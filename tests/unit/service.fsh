// What scripts/service.fsh sums a soak of the registry into: uptime, latency percentiles, memory
// from start to end, and the record shown for reading. In process, importing only the script.
import { samples, shown, summarize } from "../../scripts/service.fsh";

const RUN = {
  version: "0.1.5",
  commit: "0123456789abcdef",
  date: "2026-12-10T00:00:00.000Z",
  machine: "darwin-arm64, 8 cores",
  seconds: 60.0,
};

test("a soak's uptime, percentiles and memory are summed from its samples", () => {
  let s = samples();
  s.probes = 200;
  s.up = 199;
  s.restarts = 1;
  s.requests = 101;
  s.errors = 1;
  for (let i = 100; i >= 0; i--) s.latencies.push(i as f64);
  s.rss = [8000, 9500, 9000];
  const soak = summarize(s, RUN.clone());
  assert(soak.uptime === 0.995, `uptime ${soak.uptime}`);
  assert(
    soak.p50 === 50.0 && soak.p90 === 90.0 && soak.p99 === 99.0,
    `percentiles ${soak.p50} ${soak.p90} ${soak.p99}`,
  );
  assert(
    soak.rssFirst === 8000 && soak.rssPeak === 9500 && soak.rssLast === 9000,
    "memory",
  );
  assert(
    soak.restarts === 1 && soak.errors === 1 && soak.version === "0.1.5",
    "counts",
  );
  assert(shown(soak).includes("uptime    99.500%, 1 restart\n"), shown(soak));
  assert(shown(soak).includes("9000 KiB at the end (+1000)"), shown(soak));
});

test("a soak with no samples is all zeros, not a division by zero", () => {
  const soak = summarize(samples(), RUN.clone());
  assert(
    soak.uptime === 0.0 &&
      soak.p99 === 0.0 &&
      soak.rssPeak === 0 &&
      soak.rssLast === 0,
    "zeros",
  );
});
