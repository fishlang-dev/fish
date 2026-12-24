// case: void_return_value
function f(): void {
  return 1  // error: type 'i64' is not assignable to return type 'void'
}

function main() {
  f()
}
// case: void_value
function nothing() {
}

function main() {
  const x = nothing()  // error: 'nothing' does not return a value
}
// case: void_operator_value
// expect: true
// expect: true
function main() {
  const u = void 0;
  console.log(u === undefined);
  let o: i64 | undefined = 4;
  o = void 0;
  console.log(o === undefined);
}
// case: void_operator_return
// expect: ran 1
// expect: ran 2
// expect: ran 3
// expect: none
@mustUse
function f(n: i64): i64 {
  console.log(`ran ${n}`);
  return n;
}
function g(): void {
  return void f(1);
}
function h(): i64 | undefined {
  return void f(3);
}
function run(cb: () => void) {
  cb();
}
function main() {
  g();
  run(() => void f(2));
  console.log(h() === undefined ? "none" : "some");
}
// case: void_operator_effect
function f(): i64 {
  return 1;
}
function main() {
  const x = void f();  // error: 'void' here would drop a value that does something
}
// case: void_type_argument_values
// A `void` that a type argument stands for is a value holding nothing, as `undefined` is in JavaScript.
// expect: ran
// expect: ran
// expect: ran
// expect: ran
// expect: kept null
// expect: true
// expect: 7
// expect: 7
// expect: 7
// expect: 7
// expect: kept 7
// expect: true
function same<T>(x: T): T {
  return x;
}
function lent<T>(x: Ref<T>): void {}
function run<T>(f: () => T): void {
  const x = f();
  lent<T>(x);
  let y = same<T>(f());
  y = f();
  let later: T;
  later = f();
  console.log("kept", y);
  console.log(later === x);
}
function main(): void {
  run<void>(() => console.log("ran"));
  run<i64>(() => {
    console.log(7);
    return 7;
  });
}
// case: void_type_argument_collections
// expect: 3 2 a
// expect: 1 true 0
// expect: 2 2 3
// expect: 0
// expect: 3 2 a
// expect: 1 true 0
// expect: 2 2 3
// expect: 0
function hold<T>(f: () => T): void {
  let xs = [f(), f()];
  xs.push(f());
  const pair: [T, string] = [f(), "a"];
  const all = [...xs];
  xs.pop();
  console.log(all.length, xs.length, pair[1]);
  let m = new Map<string, T>();
  m.set("k", f());
  const size = m.size;
  const had = m.has("k");
  m.delete("k");
  console.log(size, had, m.size);
  const mapped = [1, 2].map((_n) => f());
  const made = Array.from({ length: 2 }, () => f());
  let n: i64 = 0;
  for (const _x of all) n += 1;
  console.log(mapped.length, made.length, n);
}
function count<T>(xs: T[]): i64 {
  return xs.length as i64;
}
function main(): void {
  hold<void>(() => {});
  console.log(count<void>([]));
  hold<string>(() => "s");
  console.log(count<string>([]));
}
// case: void_type_argument_fields
// expect: ran
// expect: ran
// expect: ran
// expect: 1 one
// expect: ran
// expect: 1 one
class Box<T> {
  value: T;
  make: () => T;
  constructor(make: () => T) {
    this.value = make();
    this.make = make;
  }
  again(this: Mut<this>): T {
    this.value = this.make();
    return this.make();
  }
}
type Named<T> = { name: string; value: T; n: i64 };
function named<T>(value: T): Named<T> {
  return { name: "one", value, n: 1 };
}
function twice<T>(make: () => T): T {
  const get = (): T => make();
  return get();
}
function main(): void {
  let b = new Box<void>(() => console.log("ran"));
  b.again();
  const v = named<void>(undefined);
  console.log(v.n, v.name);
  twice<void>(() => console.log("ran"));
  const s = named<string>("s");
  console.log(s.n, s.name);
}
// case: void_type_argument_unions
// With `void`, `T | null` has the one value `null`.
// expect: true
// expect: true
// expect: undefined
// expect: false
// expect: true
// expect: number
function maybe<T>(f: () => T, on: boolean): T | null {
  if (on) return f();
  return null;
}
function either<T>(f: () => T, on: boolean): T | string {
  if (on) return f();
  return "s";
}
function main(): void {
  const nothing = () => {};
  console.log(maybe<void>(nothing, true) === null);
  console.log(maybe<void>(nothing, false) === null);
  const e = either<void>(nothing, true);
  console.log(typeof e);
  console.log(maybe<i64>(() => 1, true) === null);
  console.log(maybe<i64>(() => 1, false) === null);
  const n = either<i64>(() => 1, true);
  console.log(typeof n);
}
// case: void_type_argument_async
// expect: ran
// expect: timed
// expect: ran
// expect: ran
// expect: 2
// expect: spawned
// expect: true
// expect: timed
// expect: 2
// expect: false
async function timed<T>(f: () => Promise<T>): Promise<T> {
  const r = await f();
  console.log("timed");
  return r;
}
async function both<T>(f: () => Promise<T>): Promise<i64> {
  const all = await Promise.all([f(), f()]);
  return all.length as i64;
}
async function maybe<T>(f: () => Promise<T>): Promise<T | null> {
  return await f();
}
async function ran(): Promise<void> {
  await sleep(1);
  console.log("ran");
}
async function one(): Promise<i64> {
  await sleep(1);
  return 1;
}
async function main(): Promise<void> {
  await timed<void>(ran);
  console.log(await both<void>(ran));
  const task = spawn(timedQuietly());
  await task;
  console.log((await maybe<void>(async () => {})) === null);
  await timed<i64>(one);
  console.log(await both<i64>(one));
  console.log((await maybe<i64>(one)) === null);
}
async function timedQuietly(): Promise<void> {
  await keep<void>(async () => console.log("spawned"));
}
async function keep<T>(f: () => Promise<T>): Promise<T> {
  let xs = [await f()];
  return xs.pop()!;
}
// case: void_type_argument_channel
// error: a 'Channel' can't carry 'void'
async function send<T>(f: () => T): Promise<void> {
  const c = new Channel<T>(1);
  await c.send(f());
}
async function main(): Promise<void> {
  await send<void>(() => {});
}
// case: void_type_argument_inferred
// A callback giving nothing makes the type parameter it gives `void`.
// expect: run
// expect: nested
// expect: 1
// expect: 2
// expect: 2
// expect: box
// expect: timed
// expect: 2 m
function run<T>(f: () => T): T {
  return f();
}
function nested<T>(f: () => T): T {
  return run(() => f());
}
function each<T, R>(xs: T[], f: (x: Ref<T>) => R): R[] {
  let out: R[] = [];
  for (const x of xs) out.push(f(x));
  return out;
}
class Box<T> {
  constructor(private make: () => T) {}
  go(this: Ref<this>): T {
    return this.make();
  }
}
async function timed<T>(f: () => Promise<T>): Promise<T> {
  return await f();
}
async function main(): Promise<void> {
  run(() => console.log("run"));
  nested(() => {
    console.log("nested");
  });
  console.log(
    each([1, 2], (x) => {
      console.log(x);
    }).length,
  );
  const b = new Box(() => {
    console.log("box");
  });
  b.go();
  await timed(async () => {
    console.log("timed");
  });
  console.log(
    run(() => 2),
    nested(() => "m"),
  );
}

