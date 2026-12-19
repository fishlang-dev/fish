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
