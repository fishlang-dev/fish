// case: clone
// `.clone()` copies an object, an instance or a union; a class's own `clone()` runs instead,
// through a type parameter too.
type Point = { x: i64; y: i64 }

class Counter {
  n: i64 = 0
  bump(this: Mut<this>) {
    this.n = this.n + 1
  }
}

class Tracked {
  copies: i64 = 0
  clone(): Tracked {
    let t = new Tracked()
    t.copies = this.copies + 1
    return t
  }
}

interface Shape {
  sides: i64
}

function twin<T>(t: T): T {
  return t.clone()
}

function main() {
  let p: Point = { x: 1, y: 2 }
  let q = p.clone()
  q.x = 9
  let c = new Counter()
  let d = c.clone()
  d.bump()
  d.bump()
  const u: Point | i64 = { x: 3, y: 4 }
  const v = u.clone()
  const t = new Tracked().clone().clone()
  const w = twin(new Tracked())
  const z = twin({ x: 5, y: 6 })
  print(p.x, q.x, c.n, d.n, typeof v === "number" ? 0 : v.y, t.copies, w.copies, z.y)
}
// expect: 1 9 0 2 4 2 1 6
// case: clone_inherited
// A base's own clone() makes a base, so a derived class without one gets the compiler's copy;
// Copy values clone too.
class Base {
  n: i64 = 1
  clone(): Base {
    let b = new Base()
    b.n = this.n + 100
    return b
  }
}

class Derived extends Base {
  m: i64 = 2
}

function main() {
  const d = new Derived()
  const e: Derived = d.clone()
  const five = 5
  print(e.n, e.m, d.clone().n, new Base().clone().n, five.clone())
}
// expect: 1 2 1 101 5
// case: clone_shape
class Tracked {
  copies: i64 = 0
  clone(extra: i64): Tracked {
    return new Tracked()
  }
}

function main() {}
// error: a 'clone' method must take no parameters and return 'Tracked', since it replaces the compiler's copy
// case: structured_clone
// expect: 1 9 [1,2] [1,2,3]
// expect: 1 7 true
// `structuredClone(x)` is a deep `x.clone()`: changing the copy leaves the original as it was.
type Point = { x: i64; y: i64; tags: i64[] }
function main() {
  const p: Point = { x: 1, y: 2, tags: [1, 2] }
  let q = structuredClone(p)
  q.x = 9
  q.tags.push(3)
  console.log(p.x, q.x, JSON.stringify(p.tags), JSON.stringify(q.tags))
  const m = new Map<string, i64>([["ann", 7]])
  const n = structuredClone(m)
  console.log(n.size, n.get("ann") ?? 0, structuredClone("s") === "s")
}
// case: structured_clone_handle
// error: 'structuredClone' copies as 'clone()' does: can't clone a JoinHandle, or a value holding one
async function work(s: string): Promise<string> { return s + "!"; }
async function main() { const o = { h: spawn(work("a")), n: 1 }; const q = structuredClone(o); const v = await o.h; }
// case: structured_clone_function
// error: 'structuredClone' copies as 'clone()' does: can't clone a value holding a Dyn
function main() { const o = { f: (x: i64) => x + 1, n: 1 }; const q = structuredClone(o); }
// case: structured_clone_options
// error: 'structuredClone' options are not supported yet
function main() { const q = structuredClone([1], { transfer: [] }); }

