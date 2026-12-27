// case: optional_chain_method_changes_a_plain_field
// expect: 3
// expect: 5 q
// The caller stores the field as the class itself, not as an Option of it.
class C {
  n: i64 = 0;
  add(this: Mut<this>, k: i64): i64 { this.n += k; return this.n; }
}
type P = { a: string; c?: C };
function go(p: Mut<P>) {
  console.log(p.c?.add(3) ?? 0);
  p.c?.add(2);
}
function main() {
  let p = { a: "q", c: new C() };
  go(p);
  console.log(p.c.n, p.a);
}
// case: optional_chain_method_changes_an_option_field
// expect: 4
// expect: none
class C {
  n: i64 = 0;
  add(this: Mut<this>, k: i64): i64 { this.n += k; return this.n; }
}
type P = { c?: C };
function go(p: Mut<P>) { p.c?.add(4); }
function main() {
  let p: P = { c: new C() };
  go(p);
  console.log(p.c?.n ?? -1);
  let q: P = {};
  go(q);
  console.log(q.c === undefined ? "none" : "some");
}
// case: optional_chain_array_changes_a_plain_field
// expect: 1,2,3,9
// expect: b
type P = { xs?: i64[]; ss: string[] | null };
function go(p: Mut<P>) {
  p.xs?.push(9);
  p.xs?.sort((a, b) => a - b);
  p.ss?.pop();
  p.ss?.reverse();
}
function main() {
  let p = { xs: [3, 1, 2], ss: ["b", "a"] };
  go(p);
  console.log(p.xs.join(","));
  console.log(p.ss.join(","));
}
// case: optional_chain_getter_reads_a_plain_field
// expect: 7
// expect: 8
class C {
  n: i64 = 7;
  get v(): i64 { return this.n; }
}
interface Held { c?: C; }
function read(h: Ref<Held>): i64 { return h.c?.v ?? 0; }
function bump<T extends { c: C | null }>(h: Mut<T>): i64 {
  if (h.c !== null) h.c.n += 1;
  return h.c?.v ?? 0;
}
function main() {
  let h = { c: new C() };
  console.log(read(h));
  console.log(bump(h));
}
// case: optional_chain_method_changes_a_class_holding_itself
// expect: 1 7
// expect: 3 12
// expect: 1
// Such a field points at a block, which is where the change goes.
class T {
  v: i64[] = [1, 2];
  next?: T;
  id: i64;
  constructor(id: i64) { this.id = id; }
  clear(this: Mut<this>): void { this.v = [7]; }
  up(this: Mut<this>): void { this.id += 1; this.next?.up(); }
}
function go(p: Mut<{ t?: T }>): void { p.t?.clear(); }
function main() {
  let t = new T(1);
  t.next = new T(10);
  t.next?.clear();
  console.log(t.next!.v.length, t.next!.v[0]!);
  t.up();
  t.up();
  console.log(t.id, t.next!.id);
  let p = { t: new T(1) };
  go(p);
  console.log(p.t.v.length);
}
// case: optional_call_of_a_plain_callable_field
// expect: ab
// expect: 10
// expect: none
type P = { z: i64; f?: () => string };
function go(v: Ref<P>): void { console.log(v.f?.() ?? "none"); }
function nested(v: Ref<{ o: { f?: (n: i64) => i64 } }>): void { console.log(v.o.f?.(2) ?? -1); }
function main() {
  const p = { z: 3, f: () => "a" + "b" };
  go(p);
  const k: i64 = 5;
  const q = { o: { f: (n: i64) => n * k } };
  nested(q);
  const none: P = { z: 1 };
  go(none);
}
// case: optional_chain_method_changes_a_temporary
// expect: 0
// expect: 1 made on the heap, long
// `pop` hands its element over and `at` gives a copy: each is changed and dropped once.
class U {
  s: string;
  constructor(s: string) { this.s = `${s} made on the heap, long`; }
  set(this: Mut<this>, s: string): void { this.s = `${s} made on the heap, long`; }
}
function main() {
  let xs = [new U("1")];
  xs.pop()?.set("2");
  xs.pop()?.set("2");
  console.log(xs.length);
  let ys = [new U("1")];
  let y = ys.at(0);
  y?.set("2");
  console.log(ys[0]!.s);
}
// case: optional_chain_method_on_a_chained_element
// error: can't call 'set' on an element read through '?.', which would change a copy
class U { n: i64 = 0; set(this: Mut<this>, n: i64): void { this.n = n; } }
function main() {
  let m: { a?: U[] } = { a: [new U()] };
  m.a?.[0]?.set(3);
  console.log(m.a![0]!.n);
}

// case: index_after_an_optional_chain_that_found_nothing
// expect: none none
// expect: none -1 none
// expect: 0 none none
// expect: a a
// expect: a 7 a1
// expect: 1 A y
type Row = { name: string; tags: string[] };
type Page = {
  items: Row[];
  grid: i64[][];
  word: string;
  many: Map<string, Row[]>;
};
function row(name: string): Row {
  return { name, tags: [name + "1"] };
}
function find(id: i64): Page | null {
  if (id > 5) return null;
  return {
    items: [row("a")],
    grid: [[7]],
    word: "xyz",
    many: new Map([["k", [row("m")]]]),
  };
}
function show(p: Page | null): void {
  console.log(
    p?.items[0].name ?? "none",
    p?.grid[0][0] ?? -1,
    p?.items[0].tags[0] ?? "none",
  );
  console.log(
    p?.items[0].name.length ?? 0,
    p?.items[0].name.toUpperCase() ?? "none",
    p?.word[1] ?? "none",
  );
}

