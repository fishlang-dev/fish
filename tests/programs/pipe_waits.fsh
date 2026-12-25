// case: pipe_waits_past_its_topic
async function two(): Promise<i64> {
  await sleep(1);
  return 2;
}
async function inc(n: i64): Promise<i64> {
  await sleep(1);
  return n + 1;
}
function add(a: i64, b: i64): i64 {
  return a + b;
}
async function main(): Promise<void> {
  const x = 1 |> add(%, await two());
  console.log(x, 1 |> await inc(%) |> await inc(%));
  console.log(1 |> add(%, await two()) |> await inc(%) |> `${%} ${await two()} ${%}`);
  5 |> console.log(%, await two(), %);
  if (1 |> (await inc(%)) > 1) console.log("if");
  for (const n of [1, 2] |> [...%, await two()]) console.log(n);
  let y = 0;
  y = 3 |> await inc(%);
  console.log(y);
}
// expect: 3 3
// expect: 4 2 4
// expect: 5 2 5
// expect: if
// expect: 1
// expect: 2
// expect: 2
// expect: 4
// case: pipe_waits_holding_what_it_was_given
type Box = { name: string; n: i64 };
class Counter {
  n: i64;
  constructor() {
    this.n = 1;
  }
  get twice(): i64 {
    console.log("get");
    return this.n * 2;
  }
  async bump(this: Mut<this>): Promise<i64> {
    await sleep(1);
    this.n += 10;
    return this.n;
  }
  async around(this: Mut<this>): Promise<string> {
    return this.n |> `${%} ${await this.bump()} ${%}`;
  }
}
function make(n: i64): Box {
  console.log("make", n);
  return { name: "b" + n, n };
}
async function same(s: string): Promise<string> {
  await sleep(1);
  return s;
}
async function change(f: () => void): Promise<string> {
  await sleep(1);
  f();
  return "w";
}
async function main(): Promise<void> {
  console.log(make(1) |> `${%.name} ${await same("x")} ${%.n}`);
  let c = new Counter();
  console.log(c.twice |> `${%} ${await same("x")} ${%}`);
  console.log(await c.around());
  let n = 1;
  console.log(n |> `${%} ${await change(() => { n = 9; })} ${%}`, n);
  let xs = ["a"];
  console.log(xs |> [await change(() => xs.push("b")), ...%]);
}
// expect: make 1
// expect: b1 x 1
// expect: get
// expect: 2 x 2
// expect: 1 11 1
// expect: 1 w 1 9
// expect: [ 'w', 'a', 'b' ]
// case: pipe_waits_changing_what_it_was_given
class Names {
  all: string[];
  constructor() {
    this.all = ["a"];
  }
  async add(this: Mut<this>, s: string): Promise<i64> {
    await sleep(1);
    this.all.push(s);
    return 9;
  }
  async both(this: Mut<this>): Promise<string> {
    return this |> `${%.all.length} ${await this.add("b")} ${%.all.length}`;
  }
}
async function fill(xs: Mut<string[]>): Promise<string> {
  await sleep(1);
  xs.push("z");
  return "filled";
}
async function main(): Promise<void> {
  let names = new Names();
  console.log(await names.both());
  let xs = ["a"];
  console.log(xs |> `${await fill(%)} ${%.length}`);
}
// expect: 1 9 2
// expect: filled 2
// case: pipe_waits_and_moves
type Box = { name: string };
async function same(s: string): Promise<string> {
  await sleep(1);
  return s;
}
async function take(b: Box): Promise<string> {
  await sleep(1);
  return "took " + b.name;
}
async function look(b: Ref<Box>): Promise<string> {
  await sleep(1);
  return b.name;
}
async function main(): Promise<void> {
  const a: Box = { name: "a" };
  console.log(a |> await take(%));
  const b: Box = { name: "b" };
  console.log(b |> (await look(%)) + (await same("-")) + %.name + (await look(%)), b.name);
  const c: Box = { name: "c" };
  console.log(c |> (await same("first, ")) + (await take(%)));
  const made = "d" |> { name: await same(% + "!") } |> await take(%);
  console.log(made);
}
// expect: took a
// expect: b-bb b
// expect: first, took c
// expect: took d!
// case: pipe_waits_inside_pipes_matches_and_arrows
async function inc(n: i64): Promise<i64> {
  await sleep(1);
  return n + 1;
}
function add(a: i64, b: i64): i64 {
  return a + b;
}
async function main(): Promise<void> {
  console.log(1 |> add(%, 10 |> add(%, await inc(%))) |> add(%, await (% |> inc(%))));
  console.log(2 |> (% * 100 |> add(%, await inc(%))));
  console.log(1 |> match (%) {
    case 1 => await inc(%),
    case _ => 0,
  });
  const f = async (n: i64) => n |> add(%, await inc(%));
  console.log(await f(3), await f(4));
  console.log(5 |> [await inc(%), ...[1, 2].map((k) => k + %)]);
}
// expect: 45
// expect: 401
// expect: 2
// expect: 7 9
// expect: [ 6, 6, 7 ]
// case: pipe_yields
type Box = { name: string; n: i64 };
function* values(): Generator<i64> {
  1 |> (yield %);
  const b: Box = { name: "b", n: 2 };
  b |> (yield %.n);
  console.log(b.name);
  [3, 4] |> (yield* %);
}
function* sums(): Generator<i64, void, i64> {
  const x = 1 |> % * 10 + (yield %);
  console.log("got", x);
}
async function wait(): Promise<i64> {
  await sleep(1);
  return 1;
}
async function* later(): AsyncGenerator<i64> {
  5 |> (yield % + (await wait()));
}
async function main(): Promise<void> {
  for (const x of values()) console.log(x);
  let s = sums();
  s.next(0);
  s.next(7);
  for await (const x of later()) console.log(x);
}
// expect: 1
// expect: 2
// expect: b
// expect: 3
// expect: 4
// expect: got 17
// expect: 6
// case: pipe_yields_while_compiling
function* values(): Generator<i64> {
  1 |> (yield %);
  const xs = [3, 4];
  xs |> (yield %[0]! + %[1]!);
}
function total(): i64 {
  let t = 0;
  for (const x of values()) t += x;
  return t;
}
const TOTAL = comptime total();
function main(): void {
  console.log(TOTAL, total());
}
// expect: 8 8
// case: pipe_waits_past_a_condition
async function inc(n: i64): Promise<i64> {
  await sleep(1);
  return n + 1;
}
async function main(): Promise<void> {
  const x = 1 |> (% > 0 ? await inc(%) : 0);
  console.log(x);
}
// error: 'await' isn't supported here yet: past a '&&', '||', '??', '?:' or '?.'
// case: pipe_topic_moved_before_a_wait
type Box = { name: string };
async function take(b: Box): Promise<string> {
  await sleep(1);
  return b.name;
}
function make(): Box {
  return { name: "made" };
}
async function main(): Promise<void> {
  console.log(make() |> (await take(%)) + (await take(%)));
}
// error: '%' was moved, so it can't be used here
// error: pass '%.clone()' to keep a copy
// case: pipe_place_reassigned_while_it_waits
async function change(f: () => void): Promise<string> {
  await sleep(1);
  f();
  return "w";
}
async function main(): Promise<void> {
  let xs = ["a"];
  console.log(xs |> [await change(() => { xs = ["b"]; }), ...%]);
}
// error: cannot mutably lend 'xs' while '%' borrows 'xs' and is used later
