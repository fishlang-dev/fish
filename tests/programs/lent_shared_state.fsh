// case: lent_state_wider_union
// expect: b
type U = { c: Cell<string[]> } | i64;
function made(n: i64): U | undefined {
  if (n > 9) return undefined;
  return { c: new Cell(["a"]) };
}
function main(): void {
  const x = made(1);
  if (x !== undefined) {
    const r: Ref<U> = x;
    if (typeof r !== "number") r.c.set(["b"]);
  }
  if (x !== undefined && typeof x !== "number")
    console.log(x.c.replace([]).join("+"));
}

// case: lent_state_one_member
// expect: 1
class Memory {
  hits: Lock<{ n: i64 }> = new Lock({ n: 0 });
}
class Disk {
  path: string = "disk";
}
function use(s: Ref<Memory | Disk>): void {
  if (s instanceof Memory)
    s.hits.update((h) => {
      h.n = h.n + 1;
    });
}
function main(): void {
  const m = new Memory();
  use(m);
  m.hits.update((h) => {
    console.log(h.n);
  });
}

// case: lent_state_below_a_reference
// expect: 9
type A = { kind: "a"; c: Atomic<i64> };
type B = { kind: "b"; n: string };
function hit(u: Ref<A | B>): void {
  if (u.kind === "a") u.c.add(8);
}
function via(r: Ref<A | B | undefined>): void {
  if (r !== undefined) hit(r);
}
function main(): void {
  const x: A | B | undefined = { kind: "a", c: new Atomic(1) };
  via(x);
  if (x !== undefined && x.kind === "a") console.log(x.c.load());
}

// case: lent_state_element
// expect: 9
type A = { kind: "a"; c: Cell<i64> };
type B = { kind: "b"; n: string };
function hit(u: Ref<A | B>): void {
  if (u.kind === "a") u.c.set(9);
}
function main(): void {
  const xs: A[] = [{ kind: "a", c: new Cell(1) }];
  for (const x of xs) hit(x);
  console.log(xs[0].c.get());
}

// case: lent_state_chosen_with_coalesce
// expect: 9
// expect: 0
class Memory {
  hits: Cell<i64> = new Cell(0);
}
function hit(m: Ref<Memory>): void {
  m.hits.set(9);
}
function one(n: i64): Memory | undefined {
  if (n > 9) return undefined;
  return new Memory();
}
function main(): void {
  const x = one(1);
  const y = new Memory();
  hit(x ?? y);
  if (x !== undefined) console.log(x.hits.get());
  console.log(y.hits.get());
}

// case: lent_state_chosen_with_match
// expect: 9
// expect: 0
class Memory {
  hits: Cell<i64> = new Cell(0);
}
function hit(m: Ref<Memory>): void {
  m.hits.set(9);
}
function main(): void {
  const x = new Memory();
  const y = new Memory();
  const n = 1;
  hit(
    match (n) {
      case 1 => x,
      case _ => y,
    },
  );
  console.log(x.hits.get());
  console.log(y.hits.get());
}

// case: lent_state_declared_wide
// expect: 1
// expect: 9
class Memory {
  hits: Lock<{ n: i64 }> = new Lock({ n: 0 });
}
class Disk {
  path: string = "disk";
}
function pick(n: i64): Memory | Disk {
  if (n > 9) return new Disk();
  return new Memory();
}
function use(s: Ref<Memory | Disk>): void {
  if (s instanceof Memory)
    s.hits.update((h) => {
      h.n = h.n + 1;
    });
}
type A = { kind: "a"; c: Cell<i64> };
function one(n: i64): A | undefined {
  if (n > 9) return undefined;
  return { kind: "a", c: new Cell(1) };
}
function main(): void {
  const m = pick(1);
  use(m);
  if (m instanceof Memory)
    m.hits.update((h) => {
      console.log(h.n);
    });
  const x = one(1);
  if (x !== undefined) {
    const r: Ref<A> = x;
    r.c.set(9);
  }
  if (x !== undefined) console.log(x.c.get());
}

