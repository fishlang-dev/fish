// OpenTelemetry trace sampling in std:trace: OTEL_TRACES_SAMPLER, OTEL_TRACES_SAMPLER_ARG,
// configureTracing sampler options, parent-based propagation across traceparent, low-cost dropped
// spans, and independence of std:log and std:metrics.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { spawnSync } from "std:child_process";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { removed, scratch, text } from "./support.fsh";

function compileProg(dir: string, name: string, src: string): string {
  const file = join(dir, `${name}.fsh`);
  const bin = join(dir, name);
  try {
    writeFileSync(file, src);
    build(cachedSession(), file, bin);
  } catch (e) {
    if (e instanceof CompileError) assert(false, formatError(e, file, src));
    else assert(false, (e as { message: string }).message);
  }
  return bin;
}

function runProg(
  bin: string,
  envVars: string[],
  args: string[],
): { stdout: string; stderr: string } {
  let cmdArgs: string[] = [
    "-u",
    "OTEL_TRACES_SAMPLER",
    "-u",
    "OTEL_TRACES_SAMPLER_ARG",
    "-u",
    "OTEL_TRACES_EXPORTER",
    "-u",
    "OTEL_EXPORTER_OTLP_ENDPOINT",
    "FISH_LEAKS=1",
  ];
  for (const e of envVars) cmdArgs.push(e);
  cmdArgs.push(bin);
  for (const a of args) cmdArgs.push(a);
  const run = spawnSync("env", cmdArgs);
  const out = text(run.stdout);
  const err = text(run.stderr);
  assert(
    run.status === 0,
    `binary exited ${run.status ?? -1} (env=${envVars.join(",")}, args=${args.join(",")}):\nstdout:\n${out}\nstderr:\n${err}`,
  );
  assert(!err.includes("fish: leaked"), `memory leak detected:\n${err}`);
  return { stdout: out, stderr: err };
}

const ENV_AND_RATIO_PROG = `import { configureTracing, span, takeSpans } from "std:trace";
import { argv } from "std:process";

async function main(): Promise<void> throws IoError | AbortError {
  const mode = argv.length > 2 ? argv[2] : "";
  if (mode === "env-roots") {
    configureTracing({ exporter: "memory" });
    let sampledCount: i64 = 0;
    const total: i64 = 200;
    for (let i: i64 = 0; i < total; i++) {
      using s = span("root");
      assert(s.traceId.length === 32, "traceId should be 32 hex chars");
      assert(s.spanId.length === 16, "spanId should be 16 hex chars");
      if (s.sampled) sampledCount++;
      s.set("idx", i);
      s.addEvent("tick", { n: i });
    }
    const recorded = takeSpans().length as i64;
    assert(recorded === sampledCount, "recorded " + String(recorded) + " != sampled " + String(sampledCount));
    console.log("sampled=" + String(sampledCount));
    return;
  }

  if (mode === "ratio-deterministic") {
    configureTracing({ exporter: "memory", sampler: "traceidratio", samplerArg: 0.5 });
    const ready = shared({ port: new Atomic(0) });
    const sReady = ready.clone();
    const srv = await serve(
      {
        port: 0,
        hostname: "127.0.0.1",
        trace: true,
        onListen: (info: ServeInfo) => {
          sReady.port.store(info.port);
        },
      },
      async (_req: Request) => {
        using child = span("child");
        return new Response(child.sampled ? "1" : "0");
      },
    );
    while (ready.port.load() === 0) await sleep(1);
    const base = "http://127.0.0.1:" + String(ready.port.load());

    // Low 53 bits of traceId = 1 < 2^52 -> sampled at 0.5.
    const lowTp = "00-00000000000000000000000000000001-1111111111111111-00";
    // Low 53 bits of traceId = 2^53 - 1 >= 2^52 -> dropped at 0.5.
    const highTp = "00-0000000000000000ffffffffffffffff-2222222222222222-01";

    let h1 = new Headers();
    h1.set("traceparent", lowTp);
    const r1a = await (await fetch(base + "/a", { headers: h1 })).text();
    let h1b = new Headers();
    h1b.set("traceparent", lowTp);
    const r1b = await (await fetch(base + "/b", { headers: h1b })).text();

    let h2 = new Headers();
    h2.set("traceparent", highTp);
    const r2a = await (await fetch(base + "/c", { headers: h2 })).text();
    let h2b = new Headers();
    h2b.set("traceparent", highTp);
    const r2b = await (await fetch(base + "/d", { headers: h2b })).text();

    srv.stop();
    await srv.finished;

    assert(r1a === "1" && r1b === "1", "low traceId should deterministically sample: " + r1a + "," + r1b);
    assert(r2a === "0" && r2b === "0", "high traceId should deterministically drop: " + r2a + "," + r2b);
    const spans = takeSpans();
    // 2 requests for lowTp, each with server span + child span = 4 spans.
    assert(spans.length === 4, "expected 4 spans for lowTp, got " + String(spans.length));
    console.log("ok-deterministic");
    return;
  }

  if (mode === "programmatic-clamping") {
    configureTracing({ exporter: "memory", sampler: "traceidratio", samplerArg: -0.5 });
    for (let i: i64 = 0; i < 20; i++) {
      using s = span("neg");
      assert(!s.sampled, "negative ratio should clamp to 0");
    }
    assert(takeSpans().length === 0, "negative ratio should record 0 spans");

    configureTracing({ exporter: "memory", sampler: "traceidratio", samplerArg: 1.5 });
    for (let i: i64 = 0; i < 20; i++) {
      using s = span("over");
      assert(s.sampled, "ratio > 1 should clamp to 1");
    }
    assert(takeSpans().length === 20, "ratio > 1 should record 20 spans");
    console.log("ok-clamp");
    return;
  }

  if (mode === "dropped-fast-path") {
    configureTracing({ exporter: "memory", sampler: "always_off" });
    const err = new Error("ignored error");
    for (let i: i64 = 0; i < 1000; i++) {
      using outer = span("outer");
      assert(!outer.sampled, "outer must be unsampled");
      outer.set("k1", "value");
      outer.set("k2", i);
      outer.set("k3", true);
      outer.setStatus("error", "boom");
      outer.addEvent("ev", { a: "b", n: i });
      outer.recordError(err);
      using inner = span("inner");
      assert(!inner.sampled, "inner must be unsampled");
      assert(inner.traceId === outer.traceId, "inner must keep outer traceId");
      assert(inner.parentSpanId === outer.spanId, "inner must keep outer spanId");
    }
    assert(takeSpans().length === 0, "dropped fast path must record 0 spans");
    console.log("ok-fast");
    return;
  }

  assert(false, "unknown mode: " + mode);
}
`;

