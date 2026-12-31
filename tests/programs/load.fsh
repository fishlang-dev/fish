// case: load_once
// expect: 3 3
// expect: status is 200 3 0
// expect: is 201 0 3
// With no duration and no stages, each user runs one iteration; checks on a server in the same
// program count every pass and failure.
import { check, LoadError, run } from "std:load";
async function main(): Promise<void> throws LoadError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (_req: Request) => new Response("ok")));
  while (found.port.load() === 0) await sleep(1);
  const url = "http://127.0.0.1:" + String(found.port.load()) + "/";
  const s = await run({ vus: 3 }, async () => {
    try {
      const res = await fetch(url);
      check(res, { "status is 200": (r) => r.status === 200, "is 201": (r) => r.status === 201 });
    } catch (_e) {}
  });
  console.log(s.durations.length, s.vusMax);
  for (const c of s.checks) console.log(c.name, c.passes, c.fails);
}
// case: load_stages
// expect: 1 5 10 5 0 -1
// expect: 3 3 -1
// expect: 90000 1500 250 7200000
// Stages ramp linearly from the starting users, 1 unless vus says, to each target; a fixed
// duration keeps vus users; past the end there are none.
import { LoadError, parseDuration, vusAt } from "std:load";
function main(): void throws LoadError {
  const ramp = { stages: [{ duration: "1s", target: 10 }, { duration: "1s", target: 0 }] };
  console.log(vusAt(ramp.clone(), 0.0), vusAt(ramp.clone(), 450.0), vusAt(ramp.clone(), 1000.0), vusAt(ramp.clone(), 1500.0), vusAt(ramp.clone(), 1999.9), vusAt(ramp, 2000.0));
  const fixed = { vus: 3, duration: "1m" };
  console.log(vusAt(fixed.clone(), 0.0), vusAt(fixed.clone(), 59999.0), vusAt(fixed, 60000.0));
  console.log(parseDuration("1m30s"), parseDuration("1.5s"), parseDuration("250ms"), parseDuration("2h"));
}
// case: load_bad_duration
// expect: '30 seconds' isn't a duration; write one as k6 does, as "30s", "1m30s" or "500ms"
// expect: a stage's target is -2; give a number of users from 0 up
import { run, vusAt } from "std:load";
async function main(): Promise<void> {
  try {
    const _n = vusAt({ duration: "30 seconds" }, 0.0);
  } catch (e) {
    console.log(e.message);
  }
  try {
    const _s = await run({ stages: [{ duration: "1s", target: -2 }] }, async () => {});
  } catch (e) {
    console.log(e.message);
  }
}
// case: load_ramp
// expect: true true true
// expect: 2 slow
// A short ramp up and down runs several users at its peak and counts what iterations report.
import { countError, LoadError, run } from "std:load";
async function main(): Promise<void> throws LoadError {
  const counter = shared({ n: new Atomic(0) });
  const seen = counter.clone();
  const s = await run({ stages: [{ duration: "200ms", target: 4 }, { duration: "100ms", target: 0 }] }, async () => {
    await sleep(2);
    if (seen.n.add(1) < 2) countError("slow");
  });
  console.log(s.vusMax >= 3, s.durations.length > 10, s.seconds >= 0.3);
  for (const e of s.errors) console.log(e.count, e.message);
}
// case: load_report
// expect: 2.5 1 4 3.25
// expect:   checks..................: 75.00% 3 passed, 1 failed
// expect:     ok status is 200: 2 passed, 0 failed
// expect:     FAIL fast: 1 passed, 1 failed
// expect:   iterations..............: 4 2.00/s
// expect:   iteration_duration......: avg=626µs min=500µs med=650µs max=705µs p(90)=704µs p(95)=704µs p(99)=705µs
// expect:   errors..................: 1
// expect:     1 x refused
// expect:   vus_max.................: 2
// Percentiles fall between the nearest ranks, as k6's do, and the summary reads as k6's end of test.
import { percentile, report, type Summary } from "std:load";
function main(): void {
  const xs = [1.0, 2.0, 3.0, 4.0];
  console.log(percentile(xs, 50.0), percentile(xs, 0.0), percentile(xs, 100.0), percentile(xs, 75.0));
  const summary: Summary = { durations: [0.5, 0.6, 0.7, 0.705], seconds: 2.0, vusMax: 2, checks: [{ name: "status is 200", passes: 2, fails: 0 }, { name: "fast", passes: 1, fails: 1 }], errors: [{ message: "refused", count: 1 }] };
  console.log(report(summary));
}
// case: load_iteration_panics
// expect: 1 2 no user 2
// A panic in an iteration ends that user and is counted as an error; the run still ends.
import { LoadError, run } from "std:load";
async function main(): Promise<void> throws LoadError {
  const n = shared({ c: new Atomic(0) });
  const seen = n.clone();
  const s = await run({ vus: 3 }, async () => {
    if (seen.c.add(1) < 2) panic("no user");
  });
  console.log(s.durations.length, s.errors[0].count, s.errors[0].message, n.c.load() - 1);
}