// case: lent_state_behind_a_pointer
// expect: 9
// expect: 9
type P = { kind: "p"; c: Rc<{ n: Cell<i64> }> };
type Q = { kind: "q"; cs: { c: Atomic<i64> }[] };
type Z = { kind: "z" };
function hit(u: Ref<P | Q | Z>): void {
  if (u.kind === "p") u.c.n.set(9);
  if (u.kind === "q") u.cs[0].c.add(8);
}
function main(): void {
  const p: P = { kind: "p", c: new Rc({ n: new Cell(1) }) };
  const q: Q = { kind: "q", cs: [{ c: new Atomic(1) }] };
  hit(p);
  hit(q);
  console.log(p.c.n.get());
  console.log(q.cs[0].c.load());
}

// case: lent_state_made_for_the_call
// expect: b+c
type A = { kind: "a"; c: Cell<string[]> };
type B = { kind: "b"; n: string };
function hit(u: Ref<A | B>): void {
  if (u.kind !== "a") return;
  u.c.set(["b", "c"]);
  const now = u.c.replace(["d" + "e"]);
  console.log(now.join("+"));
}
function make(): A {
  return { kind: "a", c: new Cell(["a" + "a"]) };
}
function main(): void {
  hit(make());
}

// case: lent_state_narrowed_as_its_whole_union
// expect: 9
// expect: 9
type A = { kind: "a"; c: Cell<i64> };
type B = { kind: "b"; n: string };
function hit(u: Ref<A | B>): void {
  if (u.kind === "a") u.c.set(9);
}
function pick(n: i64): A | B {
  if (n > 9) return { kind: "b", n: "b" };
  return { kind: "a", c: new Cell(1) };
}
function main(): void {
  const x = pick(1);
  if (x.kind === "a") {
    hit(x);
    console.log(x.c.get());
  }
  const h: { x: A | B } = { x: pick(1) };
  if (h.x.kind === "a") {
    hit(h.x);
    console.log(h.x.c.get());
  }
}

// case: lent_state_in_a_field_of_a_temporary
// expect: b+c
class Inner {
  c: Cell<string[]> = new Cell(["a" + "a"]);
}
class Outer {
  name: string = "o" + "o";
  inner: Inner = new Inner();
}
function hit(i: Ref<Inner>): void {
  i.c.set(["b", "c"]);
  const now = i.c.replace(["d" + "e"]);
  console.log(now.join("+"));
}
function main(): void {
  hit(new Outer().inner);
}

// case: lent_state_guarded_reference
// expect: none
// expect: m 5
// expect: d
// expect: 6
// A check on a reference only reads through it, whatever the order of the members' names.
class Aoff {
  name: string = "o";
  hit(): void {}
}
class Mem {
  name: string = "m";
  hits: Atomic<i64> = new Atomic(3);
  hit(): void {
    this.hits.add(1);
  }
}
class Disk {
  name: string = "d";
  hit(): void {}
}
function pick(n: i64): Aoff | Mem | Disk | null {
  if (n === 0) return null;
  if (n === 1) return new Mem();
  return n === 2 ? new Disk() : new Aoff();
}
function show(x: Ref<Aoff | Mem | Disk | null>): string {
  if (x === null) return "none";
  if (x instanceof Aoff) return "off";
  x.hit();
  if (x instanceof Mem) x.hits.add(1);
  const y = x;
  if (y instanceof Mem) return `${y.name} ${y.hits.load()}`;
  return y.name;
}
function main(): void {
  const xs = [pick(0), pick(1), pick(2)];
  for (const x of xs) console.log(show(x));
  xs.forEach((x) => {
    if (x === null) return;
    const y = x;
    y.hit();
    if (y instanceof Mem) console.log(y.hits.load());
  });
}

