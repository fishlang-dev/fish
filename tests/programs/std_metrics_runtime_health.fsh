// case: metrics_runtime_health_render
// expect: default omits runtime: true
// expect: opt-out omits runtime: true
// expect: process_resident_memory_bytes: true
// expect: process_cpu_seconds_total: true
// expect: process_open_fds: true
// expect: process_max_fds: true
// expect: process_start_time_seconds: true
// expect: fish_runtime_tasks_live: true
// expect: fish_runtime_workers_busy: true
// expect: fish_runtime_workers_total: true
// expect: tasks_live tracks spawned tasks: true
// metrics({ includeRuntime: true }) emits process and scheduler health metrics on demand, while
// metrics() and metrics({ includeRuntime: false }) emit only registered families.
import { Counter, metrics } from "std:metrics";

function metricValue(text: string, name: string): f64 {
  for (const line of text.split("\n")) {
    if (line.startsWith(name + " ")) {
      return Number(line.slice((name.length as i64) + 1)) ?? -1;
    }
  }
  return -1;
}

async function sleeper(): Promise<void> {
  await sleep(500);
}

async function main(): Promise<void> {
  const c = new Counter({ name: "app_events_total", help: "App events." });
  c.inc();
  const plain = metrics();
  const optOut = metrics({ includeRuntime: false });
  console.log(
    "default omits runtime:",
    !plain.includes("process_resident_memory_bytes") &&
      !plain.includes("fish_runtime_tasks_live"),
  );
  console.log(
    "opt-out omits runtime:",
    !optOut.includes("process_resident_memory_bytes") &&
      !optOut.includes("fish_runtime_tasks_live"),
  );
  const full = metrics({ includeRuntime: true });
  const rss = metricValue(full, "process_resident_memory_bytes");
  const cpu = metricValue(full, "process_cpu_seconds_total");
  const openFds = metricValue(full, "process_open_fds");
  const maxFds = metricValue(full, "process_max_fds");
  const startTime = metricValue(full, "process_start_time_seconds");
  const liveBefore = metricValue(full, "fish_runtime_tasks_live");
  const busy = metricValue(full, "fish_runtime_workers_busy");
  const total = metricValue(full, "fish_runtime_workers_total");
  console.log(
    "process_resident_memory_bytes:",
    full.includes("# TYPE process_resident_memory_bytes gauge") && rss > 0,
  );
  console.log(
    "process_cpu_seconds_total:",
    full.includes("# TYPE process_cpu_seconds_total counter") && cpu >= 0,
  );
  console.log(
    "process_open_fds:",
    full.includes("# TYPE process_open_fds gauge") && openFds > 0,
  );
  console.log(
    "process_max_fds:",
    full.includes("# TYPE process_max_fds gauge") && maxFds >= openFds,
  );
  console.log(
    "process_start_time_seconds:",
    full.includes("# TYPE process_start_time_seconds gauge") &&
      startTime > 1700000000,
  );
  console.log(
    "fish_runtime_tasks_live:",
    full.includes("# TYPE fish_runtime_tasks_live gauge") && liveBefore >= 1,
  );
  console.log(
    "fish_runtime_workers_busy:",
    full.includes("# TYPE fish_runtime_workers_busy gauge") && busy >= 1,
  );
  console.log(
    "fish_runtime_workers_total:",
    full.includes("# TYPE fish_runtime_workers_total gauge") && total >= 1,
  );
  const t1 = spawn(sleeper());
  const t2 = spawn(sleeper());
  const t3 = spawn(sleeper());
  const liveDuring = metricValue(
    metrics({ includeRuntime: true }),
    "fish_runtime_tasks_live",
  );
  t1.abort();
  t2.abort();
  t3.abort();
  console.log("tasks_live tracks spawned tasks:", liveDuring >= liveBefore + 3);
}

// case: metrics_runtime_health_handler
// expect: default handler has runtime: true
// expect: opt-out handler omits runtime: true
// metricsHandler includes runtime health by default; createMetricsHandler({ includeRuntime: false })
// omits it.
import { createMetricsHandler, metricsHandler } from "std:metrics";

async function main(): Promise<void> throws IoError | AbortError {
  let app = new Router();
  app.get("/metrics", metricsHandler);
  app.get(
    "/metrics-plain",
    createMetricsHandler({ includeRuntime: false }),
  );
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(
    serve(
      {
        port: 0,
        hostname: "127.0.0.1",
        onListen: (info) => {
          seen.port.store(info.port);
        },
      },
      app.handler(),
    ),
  );
  while (found.port.load() === 0) await sleep(1);
  const base = "http://127.0.0.1:" + String(found.port.load());
  const r1 = await fetch(base + "/metrics");
  const t1 = await r1.text();
  const r2 = await fetch(base + "/metrics-plain");
  const t2 = await r2.text();
  console.log(
    "default handler has runtime:",
    t1.includes("process_resident_memory_bytes ") &&
      t1.includes("process_cpu_seconds_total ") &&
      t1.includes("fish_runtime_tasks_live ") &&
      t1.includes("fish_runtime_workers_total "),
  );
  console.log(
    "opt-out handler omits runtime:",
    !t2.includes("process_resident_memory_bytes") &&
      !t2.includes("fish_runtime_tasks_live") &&
      t2.includes("http_requests_total"),
  );
}

// case: metrics_runtime_health_otlp
// expect: otlp runtime health: true
// OTLP metrics export includes process and Fish runtime health metrics alongside registered ones.
import { configureTracing, flushTraces, span } from "std:trace";
import { Counter } from "std:metrics";

type Got = shared<{ port: Atomic<i64>; body: Lock<string> }>;

async function collect(got: Got): Promise<void> throws IoError {
  const seen = got.clone();
  const kept = got.clone();
  const server = await serve(
    {
      port: 0,
      hostname: "127.0.0.1",
      trace: false,
      onListen: (listening: ServeInfo) => {
        seen.port.store(listening.port);
      },
    },
    async (req: Request) => {
      const path = req.path.clone();
      const body = await req.text();
      if (path === "/v1/metrics") {
        kept.body.update((_b) => body);
      }
      return new Response("{}");
    },
  );
  await server.finished;
}

async function main(): Promise<void> {
  const got: Got = shared({ port: new Atomic(0), body: new Lock<string>("") });
  spawn(collect(got.clone()));
  while (got.port.load() === 0) await sleep(1);
  configureTracing({
    endpoint: "http://127.0.0.1:" + String(got.port.load()),
    serviceName: "health",
    batchDelay: 60000,
  });
  const jobs = new Counter({ name: "jobs_total", help: "Jobs." });
  let s = span("work");
  jobs.inc();
  s.end();
  await flushTraces();
  const body = got.body.update((b) => b.clone());
  const ok =
    body.includes('"name":"jobs_total"') &&
    body.includes('"name":"process_resident_memory_bytes"') &&
    /"name":"process_cpu_seconds_total","description":"[^"]*","sum":\{"aggregationTemporality":2,"isMonotonic":true/.test(
      body,
    ) &&
    body.includes('"name":"process_open_fds"') &&
    body.includes('"name":"process_max_fds"') &&
    body.includes('"name":"process_start_time_seconds"') &&
    body.includes('"name":"fish_runtime_tasks_live"') &&
    body.includes('"name":"fish_runtime_workers_busy"') &&
    body.includes('"name":"fish_runtime_workers_total"');
  console.log("otlp runtime health:", ok);
}
