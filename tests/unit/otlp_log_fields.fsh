// Per-field typed OTLP AnyValue export for std:log entries on /v1/logs:
// strings, integers, floats, booleans, null, nested objects (kvlistValue),
// arrays (arrayValue), escaped keys/values, empty fields, non-object fields,
// and deep nesting under bounded recursion, with zero leaks under FISH_LEAKS=1.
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
    "OTEL_TRACES_EXPORTER",
    "-u",
    "OTEL_EXPORTER_OTLP_ENDPOINT",
    "-u",
    "OTEL_LOGS_EXPORTER",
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
    `binary exited ${run.status ?? -1}:\nstdout:\n${out}\nstderr:\n${err}`,
  );
  assert(!err.includes("fish: leaked"), `memory leak detected:\n${err}`);
  return { stdout: out, stderr: err };
}

const OTLP_LOG_FIELDS_PROG = `import { configureTracing, flushTraces, span } from "std:trace";
import * as log from "std:log";

function findRecord(records: Ref<string[]>, msg: string): string {
  const needle = '"body":{"stringValue":' + JSON.stringify(msg) + "}";
  for (let i: usize = 0; i < records.length; i++) {
    if (records[i].includes(needle)) return records[i].clone();
  }
  assert(false, "missing log record for message: " + msg);
  return "";
}

async function main(): Promise<void> throws IoError | AbortError | JsonError {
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
    serviceName: "log-fields-test",
    batchDelay: 60000,
  });

  // 1. All primitive and nested OTLP AnyValue types in one object.
  {
    using _s = span("typed-op");
    log.logger("billing").info("typed-fields", {
      str: "hello",
      posInt: 42,
      negInt: -7,
      zero: 0,
      bigInt: 9223372036854775807,
      flt: 3.25,
      negFlt: -0.5,
      yes: true,
      no: false,
      nothing: null,
      nested: {
        user: "ada",
        retries: 3,
        ok: true,
        emptyObj: {},
        tags: ["a", "b"],
      },
      items: [1, 2.5, "x", false, null, { k: "v" }, []],
    });
  }

  // 2. Escaped characters in keys and values.
  log.warn("escaped-fields", {
    "k\\"quote": "line1\\nline2\\t\\\\\\"end\\"",
    "back\\\\slash": "caf\\u00e9",
  });

  // 3. Empty object and omitted fields.
  log.info("empty-object", {});
  log.error("no-fields");

  // 4. Non-object JSON value passed as fields.
  log.info("array-root", [10, "twenty", true, null]);

  // 5. Deeply nested structure exceeding the recursion limit.
  let deepJson = "99";
  for (let i: i64 = 0; i < 80; i++) deepJson = '{"n":' + deepJson + "}";
  const deepVal = JSON.parse(deepJson);
  log.info("deep-nested", { marker: "alive", deep: deepVal });

  await flushTraces();
  collector.stop();
  await collector.finished;

  const bodies = got.bodies.update((arr) => arr.splice(0));
  assert(bodies.length >= 1, "expected at least one /v1/logs POST");

  // Every posted OTLP payload must parse cleanly as JSON.
  let records: string[] = [];
  for (const b of bodies) {
    JSON.parse(b);
    const parts = b.split('{"timeUnixNano"').slice(1);
    for (const p of parts) records.push('{"timeUnixNano"' + p);
  }
  assert(records.length === 6, "expected 6 log records, got " + String(records.length));

  // Verify 1: typed fields exported individually without a "fields" wrapper.
  const r1 = findRecord(records, "typed-fields");
  assert(!r1.includes('"key":"fields"'), "object fields should not use fields wrapper: " + r1);
  assert(r1.includes('"key":"module","value":{"stringValue":"billing"}'), "missing module: " + r1);
  assert(r1.includes('"key":"str","value":{"stringValue":"hello"}'), "missing str: " + r1);
  assert(r1.includes('"key":"posInt","value":{"intValue":"42"}'), "missing posInt: " + r1);
  assert(r1.includes('"key":"negInt","value":{"intValue":"-7"}'), "missing negInt: " + r1);
  assert(r1.includes('"key":"zero","value":{"intValue":"0"}'), "missing zero: " + r1);
  assert(
    r1.includes('"key":"bigInt","value":{"intValue":"9223372036854775807"}'),
    "missing bigInt: " + r1,
  );
  assert(r1.includes('"key":"flt","value":{"doubleValue":3.25}'), "missing flt: " + r1);
  assert(r1.includes('"key":"negFlt","value":{"doubleValue":-0.5}'), "missing negFlt: " + r1);
  assert(r1.includes('"key":"yes","value":{"boolValue":true}'), "missing yes: " + r1);
  assert(r1.includes('"key":"no","value":{"boolValue":false}'), "missing no: " + r1);
  assert(r1.includes('"key":"nothing","value":{}'), "missing null AnyValue: " + r1);
  assert(
    r1.includes(
      '"key":"nested","value":{"kvlistValue":{"values":[' +
        '{"key":"user","value":{"stringValue":"ada"}},' +
        '{"key":"retries","value":{"intValue":"3"}},' +
        '{"key":"ok","value":{"boolValue":true}},' +
        '{"key":"emptyObj","value":{"kvlistValue":{"values":[]}}},' +
        '{"key":"tags","value":{"arrayValue":{"values":[{"stringValue":"a"},{"stringValue":"b"}]}}}' +
        ']}}',
    ),
    "missing nested kvlistValue: " + r1,
  );
  assert(
    r1.includes(
      '"key":"items","value":{"arrayValue":{"values":[' +
        '{"intValue":"1"},' +
        '{"doubleValue":2.5},' +
        '{"stringValue":"x"},' +
        '{"boolValue":false},' +
        '{},' +
        '{"kvlistValue":{"values":[{"key":"k","value":{"stringValue":"v"}}]}},' +
        '{"arrayValue":{"values":[]}}' +
        ']}}',
    ),
    "missing items arrayValue: " + r1,
  );
  assert(r1.includes('"traceId":"'), "missing traceId on in-span log: " + r1);

  // Verify 2: escaped characters in keys and values.
  const r2 = findRecord(records, "escaped-fields");
  assert(
    r2.includes('"key":"k\\\\"quote","value":{"stringValue":"line1\\\\nline2\\\\t\\\\\\\\\\\\"end\\\\""}'),
    "missing escaped key/value: " + r2,
  );
  assert(
    r2.includes('"key":"back\\\\\\\\slash","value":{"stringValue":"caf\\u00e9"}'),
    "missing escaped backslash key: " + r2,
  );

  // Verify 3: empty fields object and omitted fields emit empty attributes list.
  const r3 = findRecord(records, "empty-object");
  assert(r3.includes('"attributes":[]'), "empty fields object should emit empty attributes: " + r3);
  const r4 = findRecord(records, "no-fields");
  assert(r4.includes('"attributes":[]'), "omitted fields should emit empty attributes: " + r4);

  // Verify 4: non-object JSON value exported as typed AnyValue under "fields".
  const r5 = findRecord(records, "array-root");
  assert(
    r5.includes(
      '"key":"fields","value":{"arrayValue":{"values":[{"intValue":"10"},{"stringValue":"twenty"},{"boolValue":true},{}]}}',
    ),
    "non-object array should export under fields as arrayValue: " + r5,
  );

  // Verify 5: deeply nested object stays valid JSON, preserves sibling typed attributes,
  // and degrades the excess depth to stringValue instead of overflowing the stack.
  const r6 = findRecord(records, "deep-nested");
  assert(r6.includes('"key":"marker","value":{"stringValue":"alive"}'), "missing sibling marker: " + r6);
  assert(r6.includes('"key":"deep","value":{"kvlistValue":'), "deep should start as kvlistValue: " + r6);
  assert(r6.includes('"stringValue":"{\\\\"n\\\\":'), "excess nesting should degrade to stringValue: " + r6);

  console.log("ok-otlp-log-fields");
}
`;

test(
  "std:log exports each field as a typed OTLP AnyValue attribute on /v1/logs",
  () => {
    const dir = scratch("fish-otlp-log-fields-");
    try {
      const bin = compileProg(dir, "otlp_fields", OTLP_LOG_FIELDS_PROG);
      const res = runProg(bin, [], []);
      assert(res.stdout.trim() === "ok-otlp-log-fields", res.stdout);
    } finally {
      removed(dir);
    }
  },
  { timeout: 180_000 },
);
