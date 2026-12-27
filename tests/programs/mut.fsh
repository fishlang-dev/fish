// case: mut_assignment_value
class P {
  x = 1
}

function f(m: Mut<P>, n: P): P {
  const old = (m = n)
  return old
}

function main() {}
// error: this assignment's value can't be used: it was moved into what 'm' points to
// case: mut_field_constructor
// A constructor sets a mutable reference field; later assignments write through it.
class P { x = 0 }

class C<A extends Lifetime> {
  m: Mut<P, A>
  constructor(m: Mut<P, A>) { this.m = m }
  poke(this: Mut<this>) { this.m.x = this.m.x + 5 }
}

class D {
  m: Mut<i64>
  constructor(m: Mut<i64>) { this.m = m }
}

function main() {
  let p = new P()
  let c = new C(p)
  c.poke()
  print(c.m.x)
  let k = 1
  let d = new D(k)
  d.m = 5
  print(d.m)
}
// expect: 5
// expect: 5
// case: mut_kept_by_this
// A mutable reference stored in `this` stays lent to it, so it can't be used beside it.
class D {
  m: Mut<i64>
  n: i64
  constructor(a: Mut<i64>) {
    this.m = a
    this.n = 0
    const r: Ref<i64> = a
    this.bump()
    print(r)
  }
  bump(this: Mut<this>) { this.m = 41 }
}

function main() {
  let k = 1
  new D(k)
}
// error: cannot use 'a' while 'this' borrows 'a' mutably and is used later
// case: mut_lend_through_shared
type P = { x: i64 }
type H = { m: Mut<P> }

function poke(m: Mut<P>) {
  m.x = 4
}

function w(a: Ref<H>) {
  poke(a.m)
}

function main() {}
// error: cannot mutably borrow 'a.m' because 'a' is a shared reference ('Ref'), which only reads
// case: mut_method_passes_mut
// A method that changes `this` can pass a mutable reference on to another one, repeatedly.
class Counter { n = 0 }
class W {
  total = 0
  add(this: Mut<this>, c: Mut<Counter>) {
    c.n = c.n + 1
    this.total = this.total + c.n
  }
  run(this: Mut<this>, c: Mut<Counter>) {
    this.add(c)
    this.add(c)
    c.n = c.n + 10
  }
}
function main() {
  let w = new W()
  let c = new Counter()
  w.add(c)
  w.add(c)
  c.n = c.n + 10
  w.run(c)
  print(w.total, c.n)
}
// expect: 30 24
// case: mut_narrowed_replaced
// After a whole value of another member goes through a narrowed mutable reference, it reads
// as declared again.
type P = { kind: "p"; x: i64 }
type Q = { kind: "q"; z: i64 }

function f(m: Mut<P | Q>) {
  if (m.kind === "q") {
    m = { kind: "p", x: 4 }
    print(m.z)
  }
}

function main() {}
// error: property 'z' does not exist
// case: mut_narrowed_replaced_after
// A branch that gives a narrowed mutable reference another member doesn't carry the narrowing
// past the `if`, even when the other branch leaves.
type P = { kind: "p"; x: i64; y: i64 }
type Q = { kind: "q"; z: i64 }

function f(m: Mut<P | Q>): i64 {
  if (m.kind === "q") {
    m = { kind: "p", x: 77, y: 88 }
  } else {
    return 0
  }
  return m.z
}

function main() {}
// error: property 'z' does not exist
// case: mut_narrowed_replaced_condition
// A narrowed mutable reference is given another member only as a statement of its own: inside
// a condition, what the condition proves could still claim the old member.
type P = { kind: "p"; x: i64; y: i64 }
type Q = { kind: "q"; z: i64 }

function f(m: Mut<P | Q>): i64 {
  if (m.kind === "q" && (m = { kind: "p", x: 77, y: 88 }).kind === "p") {
    return m.z
  }
  return 0
}

function main() {}
// error: can't give 'm' another member inside a larger expression while a check narrows it
// case: mut_narrowed_replaced_loop
// A loop inside a narrowing check would come back to reads checked as narrowed.
type P = { kind: "p"; x: i64 }
type Q = { kind: "q"; z: i64 }

function f(m: Mut<P | Q>, n: i64) {
  if (m.kind === "q") {
    let i = 0
    while (i < n) {
      print(m.z)
      m = { kind: "p", x: 4 }
      i++
    }
  }
}

function main() {}
// error: can't give 'm' another member inside a loop here: a check outside the loop narrowed it
// case: mut_narrowed_replaced_switch
// A case that gives a narrowed mutable reference another member doesn't carry the narrowing
// into the case it falls through to.
type P = { kind: "p"; x: i64 }
type Q = { kind: "q"; z: i64 }
type R = { kind: "r"; z: i64 }

function f(m: Mut<P | Q | R>): i64 {
  switch (m.kind) {
    case "q":
      m = { kind: "p", x: 1 }
    case "r":
      return m.z
  }
  return 0
}

function main() {}
// error: property 'z' does not exist
// case: mut_narrowed_update
// An update through a narrowed mutable reference keeps its member, so narrowing holds; a whole
// value of another member ends the narrowing only after it.
type P = { kind: "p"; x: i64 }
type Q = { kind: "q"; z: i64 }

function h(m: Mut<i64 | boolean>) {
  if (typeof m === "number") {
    m = 3
    m++
    m += 10
  }
}

function f(m: Mut<P | Q>) {
  if (m.kind === "q") m = { kind: "p", x: 4 }
  else m.x = 9
}

function main() {
  let t: i64 | boolean = 1
  h(t)
  let u: P | Q = { kind: "q", z: 1 }
  f(u)
  f(u)
  print(t === 14, u.kind === "p" ? u.x : -1)
}
// expect: true 9
// case: mut_readonly
type P = { readonly x: i64 }

function poke(m: Mut<P>) {
  m.x = 5
}

function main() {}
// error: cannot assign to 'x' because it is a read-only property
// case: mut_through_shared
type P = { x: i64 }
type H = { m: Mut<P> }

function w(h: Ref<H>) {
  h.m.x = 7
}

function main() {}
// error: cannot assign to 'h.m.x' because 'h' is a shared reference ('Ref'), which only reads
// case: mut_variant_change
// A whole value written through a narrowed mutable reference may change its member, and a
// mutable reference field is written through like a variable.
type P = { kind: "p"; x: i64 }
type Q = { kind: "q"; z: i64 }

function flip(m: Mut<P | Q>) {
  if (m.kind === "q") {
    m = { kind: "p", x: 4 }
  }
}

type H = { n: Mut<i64> }

function main() {
  let u: P | Q = { kind: "q", z: 1 }
  flip(u)
  let k = 0
  let h: H = { n: k }
  h.n = 7
  h.n += 2
  print(u.kind === "p" ? u.x : -1, k)
}
// expect: 4 9
// case: mut_while_borrowed
type P = { x: i64 }

function main() {
  let p: P = { x: 0 }
  let m: Mut<P> = p
  const r: Ref<i64> = m.x
  m.x = 2
  print(r)
}
// error: cannot change 'm.x' while 'r' borrows 'm.x' and is used later
// case: mut_whole_keep
class P {
  x = 1
}

class View {
  r: Ref<P>
  constructor(r: Ref<P>) {
    this.r = r
  }
}

function f(m: Mut<View>) {
  let local = new P()
  m = new View(local)
}

