// What is read out of an Rc or a shared value before an await is what it held then, whichever of
// its owners the awaited call changes it through.
// case: rc_changed_through_another_owner
// expect: [ 'a', 'b', 'c' ]
// expect: { by: 'c', name: 'first' }
// expect: true c
// expect: small c
// expect: a,b c
// expect: first c
type Tag = { name: string };
type State = { xs: string[]; tag: Tag; n: i64 };
const made = () =>
  new Rc<State>({ xs: ["a", "b"], tag: { name: "first" }, n: 1 });
async function change(r: Rc<State>): Promise<string> {
  await sleep(0);
  r.update((s) => {
    s.xs = [];
    s.tag = { name: "changed" };
    s.n = 9;
  });
  return "c";
}
function show(t: Ref<Tag>, by: string): void {
  console.log(t.name, by);
}
async function main() {
  const a = made();
  console.log([...a.xs, await change(a.clone())]);
  const b = made();
  console.log({ ...b.tag, by: await change(b.clone()) });
  const c = made();
  console.log(c.n === 1, await change(c.clone()));
  const d = made();
  console.log(d.n > 5 ? "large" : "small", await change(d.clone()));
  const e = made();
  console.log(`${e.xs} ${await change(e.clone())}`);
  const f = made();
  show(f.tag, await change(f.clone()));
}
// case: rc_field_changed_through_another_object
// expect: [ 'a', 'b' ] 0
// expect: a 1
class Holder {
  q: Rc<{ xs: string[]; ys: string[] | null }>;
  constructor(q: Rc<{ xs: string[]; ys: string[] | null }>) {
    this.q = q;
  }
  async spread(this: Ref<this>, other: Ref<Holder>): Promise<void> {
    console.log([...this.q.xs, await other.clear()], this.q.xs.length);
  }
  async pick(this: Ref<this>, other: Ref<Holder>): Promise<void> {
    show(this.q.ys ?? this.q.xs, await other.clear());
  }
  async clear(this: Ref<this>): Promise<string> {
    await sleep(0);
    this.q.update((q) => {
      q.xs = [];
      q.ys = ["y", "z"];
    });
    return "b";
  }
}
function show(xs: Ref<string[]>, by: string): void {
  console.log(xs.join(), by.length);
}
function holders(): [Holder, Holder] {
  const q = new Rc<{ xs: string[]; ys: string[] | null }>({
    xs: ["a"],
    ys: null,
  });
  return [new Holder(q.clone()), new Holder(q)];
}
async function main() {
  const [a, b] = holders();
  await a.spread(b);
  const [c, d] = holders();
  await c.pick(d);
}
// case: rc_method_receiver_read_before_an_await
// expect: ab
// expect: first
type State = { xs: string[]; all: { name: string }[] };
async function change(r: Rc<State>): Promise<string> {
  r.update((s) => {
    s.xs = ["z"];
    s.all = [];
  });
  return "";
}
function show(t: Ref<{ name: string }>, by: string): void {
  console.log(t.name + by);
}
async function main() {
  const r = new Rc<State>({ xs: ["a", "b"], all: [{ name: "first" }] });
  const other = r.clone();
  console.log(r.xs.join(await change(other.clone())));
  other.update((s) => {
    s.all = [{ name: "first" }];
  });
  show(r.all[0], await change(other));
}
// case: rc_changed_by_another_task
// expect: [ 'a', 'k' ] true k
async function read(r: Rc<{ xs: string[] }>): Promise<void> {
  console.log([...r.xs, await wait()], r.xs.length === 0, await wait());
}
async function wait(): Promise<string> {
  await sleep(5);
  return "k";
}
async function clear(r: Rc<{ xs: string[] }>): Promise<void> {
  r.update((s) => {
    s.xs = [];
  });
}
async function main() {
  const r = new Rc<{ xs: string[] }>({ xs: ["a"] });
  await Promise.all([read(r.clone()), clear(r.clone())]);
}
// case: shared_changed_through_another_owner
// expect: [ 'a', 'k' ]
// expect: true k
// expect: a k
type State = { xs: string[]; ys: string[] | null; n: i64 };
const all = shared<State>({ xs: ["a"], ys: null, n: 1 });
async function change(s: shared<State>, n: i64): Promise<string> {
  s.update((v) => {
    v.xs = ["a"];
    v.n = n;
    if (n === 9) v.xs = [];
  });
  return "k";
}
function show(xs: Ref<string[]>, by: string): void {
  console.log(xs.join(), by);
}
async function main() {
  console.log([...all.xs, await change(all.clone(), 9)]);
  console.log(all.n === 9, await change(all.clone(), 1));
  show(all.ys ?? all.xs, await change(all.clone(), 9));
}
// case: rc_changed_before_a_yield_resumes
// expect: [ 'a', '1' ]
// expect: large 2
// expect: a 3
type State = { xs: string[]; ys: string[] | null; n: i64 };
function show(xs: Ref<string[]>, by: string): void {
  console.log(xs.join(), by);
}
function* steps(r: Rc<State>): Generator<i64, void, string> {
  console.log([...r.xs, yield 1]);
  console.log(r.n > 5 ? "large" : "small", yield 2);
  show(r.ys ?? r.xs, yield 3);
}
function main() {
  const r = new Rc<State>({ xs: ["a"], ys: null, n: 1 });
  let it = steps(r.clone());
  it.next("0");
  for (const by of ["1", "2", "3"]) {
    r.update((s) => {
      s.xs = s.n === 1 ? [] : ["a"];
      s.n = s.n === 1 ? 9 : 1;
    });
    it.next(by);
  }
}
// case: rc_reached_through_a_choice
// expect: [ 'a', 'k' ]
// expect: true k
// expect: a k
type State = { xs: string[]; n: i64 };
const made = () => new Rc<State>({ xs: ["a"], n: 1 });
async function change(r: Rc<State>): Promise<string> {
  r.update((s) => {
    s.xs = [];
    s.n = 9;
  });
  return "k";
}
function show(xs: Ref<string[]>, by: string): void {
  console.log(xs.join(), by);
}
async function main() {
  const none: Rc<State> | null = null;
  const a = made();
  console.log([...(none ?? a).xs, await change(a.clone())]);
  const b = made();
  console.log((b.n > 5 ? a : b).n === 1, await change(b.clone()));
  const c = made();
  const weak = c.downgrade();
  show((weak.upgrade() ?? a).xs, await change(c.clone()));
}
// case: getter_reading_a_cell_before_an_await
// expect: true k
// expect: two k
// expect: [ '3', 'k' ]
// expect: 4 k
class Counter {
  count: Rc<Cell<i64>>;
  constructor(count: Rc<Cell<i64>>) {
    this.count = count;
  }
  get now(): i64 {
    return this.count.read((c) => c.get());
  }
  get shown(): string[] {
    return [String(this.now)];
  }
  async up(this: Ref<this>): Promise<string> {
    await sleep(0);
    this.count.read((c) => {
      c.set(c.get() + 1);
    });
    return "k";
  }
}
function show(xs: Ref<string[]>, by: string): void {
  console.log(xs.join(), by);
}
async function main() {
  const count = new Rc<Cell<i64>>(new Cell<i64>(1));
  const a = new Counter(count.clone());
  const b = new Counter(count);
  console.log(a.now === 1, await b.up());
  console.log(a.now === 2 ? "two" : "more", await b.up());
  console.log([...a.shown, await b.up()]);
  show(a.shown, await b.up());
}
// case: rc_element_written_at_an_awaited_index
// error: cannot assign to 'r.xs[...]' because 'r' is an 'Rc'
async function first(): Promise<usize> {
  return 0;
}
async function main() {
  const r = new Rc<{ xs: string[] }>({ xs: ["a"] });
  r.xs[await first()] = "b";
}