// case: lent_state_guarded_then_lent
// expect: 4
class Mem {
  hits: Atomic<i64> = new Atomic(3);
}
class Disk {
  path: string = "d";
}
function bump(x: Ref<Mem | Disk>): void {
  if (x instanceof Mem) x.hits.add(1);
}
function f(x: Ref<Mem | Disk | null>): void {
  if (x === null) return;
  bump(x);
}
function main(): void {
  const m = new Mem();
  f(m);
  console.log(m.hits.load());
}

// case: lent_state_across_an_await
// expect: 5
// expect: 5
// expect: 5
class Aa {
  n: Atomic<i64> = new Atomic(3);
}
class Ab {
  s: string = "b";
}
class Zz {
  z: string = "z";
}
function pick(n: i64): Aa | Ab | Zz {
  if (n === 0) return new Aa();
  return n === 1 ? new Ab() : new Zz();
}
async function go(x: Ref<Aa | Ab>): Promise<void> {
  await sleep(1);
  if (x instanceof Aa) x.n.add(1);
  await sleep(1);
  if (x instanceof Aa) x.n.add(1);
}
async function via(x: Ref<Aa | Ab | Zz>): Promise<void> {
  if (x instanceof Zz) return;
  await go(x);
}
async function main(): Promise<void> {
  const x = pick(0);
  if (!(x instanceof Zz)) await go(x);
  if (x instanceof Aa) console.log(x.n.load());
  const h: { x: Aa | Ab | Zz } = { x: pick(0) };
  if (!(h.x instanceof Zz)) await go(h.x);
  if (h.x instanceof Aa) console.log(h.x.n.load());
  const y = pick(0);
  await via(y);
  if (y instanceof Aa) console.log(y.n.load());
}

// case: lent_state_in_a_top_level_const
// expect: 4
// expect: 3
// expect: 7
// expect: 2
class Stats {
  n: Atomic<i64> = new Atomic(1);
  l: Lock<{ v: i64 }> = new Lock({ v: 6 });
  bump(): void {
    this.n.add(1);
  }
}
class Service {
  stats: Stats = new Stats();
}
const G = new Stats();
const S = new Service();
const L = lazy(() => new Stats());
function inc(s: Ref<Stats>): void {
  s.n.add(1);
}
function main(): void {
  G.n.add(1);
  G.bump();
  inc(G);
  console.log(G.n.load());
  S.stats.n.add(1);
  S.stats.bump();
  console.log(S.stats.n.load());
  L.l.update((x) => {
    x.v = x.v + 1;
  });
  L.l.update((x) => {
    console.log(x.v);
  });
  L.n.add(1);
  console.log(L.n.load());
}

// case: lent_state_in_a_chain_from_a_temporary
// expect: made
// expect: made
// expect: made
// expect: aa
// expect: ok
class S {
  c: Cell<string[]> = new Cell(["a" + "a"]);
  put(): void {
    this.c.set(["b" + "b"]);
  }
  show(): string {
    return this.c.replace([]).join("+");
  }
}
class R {
  r: string = "r" + "r";
  put(): void {}
}
class H {
  p: string = "x" + "x";
  v: S = new S();
}
class U {
  p: string = "x" + "x";
  v: S | R = new S();
}
class O {
  p: string = "x" + "x";
  v: S | null = new S();
}
function mh(n: i64): H | null {
  if (n > 1) return null;
  console.log("made");
  return new H();
}
function mu(): U {
  return new U();
}
function main(): void {
  for (let i = 0; i < 3; i++) mh(i)?.v.put();
  mu().v.put();
  new O().v?.put();
  console.log(mh(1)?.v.show() ?? "none");
  URL.parse("http://e.com/?a=1")?.searchParams.append("z", "1");
  console.log("ok");
}

// case: shared_state_through_a_bang_or_an_as
// expect: bb
// expect: bb
// expect: bb
class S {
  c: Cell<string[]> = new Cell(["a" + "a"]);
  put(): void {
    this.c.set(["b" + "b"]);
  }
  val(): string {
    const v = this.c.replace([]);
    const joined = v.join("+");
    this.c.set(v);
    return joined;
  }
}
class H {
  s: S | null = new S();
}
function one(n: i64): S | null {
  return n > 5 ? null : new S();
}
function main(): void {
  const x = one(1);
  x!.put();
  console.log(x!.val());
  const y: S | null | string = one(2);
  (y as S).put();
  console.log((y as S).val());
  const h = new H();
  h.s!.put();
  console.log(h.s!.val());
}

