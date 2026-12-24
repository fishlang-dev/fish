// What a statement reads before an await is what it held then, however the read reaches a value
// something else may change while it waits.
// case: path_below_a_getter
// expect: 2 c
// expect: a,b c
// expect: a b c
// expect: first 1 c
// expect: 2 c
type State = { xs: string[]; tag: { name: string; n: i64 } };
class View {
  r: Rc<State>;
  constructor(r: Rc<State>) {
    this.r = r;
  }
  get xs(): string[] {
    return this.r.xs;
  }
  get tag(): { name: string; n: i64 } {
    return this.r.tag;
  }
}
class Holder {
  view: View;
  constructor(view: View) {
    this.view = view;
  }
  get inner(): Ref<View> {
    return this.view;
  }
}
async function change(r: Rc<State>): Promise<string> {
  await sleep(0);
  r.update((s) => {
    s.xs = [];
    s.tag = { name: "changed", n: 9 };
  });
  return "c";
}
function made(): [Rc<State>, Holder] {
  const r = new Rc<State>({ xs: ["a", "b"], tag: { name: "first", n: 1 } });
  return [r.clone(), new Holder(new View(r))];
}
async function main() {
  const [a, av] = made();
  console.log(av.view.xs.length, await change(a.clone()));
  const [b, bv] = made();
  console.log(`${bv.view.xs}`, await change(b.clone()));
  const [c, cv] = made();
  console.log(cv.view.xs[0], cv.view.xs[1], await change(c.clone()));
  const [d, dv] = made();
  console.log(dv.view.tag.name, dv.view.tag.n, await change(d.clone()));
  const [e, ev] = made();
  console.log(ev.inner.xs.length, await change(e.clone()));
}
// case: getter_giving_a_reference
// expect: a c
// expect: [ 'a', 'c' ]
// expect: ac
class Lists {
  a: string[];
  b: string[];
  at: Rc<{ n: i64 }>;
  constructor(at: Rc<{ n: i64 }>) {
    this.a = ["a", ""];
    this.b = ["b"];
    this.at = at;
  }
  get now(): Ref<string[]> {
    return this.at.n === 0 ? this.a : this.b;
  }
}
async function change(at: Rc<{ n: i64 }>, n: i64): Promise<string> {
  at.update((s) => {
    s.n = n;
  });
  return "c";
}
function show(xs: Ref<string[]>, by: string): void {
  console.log(xs[0], by);
}
async function main() {
  const at = new Rc<{ n: i64 }>({ n: 0 });
  const lists = new Lists(at.clone());
  show(lists.now, await change(at.clone(), 1));
  await change(at.clone(), 0);
  console.log(
    [...lists.now, await change(at.clone(), 1)].filter((x) => x !== ""),
  );
  await change(at.clone(), 0);
  console.log(lists.now.join(await change(at, 1)));
}
// case: static_getter_and_top_level_values
// expect: 2 c
// expect: o c
// expect: el c
// expect: o c
type State = { b: boolean; xs: string[]; o: Tag; all: Tag[] };
type Tag = { name: string };
const top = new Rc<State>({ b: true, xs: [], o: { name: "" }, all: [] });
class Now {
  static get xs(): string[] {
    return top.xs;
  }
}
function reset(b: boolean): void {
  top.update((s) => {
    s.b = b;
    s.xs = ["a", "b"];
    s.o = { name: "o" };
    s.all = [{ name: "el" }];
  });
}
async function change(): Promise<string> {
  await sleep(0);
  top.update((s) => {
    s.b = !s.b;
    s.xs = [];
    s.o = { name: "changed" };
    s.all = [{ name: "changed" }, { name: "changed" }];
  });
  return "c";
}
function show(t: Ref<Tag>, by: string): void {
  console.log(t.name, by);
}
async function main() {
  reset(true);
  console.log(Now.xs.length, await change());
  reset(true);
  show(top.b ? top.o : top.all[0], await change());
  reset(false);
  show(top.b ? top.o : top.all[0], await change());
  reset(true);
  show(
    top.b ? (top.xs.length === 2 ? top.o : top.all[0]) : top.o,
    await change(),
  );
}
// case: choice_inside_a_choice
// expect: a c
// expect: [ 'a', 'c' ]
// expect: ac
type State = { xs: string[]; ys: string[] | null };
const made = () => new Rc<State>({ xs: ["a"], ys: null });
async function change(r: Rc<State>): Promise<string> {
  await sleep(0);
  r.update((s) => {
    s.xs = ["new"];
    s.ys = ["y", "z"];
  });
  return "c";
}
function show(xs: Ref<string[]>, by: string): void {
  console.log(xs.join(), by);
}
async function main() {
  const other = made();
  const first = other.xs.length === 1;
  const a = made();
  const a2 = a.clone();
  show((first ? a : other).ys ?? (first ? a : other).xs, await change(a2));
  const b = made();
  const b2 = b.clone();
  console.log([
    ...((first ? b : other).ys ?? (first ? b : other).xs),
    await change(b2),
  ]);
  const c = made();
  const c2 = c.clone();
  console.log(
    [...((first ? c : other).ys ?? (first ? c : other).xs), ""].join(
      await change(c2),
    ),
  );
}
// case: through_an_interface_and_a_type_parameter
// expect: [ 'a', 'b', 'c' ]
// expect: 2 c
interface Listed {
  get xs(): string[];
}
type State = { xs: string[] };
class View {
  r: Rc<State>;
  constructor(r: Rc<State>) {
    this.r = r;
  }
  get xs(): string[] {
    return this.r.xs;
  }
}
async function change(r: Rc<State>): Promise<string> {
  r.update((s) => {
    s.xs = [];
  });
  return "c";
}
async function listed(v: Ref<Listed>, r: Rc<State>): Promise<void> {
  console.log([...v.xs, await change(r)]);
}
async function held<T extends Listed>(v: Ref<T>, r: Rc<State>): Promise<void> {
  console.log(v.xs.length, await change(r));
}
async function main() {
  const a = new Rc<State>({ xs: ["a", "b"] });
  const view = new View(a.clone());
  await listed(view, a.clone());
  a.update((s) => {
    s.xs = ["a", "b"];
  });
  await held(view, a);
}
// case: held_in_place_where_it_holds_a_cell
// expect: 6 6
// expect: 11
class Count {
  n: Cell<i64>;
  constructor(n: i64) {
    this.n = new Cell<i64>(n);
  }
  add(by: i64): i64 {
    this.n.set(this.n.get() + by);
    return this.n.get();
  }
}
async function five(): Promise<i64> {
  return 5;
}
async function main() {
  const r = new Rc<{ all: Count[]; one: Count }>({
    all: [new Count(1)],
    one: new Count(6),
  });
  const n = r.all[0].add(await five());
  console.log(n, r.all[0].n.get());
  console.log(r.one.add(await five()));
}
// case: getter_before_a_yield
// expect: 2 c
// expect: <> c
type State = { xs: string[] };
class View {
  r: Rc<State>;
  constructor(r: Rc<State>) {
    this.r = r;
  }
  get xs(): string[] {
    return this.r.xs;
  }
}
function* shown(v: View): Generator<i64, void, string> {
  console.log(v.xs.length, yield 1);
  console.log(`<${v.xs}> ${yield 2}`);
}
function main() {
  const r = new Rc<State>({ xs: ["a", "b"] });
  let it = shown(new View(r.clone()));
  it.next("");
  r.update((s) => {
    s.xs = [];
  });
  it.next("c");
  r.update((s) => {
    s.xs = ["new"];
  });
  it.next("c");
}
// case: read_that_can_not_be_copied
// error: may change while it waits, and can't be copied; give this value a name in a statement of its own first, as in 'const x = await ...;'
class Named {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  clone(): Named {
    return new Named(this.name + " again");
  }
  say(by: string): string {
    return this.name + by;
  }
}
async function change(r: Rc<{ all: Named[] }>): Promise<string> {
  r.update((s) => {
    s.all = [];
  });
  return "c";
}
async function main() {
  const r = new Rc<{ all: Named[] }>({ all: [new Named("a")] });
  console.log(r.all[0].say(await change(r.clone())));
}
// case: type_error_in_a_shared_choice_before_an_await
// error: property 'nn' does not exist on type 'Rc<{ n: i64; ys: string[] }>'
async function by(): Promise<string> {
  await sleep(0);
  return "b";
}
async function f(r: Rc<{ n: i64; ys: string[] }>, y: boolean): Promise<void> {
  console.log(y ? r.nn : 1, await by());
}
async function main() {
  await f(new Rc<{ n: i64; ys: string[] }>({ n: 1, ys: [] }), true);
}
// case: type_error_past_a_shared_choice_before_an_await
// error: property 'lenght' does not exist on type 'string[]'; did you mean 'length'?
async function by(): Promise<string> {
  await sleep(0);
  return "b";
}
async function f(r: Rc<{ ys: string[] | null }>): Promise<void> {
  console.log((r.ys ?? []).lenght, await by());
}
async function main() {
  await f(new Rc<{ ys: string[] | null }>({ ys: null }));
}
// case: type_error_past_a_shared_union_before_an_await
// error: property 't' does not exist on type
type Part = { k: "a"; t: string } | { k: "b"; n: i64 };
async function by(): Promise<string> {
  await sleep(0);
  return "b";
}
async function f(r: Rc<{ t: Part }>, y: boolean): Promise<void> {
  console.log((y ? r.t : r.t).t, await by());
}
async function main() {
  await f(new Rc<{ t: Part }>({ t: { k: "b", n: 1 } }), true);
}
