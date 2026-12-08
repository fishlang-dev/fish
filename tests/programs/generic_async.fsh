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