// case: shared_state_through_optional_steps
// expect: bb
// expect: bb
// expect: aa
// expect: none
class S {
  c: Cell<string[]> = new Cell(["a" + "a"]);
  put(): void {
    this.c.set(["b" + "b"]);
  }
  val(): string {
    const v = this.c.replace([]);
    const joined = v.join("+");
    this.c.set(v);
    return joined;
  }
}
class I {
  s: S = new S();
  q: S | null = new S();
}
class H {
  i: I = new I();
}
function mk(n: i64): H | null {
  return n > 5 ? null : new H();
}
function main(): void {
  mk(1)?.i?.s?.put();
  const h = mk(1);
  h?.i?.s?.put();
  h?.i?.q?.put();
  console.log(h?.i?.s?.val() ?? "none");
  console.log(h?.i?.q?.val() ?? "none");
  console.log(mk(1)?.i?.s?.val() ?? "none");
  console.log(mk(9)?.i?.s?.val() ?? "none");
}

// case: shared_state_of_a_url_that_may_be_missing
// expect: 1
// expect: https://a.b/?a=1&b=2
function main(): void {
  const u = URL.parse("https://a.b/?a=1");
  console.log(u?.searchParams.get("a") ?? "none");
  u?.searchParams.append("b", "2");
  console.log(u?.href ?? "none");
}

// case: shared_state_of_a_choice
// expect: bb
// expect: bb aa
// expect: aa
// expect: bb
// expect: bb
class S {
  c: Cell<string[]> = new Cell(["a" + "a"]);
  put(): void {
    this.c.set(["b" + "b"]);
  }
  val(): string {
    const v = this.c.replace([]);
    const joined = v.join("+");
    this.c.set(v);
    return joined;
  }
}
function one(n: i64): S | null {
  return n > 5 ? null : new S();
}
function main(): void {
  const n = one(1) === null ? 9 : 1;
  const x = new S();
  const y = new S();
  (n > 5 ? y : x).put();
  console.log(x.val());
  const some = one(1);
  (some ?? y).put();
  console.log(some!.val(), y.val());
  const none = one(9);
  console.log((none ?? new S()).val());
  (none ?? y).put();
  console.log(y.val());
  let z = new S();
  (z = new S()).put();
  console.log(z.val());
}

// case: optional_chain_runs_what_it_starts_from_once
// expect: 1 bb
// expect: 2 qq,zz
class S {
  c: Cell<string[]> = new Cell(["a" + "a"]);
  put(): void {
    this.c.set(["b" + "b"]);
  }
  val(): string {
    const v = this.c.replace([]);
    const joined = v.join("+");
    this.c.set(v);
    return joined;
  }
}
class T {
  t: S | null = new S();
  xs: string[] | null = ["q" + "q"];
}
function main(): void {
  let calls = 0;
  let ts = [new T()];
  function at(): usize {
    calls += 1;
    return 0;
  }
  ts[at()].t?.put();
  console.log(calls, ts[0].t?.val() ?? "none");
  ts[at()].xs?.push("z" + "z");
  console.log(calls, ts[0].xs?.join(",") ?? "none");
}

// case: shared_state_of_a_match_with_guards_and_blocks
// expect: 5 0
// expect: 5 7
class Hits {
  n: Cell<i64> = new Cell(0);
  name: string = "h" + "h";
  hit(by: i64): i64 {
    this.n.set(this.n.get() + by);
    return this.n.get();
  }
}
function main(): void {
  const a = new Hits();
  const b = new Hits();
  for (let i = 0; i < 2; i++) {
    match (i) {
      case x if x < 1 => a,
      case _ => b,
    }.hit(i < 1 ? 5 : 7);
    console.log(a.n.get(), b.n.get());
    match (i) {
      case 0 => {
        return new Hits();
      },
      case _ => b,
    }.hit(0);
  }
}

