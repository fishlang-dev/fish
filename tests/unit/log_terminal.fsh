// Terminal-readable stderr formatting for std:log: aligned colored lines when stderr is a
// terminal or FISH_LOG_FORMAT=pretty/text, JSON lines otherwise or when FISH_LOG_FORMAT=json,
// NO_COLOR respected, control/ANSI characters neutralized, and OTLP /v1/logs export unchanged.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { spawnSync } from "std:child_process";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { removed, same, scratch, text } from "./support.fsh";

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
): { stdout: string; stderr: string } {
  let cmdArgs: string[] = [
    "-u",
    "FISH_LOG",
    "-u",
    "FISH_LOG_FORMAT",
    "-u",
    "NO_COLOR",
    "-u",
    "TERM",
    "-u",
    "OTEL_TRACES_EXPORTER",
    "-u",
    "OTEL_EXPORTER_OTLP_ENDPOINT",
    "-u",
    "OTEL_LOGS_EXPORTER",
    "FISH_LEAKS=1",
  ];
  for (const e of envVars) cmdArgs.push(e);
  cmdArgs.push(bin);
  const run = spawnSync("env", cmdArgs);
  const out = text(run.stdout);
  const err = text(run.stderr);
  assert(
    run.status === 0,
    `binary exited ${run.status ?? -1}:\nstdout:\n${out}\nstderr:\n${err}`,
  );
  assert(!err.includes("fish: leaked"), `memory leak detected:\n${err}`);
  return { stdout: out, stderr: err };
}

function stripAnsi(s: string): string {
  let out = "";
  let i: usize = 0;
  while (i < s.length) {
    if (
      (s.charCodeAt(i) as i64) === 27 &&
      i + 1 < s.length &&
      (s.charCodeAt(i + 1) as i64) === 91
    ) {
      i += 2;
      while (i < s.length) {
        const c = s.charCodeAt(i) as i64;
        i += 1;
        if (c >= 64 && c <= 126) break;
      }
      continue;
    }
    out += s.slice(i as i64, (i + 1) as i64);
    i += 1;
  }
  return out;
}

function splitNonEmpty(s: string): string[] {
  let out: string[] = [];
  for (const line of s.split("\n")) {
    if (line.length > 0) out.push(line);
  }
  return out;
}

const LOG_PROGRAM = `import * as log from "std:log";
import { isatty } from "std:tty";

async function main(): Promise<void> throws IoError | AbortError {
  const _tty = isatty(2);
  log.debug("booting", { attempt: 1, ok: true });
  log.info("ready", { user: "ann", note: "hello world", empty: "" });
  log.warn("list", [1, 2]);
  const db = log.logger("db.pool");
  db.error("query failed", { sql: "select 1", meta: { retries: 3 } });
  log.info("unsafe\\u001b[31mred\\nforged\\r\\t\\u009b32m", {
    val: "a\\u001b[2Jb\\nc",
    eq: "k=v",
  });
}
`;

const OTLP_PRETTY_PROGRAM = `import { configureTracing, flushTraces } from "std:trace";
import * as log from "std:log";

async function main(): Promise<void> throws IoError | AbortError {
  const got = shared({
    port: new Atomic(0),
    bodies: new Lock<string[]>([]),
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
      if (req.path === "/v1/logs") {
        hGot.bodies.update((arr) => {
          arr.push(body);
        });
      }
      return new Response("{}");
    },
  );
  while (got.port.load() === 0) await sleep(1);

  configureTracing({
    endpoint: "http://127.0.0.1:" + String(got.port.load()),
    serviceName: "pretty-otlp-test",
    batchDelay: 60000,
  });

  const mod = log.logger("api");
  mod.warn("disk\\nfull", { host: "node-1", used: 95, critical: true });
  await flushTraces();
  collector.stop();
  await collector.finished;

  const bodies = got.bodies.update((arr) => arr.splice(0));
  assert(bodies.length === 1, "expected 1 OTLP /v1/logs batch");
  const payload = bodies[0];
  assert(
    payload.includes('"severityText":"WARN"'),
    "OTLP severityText unchanged: " + payload,
  );
  assert(
    payload.includes('"body":{"stringValue":"disk\\\\nfull"}'),
    "OTLP body unchanged: " + payload,
  );
  assert(
    payload.includes('{"key":"module","value":{"stringValue":"api"}}'),
    "OTLP module attribute unchanged: " + payload,
  );
  assert(
    payload.includes('{"key":"host","value":{"stringValue":"node-1"}}'),
    "OTLP string attribute unchanged: " + payload,
  );
  assert(
    payload.includes('{"key":"used","value":{"intValue":"95"}}'),
    "OTLP int attribute unchanged: " + payload,
  );
  assert(
    payload.includes('{"key":"critical","value":{"boolValue":true}}'),
    "OTLP bool attribute unchanged: " + payload,
  );
  console.log("otlp-ok");
}
`;

