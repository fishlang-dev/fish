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
// case: startup_const_env
// A const comptime can't compute, as one reading the environment, is made at start-up, and so is
// one computed from it.
// env: GREETING=hello
// expect: hello world
// expect: 11
const greeting: string = process.env.GREETING ?? "none";
const line = `${greeting} world`;
const size = line.length;
function main() {
  console.log(line);
  console.log(size);
}
// case: startup_const_in_order
// Made in its place among the file's statements.
// env: NAME=fish
// expect: first
// expect: fish
// expect: main fish
console.log("first");
const name: string = process.env.NAME ?? "none";
console.log(name);
function main() {
  console.log(`main ${name}`);
}
// case: startup_const_await
// A const whose initializer awaits makes main wait for it.
// expect: start-up
// expect: 42
async function load(): Promise<i64> {
  return 42;
}
const answer = await load();
console.log("start-up");
function main() {
  console.log(answer);
}
// case: startup_const_throw_panics
// An error a const's initializer lets out panics at start-up.
// panic: uncaught error at start-up: [Error: bad x]
function parse(s: string): i64 throws Error {
  throw new Error(`bad ${s}`);
}
const port = parse("x");
function main() {
  console.log(port);
}
// case: startup_const_computed
// A const comptime computes stays computed while compiling.
// mode: llvm
// ir-not: fsh.lazy.doubled
function twice(n: i64): i64 {
  return n * 2;
}
const doubled = twice(21);
function main() {
  console.log(doubled);
}
// case: startup_const_read_early
// A read in start-up code before a const made at start-up is made is refused; one that only reads
// and computes is made on its first read instead.
// error: 'late' is read here before the start-up code makes it
console.log(late);
const late: string = (process.env.LATE ?? "none").trim();
function main() {}
// case: startup_const_read_early_call
// error: 'later' is read here before the start-up code makes it
function show() {
  console.log(later);
}
show();
const later: string = (process.env.LATER ?? "none").trim();
function main() {}