// case: shared_state_in_a_union_made_while_compiling
// expect: 5
// expect: 8
type Slot = { kind: "on"; n: Atomic<i64> } | { kind: "off"; why: string };
const TOTAL: { n: Atomic<i64> | null; name: string } = {
  n: new Atomic(2),
  name: "t",
};
const SLOTS: Slot[] = [
  { kind: "on", n: new Atomic(1) },
  { kind: "off", why: "x" },
];
function main(): void {
  TOTAL.n?.add(3);
  console.log(TOTAL.n?.load() ?? 0);
  for (const s of SLOTS) if (s.kind === "on") s.n.add(7);
  for (const s of SLOTS) if (s.kind === "on") console.log(s.n.load());
}

// case: shared_state_of_a_wider_value_lent_as_a_union
// expect: 4
type Wide = { n: Cell<i64>; name: string };
function add(v: Ref<{ n: Cell<i64> } | null>): void {
  if (v !== null) v.n.set(4);
}
function main(): void {
  const w: Wide = { n: new Cell<i64>(1), name: "w" + "w" };
  add(w);
  console.log(w.n.get());
}

// case: shared_state_of_a_value_whose_fields_are_elsewhere
// error: E0801
// error: would lend a copy of the Cell it holds
// error: help: no planned feature lifts this
type Wide = { a: string; n: Cell<i64> };
function add(v: Ref<{ n: Cell<i64> } | null>): void {
  if (v !== null) v.n.set(4);
}
function main(): void {
  const w: Wide = { a: "w" + "w", n: new Cell<i64>(1) };
  add(w);
  console.log(w.n.get());
}

// case: shared_state_lent_as_its_own_type_or_behind_an_rc
// expect: 4
// expect: 5
type Wide = { a: string; n: Cell<i64> };
type Kept = { a: string; c: Rc<{ n: Cell<i64> }> };
function add(v: Ref<Wide | null>): void {
  if (v !== null) v.n.set(4);
}
function addKept(v: Ref<{ c: Rc<{ n: Cell<i64> }> } | null>): void {
  if (v !== null) v.c.n.set(5);
}
function main(): void {
  const w: Wide = { a: "w" + "w", n: new Cell<i64>(1) };
  add(w);
  console.log(w.n.get());
  const k: Kept = { a: "k" + "k", c: new Rc({ n: new Cell<i64>(1) }) };
  addKept(k);
  console.log(k.c.n.get());
}

// case: shared_state_of_a_choice_changed_while_lent
// error: E0203
// error: cannot mutably lend 'a' while 'a' is lent to 'hit' for this call
class Hits {
  n: Cell<i64> = new Cell(0);
  name: string = "h" + "h";
  hit(by: i64): i64 {
    this.n.set(by);
    return this.n.get();
  }
}
function clear(h: Mut<Hits | null>): i64 {
  h = null;
  return 1;
}
function main(): void {
  let a: Hits | null = new Hits();
  const b = new Hits();
  if (b.n.get() > 0) a = null;
  console.log((a ?? b).hit(clear(a)));
}

// case: shared_state_of_a_choice_lent_to_two
// expect: 2
class Hits {
  n: Cell<i64> = new Cell(0);
  add(other: Ref<Hits>): void {
    this.n.set(this.n.get() + other.n.get() + 1);
  }
}
function main(): void {
  let a: Hits | null = new Hits();
  const b = new Hits();
  if (b.n.get() > 0) a = null;
  (a ?? b).add(b);
  (a ?? b).add(b);
  if (a !== null) console.log(a.n.get());
}