test(
  "std:log formats readable aligned lines with FISH_LOG_FORMAT and NO_COLOR while keeping JSON and OTLP unchanged",
  () => {
    const dir = scratch("fish-log-term-");
    try {
      const bin = compileProg(dir, "log_term", LOG_PROGRAM);

    // 1. Default non-TTY emits JSON lines unchanged.
    const defRun = runProg(bin, ["FISH_LOG=debug"]);
    const defLines = splitNonEmpty(defRun.stderr);
    same(String(defLines.length), "5", "default non-TTY line count");
    for (const line of defLines) {
      assert(line.startsWith('{"ts":"'), `expected JSON line: ${line}`);
    }

    // 2. FISH_LOG_FORMAT=json forces JSON lines.
    const jsonRun = runProg(bin, ["FISH_LOG=debug", "FISH_LOG_FORMAT=JSON"]);
    const jsonLines = splitNonEmpty(jsonRun.stderr);
    same(String(jsonLines.length), "5", "forced JSON line count");
    for (const line of jsonLines) {
      assert(line.startsWith('{"ts":"'), `expected forced JSON line: ${line}`);
    }

    // 3. FISH_LOG_FORMAT=pretty emits colored aligned lines with fields after message.
    const prettyRun = runProg(bin, [
      "FISH_LOG=debug",
      "FISH_LOG_FORMAT=pretty",
    ]);
    assert(
      prettyRun.stderr.includes("\u001b["),
      `expected ANSI colors in pretty output:\n${prettyRun.stderr}`,
    );
    const prettyLines = splitNonEmpty(prettyRun.stderr);
    same(String(prettyLines.length), "5", "pretty line count");
    const stripped = prettyLines.map((l) => stripAnsi(l));
    // Verify timestamp (24 chars) + space + fixed-width 5-char level + space + message & fields.
    same(
      stripped[0].slice(24),
      " DEBUG booting attempt=1 ok=true",
      "DEBUG pretty line",
    );
    same(
      stripped[1].slice(24),
      ' INFO  ready user=ann note="hello world" empty=""',
      "INFO pretty line",
    );
    same(
      stripped[2].slice(24),
      " WARN  list fields=[1,2]",
      "WARN pretty line with non-object fields",
    );
    same(
      stripped[3].slice(24),
      ' ERROR [db.pool] query failed sql="select 1" meta={"retries":3}',
      "ERROR pretty line with module and nested object",
    );
    same(
      stripped[4].slice(24),
      ' INFO  unsafe\\x1b[31mred\\nforged\\r\\t\\x9b32m val="a\\x1b[2Jb\\nc" eq="k=v"',
      "control chars and ANSI escapes neutralized",
    );

    // 4. NO_COLOR=1 strips all ANSI escape sequences while preserving aligned layout and fields.
    const noColorRun = runProg(bin, [
      "FISH_LOG=debug",
      "FISH_LOG_FORMAT=text",
      "NO_COLOR=1",
    ]);
    assert(
      !noColorRun.stderr.includes("\u001b"),
      `NO_COLOR=1 must emit no ESC bytes:\n${noColorRun.stderr}`,
    );
    assert(
      !noColorRun.stderr.includes("\u009b"),
      `NO_COLOR=1 must emit no C1 CSI bytes:\n${noColorRun.stderr}`,
    );
    const noColorLines = splitNonEmpty(noColorRun.stderr);
    same(String(noColorLines.length), "5", "NO_COLOR line count");
    for (let i: usize = 0; i < 5; i++) {
      assert(
        noColorLines[i].slice(23, 24) === "Z",
        `ISO UTC timestamp at column 23: ${noColorLines[i]}`,
      );
      same(
        noColorLines[i].slice(24),
        stripped[i].slice(24),
        `NO_COLOR line ${i} matches stripped colored layout`,
      );
    }

    // 5. OTLP /v1/logs export is unchanged when FISH_LOG_FORMAT=pretty is active.
    const otlpBin = compileProg(dir, "log_otlp_pretty", OTLP_PRETTY_PROGRAM);
    const otlpRun = runProg(otlpBin, [
      "FISH_LOG=debug",
      "FISH_LOG_FORMAT=pretty",
      "NO_COLOR=1",
    ]);
    same(otlpRun.stdout.trim(), "otlp-ok", "OTLP export verified");
      assert(
        otlpRun.stderr.includes(
          "WARN  [api] disk\\nfull host=node-1 used=95 critical=true",
        ),
        `expected pretty stderr alongside OTLP export:\n${otlpRun.stderr}`,
      );
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);