const PROPAGATION_PROG = `import { configureTracing, span, takeSpans } from "std:trace";
import { argv } from "std:process";

async function main(): Promise<void> throws IoError | AbortError {
  const mode = argv.length > 2 ? argv[2] : "";
  configureTracing({ exporter: "memory" });

  // Downstream sink server (trace: false) that echoes received traceparent header.
  const sink = shared({ port: new Atomic(0) });
  const sSink = sink.clone();
  const sinkSrv = await serve(
    {
      port: 0,
      hostname: "127.0.0.1",
      trace: false,
      onListen: (info: ServeInfo) => {
        sSink.port.store(info.port);
      },
    },
    async (req: Request) => {
      return new Response(req.headers.get("traceparent") ?? "");
    },
  );
  while (sink.port.load() === 0) await sleep(1);
  const sinkUrl = "http://127.0.0.1:" + String(sink.port.load()) + "/sink";

  // Middle service (trace: true) that creates a child span and calls sink via fetch.
  const mid = shared({ port: new Atomic(0) });
  const sMid = mid.clone();
  const midSrv = await serve(
    {
      port: 0,
      hostname: "127.0.0.1",
      trace: true,
      onListen: (info: ServeInfo) => {
        sMid.port.store(info.port);
      },
    },
    async (_req: Request) => {
      using work = span("mid-work");
      let downstreamTp = "";
      try {
        const res = await fetch(sinkUrl);
        downstreamTp = await res.text();
      } catch (e) {
        downstreamTp = "ERR:" + e.message;
      }
      return new Response(
        (work.sampled ? "1" : "0") + "|" + work.traceId + "|" + downstreamTp,
      );
    },
  );
  while (mid.port.load() === 0) await sleep(1);
  const midUrl = "http://127.0.0.1:" + String(mid.port.load()) + "/mid";

  const traceId = "4bf92f3577b34da6a3ce929d0e0e4736";
  const parentId = "00f067aa0ba902b7";

  if (mode === "incoming") {
    const incomingFlag = argv.length > 3 ? argv[3] : "";
    let h = new Headers();
    if (incomingFlag.length > 0) {
      h.set("traceparent", "00-" + traceId + "-" + parentId + "-" + incomingFlag);
    }
    const body = await (await fetch(midUrl, { headers: h })).text();
    midSrv.stop();
    sinkSrv.stop();
    await midSrv.finished;
    await sinkSrv.finished;
    const spans = takeSpans();
    console.log(body + "|" + String(spans.length));
    return;
  }

  assert(false, "unknown mode: " + mode);
}
`;

