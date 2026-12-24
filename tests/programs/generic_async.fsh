// case: generic_async_callback
// expect: 3 x-y
// expect: 7
// A type parameter in the Promise an async callback gives is inferred from the callback, or taken
// from the type arguments written.
type Add = { a: i64; b: i64 };
async function run<P, R>(params: P, handler: (params: P) => Promise<R>): Promise<R> {
  return await handler(params);
}
class Box {
  n: i64 = 0;
  async call<P, R>(params: P, handler: (params: P) => Promise<R | string>): Promise<R | string> {
    return await handler(params);
  }
}
async function main(): Promise<void> {
  const sum = await run({ a: 1, b: 2 }, async (p: Add): Promise<i64> => p.a + p.b);
  const joined = await run<string[], string>(["x", "y"], async (p: string[]): Promise<string> => p.join("-"));
  console.log(sum, joined);
  const box = new Box();
  const got = await box.call<Add, i64>({ a: 3, b: 4 }, async (p: Add): Promise<i64 | string> => p.a + p.b);
  console.log(got);
}
// case: generic_promise_race_timeout
// expect: 1
// expect: 0
async function after<T>(ms: i64, value: T): Promise<T> {
  await sleep(ms);
  return value;
}

async function orDefault<T>(p: Promise<T>, ms: i64, fallback: T): Promise<T> {
  const r = await Promise.race([p, after<T>(ms, fallback)]);
  return r;
}

async function main() {
  const fast = await orDefault(after(1, 1), 1000, 0);
  console.log(fast);
  const slow = await orDefault(after(1000, 1), 1, 0);
  console.log(slow);
}
// case: generic_promise_all
// expect: 2 two
async function pair<A, B>(a: Promise<A>, b: Promise<B>): Promise<[A, B]> {
  const r = await Promise.all([a, b]);
  return r;
}

async function two(): Promise<i64> {
  await yieldNow();
  return 2;
}

async function named(): Promise<string> {
  return "two";
}

async function main() {
  const [n, s] = await pair(two(), named());
  console.log(n, s);
}
// case: generic_promise_resolve_argument
// expect: 41
// expect: hi
async function id<T>(p: Promise<T>): Promise<T> {
  const v = await p;
  return v;
}

async function main() {
  const n = await id(Promise.resolve(41));
  console.log(n);
  const s = await id<string>(Promise.resolve("hi"));
  console.log(s);
}
// case: generic_promise_union_or_null
// expect: u
// expect: 3
async function orNull<T>(p: Promise<T>): Promise<T | null> {
  const a = await p;
  return a;
}

async function word(): Promise<i32 | string> {
  return "u";
}

async function num(): Promise<i32 | string> {
  return 3 as i32;
}