function main() {
  for (const id of [9, 1]) {
    console.log(
      find(id)?.items[0].name ?? "none",
      find(id)?.items[0].name ?? "none",
    );
    const p = find(id);
    show(p);
  }
}

// case: index_after_an_optional_chain_across_an_await
// expect: none -1
// expect: none
// expect: a 7
// expect: a1
type Row = { name: string; tags: string[] };
type Page = {
  items: Row[];
  grid: i64[][];
  word: string;
  many: Map<string, Row[]>;
};
function row(name: string): Row {
  return { name, tags: [name + "1"] };
}
function find(id: i64): Page | null {
  if (id > 5) return null;
  return {
    items: [row("a")],
    grid: [[7]],
    word: "xyz",
    many: new Map([["k", [row("m")]]]),
  };
}
function show(p: Page | null): void {
  console.log(
    p?.items[0].name ?? "none",
    p?.grid[0][0] ?? -1,
    p?.items[0].tags[0] ?? "none",
  );
  console.log(
    p?.items[0].name.length ?? 0,
    p?.items[0].name.toUpperCase() ?? "none",
    p?.word[1] ?? "none",
  );
}

async function later(id: i64): Promise<Page | null> {
  await sleep(1);
  return find(id);
}
async function main() {
  for (const id of [9, 1]) {
    const p = await later(id);
    await sleep(1);
    console.log(p?.items[0].name ?? "none", p?.grid[0][0] ?? -1);
    console.log((await later(id))?.items[0].tags[0] ?? "none");
  }
}

// case: index_past_the_end_after_an_optional_chain
// expect: a
// panic: the len is 1 but the index is 4
type Row = { name: string; tags: string[] };
type Page = {
  items: Row[];
  grid: i64[][];
  word: string;
  many: Map<string, Row[]>;
};
function row(name: string): Row {
  return { name, tags: [name + "1"] };
}
function find(id: i64): Page | null {
  if (id > 5) return null;
  return {
    items: [row("a")],
    grid: [[7]],
    word: "xyz",
    many: new Map([["k", [row("m")]]]),
  };
}
function show(p: Page | null): void {
  console.log(
    p?.items[0].name ?? "none",
    p?.grid[0][0] ?? -1,
    p?.items[0].tags[0] ?? "none",
  );
  console.log(
    p?.items[0].name.length ?? 0,
    p?.items[0].name.toUpperCase() ?? "none",
    p?.word[1] ?? "none",
  );
}

function main() {
  const p = find(1);
  console.log(p?.items[0].name ?? "none");
  console.log(p?.items[4].name ?? "none");
}

// case: shared_state_indexed_after_an_optional_chain
// expect: none -1 none none
// expect: ss 2 s ss
// expect: 2 1 2 h1
class Hits {
  seen: Cell<string[]> = new Cell<string[]>([]);
  n: Atomic<i64> = new Atomic(0);
  name: string = "h" + "1";
  put(): void {
    this.n.add(1);
    this.seen.set(["s".repeat(this.n.load() as usize)]);
  }
  count(): i64 {
    return this.n.load();
  }
  last(): string {
    const seen = this.seen.replace([]);
    const last = seen.join("+");
    this.seen.set(seen);
    return last;
  }
}
type Pool = { hits: Hits[]; grid: Hits[][]; rows: { h: Hits }[] };
function pool(id: i64): Pool | null {
  if (id > 5) return null;
  return {
    hits: [new Hits()],
    grid: [[new Hits()]],
    rows: [{ h: new Hits() }],
  };
}

function main() {
  for (const id of [9, 1]) {
    const p = pool(id);
    p?.hits[0].put();
    p?.hits[0].put();
    p?.grid[0][0].put();
    p?.rows[0].h.put();
    p?.rows[0].h.put();
    console.log(
      p?.hits[0].last() ?? "none",
      p?.hits[0].count() ?? -1,
      p?.grid[0][0].last() ?? "none",
      p?.rows[0].h.last() ?? "none",
    );
    if (p !== null)
      console.log(
        p.hits[0].n.load(),
        p.grid[0][0].n.load(),
        p.rows[0].h.n.load(),
        p.hits[0].name,
      );
  }
}

// case: shared_state_indexed_after_an_optional_chain_across_an_await
// expect: none
// expect: ss
// expect: 2
class Hits {
  seen: Cell<string[]> = new Cell<string[]>([]);
  n: Atomic<i64> = new Atomic(0);
  name: string = "h" + "1";
  put(): void {
    this.n.add(1);
    this.seen.set(["s".repeat(this.n.load() as usize)]);
  }
  count(): i64 {
    return this.n.load();
  }
  last(): string {
    const seen = this.seen.replace([]);
    const last = seen.join("+");
    this.seen.set(seen);
    return last;
  }
}
type Pool = { hits: Hits[]; grid: Hits[][]; rows: { h: Hits }[] };
function pool(id: i64): Pool | null {
  if (id > 5) return null;
  return {
    hits: [new Hits()],
    grid: [[new Hits()]],
    rows: [{ h: new Hits() }],
  };
}

async function main() {
  for (const id of [9, 1]) {
    const p = pool(id);
    p?.hits[0].put();
    await sleep(1);
    p?.hits[0].put();
    console.log(p?.hits[0].last() ?? "none");
    if (p !== null) console.log(p.hits[0].n.load());
  }
}