// case: large_records_copied
type Part = {
  s0: string;
  s1: string;
  s2: string;
  s3: string;
  s4: string;
  s5: string;
  s6: string;
  s7: string;
  s8: string;
  s9: string;
  s10: string;
  s11: string;
  s12: string;
  s13: string;
  s14: string;
  s15: string;
  s16: string;
  s17: string;
  s18: string;
  s19: string;
  s20: string;
  s21: string;
  s22: string;
  s23: string;
  s24: string;
  s25: string;
  s26: string;
  s27: string;
  s28: string;
  s29: string;
  s30: string;
  s31: string;
  s32: string;
  s33: string;
  s34: string;
  s35: string;
  s36: string;
  s37: string;
  s38: string;
  s39: string;
  s40: string;
  s41: string;
  s42: string;
  s43: string;
  s44: string;
  s45: string;
  s46: string;
  s47: string;
  s48: string;
  s49: string;
  s50: string;
  s51: string;
  s52: string;
  s53: string;
  s54: string;
  s55: string;
  s56: string;
  s57: string;
  s58: string;
  s59: string;
  s60: string;
  s61: string;
  s62: string;
  s63: string;
  s64: string;
  s65: string;
  s66: string;
  s67: string;
  s68: string;
  s69: string;
};
type Whole = { a: Part; b: Part; names: string[]; next: Part | null };
function part(t: string): Part {
  return { s0: t, s1: t, s2: t, s3: t, s4: t, s5: t, s6: t, s7: t, s8: t, s9: t, s10: t, s11: t, s12: t, s13: t, s14: t, s15: t, s16: t, s17: t, s18: t, s19: t, s20: t, s21: t, s22: t, s23: t, s24: t, s25: t, s26: t, s27: t, s28: t, s29: t, s30: t, s31: t, s32: t, s33: t, s34: t, s35: t, s36: t, s37: t, s38: t, s39: t, s40: t, s41: t, s42: t, s43: t, s44: t, s45: t, s46: t, s47: t, s48: t, s49: t, s50: t, s51: t, s52: t, s53: t, s54: t, s55: t, s56: t, s57: t, s58: t, s59: t, s60: t, s61: t, s62: t, s63: t, s64: t, s65: t, s66: t, s67: t, s68: t, s69: t };
}
function main() {
  let whole: Whole = { a: part("a1"), b: part("b1"), names: ["n"], next: part("c1") };
  let copy = whole.clone();
  copy.a.s0 = "changed";
  copy.names.push("m");
  copy.b.s69 = "last";
  const all = [whole.clone(), copy.clone()];
  const again = all.clone();
  const held = new Map<string, Whole>([["k", copy]]);
  const kept = held.clone();
  console.log(whole.a.s0, whole.names.length, whole.b.s69, whole.next!.s1);
  console.log(again[1]!.a.s0, again[1]!.names.length, again[0]!.b.s69);
  console.log(kept.get("k")!.a.s0, kept.get("k")!.b.s69, kept.get("k")!.next!.s69);
}
// expect: a1 1 b1 c1
// expect: changed 2 b1
// expect: changed last c1

// case: a_temporary_cloned_into_its_owner
// The clone of a temporary counts the same text again, and both counts are given up, whatever
// takes the clone.
class Page {
  path: string;
  size: bigint;
  constructor(path: string, size: bigint) {
    this.path = path;
    this.size = size;
  }
  longer(than: string): boolean {
    return this.path.length > than.length;
  }
}

function page(): Page {
  return new Page("a".repeat(100), 10n ** 40n);
}

function take(s: string): usize {
  return s.length;
}

function both(a: string, b: string): usize {
  return a.length + b.length;
}

function same<T>(x: T): T {
  return x;
}

function main(): void {
  const g = shared(page());
  const r = new Rc(page());
  console.log(
    take(g.path.clone()),
    take(r.path.clone()),
    take("b".repeat(50).clone()),
  );
  // expect: 100 100 50
  console.log(
    both(g.path.clone(), r.path.clone()),
    take(g.path.clone().clone()),
  );
  // expect: 200 100
  console.log(same(g.size.clone()) === same(BigInt(r.size)));
  // expect: true
  const next = shared(new Page(g.path.clone(), r.size.clone()));
  console.log(next.path.length, page().longer(g.path.clone()));
  // expect: 100 false
  const list = [g.path.clone(), r.path.clone()].with(0, g.path.clone());
  console.log(list.length);
  // expect: 2
  let seen = new Map<string, string>();
  seen.set(g.path.clone(), r.path.clone());
  console.log(seen.size);
  // expect: 1
  const base = { path: "x", n: 1 };
  const over = { ...base, path: g.path.clone() };
  const under = { path: g.path.clone(), ...base };
  console.log(over.path.length, under.path.length);
  // expect: 100 1
}

