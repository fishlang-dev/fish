// case: promise_then_sync_and_async
// expect: 10 6 15 6 99
// expect: side 5
// expect: after-void
// expect: async-void 5
async function give(n: i64): Promise<i64> {
  await sleep(1);
  return n;
}
async function plusOne(n: i64): Promise<i64> {
  await sleep(1);
  return n + 1;
}
async function noop(): Promise<void> {
  await sleep(1);
}
async function main(): Promise<void> {
  const a = await give(5).then((v) => v * 2);
  const b = await give(5).then((v) => plusOne(v));
  const c = await give(5).then(async (v) => {
    await sleep(1);
    return v + 10;
  });
  const d = await give(5).then(plusOne);
  const e = await give(5).then(() => 99);
  console.log(a, b, c, d, e);
  await give(5).then((v) => { console.log("side", v); });
  const f = await noop().then(() => "after-void");
  console.log(f);
  await give(5).then(async (v) => {
    await sleep(1);
    console.log("async-void", v);
  });
}
// case: promise_then_on_rejected
// expect: 4 10 3
// expect: from-fulfilled
class Boom {
  message: string;
  constructor(m: string) { this.message = m; }
}
class OtherErr {
  message: string;
  constructor(m: string) { this.message = m; }
}
async function fail(msg: string): Promise<i64> throws Boom {
  await sleep(1);
  throw new Boom(msg);
}
async function maybe(n: i64): Promise<i64> throws Boom {
  await sleep(1);
  if (n < 0) throw new Boom("neg");
  return n;
}
async function main(): Promise<void> {
  const a = await fail("boom").then((v) => v * 2, (e) => e.message.length as i64);
  const b = await maybe(5).then((v) => v * 2, (e) => -1);
  const c = await fail("abc").then(
    (v) => v * 2,
    async (e) => {
      await sleep(1);
      return e.message.length as i64;
    },
  );
  console.log(a, b, c);
  try {
    const d = await maybe(5).then(
      (v) => {
        if (v > 0) throw new OtherErr("from-fulfilled");
        return v;
      },
      (e) => -1,
    );
    console.log(d);
  } catch (e) {
    console.log(e.message);
  }
}
// case: promise_catch
// expect: 4 7 42
// expect: rethrown oops!
// expect: null
class Boom {
  message: string;
  constructor(m: string) { this.message = m; }
}
class OtherErr {
  message: string;
  constructor(m: string) { this.message = m; }
}
async function fail(msg: string): Promise<i64> throws Boom {
  await sleep(1);
  throw new Boom(msg);
}
async function maybe(n: i64): Promise<i64> throws Boom {
  await sleep(1);
  if (n < 0) throw new Boom("neg");
  return n;
}
async function main(): Promise<void> {
  const a = await fail("oops").catch((e) => e.message.length as i64);
  const b = await maybe(7).catch((e) => -1);
  const c = await fail("oops").catch(async (e) => {
    await sleep(1);
    return 42;
  });
  console.log(a, b, c);
  try {
    const d = await fail("oops").catch((e) => {
      throw new OtherErr(e.message + "!");
    });
    console.log(d);
  } catch (e) {
    console.log("rethrown", e.message);
  }
  const e: i64 | null = await fail("oops").catch(() => null);
  console.log(e);
}
// case: promise_finally
// expect: clean-ok
// expect: 10
// expect: clean-try-ok
// expect: 12
// expect: clean-err
// expect: caught bad
// expect: async-clean
// expect: 10
// expect: override
// expect: 10
// expect: void-clean
class Boom {
  message: string;
  constructor(m: string) { this.message = m; }
}
class OtherErr {
  message: string;
  constructor(m: string) { this.message = m; }
}
async function give(n: i64): Promise<i64> {
  await sleep(1);
  return n;
}
async function noop(): Promise<void> {
  await sleep(1);
}
async function fail(msg: string): Promise<i64> throws Boom {
  await sleep(1);
  throw new Boom(msg);
}
async function maybe(n: i64): Promise<i64> throws Boom {
  await sleep(1);
  if (n < 0) throw new Boom("neg");
  return n;
}
async function main(): Promise<void> throws Boom {
  const a = await give(10).finally(() => { console.log("clean-ok"); });
  console.log(a);
  const b = await maybe(12).finally(() => { console.log("clean-try-ok"); });
  console.log(b);
  try {
    const c = await fail("bad").finally(() => { console.log("clean-err"); });
    console.log(c);
  } catch (e) {
    console.log("caught", e.message);
  }
  const d = await give(10).finally(async () => {
    await sleep(1);
    console.log("async-clean");
  });
  console.log(d);
  try {
    const e = await fail("orig").finally(() => {
      throw new OtherErr("override");
    });
    console.log(e);
  } catch (e) {
    if (e instanceof OtherErr) console.log(e.message);
    else console.log("wrong", e.message);
  }
  const f = await give(10).finally(() => 999);
  console.log(f);
  await noop().finally(() => { console.log("void-clean"); });
}
// case: promise_chain_multi_step
// expect: before await
// expect: work 2
// expect: done
// expect: 7
// expect: after-catch
// expect: 12
// expect: 5
// expect: 10 20
class Boom {
  message: string;
  constructor(m: string) { this.message = m; }
}
async function work(n: i64): Promise<i64> {
  await sleep(1);
  console.log("work", n);
  return n;
}
async function plusOne(n: i64): Promise<i64> {
  await sleep(1);
  return n + 1;
}
async function fail(msg: string): Promise<i64> throws Boom {
  await sleep(1);
  throw new Boom(msg);
}
async function main(): Promise<void> {
  const lazy = work(2)
    .then((v) => v * 3)
    .then((v) => plusOne(v))
    .finally(() => { console.log("done"); });
  console.log("before await");
  const a = await lazy;
  console.log(a);
  const b = await fail("hi")
    .catch((e) => e.message.length as i64)
    .then((n) => n + 10)
    .finally(() => { console.log("after-catch"); });
  console.log(b);
  const stored: Promise<i64> = plusOne(3);
  const c = await stored.then((v) => v + 1);
  console.log(c);
  const [x, y] = await Promise.all([
    plusOne(0).then((v) => v * 10),
    plusOne(1).then((v) => v * 10),
  ]);
  console.log(x, y);
}
// case: promise_catch_never_throws
// error: this Promise can't throw, so 'catch' can never run
async function give(n: i64): Promise<i64> { return n; }
async function main(): Promise<void> {
  const x = await give(1).catch((e) => 0);
}
// case: promise_then_second_never_throws
// error: this Promise can't throw, so the second callback to 'then' can never run
async function give(n: i64): Promise<i64> { return n; }
async function main(): Promise<void> {
  const x = await give(1).then((v) => v, (e) => 0);
}
// case: promise_finally_takes_arg
// error: 'finally' passes no arguments to its callback
async function give(n: i64): Promise<i64> { return n; }
async function main(): Promise<void> {
  const x = await give(1).finally((v) => {});
}
// case: promise_then_unawaited
// error: this Promise does nothing until it's awaited
async function give(n: i64): Promise<i64> { return n; }
async function main(): Promise<void> {
  give(1).then((v) => v * 2);
}
