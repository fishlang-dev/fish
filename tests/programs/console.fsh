// case: console_error_order
// expect: out
function main() {
  console.error("to stderr");
  console.warn({ w: 1 });
  console.log("out");
}
// case: clock_types
// expect: true true
function main() {
  const d: i64 = Date.now();
  const p: f64 = performance.now();
  console.log(d > 0, p >= 0.0);
}
// case: date_other_members
// error: 'Date.fromSeconds' isn't supported yet; 'Date.now()' is
function main() {
  console.log(Date.fromSeconds(2026));
}
// case: clock_arguments
// error: 'Date.now' takes no arguments
function main() {
  console.log(Date.now(1));
}
// case: clock_own_date
// expect: mine
class Date { static now(): string { return "mine"; } }
function main() {
  console.log(Date.now());
}
// case: console_own_object
// expect: mine y
// expect: mine z
class Logger {
  error(s: string): void { print("mine " + s); }
  log(s: string): void { print("mine " + s); }
}
function main() {
  const console = new Logger();
  console.error("y");
  console.log("z");
}
// case: clock_optional_call
// error: 'Date' is always there, so 'Date.now()' is called without '?.'
function main() {
  const t = Date?.now();
}
// case: console_debug_info
// expect: debug 1
// expect: info true
function main() {
  console.debug("debug", 1);
  console.info("info", true);
}
// case: console_group
// expect: top
// expect: one
// expect:   two lines
// expect:   second
// expect:     inner { a: 1 }
// expect:     3 widths
// expect:   back
// expect:   default: 1
// expect: out
// expect: after
// stderr:   warned
function main() {
  console.log("top");
  console.group("one");
  console.log("two lines\nsecond");
  console.group();
  console.log("inner", { a: 1 });
  console.log("%d widths", 3);
  console.groupEnd();
  console.log("back");
  console.warn("warned");
  console.count();
  console.groupEnd();
  console.log("out");
  console.groupEnd();
  console.log("after");
}
// case: console_count
// expect: default: 1
// expect: a: 1
// expect: default: 2
// expect: a: 2
function main() {
  console.count();
  console.count("a");
  console.count("default");
  const label = "a";
  console.count(label);
}
// case: console_time_warnings
// expect: done
// stderr: Warning: Label 't' already exists for console.time()
// stderr: Warning: No such label 'gone' for console.timeEnd()
function main() {
  console.time("t");
  console.time("t");
  console.timeEnd("gone");
  console.log("done");
}
// case: console_assert
// expect: checked 1
// stderr: Assertion failed: x is 5
// stderr: Assertion failed
// stderr: Assertion failed 42
function main() {
  let n = 0;
  const count = (): string => {
    n++;
    return "ran";
  };
  console.assert(true, count());
  console.log("checked", n);
  console.assert(1 > 2, "x is %d", 5);
  console.assert(false);
  console.assert(false, 42);
}
// case: console_trace
// expect: before
// stderr: Trace: here 1
// stderr:     at console_trace.fsh:6:3
function main() {
  console.log("before");
  console.trace("here", 1);
}
// case: console_label_type
// error: 'console.time' takes its label as a 'string', not 'i64'
function main() {
  console.time(1);
}
// case: console_group_end_arguments
// error: 'console.groupEnd' takes no arguments
function main() {
  console.groupEnd("x");
}
// case: console_assert_condition
// error: condition must be a boolean, not 'i64'
function main() {
  console.assert(1, "one");
}
// case: console_missing_method
// error: 'console' has no member 'nope'; it has 'log',
function main() {
  console.nope("hi");
}
// case: console_missing_property
// error: 'console' has no member 'nope'
function main() {
  const f = console.nope;
}
// case: global_missing_member
// error: 'JSON' has no member 'nope'
function main() {
  console.log(JSON.nope("{}"));
}
// case: missing_global_still_missing
// error: cannot find name 'nowhere'
function main() {
  console.log(nowhere.nope());
}
// case: console_dir
// expect: 'hi'
// expect: { a: { b: { c: [Object] } }, n: 5 }
// expect: { a: [Object], n: 5 }
// expect: g
// expect:   { a: 1 }
// expect: 42
function main() {
  const v = { a: { b: { c: { d: 1 } } }, n: 5 };
  console.dir("hi");
  console.dir(v);
  console.dir(v, { depth: 0 });
  console.group("g");
  console.dir({ a: 1 });
  console.groupEnd();
  console.dir(42);
}
// case: console_dir_arguments
// error: 'console.dir' takes a value, then its options, as in 'console.dir(x, { depth: 4 })'
function main() {
  console.dir();
}