function main() {}
// error: keeping references through the reference 'm' is not supported yet
// case: mut_whole_while_borrowed
function main() {
  let n = 1
  let m: Mut<i64> = n
  const r: Ref<i64> = m
  m = 9
  print(r)
}
// error: cannot change 'm' while 'r' borrows 'm' and is used later
// case: mut_whole_wider
function reset(m: Mut<{ x: i64 }>) {
  m = { x: 1 }
}

function main() {}
// error: can't assign a whole value through 'm', which may point to a wider value; assign its fields instead
// case: mut_writes
// A mutable reference changes what it points to: fields, compound assignments, `++`, whole
// values and mutating methods, through parameters, variables and fields.
class Counter {
  n = 0
  bump(this: Mut<this>) {
    this.n = this.n + 1
  }
}

type P = { x: i64; c: Counter }
type H = { m: Mut<P> }

function poke(m: Mut<P>) {
  m.x = 5
  m.x += 1
  m.x++
  m.c.bump()
}

function inc(k: Mut<i64>) {
  k = k + 1
  k += 10
  k++
}

class Q {
  x = 0
  c = new Counter()
}

function reset(m: Mut<Q>) {
  let fresh = new Q()
  fresh.x = 100
  m = fresh
}

function main() {
  let p: P = { x: 0, c: new Counter() }
  poke(p)
  let n = 1
  inc(n)
  let q: P = { x: 0, c: new Counter() }
  let h: H = { m: q }
  h.m.x = 3
  h.m.c.bump()
  print(p.x, p.c.n, n, q.x, q.c.n)
  let r = new Q()
  r.c.bump()
  reset(r)
  let local: Mut<i64> = n
  local = 40
  print(r.x, r.c.n, n)
}
// expect: 7 1 13 3 1
// expect: 100 0 40

// case: mut_field_of_a_type_with_an_optional_field_is_lent_not_copied
// expect: 11
class Arena {
  xs: i64[] = [];
  add(this: Mut<this>, v: i64): usize {
    this.xs.push(v);
    return this.xs.length;
  }
}
type Tables = { arena: Arena; n?: i64 };
function add(t: Mut<Tables>): usize {
  return t.arena.add(1);
}
type HasT = { tables: Tables };
class View<H extends HasT> {
  host: Mut<H>;
  constructor(h: Mut<H>) {
    this.host = h;
  }
  go(this: Mut<this>): usize {
    const n = add(this.host.tables);
    return n + this.host.tables.arena.xs.length * 10;
  }
}
class Checker {
  tables: Tables;
  constructor(t: Tables) {
    this.tables = t;
  }
  view(this: Mut<this>): View<Checker> {
    return new View<Checker>(this);
  }
}
function main() {
  let c = new Checker({ arena: new Arena() });
  let v = c.view();
  console.log(v.go());
}
// case: mut_temporary_array_changed_by_its_borrower
// expect: 7 xxxyy
// expect: 3
// A temporary array lent as Mut is dropped as its borrower left it: emptied, or grown.
function drain(xs: Mut<string[]>): i64 {
  let n = 0;
  while (xs.length > 0) {
    const s = xs.shift()!;
    n += s.length as i64;
  }
  return n;
}

function grow(xs: Mut<string[]>): string {
  xs.push("y".repeat(2));
  return xs.join("");
}

function main() {
  const name = "x".repeat(3);
  const drained = drain([`a ${name} b`]);
  const grown = grow([name]);
  console.log(drained, grown);
  console.log(drain([name]));
}
// case: mut_replaced_by_the_value_assigned_through_it
// errors: 10
// error: cannot mutably lend 'a' while 'a.rows[...]' is lent to the assignment to 'q.t' for this call
// error: cannot mutably lend 'a' while 'a.rows[...]' is lent to the assignment to 'q.t' for this call
// error: cannot use 'a' while 'q' borrows 'a.rows[...]' mutably and is used later
// error: cannot mutably lend 'a' while 'a.rows[...]' is lent to the assignment to 'q' for this call
// error: cannot mutably lend 'a' while 'a.rows[...].t' is lent to the assignment to 'q' for this call
// error: cannot mutably lend 'a' while 'a.rows' is lent to the read of 'q[...]' for this call
// error: cannot mutably lend 'a' while 'a' is lent to the read of '(...)[...]' for this call
// error: cannot mutably lend 'a' while 'a.rows' is lent to the assignment to 'q[0].t' for this call
// error: cannot mutably lend 'v' while 'v.rows[...]' is lent to the assignment to 'q.t' for this call
// error: cannot mutably lend 'a' while 'a.rows[...]' is lent to the assignment to 'q.t' for this call
type Row = { t: string };
type Rows = { rows: Row[]; n: i64 };
function rows(): Rows {
  return { rows: [{ t: "first ".repeat(9) }], n: 0 };
}
function clear(a: Mut<Rows>): string {
  a.rows = [];
  return "second ".repeat(9);
}
function none(a: Mut<Rows>): usize {
  a.rows = [];
  return 0;
}
async function later(a: Mut<Rows>): Promise<string> {
  return clear(a);
}
function all(a: Mut<Rows>): Mut<Row[]> {
  return a.rows;
}
function field() {
  let a = rows();
  let q: Mut<Row> = a.rows[0];
  q.t = clear(a);
}
function updated() {
  let a = rows();
  let q: Mut<Row> = a.rows[0];
  q.t += `${clear(a)}!`;
}
function taken() {
  let a = rows();
  let q: Mut<Row> = a.rows[0];
  [q.t, a.n] = [clear(a), 1];
}
function whole() {
  let a = rows();
  let q: Mut<Row> = a.rows[0];
  q = { t: clear(a) };
}
function text() {
  let a = rows();
  let q: Mut<string> = a.rows[0].t;
  q = clear(a);
}
function read() {
  let a = rows();
  const q: Ref<Row[]> = a.rows;
  console.log(q[none(a)].t);
}
function readFromCall() {
  let a = rows();
  console.log(all(a)[none(a)].t);
}
function element() {
  let a = rows();
  let q: Mut<Row[]> = a.rows;
  q[0].t = clear(a);
}
function held() {
  let a = new Lock(rows());
  a.update((v) => {
    let q: Mut<Row> = v.rows[0];
    q.t = clear(v);
  });
}
async function main() {
  let a = rows();
  let q: Mut<Row> = a.rows[0];
  q.t = await later(a);
}
// case: mut_kept_by_the_value_assigned_through_it
// expect: [ { n: 10, t: 'a!1' }, { n: 2, t: 'b' } ] 7
// expect: [ { n: 2, t: 'a!1' }, { n: 2, t: 'c' } ] 7
type Row = { t: string; n: i64 };
type Rows = { rows: Row[]; n: i64 };
function size(a: Ref<Rows>): i64 {
  return a.rows.length as i64;
}
function bump(r: Mut<Row>): i64 {
  r.n += 1;
  return r.n;
}
function raise(n: Mut<i64>): i64 {
  n += 6;
  return n;
}
function last(a: Ref<Rows>): usize {
  return a.rows.length - 1;
}
function main() {
  let a: Rows = {
    rows: [
      { t: "a", n: 1 },
      { t: "b", n: 2 },
    ],
    n: 1,
  };
  let q: Mut<Row> = a.rows[0];
  q.t = q.t + "!";
  q.t += `${a.n}`;
  q.n = raise(a.n);
  q.n = bump(q) + 2;
  console.log(a.rows, a.n);
  let first: Mut<Row> = a.rows[0];
  first.n = size(a);
  let all: Mut<Rows> = a;
  all.rows[last(all)].t = "c";
  all.rows[0].n = size(all);
  console.log(a.rows, a.n);
}

