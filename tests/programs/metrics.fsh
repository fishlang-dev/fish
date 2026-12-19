// case: metrics_render
// expect: # HELP jobs_total Jobs done.\nOn two lines, \\ escaped.
// expect: # TYPE jobs_total counter
// expect: jobs_total 1
// expect: jobs_total{queue="mail"} 2.5
// expect: jobs_total{queue="a\"b\nc"} 1
// expect: # HELP in_progress Jobs in progress.
// expect: # TYPE in_progress gauge
// expect: in_progress 4.5
// expect: # HELP size_bytes Sizes.
// expect: # TYPE size_bytes histogram
// expect: size_bytes_bucket{kind="a",le="10"} 2
// expect: size_bytes_bucket{kind="a",le="100"} 3
// expect: size_bytes_bucket{kind="a",le="+Inf"} 4
// expect: size_bytes_sum{kind="a"} 1065
// expect: size_bytes_count{kind="a"} 4
// Counters, gauges and histograms in the text exposition format: families in the order they were
// registered, series in the order first recorded, label values and help escaped, and a histogram's
// buckets cumulative, a value on a bound counted in it.
import { Counter, Gauge, Histogram, metrics } from "std:metrics";
function main() {
  const jobs = new Counter({ name: "jobs_total", help: "Jobs done.\nOn two lines, \\ escaped.", labelNames: ["queue"] });
  jobs.inc();
  jobs.inc(2, { queue: "mail" });
  jobs.inc(0.5, { queue: "mail" });
  jobs.inc(1, { queue: "a\"b\nc" });
  const busy = new Gauge({ name: "in_progress", help: "Jobs in progress." });
  busy.set(5);
  busy.dec();
  busy.inc(0.5);
  const sizes = new Histogram({ name: "size_bytes", help: "Sizes.", labelNames: ["kind"], buckets: [10, 100] });
  const seen: f64[] = [5, 10, 50, 1000];
  for (const n of seen) sizes.observe(n, { kind: "a" });
  console.log(metrics().trimEnd());
}
// case: metrics_default_buckets
// expect: wait_seconds_bucket{le="0.005"} 0
// expect: wait_seconds_bucket{le="10"} 1
// expect: wait_seconds_bucket{le="+Inf"} 2
// expect: wait_seconds_count 2
// A histogram given no buckets has Prometheus's defaults, 0.005 to 10 seconds.
import { Histogram, metrics } from "std:metrics";
function main() {
  const wait = new Histogram({ name: "wait_seconds", help: "Waits." });
  wait.observe(7);
  wait.observe(60);
  for (const line of metrics().split("\n")) {
    if (line.includes("\"0.005\"") || line.includes("\"10\"") || line.includes("+Inf") || line.includes("_count")) console.log(line);
  }
}
// case: metrics_duplicate_name
// panic: a metric with the name jobs_total has already been registered
import { Counter } from "std:metrics";
function main() {
  const a = new Counter({ name: "jobs_total", help: "Jobs." });
  const b = new Counter({ name: "jobs_total", help: "Jobs again." });
  a.inc();
  b.inc();
}
// case: metrics_unknown_label
// panic: label "queue" wasn't registered with this metric
import { Counter } from "std:metrics";
function main() {
  const jobs = new Counter({ name: "jobs_total", help: "Jobs." });
  jobs.inc(1, { queue: "mail" });
}
// case: metrics_counter_down
// panic: a counter can't go down
import { Counter } from "std:metrics";
function main() {
  const jobs = new Counter({ name: "jobs_total", help: "Jobs." });
  jobs.inc(-1);
}
// case: metrics_bad_name
// panic: invalid metric name: "2xx"
import { Gauge } from "std:metrics";
function main() {
  const g = new Gauge({ name: "2xx", help: "Bad." });
  g.set(1);
}
// case: metrics_served
// expect: 200 text/plain; version=0.0.4; charset=utf-8
// expect: http_requests_total{method="GET",status="200"} 2
// expect: http_requests_total{method="POST",status="404"} 1
// expect: http_request_duration_seconds_count{method="GET",status="200"} 2
// expect: http_request_duration_seconds_count{method="POST",status="404"} 1
// serve counts each request it answers by method and status, and times it; metricsHandler answers
// GET /metrics with every metric, its own request counted only after it answers.
import { metricsHandler } from "std:metrics";
async function main(): Promise<void> throws IoError | AbortError {
  let app = new Router();
  app.get("/", async (_req) => new Response("ok"));
  app.get("/metrics", metricsHandler);
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const base = "http://127.0.0.1:" + String(found.port.load());
  await fetch(base + "/");
  await fetch(base + "/");
  await fetch(base + "/nowhere", { method: "POST" });
  const res = await fetch(base + "/metrics");
  console.log(res.status, res.headers.get("content-type") ?? "-");
  const text = await res.text();
  for (const line of text.split("\n")) {
    if (line.startsWith("http_requests_total{") || line.startsWith("http_request_duration_seconds_count")) console.log(line);
  }
}
// case: metrics_request_cost
// expect: in a request: true
// expect: http_request_cpu_seconds_total true
// expect: http_request_allocations_total true
// expect: http_request_allocated_bytes_total true
// serve charges each request what its tasks cost until it answers, read with cost() in a handler
// and added up by method and status.
import { cost, metrics } from "std:metrics";
async function main(): Promise<void> throws IoError | AbortError {
  let app = new Router();
  app.get("/", async (_req) => {
    let rows: i64[][] = [];
    for (let i = 0; i < 100; i++) rows.push([i]);
    const c = cost();
    return new Response(String(c !== null && c!.allocations >= 100) + " " + String(rows.length));
  });
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const res = await fetch("http://127.0.0.1:" + String(found.port.load()) + "/");
  const body = await res.text();
  console.log("in a request:", body.startsWith("true"));
  for (const line of metrics().split("\n")) {
    const m = line.match(/^(http_request_(?:cpu_seconds|allocations|allocated_bytes)_total)\{method="GET",status="200"\} (.+)$/);
    if (m !== null) console.log(m[1]!, m[1]! === "http_request_cpu_seconds_total" ? Number(m[2]!)! >= 0 : Number(m[2]!)! > 0);
  }
}
// case: metrics_measure
// expect: true
// expect: 1000 true true 1 true
// measure() runs a task and gives its value and what it and the tasks it spawned cost; outside a
// request or measure(), cost() is null.
import { cost, measure } from "std:metrics";
async function leaf(): Promise<i64> {
  return 1;
}
async function work(n: i64): Promise<i64> {
  let rows: i64[][] = [];
  for (let i = 0; i < n; i++) rows.push([i, i]);
  const h = spawn(leaf());
  await h;
  return rows.length as i64;
}
async function main() {
  const outside = cost();
  console.log(outside === null);
  const m = await measure(work(1000));
  console.log(m.value, m.cost.allocations >= 1000, m.cost.allocatedBytes >= 16000, m.cost.tasks, m.cost.cpuMs >= 0);
}
