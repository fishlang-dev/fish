// case: name_reassigned_while_the_statement_waits
class Point {
  x: i64;
  constructor(x: i64) {
    this.x = x;
  }
}
async function change(f: () => void): Promise<string> {
  await sleep(1);
  f();
  return "w";
}
async function main(): Promise<void> {
  let xs = ["a"];
  console.log(
    xs,
    await change(() => {
      xs = ["Z"];
    }),
  );
  console.log(xs);
  let o = { a: "x" };
  console.log(
    o,
    await change(() => {
      o = { a: "Z" };
    }),
  );
  let p = new Point(1);
  console.log(
    p,
    await change(() => {
      p = new Point(2);
    }),
  );
  let m = new Map([["a", 1]]);
  console.log(
    m,
    await change(() => {
      m = new Map([["z", 2]]);
    }),
  );
  let t: [string, string[]] = ["a", ["b"]];
  console.log(
    t,
    await change(() => {
      t = ["Z", []];
    }),
  );
  let ys: string[] | null = ["a"];
  console.log(
    ys,
    await change(() => {
      ys = null;
    }),
  );
  let zs: string[] | null = ["n"];
  if (zs !== null)
    console.log(
      zs,
      await change(() => {
        zs = null;
      }),
    );
}
// expect: [ 'a' ] w
// expect: [ 'Z' ]
// expect: { a: 'x' } w
// expect: Point { x: 1 } w
// expect: Map(1) { 'a' => 1 } w
// expect: [ 'a', [ 'b' ] ] w
// expect: [ 'a' ] w
// expect: [ 'n' ] w
// case: name_reassigned_while_a_call_waits_for_its_arguments
async function change(f: () => void): Promise<string> {
  await sleep(1);
  f();
  return "w";
}
function show(x: Ref<string[]>, by: string): string {
  return x.join() + by;
}
async function main(): Promise<void> {
  let xs = ["a"];
  console.log(
    show(
      xs,
      await change(() => {
        xs = ["Z"];
      }),
    ),
  );
  for (let i = 0; i < 2; i++) {
    const s = show(
      xs,
      await change(() => {
        xs = [`${i}`];
      }),
    );
    console.log(s, xs);
  }
  console.log(
    `${xs} ${await change(() => {
      xs = ["T"];
    })} ${xs}`,
  );
}
// expect: aw
// expect: Zw [ '0' ]
// expect: 0w [ '1' ]
// expect: 1 w T
// case: name_moved_before_the_await_that_reassigns_it
async function change(f: () => void): Promise<string> {
  await sleep(1);
  f();
  return "w";
}
class Pair {
  xs: string[];
  by: string;
  constructor(xs: string[], by: string) {
    this.xs = xs;
    this.by = by;
  }
}
async function main(): Promise<void> {
  let xs = ["a"];
  const list = [
    xs,
    [
      await change(() => {
        xs = ["b"];
      }),
    ],
  ];
  const o = {
    xs,
    by: await change(() => {
      xs = ["c"];
    }),
  };
  const p = new Pair(
    xs,
    await change(() => {
      xs = ["d"];
    }),
  );
  console.log(list, o, p, xs);
  let ys = ["y"];
  console.log(
    xs,
    ys,
    await change(() => {
      [xs, ys] = [["e"], ["f"]];
    }),
  );
}
// expect: [ [ 'a' ], [ 'w' ] ] { by: 'w', xs: [ 'b' ] } Pair { xs: [ 'c' ], by: 'w' } [ 'd' ]
// expect: [ 'd' ] [ 'y' ] w
// case: name_reassigned_by_a_nested_function_while_a_statement_waits
async function change(f: () => void): Promise<string> {
  await sleep(1);
  f();
  return "w";
}
async function main(): Promise<void> {
  let xs = ["a"];
  function reset(): void {
    xs = ["Z"];
  }
  console.log(
    xs,
    await change(() => {
      reset();
    }),
  );
  xs = ["b"];
  console.log(xs, await change(reset));
  function again(): void {
    reset();
  }
  xs = ["c"];
  console.log(xs, await change(again));
  console.log(xs);
}
// expect: [ 'a' ] w
// expect: [ 'b' ] w
// expect: [ 'c' ] w
// expect: [ 'Z' ]
// case: name_reassigned_in_what_a_yield_gives
function* steps(): Generator<i64, void, string> {
  let xs = ["a"];
  console.log(xs, yield (xs = ["Q", "R"]).length as i64);
  console.log(xs);
}
function main(): void {
  let it = steps();
  it.next("");
  it.next("r");
}
// expect: [ 'a' ] r
// expect: [ 'Q', 'R' ]
// case: name_only_read_while_a_statement_waits
// Reading a name in the wait, or shadowing it, copies nothing.
class Held {
  n: i64;
  constructor(n: i64) {
    this.n = n;
  }
  clone(): Held {
    console.log("copied");
    return new Held(this.n);
  }
}
async function read(h: Ref<Held>): Promise<i64> {
  await sleep(1);
  return h.n;
}
async function run(f: () => i64): Promise<i64> {
  await sleep(1);
  return f();
}
function show(h: Ref<Held>, by: i64): i64 {
  return h.n + by;
}
async function given(h: Held): Promise<void> {
  console.log(show(h, await read(h)));
}
async function main(): Promise<void> {
  let h = new Held(1);
  console.log(h, await read(h));
  console.log(show(h, await run(() => h.n)));
  console.log(
    show(
      h,
      await run(() => {
        let h = 1;
        h = 5;
        return h;
      }),
    ),
  );
  h = new Held(2);
  await given(h);
}
// expect: Held { n: 1 } 1
// expect: 2
// expect: 6
// expect: 4
// case: name_changed_in_place_while_a_call_waits
// A name still holds the same array, so what changes in it is seen, as in JavaScript.
async function change(f: () => void): Promise<string> {
  await sleep(1);
  f();
  return "w";
}
function show(x: Ref<string[]>, by: string): string {
  return x.join() + by;
}
async function main(): Promise<void> {
  let xs = ["a"];
  console.log(
    show(
      xs,
      await change(() => {
        xs.push("Z");
      }),
    ),
  );
}
// expect: a,Zw
// case: reassigned_name_that_can_not_be_copied
// error: this statement reads 'c' before this 'await', which may give 'c' another value while it waits, and what 'c' holds can't be copied; read what you need from it into a 'const'
class Counter {
  n = new Atomic(1);
}
async function change(f: () => void): Promise<i64> {
  await sleep(1);
  f();
  return 1;
}
function show(c: Ref<Counter>, by: i64): i64 {
  return c.n.load() + by;
}
async function main(): Promise<void> {
  let c = new Counter();
  console.log(
    show(
      c,
      await change(() => {
        c = new Counter();
      }),
    ),
  );
}
// case: name_changed_and_reassigned_while_the_statement_waits
// error: this statement reads 'buffer' before this 'await', which may both change what 'buffer' holds and give it another value while it waits
async function change(f: () => void): Promise<string> {
  await sleep(1);
  f();
  return "w";
}
function show(x: Ref<string[]>, by: string): string {
  return x.join() + by;
}
async function main(): Promise<void> {
  let buffer: string[] = [];
  for (let i = 0; i < 4; i++)
    console.log(
      show(
        buffer,
        await change(() => {
          buffer.push(`${i}`);
          if (buffer.length === 3) buffer = [];
        }),
      ),
    );
}
// case: object_changed_and_reassigned_while_an_array_waits
// error: this statement reads 'o' before this 'await', which may both change what 'o' holds and give it another value while it waits
async function change(f: () => void): Promise<string> {
  await sleep(1);
  f();
  return "w";
}
function show(x: Ref<string[]>, by: string): string {
  return x.join() + by;
}
async function main(): Promise<void> {
  let o = { a: "a", n: 1 };
  console.log([
    o,
    {
      a: await change(() => {
        o.a = "M";
        if (o.n > 1) o = { a: "Z", n: 2 };
      }),
      n: 3,
    },
  ]);
}
// case: reassigned_name_lent_mutably_after_the_wait
// error: cannot mutably borrow 'xs' here, because what this statement waits for may give it another value first
async function change(f: () => void): Promise<string> {
  await sleep(1);
  f();
  return "w";
}
function show(x: Ref<string[]>, by: string): string {
  return x.join() + by;
}
function add(x: Mut<string[]>, by: string): void {
  x.push(by);
}
async function main(): Promise<void> {
  let xs = ["a"];
  add(
    xs,
    await change(() => {
      xs = ["Z"];
    }),
  );
}
// case: mutable_parameter_reassigned_while_a_statement_waits
// error: to use it as it was, put 'xs.clone()' in a 'const' in a statement before this one, and use that here
async function change(f: () => void): Promise<string> {
  await sleep(1);
  f();
  return "w";
}
async function put(xs: Mut<string[]>): Promise<void> {
  console.log(
    xs,
    await change(() => {
      xs = ["Z"];
    }),
  );
}
async function main(): Promise<void> {
  let xs = ["a"];
  await put(xs);
}
// case: name_changed_through_a_mutable_reference_while_a_statement_waits
// Whatever a function does with a mutable reference it is lent changes the array the name holds.
import { replace } from "std:mem";
async function change(f: () => void): Promise<string> {
  await sleep(1);
  f();
  return "w";
}
function show(x: Ref<string[]>, by: string): string {
  return x.join() + by;
}
function add(x: Mut<string[]>): void {
  x.push("p");
}
function clear(x: Mut<string[]>): void {
  x = [];
}
async function main(): Promise<void> {
  let xs = ["a"];
  console.log(show(xs, await change(() => add(xs))));
  console.log(show(xs, await change(() => clear(xs))), xs);
  console.log(show(xs, await change(() => void replace(xs, ["Z"]))), xs);
}
// expect: a,pw
// expect: w []
// expect: Zw [ 'Z' ]
// case: name_read_by_other_functions_while_a_statement_reassigns_it
async function change(f: () => void): Promise<string> {
  await sleep(1);
  f();
  return "w";
}
function show(x: Ref<string[]>, by: string): string {
  return x.join() + by;
}
async function main(): Promise<void> {
  let xs = ["a"];
  const readers: ((x: Ref<string[]>) => void)[] = [
    (x) => console.log("read", x),
  ];
  function count(): usize {
    return xs.length;
  }
  function add(): void {
    xs.push("p");
  }
  add();
  console.log(
    show(
      xs,
      await change(() => {
        for (const r of readers) r(xs);
        if (count() === 2) xs = ["Z"];
      }),
    ),
    xs,
  );
}
// expect: read [ 'a', 'p' ]
// expect: a,pw [ 'Z' ]
// case: name_changed_by_one_function_and_reassigned_by_another
// error: this statement reads 'xs' before this 'await', which may both change what 'xs' holds and give it another value while it waits
async function change(f: () => void): Promise<string> {
  await sleep(1);
  f();
  return "w";
}
function show(x: Ref<string[]>, by: string): string {
  return x.join() + by;
}
async function main(): Promise<void> {
  let xs = ["a"];
  function add(): void {
    xs.push("p");
  }
  function reset(): void {
    xs = ["Z"];
  }
  function both(): void {
    add();
    reset();
  }
  console.log(show(xs, await change(both)));
}
// case: name_lent_mutably_and_reassigned_while_a_statement_waits
// error: this statement reads 'xs' before this 'await', which may both change what 'xs' holds and give it another value while it waits
type Strings = Mut<string[]>;
async function change(f: () => void): Promise<string> {
  await sleep(1);
  f();
  return "w";
}
function show(x: Ref<string[]>, by: string): string {
  return x.join() + by;
}
function add(x: Strings): void {
  x.push("p");
}
async function main(): Promise<void> {
  let xs = ["a"];
  console.log(
    show(
      xs,
      await change(() => {
        add(xs);
        if (xs.length > 5) xs = [];
      }),
    ),
  );
}
// case: function_that_reassigns_a_name_shadowed_while_a_statement_waits
async function change(f: () => void): Promise<string> {
  await sleep(1);
  f();
  return "w";
}
function show(x: Ref<string[]>, by: string): string {
  return x.join() + by;
}
async function main(): Promise<void> {
  let xs = ["a"];
  function reset(): void {
    xs = ["Z"];
  }
  console.log(
    show(
      xs,
      await change(() => {
        const reset = "p";
        xs.push(reset);
      }),
    ),
  );
  reset();
  console.log(xs);
}
// expect: a,pw
// expect: [ 'Z' ]
// case: function_reassigned_while_its_call_waits
// error: this statement calls 'cb' once this 'await' is over, which may give 'cb' another function while it waits; to call the one it holds now, put 'cb.clone()' in a 'const' in a statement before this one and call that, or assign 'cb' after the wait
async function change(f: () => void): Promise<string> {
  await sleep(1);
  f();
  return "w";
}
async function main(): Promise<void> {
  let cb: (s: string) => string = (s) => `1${s}`;
  function next(): void {
    cb = (s) => `2${s}`;
  }
  console.log(cb(await change(next)));
}
// case: function_kept_while_its_name_is_reassigned
async function change(f: () => void): Promise<string> {
  await sleep(1);
  f();
  return "w";
}
async function main(): Promise<void> {
  let cb: (s: string) => string = (s) => `1${s}`;
  console.log(cb(await change(() => console.log(cb("in")))));
  const before = cb.clone();
  console.log(
    before(
      await change(() => {
        cb = (s) => `2${s}`;
      }),
    ),
  );
  console.log(cb("e"));
}
// expect: 1in
// expect: 1w
// expect: 1w
// expect: 2e
