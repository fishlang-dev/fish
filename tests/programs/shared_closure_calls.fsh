// case: shared_closure_calls_release
// Functions given different closures share their code, so a call of the closure with a literal runs
// each caller's own in a release build too.
// mode: release
class Holder {
  constructor(private f: (x: i64) => i64) {}
  run(): i64 {
    return this.f(1);
  }
  with(g: (x: i64) => i64): i64 {
    return g(1);
  }
}
function once(f: (x: i64) => i64): i64 {
  return f(1);
}
function passed(f: (x: i64) => i64): i64 {
  return once(f) + 1;
}
function stored(f: (x: i64) => i64): i64 {
  const g = f;
  return g(1);
}
function inObject(f: (x: i64) => i64): i64 {
  const o = { f };
  const g = o.f;
  return g(1);
}
function captured(f: (x: i64) => i64): i64 {
  const g = () => f(1);
  return g();
}
function looped(f: (x: i64) => i64): i64 {
  let total = 0;
  for (let i = 0; i < 3; i++) total += f(3);
  return total;
}
function byDefault(f: (x: i64) => i64, n: i64 = f(4)): i64 {
  return n;
}
function optional(f?: (x: i64) => i64): i64 {
  return f?.(1) ?? -1;
}
function generic<T>(f: (x: i64) => T): T {
  return f(1);
}
function both(f: (x: i64) => i64, g: (x: i64) => i64): i64 {
  return f(1) * 100 + g(1);
}
function decides(f: (x: i64) => boolean): string {
  return f(1) ? "yes" : "no";
}
function text(f: (s: string) => string): string {
  return f("a");
}
async function awaited(f: (x: i64) => i64): Promise<i64> {
  return f(1);
}
function add9(x: i64): i64 {
  return x + 9;
}
function times9(x: i64): i64 {
  return x * 9;
}
async function main() {
  console.log(
    once((x) => x + 5),
    once((x) => x * 7),
    once(add9),
    once(times9),
  );
  console.log(
    passed((x) => x + 5),
    passed((x) => x * 7),
  );
  console.log(
    stored((x) => x + 5),
    stored((x) => x * 7),
  );
  console.log(
    inObject((x) => x + 5),
    inObject((x) => x * 7),
  );
  console.log(
    captured((x) => x + 5),
    captured((x) => x * 7),
  );
  console.log(
    looped((x) => x + 5),
    looped((x) => x * 7),
  );
  console.log(
    byDefault((x) => x + 5),
    byDefault((x) => x * 7),
  );
  console.log(
    optional((x) => x + 5),
    optional((x) => x * 7),
    optional(),
  );
  console.log(
    generic((x) => x + 5),
    generic((x) => x * 7),
    generic((x) => `${x}!`),
    generic((x) => `${x}?`),
  );
  console.log(
    both(
      (x) => x + 5,
      (x) => x * 7,
    ),
    both(
      (x) => x + 6,
      (x) => x * 7,
    ),
    both(
      (x) => x + 5,
      (x) => x * 8,
    ),
  );
  console.log(
    decides((x) => x > 0),
    decides((x) => x > 1),
  );
  console.log(
    text((s) => s + "5"),
    text((s) => s + "7"),
  );
  console.log(await awaited((x) => x + 5), await awaited((x) => x * 7));
  console.log(new Holder((x) => x + 5).run(), new Holder((x) => x * 7).run());
  console.log(
    new Holder(add9).with((x) => x + 5),
    new Holder(add9).with((x) => x * 7),
  );
}
// expect: 6 7 10 9
// expect: 7 8
// expect: 6 7
// expect: 6 7
// expect: 6 7
// expect: 24 63
// expect: 9 28
// expect: 6 7 -1
// expect: 6 7 1! 1?
// expect: 607 707 608
// expect: yes no
// expect: a5 a7
// expect: 6 7
// expect: 6 7
// expect: 6 7
// case: shared_closure_beside_folded_call
// A call that depends on no closure is still computed while compiling in code callers share.
// mode: llvm
// mode: release
function inc(x: i64): i64 {
  return x + 1;
}
function once(f: (x: i64) => i64): i64 {
  return inc(40) * f(1);
}
function main() {
  console.log(
    once((x) => x + 5),
    once((x) => x * 7),
  );
}
// ir-not: call i64 @"fsh.inc"
// case: comptime_closure_calls
// What a closure gives comptime code is its caller's own, so those callers don't share code.
class Twice {
  v: i64;
  constructor(comptime n: i64) {
    this.v = n * 2;
  }
  plus(comptime n: i64): i64 {
    return this.v + n;
  }
}
function double(comptime n: i64): i64 {
  return n * 2;
}
function once(f: (x: i64) => i64): i64 {
  return comptime f(1);
}
function argument(f: (x: i64) => i64): i64 {
  return double(f(1));
}
function constructed(f: (x: i64) => i64): i64 {
  return new Twice(f(1)).v;
}
function method(f: (x: i64) => i64): i64 {
  const t = new Twice(1);
  return t.plus(f(1));
}
function handed(f: (x: i64) => i64): i64 {
  return argument(f);
}
function main() {
  console.log(
    once((x) => x + 5),
    once((x) => x * 7),
  );
  console.log(
    argument((x) => x + 5),
    argument((x) => x * 7),
  );
  console.log(
    constructed((x) => x + 5),
    constructed((x) => x * 7),
  );
  console.log(
    method((x) => x + 5),
    method((x) => x * 7),
  );
  console.log(
    handed((x) => x + 5),
    handed((x) => x * 7),
  );
}
// expect: 6 7
// expect: 12 14
// expect: 12 14
// expect: 8 9
// expect: 12 14
