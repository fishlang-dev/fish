// case: performance_mark
// expect: a mark true 0
// expect: 100
function main() {
  const a = performance.mark("a");
  console.log(a.name, a.entryType, a.startTime >= 0.0, a.duration);
  const b = performance.mark("b", { startTime: 100.0 });
  console.log(b.startTime);
}
// case: performance_measure
// expect: ab measure true true
// expect: 10 5
// expect: 70 30
// expect: 0 true
// expect: 100 true
function main() {
  const a = performance.mark("a");
  performance.mark("b", { startTime: 100.0 });
  const m = performance.measure("ab", "a", "b");
  console.log(m.name, m.entryType, m.startTime === a.startTime, m.duration === 100.0 - a.startTime);
  const o = performance.measure("o", { start: 10.0, duration: 5.0 });
  console.log(o.startTime, o.duration);
  const e = performance.measure("e", { end: "b", duration: 30.0 });
  console.log(e.startTime, e.duration);
  const z = performance.measure("z");
  console.log(z.startTime, z.duration >= 0.0);
  const s = performance.measure("s", "b");
  console.log(s.startTime, s.duration <= performance.now() - 100.0);
}
// case: performance_entries
// expect: z,a,ab,b
// expect: 2 1 0 1
// expect: 1
// expect: 0 1
function main() {
  performance.mark("a");
  performance.mark("b", { startTime: 100.0 });
  performance.measure("ab", "a", "b");
  performance.measure("z", { start: 0.0, end: 0.0 });
  console.log(performance.getEntries().map((x) => x.name).join(","));
  console.log(performance.getEntriesByType("mark").length, performance.getEntriesByName("ab").length, performance.getEntriesByName("ab", "mark").length, performance.getEntriesByName("b", "mark").length);
  performance.clearMarks("a");
  console.log(performance.getEntriesByType("mark").length);
  performance.clearMeasures();
  console.log(performance.getEntriesByType("measure").length, performance.getEntries().length);
}
// case: performance_time_origin
// expect: true true
function main() {
  const origin = performance.timeOrigin;
  const now = Date.now() as f64;
  console.log(origin > 1.7e12, origin + performance.now() - now < 1000.0);
}
// case: performance_now_alone
// expect: true
function main() {
  console.log(performance.now() >= 0.0);
}
// case: performance_unset_mark
// panic: The "nope" performance mark has not been set
function main() {
  performance.measure("x", "nope");
}
// case: performance_measure_options_and_end
// panic: measure can't take both options and an end mark
function main() {
  performance.mark("a");
  performance.measure("x", { start: "a" }, "a");
}