// case: mut_read_through_shared_is_shared
// A `Mut` read out of a holder borrowed as shared gives a `Ref`, whatever reads it.
// errors: 10
// error: cannot assign to 'm.rows' because 'm' is a shared reference ('Ref'), which only reads
// error: cannot call 'fill' on 'm' because it is a shared reference ('Ref'), which only reads
// error: cannot assign to 'm.n' because 'm' is a shared reference ('Ref'), which only reads
// error: cannot assign to 'q.rows' because 'q' is a shared reference ('Ref'), which only reads
// error: cannot assign to 'r.m.rows' because 'r.m' is a shared reference ('Ref'), which only reads
// error: cannot assign to 'c.m.rows' because 'c.m' is a shared reference ('Ref'), which only reads
// error: cannot assign to 'xs[0].rows' because 'xs[0]' is a shared reference ('Ref'), which only reads
// error: cannot assign to 'first.rows' because 'first' is a shared reference ('Ref'), which only reads
// error: cannot assign to 'left.rows' because 'left' is a shared reference ('Ref'), which only reads
// error: cannot assign to 'picked.rows' because 'picked' is a shared reference ('Ref'), which only reads
class S {
  rows: string[] = ["a".repeat(30), "c".repeat(30)]
  n: i64 = 1
  fill(this: Mut<this>): void {
    this.rows = ["b".repeat(40)]
  }
}
type H = { m: Mut<S>; k: i64 }

function byConst(h: Ref<H>): void {
  const m = h.m
  m.rows = ["b".repeat(40)]
}
function byLet(h: Ref<H>): void {
  let m = h.m
  m.fill()
}
function byCapture(h: Ref<H>): void {
  const change = (): void => {
    const m = h.m
    m.n = 2
  }
  change()
}
function byPattern(h: Ref<H>): void {
  const { m: q } = h
  q.rows = ["b".repeat(40)]
}
function byRest(h: Ref<H>): void {
  const { k, ...r } = h
  r.m.rows = ["b".repeat(40)]
}
function byLiteral(h: Ref<H>): void {
  const c = { m: h.m }
  c.m.rows = ["b".repeat(40)]
}
function byArray(h: Ref<H>): void {
  const xs = [h.m]
  xs[0].rows = ["b".repeat(40)]
}
function byElement(h: Ref<Mut<S>[]>): void {
  const first = h[0]
  first.rows = ["b".repeat(40)]
}
function byTuple(h: Ref<[Mut<S>, i64]>): void {
  const [left] = h
  left.rows = ["b".repeat(40)]
}
function byChoice(h: Ref<H>, o: Ref<H>): void {
  const picked = h.k > 0 ? h.m : o.m
  picked.rows = ["b".repeat(40)]
}

function main(): void {
  let s = new S()
  const h: H = { m: s, k: 1 }
  const seen: Ref<string> = h.m.rows[1]
  byConst(h)
  console.log(seen)
}

// case: mut_read_through_shared_option_is_shared
// So does one an Option holds, checked or unwrapped, and one a match or a pattern test binds.
// errors: 6
// error: cannot assign to 'checked.rows' because 'checked' is a shared reference ('Ref'), which only reads
// error: cannot assign to 'opened.rows' because 'opened' is a shared reference ('Ref'), which only reads
// error: cannot assign to 'other.rows' because 'other' is a shared reference ('Ref'), which only reads
// error: cannot assign to 'linked.rows' because 'linked' is a shared reference ('Ref'), which only reads
// error: cannot assign to 'node.rows' because 'node' is a shared reference ('Ref'), which only reads
// error: cannot assign to 'tested.rows' because 'tested' is a shared reference ('Ref'), which only reads
class S {
  rows: string[] = ["a".repeat(30), "c".repeat(30)]
}
type O = { m: Mut<S> | null }
type U = { kind: "a"; m: Mut<S> } | { kind: "b" }

function byCheck(h: Ref<O>): void {
  const checked = h.m
  if (checked !== null) checked.rows = ["b".repeat(40)]
}
function byBang(h: Ref<O>): void {
  const opened = h.m!
  opened.rows = ["b".repeat(40)]
}
function byDefault(h: Ref<O>, t: Mut<S>): void {
  const other = h.m ?? t
  other.rows = ["b".repeat(40)]
}
function byLink(h: Ref<{ m: Mut<S> }> | null): void {
  const linked = h?.m
  if (linked !== undefined) linked.rows = ["b".repeat(40)]
}
function byMatch(u: Ref<U>): void {
  match (u) {
    case { kind: "a", m: node } => {
      node.rows = ["b".repeat(40)]
    },
    case _ => {},
  }
}
function byTest(u: Ref<U>): void {
  if (u matches { kind: "a", m: tested }) tested.rows = ["b".repeat(40)]
}

function main(): void {
  let s = new S()
  byCheck({ m: s })
}

// case: mut_read_through_shared_lent
// Lending one on as a `Mut` is refused at the shared reference it was read through.
// errors: 6
// error: cannot mutably borrow 'h.m' because 'h' is a shared reference ('Ref'), which only reads
// error: cannot mutably borrow 'o.m' because 'o' is a shared reference ('Ref'), which only reads
// error: cannot mutably borrow 'p.m' because 'p' is a shared reference ('Ref'), which only reads
// error: cannot mutably borrow 'xs[0]' because 'xs' is a shared reference ('Ref'), which only reads
// error: cannot mutably borrow 'q.m' because 'q' is a shared reference ('Ref'), which only reads
// error: because 'w' is a shared reference ('Ref'), which only reads
class S {
  n: i64 = 1
}
type H = { m: Mut<S> }
type O = { m: Mut<S> | null }

function change(m: Mut<S>): void {
  m.n = 2
}
function changeAny(m: Mut<S> | null): void {
  if (m !== null) m.n = 2
}
function byLiteral(h: Ref<H>): void {
  const c: H = { m: h.m }
  c.m.n = 2
}
function byBang(o: Ref<O>): void {
  change(o.m!)
}
function byOption(p: Ref<O>): void {
  changeAny(p.m)
}
function byElement(xs: Ref<Mut<S>[]>): void {
  changeAny(xs[0])
}
function byReturn(q: Ref<O>): Mut<S> | null {
  return q.m
}
function byBangAbove(w: Ref<{ h: H | null }>): void {
  change(w.h!.m)
}

function main(): void {
  let s = new S()
  byLiteral({ m: s })
}

// case: mut_read_through_shared_this
// errors: 2
// error: cannot assign to 'm.n' because 'm' is a shared reference ('Ref'), which only reads
// error: cannot assign to 'held.n' because 'held' is a shared reference ('Ref'), which only reads
class S {
  n: i64 = 1
}
class View<L extends Lifetime> {
  m: Mut<S, L>
  constructor(m: Mut<S, L>) {
    this.m = m
  }
  change(): void {
    const m = this.m
    m.n = 2
  }
  later(): void {
    const run = (): void => {
      const held = this.m
      held.n = 3
    }
    run()
  }
}

function main(): void {
  let s = new S()
  const v = new View(s)
  v.change()
  v.later()
}

// case: mut_read_through_shared_reads
// What only reads one runs as it did, and holds it twice at once.
class S {
  rows: string[] = ["a", "c"]
  n: i64 = 1
}
type H = { m: Mut<S>; k: i64 }
type U = { kind: "a"; m: Mut<S> } | { kind: "b" }

