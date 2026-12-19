// What scripts/soak.fsh measures of the registry run as a service, summed into the one line of JSON
// it records per release in benchmarks/service.jsonl, and that line shown for reading.
import { percentile } from "std:load";

// Everything one run saw: health probes and those answered 200, restarts after the service
// exited, requests sent and those not answered 200, each answered request's latency in µs, and
// the service's resident memory in KiB, sampled once a tick.
export type Samples = {
  probes: i64;
  up: i64;
  restarts: i64;
  requests: i64;
  errors: i64;
  latencies: f64[];
  rss: i64[];
};

export type Run = {
  version: string;
  commit: string;
  date: string;
  machine: string;
  seconds: f64;
};

export type Soak = {
  version: string;
  commit: string;
  date: string;
  machine: string;
  seconds: f64;
  uptime: f64;
  restarts: i64;
  requests: i64;
  errors: i64;
  p50: f64;
  p90: f64;
  p99: f64;
  rssFirst: i64;
  rssPeak: i64;
  rssLast: i64;
};

export function samples(): Samples {
  return {
    probes: 0,
    up: 0,
    restarts: 0,
    requests: 0,
    errors: 0,
    latencies: [],
    rss: [],
  };
}

export function summarize(s: Ref<Samples>, run: Run): Soak {
  let sorted = s.latencies.clone();
  sorted.sort((a, b) => a - b);
  let peak: i64 = 0;
  for (const r of s.rss) if (r > peak) peak = r;
  const n = s.rss.length;
  return {
    version: run.version,
    commit: run.commit,
    date: run.date,
    machine: run.machine,
    seconds: run.seconds,
    uptime: s.probes === 0 ? 0.0 : (s.up as f64) / (s.probes as f64),
    restarts: s.restarts,
    requests: s.requests,
    errors: s.errors,
    p50: percentile(sorted, 50.0),
    p90: percentile(sorted, 90.0),
    p99: percentile(sorted, 99.0),
    rssFirst: n === 0 ? 0 : s.rss[0],
    rssPeak: peak,
    rssLast: n === 0 ? 0 : s.rss[n - 1],
  };
}

export function shown(s: Ref<Soak>): string {
  return [
    `fishc ${s.version} at ${s.commit === "" ? "an unknown commit" : s.commit.slice(0, 12)}, ${s.seconds.toFixed(0)} s on ${s.machine}`,
    `  uptime    ${(s.uptime * 100.0).toFixed(3)}%, ${s.restarts} restart${s.restarts === 1 ? "" : "s"}`,
    `  requests  ${s.requests}, ${s.errors} not answered 200`,
    `  latency   p50 ${s.p50.toFixed(0)} µs, p90 ${s.p90.toFixed(0)} µs, p99 ${s.p99.toFixed(0)} µs`,
    `  memory    ${s.rssFirst} KiB at the start, ${s.rssPeak} KiB at its peak, ${s.rssLast} KiB at the end (${s.rssLast - s.rssFirst >= 0 ? "+" : ""}${s.rssLast - s.rssFirst})`,
  ].join("\n");
}
