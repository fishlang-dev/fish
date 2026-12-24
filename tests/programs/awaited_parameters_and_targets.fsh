// case: object_parameter_fields_taken_before_an_await
// expect: t [ 'a' ] n 7
// expect: [ [ 'a' ], [ 'b' ] ]
// expect: [ 'a', 'b' ] b
type User = { name: string };
type NewPost = { title: string; tags: string[]; author: User };
class Pair {
  tags: string[];
  by: string;
  constructor(tags: string[], by: string) {
    this.tags = tags;
    this.by = by;
  }
}
async function id(): Promise<i64> {
  await sleep(0);
  return 7;
}
async function by(): Promise<string> {
  return "b";
}
function added(tags: string[], to: string): string[] {
  let all = tags;
  all.push(to);
  return all;
}
async function create(p: NewPost) {
  return { title: p.title, tags: p.tags, author: p.author, id: await id() };
}
async function listed(p: NewPost): Promise<string[][]> {
  return [p.tags, [await by()]];
}
async function paired(p: NewPost): Promise<Pair> {
  return new Pair(added(p.tags, await by()), "b");
}
function post(): NewPost {
  return { title: "t", tags: ["a"], author: { name: "n" } };
}
async function main() {
  const p = await create(post());
  console.log(p.title, p.tags, p.author.name, p.id);
  console.log(await listed(post()));
  const pair = await paired(post());
  console.log(pair.tags, pair.by);
}
// case: method_called_on_a_parameter_field_that_can_not_be_copied
// expect: u:b 1
// expect: 1
// expect: c:b
// expect: m:b
class Db {
  url: string = "u:";
  hits: Atomic<i64> = new Atomic(0);
  sync(q: string): string {
    this.hits.add(1);
    return `${this.url}${q} ${this.hits.load()}`;
  }
}
class Log {
  lines: Lock<string[]> = new Lock<string[]>([]);
  add(s: string): usize {
    return this.lines.update((all) => {
      all.push(s);
      return all.length;
    });
  }
}
class Conn {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  clone(): Conn {
    return new Conn(this.name + "'");
  }
  say(s: string): string {
    return this.name + s;
  }
}
interface Store {
  get(k: string): string;
}
class Memory implements Store {
  get(k: string): string {
    return "m:" + k;
  }
}
type Ctx = { db: Db; log: Log; conn: Conn; store: Dyn<Store> };
async function body(): Promise<string> {
  await sleep(0);
  return "b";
}
async function handle(c: Ref<Ctx>): Promise<void> {
  console.log(c.db.sync(await body()));
  console.log(c.log.add(await body()));
  console.log(c.conn.say(await body()));
  console.log(c.store.get(await body()));
}
async function main() {
  const c: Ctx = {
    db: new Db(),
    log: new Log(),
    conn: new Conn("c:"),
    store: new Memory(),
  };
  await handle(c);
}
// case: one_function_given_a_plain_object_and_a_getter
// expect: [ 'old', 'c' ]
// expect: [ 'plain', 'c' ]
// expect: old c
// expect: plain c
type State = { xs: string[] };
interface Listed {
  readonly xs: string[];
}
class Getter {
  r: Rc<State>;
  constructor(r: Rc<State>) {
    this.r = r;
  }
  get xs(): string[] {
    return this.r.xs;
  }
}
class Plain {
  xs: string[] = ["plain"];
}
class Box<T extends Listed> {
  held: T;
  constructor(held: T) {
    this.held = held;
  }
  async show(this: Ref<this>, r: Rc<State>): Promise<string> {
    return joined(this.held.xs, await change(r));
  }
}
async function change(r: Rc<State>): Promise<string> {
  await sleep(0);
  r.update((s) => {
    s.xs = ["new"];
  });
  return "c";
}
function joined(xs: Ref<string[]>, by: string): string {
  return `${xs.join()} ${by}`;
}
function added(xs: string[], to: string): string[] {
  let all = xs;
  all.push(to);
  return all;
}
async function both(l: Listed, r: Rc<State>): Promise<string[]> {
  return added(l.xs, await change(r));
}
async function main() {
  const a = new Rc<State>({ xs: ["old"] });
  console.log(await both(new Getter(a.clone()), a.clone()));
  console.log(await both(new Plain(), a));
  const b = new Rc<State>({ xs: ["old"] });
  const got = new Box(new Getter(b.clone()));
  console.log(await got.show(b.clone()));
  const plain = new Box(new Plain());
  console.log(await plain.show(b));
}
// case: getter_index_updated_runs_once
// expect: [ 1, 12 ] 1
// expect: [ { v: 11 }, { v: 2 } ] 2
class Turn {
  runs: Cell<i64> = new Cell(0);
  get next(): usize {
    this.runs.set(this.runs.get() + 1);
    return (this.runs.get() % 2) as usize;
  }
}
async function ten(): Promise<i64> {
  return 10;
}
async function main() {
  const turn = new Turn();
  let xs = [1, 2];
  xs[turn.next] += await ten();
  console.log(xs, turn.runs.get());
  let rows = [{ v: 1 }, { v: 2 }];
  rows[turn.next].v += await ten();
  console.log(rows, turn.runs.get());
}
// case: index_in_a_longer_target_read_before_the_await
// expect: [{"v":9,"w":[1]},{"v":2,"w":[2]}]
// expect: [{"v":9,"w":[1]},{"v":11,"w":[2]}]
// expect: [{"v":9,"w":[1,9]},{"v":11,"w":[2]}]
// expect: [{"v":9,"w":[1,9]},{"v":11,"w":[9]}]
// expect: [{"v":0,"w":[1,9]},{"v":11,"w":[9]}]
// expect: { a: 9, b: 2 } b
type Row = { v: i64; w: i64[] };
async function call(change: () => void): Promise<i64> {
  await sleep(0);
  change();
  return 9;
}
async function main() {
  let t: { rows: Row[] } = {
    rows: [
      { v: 1, w: [1] },
      { v: 2, w: [2] },
    ],
  };
  let i: usize = 0;
  t.rows[i].v = await call(() => {
    i = 1;
  });
  console.log(JSON.stringify(t.rows));
  t.rows[i].v += await call(() => {
    i = 0;
  });
  console.log(JSON.stringify(t.rows));
  t.rows[i].w.push(
    await call(() => {
      i = 1;
    }),
  );
  console.log(JSON.stringify(t.rows));
  t.rows[i].w[i - 1] = await call(() => {
    i = 0;
  });
  console.log(JSON.stringify(t.rows));
  t.rows[i]!.v -= await call(() => {
    i = 1;
  });
  console.log(JSON.stringify(t.rows));
  let counts: Record<string, i64> = { a: 1, b: 2 };
  let key = "a";
  counts[key] = await call(() => {
    key = "b";
  });
  console.log(counts, key);
}
// case: index_held_by_others_in_a_target
// expect: [ [ 9, 1 ], [ 2, 2 ] ] 1
// expect: [ [ 9, 1 ], [ 2, 11 ] ] 0
// expect: [ [ 9, 9 ], [ 2, 11 ] ] 1
class Grid {
  at: usize = 0;
  cells: i64[][] = [
    [1, 1],
    [2, 2],
  ];
  async turn(this: Mut<this>): Promise<i64> {
    await sleep(0);
    this.at = 1 - this.at;
    return 9;
  }
  async run(this: Mut<this>): Promise<void> {
    this.cells[this.at][this.at] = await this.turn();
    console.log(this.cells, this.at);
    this.cells[this.at][this.at] += await this.turn();
    console.log(this.cells, this.at);
  }
}
async function up(at: Rc<{ n: usize }>): Promise<i64> {
  at.update((a) => {
    a.n += 1;
  });
  return 9;
}
async function main() {
  let g = new Grid();
  await g.run();
  const at = new Rc<{ n: usize }>({ n: 0 });
  g.cells[at.n][at.n + 1] = await up(at.clone());
  console.log(g.cells, at.n);
}
// case: index_in_a_target_read_before_a_yield
// expect: [ { v: 9 }, { v: 2 } ]
type Row = { v: i64 };
function* filled(
  rows: Mut<Row[]>,
  at: Rc<{ n: usize }>,
): Generator<i64, void, i64> {
  rows[at.n].v = yield 0;
}
function main() {
  let rows: Row[] = [{ v: 1 }, { v: 2 }];
  const at = new Rc<{ n: usize }>({ n: 0 });
  {
    let g = filled(rows, at.clone());
    g.next(0);
    at.update((a) => {
      a.n = 1;
    });
    g.next(9);
  }
  console.log(rows);
}
// case: handler_awaiting_in_a_function_given_two_types
// expect: n1
// expect: n2
type Deps = { url: string };
class Other {
  url: string = "2";
  more: i64 = 1;
}
async function load(s: string): Promise<string> {
  await sleep(0);
  return `n${s}`;
}
async function mounted(deps: Deps): Promise<string> {
  const url = deps.url.clone();
  const handler = async (): Promise<{ name: string }> => ({
    name: await load(url),
  });
  return (await handler()).name;
}
async function main() {
  console.log(await mounted({ url: "1" }));
  console.log(await mounted(new Other()));
}
// case: async_function_given_growing_closures_names_each_one
// error: instantiating 'f' never ends
// error: , where the one before had
async function one(): Promise<i64> {
  return 1;
}
async function f(g: (n: i64) => i64, n: i64): Promise<i64> {
  const z = await one();
  if (n === 0) return g(z);
  return await f((x: i64) => g(x) + 1, n - 1);
}
async function main() {
  console.log(await f((x: i64) => x, 3));
}
// case: async_generic_method_giving_back_its_subclass
// expect: 1
// expect: s
// expect: 2 0
class Base {
  n: i64 = 0;
  async add<T>(this: Own<this>, x: T): Promise<this> {
    await sleep(0);
    console.log(x);
    return this;
  }
}
class Sub extends Base {
  m: i64 = 2;
}
async function main() {
  const a = await new Sub().add(1);
  const b = await a.add("s");
  console.log(b.m, b.n);
}