function total(m: Ref<S>): i64 {
  return m.n
}
function reads(h: Ref<H>): i64 {
  const m = h.m
  const { m: q, ...r } = h
  const xs = [h.m, m]
  return m.n + q.n + r.k + xs[0].n + xs[1].n + total(h.m) + total(m)
}
function part(h: Ref<H>): Ref<string> {
  const m = h.m
  return m.rows[1]
}
function option(h: Ref<{ m: Mut<S> | null }>): i64 {
  const m = h.m
  if (h.m !== null && m !== null) return h.m.n + m.n + total(h.m)
  return -1
}
function tuple(t: Ref<[i64, Mut<S>, Mut<S>]>): i64 {
  const [k, ...rest] = t
  return k + rest[0].n + rest[1].n
}
function matched(u: Ref<U>): i64 {
  return match (u) {
    case { kind: "a", m } => m.n,
    case _ => 0,
  }
}

function main(): void {
  let s = new S()
  let t = new S()
  t.n = 10
  console.log(reads({ m: s, k: 1 }))
  const h: H = { m: s, k: 1 }
  console.log(part(h))
  console.log(option({ m: t }), option({ m: null }))
  console.log(tuple([5, s, t]))
  console.log(matched({ kind: "a", m: t }), matched({ kind: "b" }))
}
// expect: 7
// expect: c
// expect: 30 -1
// expect: 16
// expect: 10 0

// case: mut_read_through_mutable
// Through a holder that is itself lent mutably, or owned, a `Mut` read out of it still changes.
class S {
  n: i64 = 1
}
type H = { m: Mut<S> }
type O = { m: Mut<S> | null }

class View<L extends Lifetime> {
  m: Mut<S, L>
  constructor(m: Mut<S, L>) {
    this.m = m
  }
  change(this: Mut<this>): void {
    const m = this.m
    m.n += 1
    const run = (): void => {
      const held = this.m
      held.n += 1
    }
    run()
  }
}
function through(h: Mut<H>): void {
  const { m } = h
  m.n += 1
}
function option(h: Mut<O>): void {
  const m = h.m
  if (m !== null) m.n += 1
}

function main(): void {
  let s = new S()
  let h: H = { m: s }
  through(h)
  const own = h.m
  own.n += 1
  let o: O = { m: s }
  option(o)
  let v = new View(s)
  v.change()
  const kept: H = { m: s }
  const m = kept.m
  m.n += 1
  console.log(s.n)
}
// expect: 7

// case: mut_read_by_a_match_is_lent
// A `Mut` a pattern binds is lent mutably until its last use, as one a `const` copies is.
// errors: 5
// error: cannot mutably lend 'h' while 'seen' borrows 'h.m.rows[...]' and is used later
// error: cannot mutably lend 'h' while 'seen' borrows 'h.m.rows[...]' and is used later
// error: cannot use 'h.m.rows[1]' while 'm' borrows 'h.m' mutably and is used later
// error: cannot use 'o' while 'seen' borrows 'o.m' mutably and is used later
// error: cannot mutably lend 'h' while 'seen' borrows 'h.m.rows[...]' and is used later
class S {
  rows: string[] = ["a".repeat(30), "c".repeat(30)]
}
type H = { m: Mut<S> }
type O = { m: Mut<S> | null }

function whole(h: Mut<H>): void {
  const seen: Ref<string> = h.m.rows[1]
  match (h) {
    case { m } => {
      m.rows = []
    },
  }
  console.log(seen)
}
function tested(h: Mut<H>): void {
  const seen: Ref<string> = h.m.rows[1]
  if (h matches { m }) m.rows = []
  console.log(seen)
}
function inside(h: Mut<H>): void {
  match (h) {
    case { m } => {
      const seen: Ref<string> = h.m.rows[1]
      m.rows = []
      console.log(seen)
    },
  }
}
function optional(o: Mut<O>): void {
  const q = o.m
  if (q === null) return
  const seen: Ref<string> = q.rows[1]
  match (o) {
    case { m: Some(m) } => {
      m.rows = []
    },
    case _ => {},
  }
  console.log(seen)
}
function closed(h: Mut<H>): void {
  const seen: Ref<string> = h.m.rows[1]
  const change = (): void => {
    match (h) {
      case { m } => {
        m.rows = []
      },
    }
  }
  change()
  console.log(seen)
}

function main(): void {
  let s = new S()
  let h: H = { m: s }
  whole(h)
}

// case: mut_read_by_a_match_changes
class S {
  n: i64 = 1
}
type D = { a: Mut<S>; b: Mut<S>; k: i64 }

function both(xs: Mut<S>[]): void {
  match (xs) {
    case [a, b] => {
      a.n = b.n + 5
      b.n = 9
    },
    case _ => {},
  }
}