const LOGS_METRICS_PROG = `import { configureTracing, flushTraces, span } from "std:trace";
import * as log from "std:log";
import { Counter, metrics } from "std:metrics";

async function main(): Promise<void> throws IoError | AbortError {
  const got = shared({
    port: new Atomic(0),
    tracePosts: new Atomic(0),
    logPosts: new Atomic(0),
    metricPosts: new Atomic(0),
    logBodies: new Lock<string[]>([]),
  });
  const sGot = got.clone();
  const hGot = got.clone();
  const collector = await serve(
    {
      port: 0,
      hostname: "127.0.0.1",
      trace: false,
      onListen: (info: ServeInfo) => {
        sGot.port.store(info.port);
      },
    },
    async (req: Request) => {
      const body = await req.text();
      if (req.path === "/v1/traces") hGot.tracePosts.add(1);
      else if (req.path === "/v1/logs") {
        hGot.logPosts.add(1);
        hGot.logBodies.update((arr) => {
          arr.push(body);
        });
      } else if (req.path === "/v1/metrics") {
        hGot.metricPosts.add(1);
      }
      return new Response("{}");
    },
  );
  while (got.port.load() === 0) await sleep(1);

  configureTracing({
    endpoint: "http://127.0.0.1:" + String(got.port.load()),
    serviceName: "sampling-test",
    batchDelay: 60000,
    sampler: "always_off",
  });

  const counter = new Counter({
    name: "sampling_requests_total",
    help: "Total requests during sampling test",
  });

  let traceId = "";
  {
    using s = span("dropped-op");
    assert(!s.sampled, "span should be dropped under always_off");
    traceId = s.traceId;
    s.set("should.not.export", true);
    log.info("still logged under dropped span");
    counter.inc(3);
  }

  await flushTraces();
  collector.stop();
  await collector.finished;

  const textMetrics = metrics();
  assert(
    textMetrics.includes("sampling_requests_total 3"),
    "metrics() should reflect counter: " + textMetrics,
  );
  assert(
    got.tracePosts.load() === 0,
    "expected 0 /v1/traces posts under always_off, got " + String(got.tracePosts.load()),
  );
  assert(
    got.logPosts.load() >= 1,
    "expected /v1/logs post even under always_off",
  );
  assert(
    got.metricPosts.load() >= 1,
    "expected /v1/metrics post even under always_off",
  );
  const bodies = got.logBodies.update((arr) => arr.splice(0));
  assert(
    bodies.some((b) => b.includes("still logged under dropped span") && b.includes(traceId)),
    "OTLP log record should carry message and traceId",
  );
  console.log("ok-logs-metrics");
}
`;