// case: shared_state_of_a_field_of_a_choice_changed_mutably
// error: E0212
// error: can't call 'rename' on a '?:', which would change a copy; call it in each branch
class Hits {
  n: Cell<i64> = new Cell(0);
  name: string = "h";
  rename(this: Mut<this>): void {
    this.name = "x";
  }
}
function main(): void {
  const a = { h: new Hits() };
  const b = { h: new Hits() };
  (a.h.n.get() > 0 ? a : b).h.rename();
}

// case: shared_state_of_a_match_changed_mutably
// error: E0206
// error: can't lend this mutably through a 'match', which would lend a copy; lend it in each branch
class Hits {
  n: Cell<i64> = new Cell(0);
  name: string = "h";
}
function rename(h: Mut<Hits>): void {
  h.name = "x";
}
function main(): void {
  let a = new Hits();
  let b = new Hits();
  rename(
    match (a.n.get()) {
      case 0 => a,
      case _ => b,
    },
  );
}

// case: shared_state_of_a_match_giving_what_it_binds
// expect: 3
type Held = { h: Hits; k: i64 };
class Hits {
  n: Cell<i64> = new Cell(0);
  name: string = "h" + "h";
  hit(by: i64): i64 {
    this.n.set(this.n.get() + by);
    return this.n.get();
  }
}
function held(n: i64): Held {
  return { h: new Hits(), k: n };
}
function main(): void {
  const n = match (held(1)) {
    case { h, k: 1 } => h,
    case _ => new Hits(),
  }.hit(3);
  console.log(n);
}

// case: shared_state_of_a_match_giving_what_it_binds_or_a_place
// error: this choice may give a value that is changed in place wherever it is shared, and here it could only be read as a copy
type Held = { h: Hits; k: i64 };
class Hits {
  n: Cell<i64> = new Cell(0);
  name: string = "h" + "h";
  hit(by: i64): i64 {
    this.n.set(this.n.get() + by);
    return this.n.get();
  }
}
function held(n: i64): Held {
  return { h: new Hits(), k: n };
}
function main(): void {
  const b = new Hits();
  const n = match (held(1)) {
    case { h, k: 1 } => h,
    case _ => b,
  }.hit(3);
  console.log(n, b.n.get());
}

// case: shared_state_of_an_element_of_a_choice
// expect: 4 0
function main(): void {
  const a = [{ n: new Cell<i64>(0), s: "a" + "a" }];
  const b = [{ n: new Cell<i64>(0), s: "b" + "b" }];
  const set = (r: Ref<{ n: Cell<i64>; s: string }>): void => {
    r.n.set(4);
  };
  set((a.length > 0 ? a : b)[0]);
  console.log(a[0].n.get(), b[0].n.get());
}

// case: shared_state_narrowed_where_the_caller_stores_something_else
// expect: num
// expect: str
// expect: 2 1
// expect: 3 1
class C {
  n: Cell<i64> = new Cell(1);
  inc(this: Mut<this>): void {
    this.n.set(this.n.get() + 1);
  }
  look(): i64 {
    return this.n.get();
  }
}
type Kept = { c: C; xs: i64[] };
function bump(c: Mut<C>): void {
  c.inc();
}
function go(v: Mut<{ w: Kept | i64 | string }>): void {
  if (typeof v.w === "number") console.log("num");
  else if (typeof v.w === "string") console.log("str");
  else {
    bump(v.w.c);
    console.log(v.w.c.look(), v.w.xs.length);
  }
}
function main(): void {
  let a: { w: i64; z: i64 } = { w: 4, z: 1 };
  go(a);
  let b: { w: i64 | string; z: i64 } = { w: "s", z: 1 };
  go(b);
  let c: { w: Kept; z: i64 } = { w: { c: new C(), xs: [1] }, z: 1 };
  go(c);
  go(c);
}

// case: shared_state_tested_where_the_caller_stores_more
// expect: 4
// expect: 4
// expect: 1
type Kept = { c: Cell<i64>; k: string | i64 };
function read(c: Ref<Cell<i64>>): i64 {
  return c.get();
}
function go(v: Ref<{ w: Kept | string }>): void {
  if (typeof v.w === "string") return;
  console.log(v.w.k);
}
function main(): void {
  const a = { w: { c: new Cell(1), extra: "x".repeat(40), k: 4 }, z: 1 };
  go(a);
  go(a);
  console.log(a.w.c.get());
}