function main(): void {
  let s = new S()
  let t = new S()
  const d: D = { a: s, b: t, k: 4 }
  match (d) {
    case { a, b, k } if (d.k > 0) => {
      a.n = b.n + k
      b.n = a.n + d.k
    },
    case _ => {},
  }
  for (const i of [1, 2]) if (d matches { a }) a.n += i
  d.a.n += 1
  console.log(d.a.n, d.b.n)
  both([s, t])
  console.log(s.n, t.n)
}
// expect: 9 9
// expect: 14 9
// case: field_of_a_choice_lent_mutably
// error: E0206
// error: can't lend this mutably through a '?:', which would lend a copy; lend it in each branch
type Row = { xs: i64[] };
function add(xs: Mut<i64[]>): void {
  xs.push(9);
}
function main(): void {
  let a: Row = { xs: [1, 2, 3] };
  let b: Row = { xs: [4] };
  add((a.xs.length > 2 ? a : b).xs);
  console.log(a.xs.length, b.xs.length);
}
// case: field_of_a_wrapped_nested_choice_lent_mutably
// error: E0206
// error: can't lend this mutably through a '?:'
type Row = { xs: i64[] };
function add(xs: Mut<i64[]>): void {
  xs.push(9);
}
function main(): void {
  let a: Row = { xs: [1, 2, 3] };
  let b: Row = { xs: [4] };
  const c = a.xs.length > 2;
  add(((c ? (c ? a : b) : b) satisfies Row).xs);
  console.log(a.xs.length, b.xs.length);
}
// case: field_of_a_match_lent_mutably
// error: E0206
// error: can't lend this mutably through a 'match', which would lend a copy; lend it in each branch
type Row = { xs: i64[] };
function add(xs: Mut<i64[]>): void {
  xs.push(9);
}
function main(): void {
  let a: Row = { xs: [1, 2, 3] };
  let b: Row = { xs: [4] };
  add(
    match (a.xs.length) {
      case 3 => a,
      case _ => b,
    }.xs,
  );
  console.log(a.xs.length, b.xs.length);
}
// case: field_of_a_wrapped_default_lent_mutably
// error: E0206
// error: can't lend this mutably through '??'
type Row = { xs: i64[] };
function add(xs: Mut<i64[]>): void {
  xs.push(9);
}
function main(): void {
  let a: Row | null = { xs: [1, 2, 3] };
  let b: Row = { xs: [4] };
  add(((a ?? b) satisfies Row).xs);
  console.log(b.xs.length);
}
// case: field_of_a_choice_changed_by_a_method
// error: E0212
// error: can't call 'grow' on a '?:', which would change a copy; call it in each branch
class Pile {
  xs: i64[] = [1];
  grow(this: Mut<this>): void {
    this.xs.push(9);
  }
}
function main(): void {
  let a = { pile: new Pile() };
  let b = { pile: new Pile() };
  (a.pile.xs.length > 0 ? a : b).pile.grow();
  console.log(a.pile.xs.length, b.pile.xs.length);
}
// case: field_of_a_choice_of_references_lent_mutably
// error: E0206
// error: can't lend this mutably through a '?:'
type Row = { xs: i64[] };
function add(xs: Mut<i64[]>): void {
  xs.push(9);
}
function either(a: Mut<Row>, b: Mut<Row>): void {
  add((a.xs.length > 2 ? a : b).xs);
}
function main(): void {
  let a: Row = { xs: [1, 2, 3] };
  let b: Row = { xs: [4] };
  either(a, b);
}
// case: constant_changed_through_a_reference_a_call_gives
// error: E0206
// error: cannot mutably borrow '(...).xs' because '(...)' is a shared reference ('Ref'), which only reads
type Row = { xs: i64[] };
function add(xs: Mut<i64[]>): void {
  xs.push(9);
}
function pick(r: Ref<Row>): Ref<Row> {
  return r;
}
function main(): void {
  const a: Row = { xs: [1] };
  add(pick(a).xs);
  console.log(a.xs.length);
}
// case: part_of_a_value_just_made_lent_mutably
// expect: 3 4
// expect: 3
// expect: 3
// expect: made 3
// expect: kept 3 1
class Pile {
  xs: i64[] = [1, 2];
  grow(this: Mut<this>): i64 {
    this.xs.push(9);
    return this.xs.length as i64;
  }
}
class Loud {
  name: string = "ma" + "de";
  xs: i64[] = [1, 2];
  [Symbol.dispose](this: Mut<this>): void {
    console.log(this.name, this.xs.length);
  }
}
type Row = { xs: i64[]; pile: Pile };
function row(n: i64): Row {
  return { xs: [n, n], pile: new Pile() };
}
function add(xs: Mut<i64[]>): i64 {
  xs.push(9);
  return xs.length as i64;
}
function main(): void {
  let a = row(1);
  const c = a.xs.length > 1;
  console.log(add(row(2).xs), add([...row(3).xs, 4]));
  console.log(row(4).pile.grow());
  console.log(add((c ? row(5) : row(6)).pile.xs));
  add(new Loud().xs);
  add((a = row(7)).xs);
  let b: Row = { xs: [], pile: new Pile() };
  add(c ? b.xs : a.xs);
  console.log("kept", a.xs.length, b.xs.length);
}
// case: element_of_a_fixed_array_just_made_lent_mutably
// expect: 2 3
// expect: 2 2
class Pile {
  xs: i64[] = [1, 2];
  grow(this: Mut<this>): usize {
    this.xs.push(9);
    return this.xs.length;
  }
}
type Row = { piles: FixedArray<Pile, 2> };
function rows(): FixedArray<i64[], 2> {
  return [[1], [2]];
}
function row(): Row {
  return { piles: [new Pile(), new Pile()] };
}
function grid(): FixedArray<FixedArray<i64[], 2>, 2> {
  return [rows(), rows()];
}
function add(xs: Mut<i64[]>): usize {
  xs.push(9);
  return xs.length;
}
function main(): void {
  console.log(add(rows()[1]), row().piles[1].grow());
  let kept = grid();
  console.log(add(kept[1][0]), add(grid()[0][1]));
}
// case: name_a_match_binds_over_an_outer_one_lent_mutably
// expect: 1
function add(xs: Mut<i64[]>): void {
  xs.push(9);
}
function made(): { xs: i64[] } {
  return { xs: [1, 2] };
}
function main(): void {
  const xs = [1];
  add(
    match (made()) {
      case { xs } => xs,
    },
  );
  console.log(xs.length);
}
// case: lend_through_a_bang_on_a_returned_reference
// error: E0206
class Pile {
  xs: string[] = ["p" + "1"];
  grow(this: Mut<this>): void {
    this.xs = ["new" + "1", "new" + "2"];
  }
  set size(n: i64) {
    this.xs.length = n;
  }
  get size(): usize {
    return this.xs.length;
  }
}
type Row = { id: i64; xs: string[]; pile: Pile };
function row(): Row {
  return { id: 1, xs: ["q".repeat(40)], pile: new Pile() };
}
function add(xs: Mut<string[]>): void {
  xs.push("more");
}
function find(rows: Ref<Row[]>, id: i64): Ref<Row> | null {
  for (const r of rows) if (r.id === id) return r;
  return null;
}
function same(r: Ref<Row>): Ref<Row> {
  return r;
}
class Box {
  row: Row = row();
  get held(): Ref<Row> {
    return this.row;
  }
}

function main(): void {
  const a: Row[] = [row()];
  add(find(a, 1)!.xs);
  console.log(a[0].xs.length);
}
// case: lend_through_a_satisfies_on_a_returned_reference
// error: E0206
class Pile {
  xs: string[] = ["p" + "1"];
  grow(this: Mut<this>): void {
    this.xs = ["new" + "1", "new" + "2"];
  }
  set size(n: i64) {
    this.xs.length = n;
  }
  get size(): usize {
    return this.xs.length;
  }
}
type Row = { id: i64; xs: string[]; pile: Pile };
function row(): Row {
  return { id: 1, xs: ["q".repeat(40)], pile: new Pile() };
}
function add(xs: Mut<string[]>): void {
  xs.push("more");
}
function find(rows: Ref<Row[]>, id: i64): Ref<Row> | null {
  for (const r of rows) if (r.id === id) return r;
  return null;
}
function same(r: Ref<Row>): Ref<Row> {
  return r;
}
class Box {
  row: Row = row();
  get held(): Ref<Row> {
    return this.row;
  }
}

function main(): void {
  const a: Row[] = [row()];
  add((same(a[0]) satisfies Ref<Row>).xs);
  console.log(a[0].xs.length);
}
// case: lend_through_an_unsafe_giving_a_reference
// error: E0206
class Pile {
  xs: string[] = ["p" + "1"];
  grow(this: Mut<this>): void {
    this.xs = ["new" + "1", "new" + "2"];
  }
  set size(n: i64) {
    this.xs.length = n;
  }
  get size(): usize {
    return this.xs.length;
  }
}
type Row = { id: i64; xs: string[]; pile: Pile };
function row(): Row {
  return { id: 1, xs: ["q".repeat(40)], pile: new Pile() };
}
function add(xs: Mut<string[]>): void {
  xs.push("more");
}
function find(rows: Ref<Row[]>, id: i64): Ref<Row> | null {
  for (const r of rows) if (r.id === id) return r;
  return null;
}
function same(r: Ref<Row>): Ref<Row> {
  return r;
}
class Box {
  row: Row = row();
  get held(): Ref<Row> {
    return this.row;
  }
}

function main(): void {
  const a: Row[] = [row()];
  add((unsafe { same(a[0]) }).xs);
  console.log(a[0].xs.length);
}
// case: lend_through_a_getter_giving_a_reference
// error: E0206
class Pile {
  xs: string[] = ["p" + "1"];
  grow(this: Mut<this>): void {
    this.xs = ["new" + "1", "new" + "2"];
  }
  set size(n: i64) {
    this.xs.length = n;
  }
  get size(): usize {
    return this.xs.length;
  }
}
type Row = { id: i64; xs: string[]; pile: Pile };
function row(): Row {
  return { id: 1, xs: ["q".repeat(40)], pile: new Pile() };
}
function add(xs: Mut<string[]>): void {
  xs.push("more");
}
function find(rows: Ref<Row[]>, id: i64): Ref<Row> | null {
  for (const r of rows) if (r.id === id) return r;
  return null;
}
function same(r: Ref<Row>): Ref<Row> {
  return r;
}
class Box {
  row: Row = row();
  get held(): Ref<Row> {
    return this.row;
  }
}