async function main() {
  const w = await orNull(word());
  console.log(w);
  const n = await orNull(num());
  console.log(n);
}
// case: awaiting_generics_over_a_class_of_many_types
// Each instance of an awaiting generic function sees the class it takes through the same type
// parameters, so the copies of its body don't count as more instances of the class.
// expect: 60
class Pile<T> {
  xs: T[];
  constructor(xs: T[]) {
    this.xs = xs;
  }
  async size(this: Ref<this>): Promise<usize> {
    await sleep(0);
    return this.xs.length;
  }
}
async function use<T>(s: Pile<T>): Promise<usize> {
  const n = await s.size();
  return n;
}
async function via<T>(xs: T[]): Promise<usize> {
  const n = await use<T>(new Pile<T>(xs));
  return n;
}
async function main() {
  let n: usize = 0;
  n += await via<0>([0]);
  n += await via<1>([1]);
  n += await via<2>([2]);
  n += await via<3>([3]);
  n += await via<4>([4]);
  n += await via<5>([5]);
  n += await via<6>([6]);
  n += await via<7>([7]);
  n += await via<8>([8]);
  n += await via<9>([9]);
  n += await via<10>([10]);
  n += await via<11>([11]);
  n += await via<12>([12]);
  n += await via<13>([13]);
  n += await via<14>([14]);
  n += await via<15>([15]);
  n += await via<16>([16]);
  n += await via<17>([17]);
  n += await via<18>([18]);
  n += await via<19>([19]);
  n += await via<20>([20]);
  n += await via<21>([21]);
  n += await via<22>([22]);
  n += await via<23>([23]);
  n += await via<24>([24]);
  n += await via<25>([25]);
  n += await via<26>([26]);
  n += await via<27>([27]);
  n += await via<28>([28]);
  n += await via<29>([29]);
  n += await via<30>([30]);
  n += await via<31>([31]);
  n += await via<32>([32]);
  n += await via<33>([33]);
  n += await via<34>([34]);
  n += await via<35>([35]);
  n += await via<36>([36]);
  n += await via<37>([37]);
  n += await via<38>([38]);
  n += await via<39>([39]);
  n += await via<40>([40]);
  n += await via<41>([41]);
  n += await via<42>([42]);
  n += await via<43>([43]);
  n += await via<44>([44]);
  n += await via<45>([45]);
  n += await via<46>([46]);
  n += await via<47>([47]);
  n += await via<48>([48]);
  n += await via<49>([49]);
  n += await via<50>([50]);
  n += await via<51>([51]);
  n += await via<52>([52]);
  n += await via<53>([53]);
  n += await via<54>([54]);
  n += await via<55>([55]);
  n += await via<56>([56]);
  n += await via<57>([57]);
  n += await via<58>([58]);
  n += await via<59>([59]);
  console.log(n);
}
// case: generic_async_bang_on_null
// expect: 1
// expect: true
// expect: true
// expect: method 1
// expect: closure 0
// expect: 2
// expect: 1
// expect: yielded
// Whether a `!` can fail is decided in the body as written, so one that takes a value out of an
// Option is no error where the type argument is `null`, and one that can't fail is still assigned
// through where the type argument may be null.
class Slot<T> {
  value: T;
  constructor(value: T) {
    this.value = value;
  }
}
async function rest<T>(make: () => Promise<T>, all: boolean): Promise<usize> {
  let xs = [await make()];
  if (all) {
    const last = [xs.pop()!];
    return last.length + xs.length;
  }
  return xs.length;
}
async function put<T>(first: T, make: () => Promise<T>): Promise<T> {
  let slot = new Slot<T>(first);
  const next = await make();
  slot.value! = next;
  return slot.value;
}
class Queue<T> {
  waiting: T[] = [];
  async next(this: Mut<this>, make: () => Promise<T>, all: boolean): Promise<usize> {
    this.waiting.push(await make());
    if (all) {
      const last = [this.waiting.pop()!];
      return last.length;
    }
    return this.waiting.length;
  }
}
async function later<T>(make: () => Promise<T>): Promise<usize> {
  const made = await make();
  const last = (xs: T[]) => {
    let rest = xs;
    return rest.pop()!;
  };
  const kept = [made];
  return kept.length > 1 ? [last(kept)].length : 0;
}
function* drained<T>(xs: T[]): Generator<T | undefined> {
  let rest = xs;
  while (rest.length > 1) yield rest.pop()!;
  yield undefined;
}
async function main(): Promise<void> {
  await rest<i64>(async () => 1, true);
  console.log(await rest<null>(async () => null, false));
  console.log((await put<i64 | null>(1, async (): Promise<i64 | null> => null)) === null);
  console.log((await put<null>(null, async () => null)) === null);
  let queue = new Queue<null>();
  console.log("method", await queue.next(async () => null, false));
  console.log("closure", await later<null>(async () => null));
  for (const x of drained<i64>([1, 2])) console.log(x === undefined ? 1 : x);
  for (const _x of drained<null>([null])) console.log("yielded");
}
// case: generic_async_wrapped_place
// expect: 2 2
// expect: 3
// expect: 2
// An `as` or a `satisfies` that gives the place it is on comes off in every instance of a body that
// awaits, as it does in the body as written, so what is done through it is done to the place.
class Held<T> {
  value: T;
  all: T[] = [];
  constructor(value: T) {
    this.value = value;
  }
}
function add<U>(to: Mut<U[]>, value: U): void {
  to.push(value);
}
async function fill<T>(make: () => Promise<T>): Promise<Held<T>> {
  let held = new Held<T>(await make());
  const first = await make();
  (held.all as T[]).push(first);
  const second = await make();
  add(held.all satisfies T[], second);
  (held.value as T) = await make();
  return held;
}
function* counted<T>(first: T, second: T): Generator<i64> {
  let xs = [first];
  yield 3;
  (xs as T[]).push(second);
  yield xs.length as i64;
}
async function main(): Promise<void> {
  const numbers = await fill<i64>(async () => 2);
  const words = await fill<string>(async () => "a");
  console.log(numbers.all.length, words.all.length);
  for (const x of counted("a", "b")) console.log(x);
}
// case: generic_async_null_default
// expect: true
// expect: 7
// expect: true
// expect: 7
// A destructuring default never makes a type parameter's field an error, whatever the instance
// stands it for.
type Pair<T> = { value: T; other: i64 };
async function valueOf<T>(make: () => Promise<Pair<T>>, or: T): Promise<T> {
  const made = await make();
  const { value = or } = made;
  return value;
}
async function assigned<T>(make: () => Promise<Pair<T>>, first: T, or: T): Promise<T> {
  const made = await make();
  let value = first;
  ({ value = or } = made);
  return value;
}
async function main(): Promise<void> {
  console.log((await valueOf<null>(async () => ({ value: null, other: 1 }), null)) === null);
  console.log(await valueOf<i64>(async () => ({ value: 7, other: 1 }), 3));
  console.log((await assigned<null>(async () => ({ value: null, other: 1 }), null, null)) === null);
  console.log(await assigned<i64>(async () => ({ value: 7, other: 1 }), 2, 3));
}
// case: generic_async_bang_always_null
// error: '!' takes the value out of an Option, and this is a 'null', which is always empty
// The body as written is still refused, whatever it is made for.
async function empty<T>(make: () => Promise<T>): Promise<void> {
  await make();
  const none = null;
  const x = none!;
}
async function main(): Promise<void> {
  await empty<i64>(async () => 1);
  await empty<null>(async () => null);
}