test(
  "OTEL_TRACES_SAMPLER always_on, always_off, traceidratio and arg handling",
  () => {
    const dir = scratch("fish-trace-sampling-ratio-");
    try {
      const bin = compileProg(dir, "ratio", ENV_AND_RATIO_PROG);

      const onRes = runProg(bin, ["OTEL_TRACES_SAMPLER=always_on"], ["env-roots"]);
      assert(onRes.stdout.trim() === "sampled=200", `always_on: ${onRes.stdout}`);

      const offRes = runProg(bin, ["OTEL_TRACES_SAMPLER=always_off"], ["env-roots"]);
      assert(offRes.stdout.trim() === "sampled=0", `always_off: ${offRes.stdout}`);

      const zeroRes = runProg(
        bin,
        ["OTEL_TRACES_SAMPLER=traceidratio", "OTEL_TRACES_SAMPLER_ARG=0.0"],
        ["env-roots"],
      );
      assert(zeroRes.stdout.trim() === "sampled=0", `ratio 0.0: ${zeroRes.stdout}`);

      const oneRes = runProg(
        bin,
        ["OTEL_TRACES_SAMPLER=traceidratio", "OTEL_TRACES_SAMPLER_ARG=1.0"],
        ["env-roots"],
      );
      assert(oneRes.stdout.trim() === "sampled=200", `ratio 1.0: ${oneRes.stdout}`);

      const halfRes = runProg(
        bin,
        ["OTEL_TRACES_SAMPLER=traceidratio", "OTEL_TRACES_SAMPLER_ARG=0.5"],
        ["env-roots"],
      );
      const halfCount =
        parseInt(halfRes.stdout.trim().slice("sampled=".length as i64)) ?? -1;
      assert(
        halfCount >= 60 && halfCount <= 140,
        `ratio 0.5 expected ~100/200, got ${halfCount}`,
      );

      // Missing and invalid OTEL_TRACES_SAMPLER_ARG default to 1.0.
      const missingArg = runProg(
        bin,
        ["OTEL_TRACES_SAMPLER=traceidratio"],
        ["env-roots"],
      );
      assert(
        missingArg.stdout.trim() === "sampled=200",
        `missing arg: ${missingArg.stdout}`,
      );

      const invalidArg = runProg(
        bin,
        ["OTEL_TRACES_SAMPLER=traceidratio", "OTEL_TRACES_SAMPLER_ARG=bogus"],
        ["env-roots"],
      );
      assert(
        invalidArg.stdout.trim() === "sampled=200",
        `invalid arg: ${invalidArg.stdout}`,
      );

      // Unknown OTEL_TRACES_SAMPLER falls back to parentbased_always_on and warns.
      const unknownSampler = runProg(
        bin,
        ["OTEL_TRACES_SAMPLER=does_not_exist"],
        ["env-roots"],
      );
      assert(
        unknownSampler.stdout.trim() === "sampled=200",
        `unknown sampler: ${unknownSampler.stdout}`,
      );
      assert(
        unknownSampler.stderr.includes("unknown OTEL_TRACES_SAMPLER"),
        `expected warning on stderr: ${unknownSampler.stderr}`,
      );

      // Deterministic decision by traceId, programmatic clamping, and dropped fast path.
      const detRes = runProg(bin, [], ["ratio-deterministic"]);
      assert(detRes.stdout.trim() === "ok-deterministic", detRes.stdout);

      const clampRes = runProg(bin, [], ["programmatic-clamping"]);
      assert(clampRes.stdout.trim() === "ok-clamp", clampRes.stdout);

      const fastRes = runProg(bin, [], ["dropped-fast-path"]);
      assert(fastRes.stdout.trim() === "ok-fast", fastRes.stdout);
    } finally {
      removed(dir);
    }
  },
  { timeout: 180_000 },
);