function main(): void {
  const a: Row[] = [row()];
  const b = new Box();
  add(b.held.xs);
  console.log(a[0].xs.length);
}
// case: lend_through_a_fallback_of_a_returned_reference
// error: E0206
class Pile {
  xs: string[] = ["p" + "1"];
  grow(this: Mut<this>): void {
    this.xs = ["new" + "1", "new" + "2"];
  }
  set size(n: i64) {
    this.xs.length = n;
  }
  get size(): usize {
    return this.xs.length;
  }
}
type Row = { id: i64; xs: string[]; pile: Pile };
function row(): Row {
  return { id: 1, xs: ["q".repeat(40)], pile: new Pile() };
}
function add(xs: Mut<string[]>): void {
  xs.push("more");
}
function find(rows: Ref<Row[]>, id: i64): Ref<Row> | null {
  for (const r of rows) if (r.id === id) return r;
  return null;
}
function same(r: Ref<Row>): Ref<Row> {
  return r;
}
class Box {
  row: Row = row();
  get held(): Ref<Row> {
    return this.row;
  }
}

function main(): void {
  const a: Row[] = [row()];
  add((find(a, 1) ?? same(a[0])).xs);
  console.log(a[0].xs.length);
}
// case: method_through_a_returned_reference
// error: E0206
class Pile {
  xs: string[] = ["p" + "1"];
  grow(this: Mut<this>): void {
    this.xs = ["new" + "1", "new" + "2"];
  }
  set size(n: i64) {
    this.xs.length = n;
  }
  get size(): usize {
    return this.xs.length;
  }
}
type Row = { id: i64; xs: string[]; pile: Pile };
function row(): Row {
  return { id: 1, xs: ["q".repeat(40)], pile: new Pile() };
}
function add(xs: Mut<string[]>): void {
  xs.push("more");
}
function find(rows: Ref<Row[]>, id: i64): Ref<Row> | null {
  for (const r of rows) if (r.id === id) return r;
  return null;
}
function same(r: Ref<Row>): Ref<Row> {
  return r;
}
class Box {
  row: Row = row();
  get held(): Ref<Row> {
    return this.row;
  }
}

function main(): void {
  const a: Row[] = [row()];
  find(a, 1)!.pile.grow();
  console.log(a[0].xs.length);
}
// case: setter_through_a_returned_reference
// error: E0206
class Pile {
  xs: string[] = ["p" + "1"];
  grow(this: Mut<this>): void {
    this.xs = ["new" + "1", "new" + "2"];
  }
  set size(n: i64) {
    this.xs.length = n;
  }
  get size(): usize {
    return this.xs.length;
  }
}
type Row = { id: i64; xs: string[]; pile: Pile };
function row(): Row {
  return { id: 1, xs: ["q".repeat(40)], pile: new Pile() };
}
function add(xs: Mut<string[]>): void {
  xs.push("more");
}
function find(rows: Ref<Row[]>, id: i64): Ref<Row> | null {
  for (const r of rows) if (r.id === id) return r;
  return null;
}
function same(r: Ref<Row>): Ref<Row> {
  return r;
}
class Box {
  row: Row = row();
  get held(): Ref<Row> {
    return this.row;
  }
}

function main(): void {
  const a: Row[] = [row()];
  find(a, 1)!.pile.size = 0;
  console.log(a[0].xs.length);
}
// case: length_set_through_a_returned_reference
// error: E0206
class Pile {
  xs: string[] = ["p" + "1"];
  grow(this: Mut<this>): void {
    this.xs = ["new" + "1", "new" + "2"];
  }
  set size(n: i64) {
    this.xs.length = n;
  }
  get size(): usize {
    return this.xs.length;
  }
}
type Row = { id: i64; xs: string[]; pile: Pile };
function row(): Row {
  return { id: 1, xs: ["q".repeat(40)], pile: new Pile() };
}
function add(xs: Mut<string[]>): void {
  xs.push("more");
}
function find(rows: Ref<Row[]>, id: i64): Ref<Row> | null {
  for (const r of rows) if (r.id === id) return r;
  return null;
}
function same(r: Ref<Row>): Ref<Row> {
  return r;
}
class Box {
  row: Row = row();
  get held(): Ref<Row> {
    return this.row;
  }
}

function main(): void {
  const a: Row[] = [row()];
  find(a, 1)!.xs.length = 0;
  console.log(a[0].xs.length);
}
// case: element_set_through_a_returned_reference
// error: E0206
class Pile {
  xs: string[] = ["p" + "1"];
  grow(this: Mut<this>): void {
    this.xs = ["new" + "1", "new" + "2"];
  }
  set size(n: i64) {
    this.xs.length = n;
  }
  get size(): usize {
    return this.xs.length;
  }
}
type Row = { id: i64; xs: string[]; pile: Pile };
function row(): Row {
  return { id: 1, xs: ["q".repeat(40)], pile: new Pile() };
}
function add(xs: Mut<string[]>): void {
  xs.push("more");
}
function find(rows: Ref<Row[]>, id: i64): Ref<Row> | null {
  for (const r of rows) if (r.id === id) return r;
  return null;
}
function same(r: Ref<Row>): Ref<Row> {
  return r;
}
class Box {
  row: Row = row();
  get held(): Ref<Row> {
    return this.row;
  }
}

function main(): void {
  const a: Row[] = [row()];
  find(a, 1)!.xs[0] = "z";
  console.log(a[0].xs.length);
}
// case: field_set_through_a_returned_reference
// error: E0206
class Pile {
  xs: string[] = ["p" + "1"];
  grow(this: Mut<this>): void {
    this.xs = ["new" + "1", "new" + "2"];
  }
  set size(n: i64) {
    this.xs.length = n;
  }
  get size(): usize {
    return this.xs.length;
  }
}
type Row = { id: i64; xs: string[]; pile: Pile };
function row(): Row {
  return { id: 1, xs: ["q".repeat(40)], pile: new Pile() };
}
function add(xs: Mut<string[]>): void {
  xs.push("more");
}
function find(rows: Ref<Row[]>, id: i64): Ref<Row> | null {
  for (const r of rows) if (r.id === id) return r;
  return null;
}
function same(r: Ref<Row>): Ref<Row> {
  return r;
}
class Box {
  row: Row = row();
  get held(): Ref<Row> {
    return this.row;
  }
}

function main(): void {
  const a: Row[] = [row()];
  find(a, 1)!.id = 2;
  console.log(a[0].xs.length);
}
// case: push_through_a_returned_reference
// error: E0206
class Pile {
  xs: string[] = ["p" + "1"];
  grow(this: Mut<this>): void {
    this.xs = ["new" + "1", "new" + "2"];
  }
  set size(n: i64) {
    this.xs.length = n;
  }
  get size(): usize {
    return this.xs.length;
  }
}
type Row = { id: i64; xs: string[]; pile: Pile };
function row(): Row {
  return { id: 1, xs: ["q".repeat(40)], pile: new Pile() };
}
function add(xs: Mut<string[]>): void {
  xs.push("more");
}
function find(rows: Ref<Row[]>, id: i64): Ref<Row> | null {
  for (const r of rows) if (r.id === id) return r;
  return null;
}
function same(r: Ref<Row>): Ref<Row> {
  return r;
}
class Box {
  row: Row = row();
  get held(): Ref<Row> {
    return this.row;
  }
}

