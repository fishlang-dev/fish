// case: otlp_logs_and_metrics
// expect: /v1/traces: span work: true
// expect: /v1/logs: 2 records, service golden: true
// expect:   9 INFO starting, module: true, fields: true, in a span: true
// expect:   17 ERROR lost, module: false, fields: false, in a span: false
// expect: /v1/metrics: service golden: true
// expect:   jobs_total, a monotonic cumulative sum of 3: true
// expect:   queue_depth, a gauge at 4: true
// expect:   latency_seconds, a cumulative histogram of 2: true
// While spans go to a collector, std:log's entries and std:metrics' families go to the same one,
// each signal to its own path, when the batch is sent.
import { configureTracing, flushTraces, span } from "std:trace";
import { error, logger } from "std:log";
import { Counter, Gauge, Histogram } from "std:metrics";

type Got = shared<{ port: Atomic<i64>; posts: Lock<string[]> }>;

async function collect(got: Got): Promise<void> throws IoError {
  const seen = got.clone();
  const kept = got.clone();
  const server = await serve({ port: 0, hostname: "127.0.0.1", trace: false, onListen: (listening: ServeInfo) => { seen.port.store(listening.port); } }, async (req: Request) => {
    const path = req.path.clone();
    const body = await req.text();
    kept.posts.update((p) => { p.push(path + " " + body); });
    return new Response("{}");
  });
  await server.finished;
}

function logs(body: string): void {
  const records = body.split('{"timeUnixNano"').slice(1);
  console.log("/v1/logs: " + String(records.length) + " records, service golden: " + String(body.includes('"stringValue":"golden"')));
  for (const r of records) {
    const m = r.match(/"severityNumber":([0-9]+),"severityText":"([A-Z]+)","body":\{"stringValue":"([^"]*)"\}/);
    if (m === null) {
      console.log("  not a log record: " + r);
      continue;
    }
    console.log("  " + m[1] + " " + m[2] + " " + m[3] + ", module: " + String(r.includes('"key":"module"')) + ", fields: " + String(r.includes('"key":"n","value":{"intValue":"1"}')) + ", in a span: " + String(r.includes('"traceId"')));
  }
}

function metrics(body: string): void {
  console.log("/v1/metrics: service golden: " + String(body.includes('"stringValue":"golden"')));
  console.log("  jobs_total, a monotonic cumulative sum of 3: " + String(/"name":"jobs_total","description":"[^"]*","sum":\{"aggregationTemporality":2,"isMonotonic":true,"dataPoints":\[\{[^}]*"asDouble":3\}/.test(body)));
  console.log("  queue_depth, a gauge at 4: " + String(/"name":"queue_depth","description":"[^"]*","gauge":\{"dataPoints":\[\{[^}]*"asDouble":4\}/.test(body)));
  console.log("  latency_seconds, a cumulative histogram of 2: " + String(/"name":"latency_seconds","description":"[^"]*","histogram":\{"aggregationTemporality":2,"dataPoints":\[\{[^}]*"count":"2"/.test(body)));
}

async function main(): Promise<void> {
  const got: Got = shared({ port: new Atomic(0), posts: new Lock<string[]>([]) });
  spawn(collect(got.clone()));
  while (got.port.load() === 0) await sleep(1);
  configureTracing({ endpoint: "http://127.0.0.1:" + String(got.port.load()), serviceName: "golden", batchDelay: 60000 });
  const jobs = new Counter({ name: "jobs_total", help: "Jobs run." });
  const depth = new Gauge({ name: "queue_depth", help: "Jobs waiting." });
  const latency = new Histogram({ name: "latency_seconds", help: "Job latency.", buckets: [0.1, 1] });
  let work = span("work");
  logger("db").info("starting", { n: 1 });
  jobs.inc(3);
  depth.set(4);
  latency.observe(0.05);
  latency.observe(2);
  work.end();
  error("lost");
  await flushTraces();
  const posts = got.posts.update((p) => p.clone());
  for (const p of posts) {
    const space = p.indexOf(" ");
    const path = p.slice(0, space);
    const body = p.slice(space + 1);
    if (path === "/v1/traces") console.log("/v1/traces: span work: " + String(body.includes('"name":"work"')));
    else if (path === "/v1/logs") logs(body);
    else if (path === "/v1/metrics") metrics(body);
    else console.log("unexpected " + path);
  }
}
// case: otlp_signals_turned_off
// env: OTEL_LOGS_EXPORTER=none
// env: OTEL_METRICS_EXPORTER=none
// expect: /v1/traces
// OTEL_LOGS_EXPORTER and OTEL_METRICS_EXPORTER set to "none" keep those signals home while spans
// still go.
import { configureTracing, flushTraces, span } from "std:trace";
import { info } from "std:log";
import { Counter } from "std:metrics";

type Got = shared<{ port: Atomic<i64>; posts: Lock<string[]> }>;

async function collect(got: Got): Promise<void> throws IoError {
  const seen = got.clone();
  const kept = got.clone();
  const server = await serve({ port: 0, hostname: "127.0.0.1", trace: false, onListen: (listening: ServeInfo) => { seen.port.store(listening.port); } }, async (req: Request) => {
    const path = req.path.clone();
    kept.posts.update((p) => { p.push(path); });
    return new Response("{}");
  });
  await server.finished;
}

async function main(): Promise<void> {
  const got: Got = shared({ port: new Atomic(0), posts: new Lock<string[]>([]) });
  spawn(collect(got.clone()));
  while (got.port.load() === 0) await sleep(1);
  configureTracing({ endpoint: "http://127.0.0.1:" + String(got.port.load()), serviceName: "golden", batchDelay: 60000 });
  const jobs = new Counter({ name: "jobs_total", help: "Jobs run." });
  let work = span("work");
  info("starting");
  jobs.inc();
  work.end();
  await flushTraces();
  for (const p of got.posts.update((p) => p.clone())) console.log(p);
}
