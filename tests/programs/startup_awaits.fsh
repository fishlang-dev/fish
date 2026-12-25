// case: startup_wait_in_argument
// A const awaits anywhere in its value, its steps running in the order written, as in a function.
// expect: 3
// expect: 7
// expect: x2y5
// expect: { a: 2, list: [ 2, 1 ] }
// expect: AB
// expect: 3
async function inc(n: i64): Promise<i64> {
  await sleep(1);
  return n + 1;
}
async function text(s: string): Promise<string> {
  await sleep(1);
  return s;
}
function add(a: i64, b: i64): i64 {
  return a + b;
}
const argument = add(1, await inc(1));
const operator = 1 + (await inc(1)) * 3;
const template = `x${await inc(1)}y${await inc(4)}`;
const literal = { a: await inc(1), list: [await inc(1), 1] };
const chain = (await text(" ab ")).trim().toUpperCase();
const piped = 1 |> (await inc(%)) |> (await inc(%));
function main(): void {
  console.log(argument);
  console.log(operator);
  console.log(template);
  console.log(literal);
  console.log(chain);
  console.log(piped);
}
// case: startup_wait_order
// expect: say 1
// expect: say 2
// expect: between 3
// expect: say 3
// expect: 6 string
async function say(n: i64): Promise<i64> {
  console.log("say", n);
  await sleep(1);
  return n;
}
const first = (await say(1)) + (await say(2));
console.log("between", first);
export const second = first + (await say(first)),
  kind: string = second > 0 ? "string" : "none";
function main(): void {
  console.log(second, kind);
}
// case: startup_wait_destructured
// expect: 3 b3
// expect: 1 [ 2 ] 5 2
// expect: 4
type Box = { n: i64; name: string };
async function box(n: i64): Promise<Box> {
  await sleep(1);
  return { n, name: `b${n}` };
}
const { n, name }: Box = await box(3);
const [
  first,
  {
    ys: [...rest],
    z = 5,
  },
] = [1, { ys: [(await box(2)).n], z: null as i64 | null }];
const [again] = [rest[0]!];
const { sum } = { sum: n + first };
function main(): void {
  console.log(n, name);
  console.log(first, rest, z, again);
  console.log(sum);
}
// case: startup_wait_error
// panic: uncaught error at start-up: [Error: no port]
async function port(): Promise<i64> throws Error {
  await sleep(1);
  throw new Error("no port");
}
function add(a: i64, b: i64): i64 {
  return a + b;
}
const at = add(1, await port());
function main(): void {
  console.log(at);
}
// case: startup_wait_read_elsewhere
// Read from tasks, a lazy const and a disposer, and dropped once as the program ends.
// expect: 3 [ 2, 3 ]
// expect: 3 [ 2, 3 ]
// expect: 4
// expect: bye 3
// expect: close held
class Held {
  [Symbol.dispose](): void {
    console.log("close held");
  }
}
async function two(): Promise<i64> {
  await sleep(1);
  return 2;
}
const total = 1 + (await two());
const list = [await two(), total];
const holds = { n: await two(), held: new Held() };
const later = lazy(() => total + 1);
class Bye {
  [Symbol.dispose](): void {
    console.log("bye", total);
  }
}
async function show(): Promise<void> {
  await sleep(1);
  console.log(total, list);
}
async function main(): Promise<void> {
  using bye = new Bye();
  await Promise.all([spawn(show()), spawn(show())]);
  console.log(later);
}
// case: startup_wait_read_early
// error: 'late' is read here before the start-up code makes it
async function two(): Promise<i64> {
  return 2;
}
const early = late + (await two());
const late = 1 + (await two());
function main(): void {
  console.log(early);
}
// case: startup_wait_in_comptime
// error: an async function can't run while compiling
async function two(): Promise<i64> {
  return 2;
}
const waited = 1 + (await two());
const now = (comptime waited) + 1;
function main(): void {
  console.log(now);
}
// case: startup_wait_read_early_part
// A part of a destructured const, or a const computed from one made at start-up, is made from it.
// error: '{ part }' is read here before the start-up code makes it
async function two(): Promise<i64> {
  return 2;
}
console.log(part);
const [part] = [await two()];
function main(): void {}
// case: startup_const_read_early_through
// error: 'late' is read here before the start-up code makes it
console.log(later);
const late: string = (process.env.LATE ?? "none").trim();
const later = late + "!";
function main(): void {}