function main(): void {
  const a: Row[] = [row()];
  find(a, 1)!.xs.push("z");
  console.log(a[0].xs.length);
}
// case: changes_through_returned_mutable_references
// expect: 2
// expect: 2
// expect: 3
class Pile {
  xs: string[] = ["p" + "1"];
  grow(this: Mut<this>): void {
    this.xs = ["new" + "1", "new" + "2"];
  }
  set size(n: i64) {
    this.xs.length = n;
  }
  get size(): usize {
    return this.xs.length;
  }
}
type Row = { id: i64; xs: string[]; pile: Pile };
function row(): Row {
  return { id: 1, xs: ["q".repeat(40)], pile: new Pile() };
}
function add(xs: Mut<string[]>): void {
  xs.push("more");
}
function find(rows: Ref<Row[]>, id: i64): Ref<Row> | null {
  for (const r of rows) if (r.id === id) return r;
  return null;
}
function same(r: Ref<Row>): Ref<Row> {
  return r;
}
class Box {
  row: Row = row();
  get held(): Ref<Row> {
    return this.row;
  }
}

function pick(rows: Mut<Row[]>, id: i64): Mut<Row> | null {
  if (rows[0].id === id) return rows[0];
  return null;
}
function whole(r: Mut<Row>): Mut<Row> {
  return r;
}
function main(): void {
  let a: Row[] = [row()];
  add(pick(a, 1)!.xs);
  console.log(a[0].xs.length);
  pick(a, 1)!.pile.grow();
  console.log(a[0].pile.xs.length);
  add(whole(a[0]).xs);
  console.log(a[0].xs.length);
}
// case: reference_a_call_gives_piped_twice
// expect: 1
// expect: 2
type Row = { xs: string[] };
function same(r: Ref<Row>): Ref<Row> {
  console.log(1);
  return r;
}
function main(): void {
  const a: Row = { xs: ["a"] };
  console.log(same(a).xs |> %.length + %.length);
}
// case: method_through_a_link_on_a_returned_mutable_reference
// expect: new1+new2
class Pile {
  xs: string[] = ["p" + "1"];
  grow(this: Mut<this>): void {
    this.xs = ["new" + "1", "new" + "2"];
  }
}
type Row = { pile: Pile | null };
function pick(rows: Mut<Row[]>): Mut<Row> | null {
  if (rows.length > 0) return rows[0];
  return null;
}
function main(): void {
  let a: Row[] = [{ pile: new Pile() }];
  pick(a)!.pile?.grow();
  console.log(a[0].pile?.xs.join("+") ?? "none");
}
// case: mut_read_through_a_choice_is_lent
// A `Mut` read out of whichever holder a choice gives is lent by each holder it may be.
// errors: 10
// error: while 'm' borrows 'h.m' mutably and is used later
// error: while 'm' borrows 'g.m' mutably and is used later
// error: while 'seen' borrows 'h.m.rows[...]' and is used later
// error: while 'seen' borrows 'h.m.rows[...]' and is used later
// error: while 'm' borrows 'h.m' mutably and is used later
// error: while 'w' borrows 'h' and is used later
// error: while 'm' borrows 'h.m' mutably and is used later
// error: while a 'for...of' loop is reading 'h.m.rows'
// error: while 'h' is lent to 'forEach'
// error: while 'm' borrows 'p' mutably and is used later
class S {
  rows: string[] = ["a".repeat(30), "c".repeat(30)];
}
type H = { m: Mut<S>; k: i64 };

function clear(m: Mut<S>): void {
  m.rows = [];
}
function first(s: Mut<S>, t: Mut<S>): void {
  let h: H = { m: s, k: 1 };
  const g: H = { m: t, k: 2 };
  const m = (h.k > 0 ? h : g).m;
  const seen: Ref<string> = h.m.rows[1];
  clear(m);
  console.log(seen);
}
function second(s: Mut<S>, t: Mut<S>): void {
  let h: H = { m: s, k: 1 };
  const g: H = { m: t, k: 2 };
  const m = (h.k > 0 ? h : g).m;
  const seen: Ref<string> = g.m.rows[1];
  clear(m);
  console.log(seen);
}
function passed(s: Mut<S>, t: Mut<S>): void {
  let h: H = { m: s, k: 1 };
  const g: H = { m: t, k: 2 };
  const seen: Ref<string> = h.m.rows[1];
  clear((h.k > 0 ? h : g).m);
  console.log(seen);
}
function absent(s: Mut<S>): void {
  let h: H = { m: s, k: 1 };
  const none: H | null = null;
  const seen: Ref<string> = h.m.rows[1];
  clear((none ?? h).m);
  console.log(seen);
}
function matched(s: Mut<S>, t: Mut<S>): void {
  let h: H = { m: s, k: 1 };
  const g: H = { m: t, k: 2 };
  match (h.k > 0 ? h : g) {
    case { m } => {
      const seen: Ref<string> = h.m.rows[1];
      m.rows = [];
      console.log(seen);
    },
  };
}
function whole(s: Mut<S>, t: Mut<S>): void {
  let h: H = { m: s, k: 1 };
  const g: H = { m: t, k: 2 };
  match (h.k > 0 ? h : g) {
    case w => {
      const seen: Ref<string> = h.m.rows[1];
      clear((h.k > 0 ? h : g).m);
      console.log(seen, w.k);
    },
  };
}
function kept(s: Mut<S>, t: Mut<S>): void {
  let h: H = { m: s, k: 1 };
  const g: H = { m: t, k: 2 };
  const m = h.k > 0 ? (h.k > 1 ? g : h).m : g.m;
  const seen: Ref<string> = h.m.rows[1];
  m.rows = [];
  console.log(seen);
}
function looped(s: Mut<S>, t: Mut<S>): void {
  let h: H = { m: s, k: 1 };
  const g: H = { m: t, k: 2 };
  for (const row of (h.k > 0 ? h : g).m.rows) {
    h.m.rows = [];
    console.log(row);
  }
}
function each(s: Mut<S>, t: Mut<S>): void {
  let h: H = { m: s, k: 1 };
  const g: H = { m: t, k: 2 };
  (h.k > 0 ? h : g).m.rows.forEach((row) => {
    h.m.rows = [];
    console.log(row);
  });
}

function unpacked(s: Mut<S>, t: Mut<S>): void {
  let h: H = { m: s, k: 1 };
  const g: H = { m: t, k: 2 };
  let p: Mut<H> = h;
  const c = p.k > 0;
  const { m } = c ? p : g;
  const seen: Ref<string> = p.m.rows[1];
  m.rows = [];
  console.log(seen);
}

function main(): void {
  let s = new S();
  let t = new S();
  first(s, t);
  second(s, t);
  passed(s, t);
  absent(s);
  matched(s, t);
  whole(s, t);
  kept(s, t);
  looped(s, t);
  each(s, t);
  unpacked(s, t);
}
// case: mut_named_twice_in_a_pattern
// Both names an `@` gives reach the same `Mut`, so neither is read while the other may write.
// errors: 4
// error: cannot use 'w.m.rows[1]' while 'm' borrows 'w.m' mutably and is used later
// error: cannot use 'w.m.rows[1]' while 'm' borrows 'w.m' mutably and is used later
// error: cannot use 'a.rows[1]' while 'b' borrows 'a' mutably and is used later
// error: cannot use 'w.h.m.rows[1]' while 'm' borrows 'w.h.m' mutably and is used later
class S {
  rows: string[] = ["a".repeat(30), "c".repeat(30)];
}
type H = { m: Mut<S> };
type N = { h: H };