// case: a_cloned_temporary_dropped_by_a_panic
// expect: caught
class Page {
  path: string;
  constructor(path: string) {
    this.path = path;
  }
}

function missing(p: Mut<Page>, n: i64): Mut<Page> {
  if (n > 0) panic("no page");
  return p;
}

async function write(n: i64): Promise<void> {
  const g = shared(new Page("a".repeat(100)));
  let p = new Page("x");
  missing(p, n).path = g.path.clone();
}

async function main(): Promise<void> {
  const h = spawn(write(1));
  try {
    await h.join();
  } catch (e) {
    console.log("caught");
  }
}

// case: a_clone_nothing_reads
// expect: 50 1 1 50
class Page {
  path: string;
  constructor(path: string) {
    this.path = path;
  }
}

interface Sized {
  size(): i64;
}

class Text {
  text: string;
  constructor(text: string) {
    this.text = text;
  }
  size(): i64 {
    return this.text.length as i64;
  }
}

function main(): void {
  const s = "a".repeat(50);
  s.clone();
  "b".repeat(50).clone();
  const list = [s.clone()];
  list.clone();
  const page = shared(new Page(s.clone()));
  page.clone();
  page.path.clone();
  const sized: Dyn<Sized> = new Text(s.clone());
  sized.clone();
  const found = list.at(0);
  found?.clone();
  let seen = new Map<string, string>();
  seen.set(s.clone(), s.clone());
  seen.clone();
  console.log(s.length, list.length, seen.size, sized.size());
}

// case: an_optional_closure_or_dyn_cloned
// expect: 43 44
// expect: own
// expect: 50 50
interface Sized {
  size(): i64;
}

class Text {
  text: string;
  constructor(text: string) {
    this.text = text;
  }
  size(): i64 {
    return this.text.length as i64;
  }
  clone(): Text {
    console.log("own");
    return new Text(this.text.clone());
  }
}

function made(n: usize): () => i64 {
  const s = "x".repeat(n);
  return () => s.length as i64;
}

function maybe(n: usize): (() => i64) | null {
  return n > 0 ? made(n) : null;
}

function text(): Dyn<Sized> | null {
  return new Text("a".repeat(50));
}

function main(): void {
  const first = maybe(43)?.clone() ?? made(44);
  const second = maybe(0)?.clone() ?? made(44);
  console.log(first(), second());
  const one = text();
  const two = one?.clone();
  console.log(one?.size() ?? 0, two?.size() ?? 0);
}

// case: clone_large_record_by_pointer
// A record larger than 1024 bytes with heap fields copies and returns through a pointer.
// expect: head tail 1 9
// expect: copy tail 1 9
type Row = FixedArray<i64, 8>;
type Huge = {
  label: string;
  rows: FixedArray<Row, 18>;
  tail: string;
};

function makeHuge(label: string): Huge {
  const z: Row = [0, 0, 0, 0, 0, 0, 0, 0];
  let rows: FixedArray<Row, 18> = [
    z, z, z, z, z, z, z, z, z,
    z, z, z, z, z, z, z, z, z,
  ];
  rows[0][0] = 1;
  rows[17][7] = 9;
  return { label, rows, tail: "tail" };
}

function echoHuge(h: Huge): Huge {
  return h;
}

function main(): void {
  const a = makeHuge("head");
  let b = echoHuge(a.clone());
  b.label = "copy";
  console.log(a.label, a.tail, a.rows[0][0], a.rows[17][7]);
  console.log(b.label, b.tail, b.rows[0][0], b.rows[17][7]);
}