// case: void_type_argument_nullish
// A left side that can only be absent always runs the right.
// expect: made
// expect: 4
// expect: 3
// expect: made
// expect: found
// expect: made
// expect: filled
function or<T>(x: T | undefined, make: () => T): T {
  return x ?? make();
}
function found<T>(m: Map<string, T>, make: () => T): void {
  const _v = m.get("none") ?? make();
  console.log("found");
}
function filled<T>(x: T | undefined, make: () => T): void {
  let y = x;
  y ??= make();
  console.log("filled");
}
function main(): void {
  or<void>(undefined, () => console.log("made"));
  console.log(or<i64>(undefined, () => 4));
  console.log(or<i64>(3, () => 4));
  let m = new Map<string, void>();
  found<void>(m, () => console.log("made"));
  filled<void>(undefined, () => console.log("made"));
}

// case: void_type_argument_computed_entry
// expect: made
// expect: 1
// expect: 1
function entry<T>(make: () => T): void {
  let m = new Map<string, T>();
  m.getOrInsertComputed("a", () => make());
  m.getOrInsertComputed("a", () => make());
  console.log(m.size);
}
function main(): void {
  entry<void>(() => console.log("made"));
  entry<i64>(() => 1);
}

// case: void_type_argument_links
// A call an optional chain skips or runs, and a getter, giving what the type parameter does.
// expect: ran
// expect: made
// expect: made
// expect: ran
// expect: made
// expect: made
// expect: got
// expect: 7
class Box<T> {
  constructor(private make: () => T) {}
  run(): T {
    return this.make();
  }
  get value(): T {
    return this.make();
  }
}
function called<T>(f: (() => T) | undefined, make: () => T): T {
  return f?.() ?? make();
}
function method<T>(b: Box<T> | undefined, make: () => T): T {
  return b?.run() ?? make();
}
function read<T>(b: Box<T>): T {
  const v = b.value;
  return v;
}
function main(): void {
  called<void>(
    () => console.log("ran"),
    () => console.log("made"),
  );
  called<void>(undefined, () => console.log("made"));
  method<void>(new Box<void>(() => console.log("ran")), () =>
    console.log("made"),
  );
  method<void>(undefined, () => console.log("made"));
  read<void>(new Box<void>(() => console.log("got")));
  console.log(read<i64>(new Box<i64>(() => 7)));
}