// case: shared_state_lent_from_a_field_the_caller_stores_as_another_type
// expect: 6
// expect: 11
// expect: 11
type Kept = { c: Cell<i64>; k: string | i64 };
function add(c: Ref<Cell<i64>>, n: i64): void {
  c.set(c.get() + n);
}
function read(c: Ref<Cell<i64>>): i64 {
  return c.get();
}
function go(v: Ref<{ w: Kept | string }>): void {
  if (typeof v.w === "string") return;
  add(v.w.c, 5);
  console.log(read(v.w.c));
}
function main(): void {
  const a = { w: { c: new Cell<i64>(1), k: 4 }, z: 1 };
  go(a);
  go(a);
  console.log(a.w.c.get());
}

// case: instance_holding_shared_state_lent_as_an_option_without_it
// expect: sv
// expect: none
// expect: 1
class Svc {
  name: string = "s" + "v";
  total: Cell<i64> = new Cell(1);
}
function label(x: Ref<{ name: string } | null>): string {
  return x === null ? "none" : x.name;
}
function main(): void {
  const s = new Svc();
  console.log(label(s));
  console.log(label(null));
  console.log(s.total.get());
}
// case: lent_shared_state_read_through_a_wider_nested_field
// expect: 3 a+
// expect: 3 a++
// expect: a++
// The caller's field two levels down is read as the wider union, and the block that makes is freed.
type S = { c: Cell<string>; n: i64 };
function add(c: Ref<Cell<string>>): string {
  c.set(c.get() + "+");
  return c.get();
}
function go(v: Ref<{ o: { w: S | null } }>): void {
  for (let i = 0; i < 2; i++) if (v.o.w !== null) console.log(v.o.w.n, add(v.o.w.c));
}
function main(): void {
  const p = { o: { w: { c: new Cell("a"), n: 3 } } };
  go(p);
  console.log(p.o.w.c.get());
}

// case: part_of_a_choice_beside_a_call_stays_lent
// A choice between a made holder and a named one lends the named one too.
// errors: 3
// error: cannot mutably lend 'h' while 'h' is lent to 'show' for this call
// error: cannot mutably lend 'h' while 'h' is lent to 'show' for this call
// error: cannot mutably lend 'h' while 'h' is lent to 'join' for this call
class S {
  rows: string[] = ["a".repeat(30)];
}
class H<L extends Lifetime> {
  s: Ref<S, L>;
  xs: string[] = ["x".repeat(30), "y".repeat(30)];
  c: Cell<i64> = new Cell(1);
  constructor(s: Ref<S, L>) {
    this.s = s;
  }
  second(): Ref<string> {
    return this.xs[1];
  }
  all(): Ref<string[]> {
    return this.xs;
  }
}
function make<L extends Lifetime>(s: Ref<S, L>): H<L> {
  return new H(s);
}
function some<L extends Lifetime>(s: Ref<S, L>): H<L> | null {
  return s.rows.length > 5 ? new H(s) : null;
}
function clear(h: Mut<H>): string {
  h.xs = ["q".repeat(40)];
  return ",";
}
function show(a: Ref<string>, b: string): void {
  console.log(a, b);
}
function called(s: Ref<S>): void {
  let h = new H(s);
  let u = new S();
  show((h.c.get() < 0 ? make(u) : h).second(), clear(h));
}
function fallback(s: Ref<S>): void {
  let h = new H(s);
  let u = new S();
  show((some(u) ?? h).second(), clear(h));
}
function joined(s: Ref<S>): void {
  let h = new H(s);
  let u = new S();
  console.log((h.c.get() < 0 ? make(u) : h).all().join(clear(h)));
}
function main(): void {
  const s = new S();
  called(s);
}
