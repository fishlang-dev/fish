// case: startup_before_main
// A file's top-level statements run in order before main().
// expect: setting up
// expect: 3
// expect: main
function setup() {
  console.log("setting up");
}
setup();
for (let i = 1; i <= 3; i++) {
  if (i === 3) console.log(i);
}
function main() {
  console.log("main");
}
// case: startup_main_call
// A script's own call of main() says only what a native program does anyway.
// expect: once
function main() {
  console.log("once");
}
main();
// case: startup_await
// A top-level await makes main() wait for the start-up code.
// expect: before
// expect: 2
// expect: main
async function two(): Promise<i64> {
  return 2;
}
console.log("before");
console.log(await two());
function main() {
  console.log("main");
}
// case: startup_await_exit_code
// expect: ready
// exit: 3
async function ready(): Promise<string> {
  return "ready";
}
console.log(await ready());
function main(): i32 {
  return 3;
}
// case: startup_caught
// expect: caught no config
// expect: main
function load(): void throws Error {
  throw new Error("no config");
}
try {
  load();
} catch (e) {
  console.log(`caught ${e.message}`);
}
function main() {
  console.log("main");
}
// case: startup_throw_panics
// An error the start-up code lets out panics before main() runs.
// expect: before
// panic: uncaught error at start-up: [Error: no config]
function load(): void throws Error {
  throw new Error("no config");
}
console.log("before");
load();
function main() {
  console.log("never");
}
// case: startup_throw_statement
// panic: uncaught error at start-up: [Error: stop]
throw new Error("stop");
function main() {}