test(
  "parentbased_* samplers follow incoming traceparent and propagate decision",
  () => {
    const dir = scratch("fish-trace-sampling-parent-");
    try {
      const bin = compileProg(dir, "prop", PROPAGATION_PROG);
      const traceId = "4bf92f3577b34da6a3ce929d0e0e4736";

      // Default (unset): parentbased_always_on.
      const defRoot = runProg(bin, [], ["incoming"]);
      const defRootParts = defRoot.stdout.trim().split("|");
      assert(defRootParts[0] === "1", `default root sampled: ${defRoot.stdout}`);
      assert(
        defRootParts[2].startsWith("00-" + defRootParts[1] + "-") &&
          defRootParts[2].endsWith("-01"),
        `default root traceparent: ${defRoot.stdout}`,
      );
      assert(defRootParts[3] === "3", `default root spans: ${defRoot.stdout}`);

      const defDrop = runProg(bin, [], ["incoming", "00"]);
      const defDropParts = defDrop.stdout.trim().split("|");
      assert(defDropParts[0] === "0", `default -00 sampled: ${defDrop.stdout}`);
      assert(defDropParts[1] === traceId, `default -00 traceId: ${defDrop.stdout}`);
      assert(
        defDropParts[2].startsWith("00-" + traceId + "-") &&
          defDropParts[2].endsWith("-00"),
        `default -00 downstream traceparent: ${defDrop.stdout}`,
      );
      assert(defDropParts[3] === "0", `default -00 spans: ${defDrop.stdout}`);

      // parentbased_always_off: root dropped, incoming -01 sampled, incoming -00 dropped.
      const pboRoot = runProg(
        bin,
        ["OTEL_TRACES_SAMPLER=parentbased_always_off"],
        ["incoming"],
      );
      const pboRootParts = pboRoot.stdout.trim().split("|");
      assert(pboRootParts[0] === "0", `pbo root sampled: ${pboRoot.stdout}`);
      assert(
        pboRootParts[2].startsWith("00-" + pboRootParts[1] + "-") &&
          pboRootParts[2].endsWith("-00"),
        `pbo root downstream traceparent: ${pboRoot.stdout}`,
      );
      assert(pboRootParts[3] === "0", `pbo root spans: ${pboRoot.stdout}`);

      const pboKeep = runProg(
        bin,
        ["OTEL_TRACES_SAMPLER=parentbased_always_off"],
        ["incoming", "01"],
      );
      const pboKeepParts = pboKeep.stdout.trim().split("|");
      assert(pboKeepParts[0] === "1", `pbo -01 sampled: ${pboKeep.stdout}`);
      assert(pboKeepParts[1] === traceId, `pbo -01 traceId: ${pboKeep.stdout}`);
      assert(
        pboKeepParts[2].startsWith("00-" + traceId + "-") &&
          pboKeepParts[2].endsWith("-01"),
        `pbo -01 downstream traceparent: ${pboKeep.stdout}`,
      );
      assert(pboKeepParts[3] === "3", `pbo -01 spans: ${pboKeep.stdout}`);

      // parentbased_traceidratio with arg 0.0: root dropped, incoming -01 sampled.
      const pbrKeep = runProg(
        bin,
        [
          "OTEL_TRACES_SAMPLER=parentbased_traceidratio",
          "OTEL_TRACES_SAMPLER_ARG=0.0",
        ],
        ["incoming", "01"],
      );
      const pbrKeepParts = pbrKeep.stdout.trim().split("|");
      assert(pbrKeepParts[0] === "1" && pbrKeepParts[3] === "3", `pbr 0.0 -01: ${pbrKeep.stdout}`);

      // parentbased_traceidratio with arg 1.0: incoming -00 still dropped.
      const pbrDrop = runProg(
        bin,
        [
          "OTEL_TRACES_SAMPLER=parentbased_traceidratio",
          "OTEL_TRACES_SAMPLER_ARG=1.0",
        ],
        ["incoming", "00"],
      );
      const pbrDropParts = pbrDrop.stdout.trim().split("|");
      assert(
        pbrDropParts[0] === "0" &&
          pbrDropParts[2].endsWith("-00") &&
          pbrDropParts[3] === "0",
        `pbr 1.0 -00: ${pbrDrop.stdout}`,
      );

      // Non-parent-based always_on overrides incoming -00.
      const forceOn = runProg(
        bin,
        ["OTEL_TRACES_SAMPLER=always_on"],
        ["incoming", "00"],
      );
      const forceOnParts = forceOn.stdout.trim().split("|");
      assert(
        forceOnParts[0] === "1" &&
          forceOnParts[2].endsWith("-01") &&
          forceOnParts[3] === "3",
        `always_on -00: ${forceOn.stdout}`,
      );

      // Non-parent-based always_off overrides incoming -01.
      const forceOff = runProg(
        bin,
        ["OTEL_TRACES_SAMPLER=always_off"],
        ["incoming", "01"],
      );
      const forceOffParts = forceOff.stdout.trim().split("|");
      assert(
        forceOffParts[0] === "0" &&
          forceOffParts[2].endsWith("-00") &&
          forceOffParts[3] === "0",
        `always_off -01: ${forceOff.stdout}`,
      );
    } finally {
      removed(dir);
    }
  },
  { timeout: 180_000 },
);

test(
  "dropped spans do not affect std:log or std:metrics export",
  () => {
    const dir = scratch("fish-trace-sampling-log-metrics-");
    try {
      const bin = compileProg(dir, "logmetrics", LOGS_METRICS_PROG);
      const res = runProg(bin, [], []);
      assert(res.stdout.trim() === "ok-logs-metrics", res.stdout);
      assert(
        res.stderr.includes('"msg":"still logged under dropped span"'),
        `stderr log missing: ${res.stderr}`,
      );
    } finally {
      removed(dir);
    }
  },
  { timeout: 180_000 },
);