function whole(h: Mut<H>): void {
  match (h) {
    case w @ { m } => {
      const seen: Ref<string> = w.m.rows[1];
      m.rows = [];
      console.log(seen);
    },
  };
}
function tested(h: Mut<H>): void {
  if (h matches w @ { m }) {
    const seen: Ref<string> = w.m.rows[1];
    m.rows = [];
    console.log(seen);
  }
}
function part(h: Mut<H>): void {
  match (h) {
    case { m: a @ b } => {
      const seen: Ref<string> = a.rows[1];
      b.rows = [];
      console.log(seen);
    },
  };
}
function below(n: Mut<N>): void {
  match (n) {
    case w @ { h: { m } } => {
      const seen: Ref<string> = w.h.m.rows[1];
      m.rows = [];
      console.log(seen);
    },
  };
}

function main(): void {
  let s = new S();
  let h: H = { m: s };
  whole(h);
  tested(h);
  part(h);
  let t = new S();
  let n: N = { h: { m: t } };
  below(n);
}
// case: mut_through_a_choice_changes
class S {
  n: i64 = 1;
  rows: i64[] = [3, 4];
}
type H = { m: Mut<S>; k: i64 };

function add(m: Mut<S>): void {
  m.n += 5;
}

function main(): void {
  let s = new S();
  let t = new S();
  let h: H = { m: s, k: 1 };
  const g: H = { m: t, k: 2 };
  const m = (h.k > 0 ? h : g).m;
  h.k = 0;
  add(m);
  add((h.k > 0 ? h : g).m);
  const same = (h.k > 0 ? h : h).m;
  same.n += 1;
  console.log(h.m.n, g.m.n, h.k);
  const row = h.m.rows[0];
  for (const x of (h.k > 0 ? h : g).m.rows) console.log(x + row + h.m.n);
  match (h) {
    case w @ { m } => {
      m.n = 40;
      console.log(w.m.n, w.k);
    },
  };
  match (h.k > 0 ? h : g) {
    case { m, k } => {
      m.n += k;
      console.log(h.m.n);
    },
  };
  console.log(g.m.n);
}
// expect: 7 6 0
// expect: 13
// expect: 14
// expect: 40 0
// expect: 40
// expect: 8

// case: mut_in_a_choice_of_shared_holders_only_reads
// A choice that may give a holder lent to be read gives its `Mut` to be read, as each holder does.
// errors: 10
// error: cannot assign to 'm.rows' because 'm' is a shared reference ('Ref'), which only reads
// error: cannot assign to 'm.rows' because 'm' is a shared reference ('Ref'), which only reads
// error: cannot assign to 'm.rows' because 'm' is a shared reference ('Ref'), which only reads
// error: cannot assign to 'w.m.rows' because 'w' is a shared reference ('Ref'), which only reads
// error: cannot assign to 'm.rows' because 'm' is a shared reference ('Ref'), which only reads
// error: argument of type 'Ref<S>' is not assignable to parameter of type 'Mut<S>'
// error: cannot assign to 'q.m.rows' because 'q' is a shared reference ('Ref'), which only reads
// error: '(...).h' can't be copied out of a shared reference, since the 'Mut' it holds could then change
// error: '(...).h' can't be copied out of a shared reference, since the 'Mut' it holds could then change
// error: cannot assign to 'm.rows' because 'm' is a shared reference ('Ref'), which only reads
class S {
  rows: string[] = ["a".repeat(30), "c".repeat(30)];
}
type H = { m: Mut<S>; k: i64 };
type W = { h: H; other: H | null };

function clear(m: Mut<S>): void {
  m.rows = [];
}
function same(a: Ref<W>): Ref<W> {
  return a;
}
function read(a: Ref<W>, b: Ref<W>): void {
  const m = (a.h.k > 0 ? a.h : b.h).m;
  m.rows = [];
}
function fallback(a: Ref<W>, b: Ref<W>): void {
  const m = (a.other ?? b.h).m;
  m.rows = [];
}
function matched(a: Ref<W>, b: Ref<W>): void {
  match (a.h.k > 0 ? a.h : b.h) {
    case { m } => {
      m.rows = [];
    },
  };
}
function whole(a: Ref<W>, b: Ref<W>): void {
  match (a.h.k > 0 ? a.h : b.h) {
    case w => {
      w.m.rows = [];
    },
  };
}
function mixed(a: Ref<W>, own: Mut<S>): void {
  const m = (a.h.k > 0 ? a.h : { m: own, k: 1 }).m;
  m.rows = [];
}
function passed(a: Ref<W>, b: Ref<W>): void {
  clear((a.h.k > 0 ? (b.h.k > 0 ? a.h : b.h) : b.h).m);
}
function left(a: Ref<W>, b: Ref<W>): void {
  match (a.h.k > 0 ? a.h : b.h) {
    case { k, ...q } => {
      q.m.rows = [];
    },
  };
}
function copied(a: Ref<W>, b: Ref<W>): void {
  const h = (a.h.k > 0 ? a : b).h;
  h.m.rows = [];
}
function given(a: Ref<W>): void {
  const h = same(a).h;
  h.m.rows = [];
}
class Pair {
  one: H;
  two: H;
  constructor(one: H, two: H) {
    this.one = one;
    this.two = two;
  }
  clear(): void {
    const m = (this.one.k > 0 ? this.one : this.two).m;
    m.rows = [];
  }
}
function main(): void {}

// case: mut_in_a_choice_of_shared_holders_is_read
class S {
  rows: string[] = ["a".repeat(30), "c".repeat(30)];
}
type H = { m: Mut<S>; k: i64; name: string };
type W = { h: H };

function named(h: Ref<H>): string {
  return `${h.name}${h.m.rows.length}`;
}
function lens(a: Ref<W>, b: Ref<W>): string {
  const m = (a.h.k > 0 ? a.h : b.h).m;
  const n = match (a.h.k > 1 ? a.h : b.h) {
    case { m, name } => `${m.rows.length}${name}`
  };
  const all = match (a.h.k > 0 ? a.h : b.h) {
    case w => `${w.m.rows.length}${w.name}`
  };
  return `${m.rows.length} ${n} ${all} ${named((a.h.k > 0 ? a : b).h)}`;
}
function clear(a: Mut<W>, b: Mut<W>): void {
  match (a.h.k > 0 ? a.h : b.h) {
    case { m } => {
      m.rows = [];
    },
  };
}
class Pair {
  one: H;
  two: H;
  constructor(one: H, two: H) {
    this.one = one;
    this.two = two;
  }
  clear(this: Mut<this>): void {
    const m = (this.one.k > 1 ? this.one : this.two).m;
    m.rows = [];
  }
}
function main(): void {
  let s = new S();
  let t = new S();
  t.rows.push("d");
  {
    let a: W = { h: { m: s, k: 1, name: "s".repeat(3) } };
    let b: W = { h: { m: t, k: 1, name: "t".repeat(3) } };
    console.log(lens(a, b));
    clear(a, b);
  }
  console.log(s.rows.length, t.rows.length);
  let pair = new Pair(
    { m: s, k: 1, name: "s" },
    { m: t, k: 1, name: "t" },
  );
  pair.clear();
  console.log(s.rows.length, t.rows.length);
}
// expect: 2 3ttt 2sss sss2
// expect: 0 3
// expect: 0 0
