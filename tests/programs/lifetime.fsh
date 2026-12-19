// case: lifetime_ambiguous
class P {
  x = 0
}

function first(x: Ref<P>, y: Ref<P>): Ref<P> {
  return x
}

function main() {}
// error: this function returns a reference and takes several, so say which it points into
// spec: memory.lifetimes normative
// case: lifetime_caller
class P {
  x = 0
}

function first<A extends Lifetime>(x: Ref<P, A>, y: Ref<P>): Ref<P, A> {
  return x
}

function main() {
  let a: P = { x: 1 }
  let b: P = { x: 2 }
  const f = first(a, b)
  b.x = 5
  a.x = 3
  print(f.x)
}
// error: cannot change 'a.x' while 'f' borrows 'a' and is used later
// spec: memory.lifetimes normative
// case: lifetime_caller_ok
// A result borrows only what its lifetime ties it to, and only until its last use.
class P {
  x = 0
}

function first<A extends Lifetime>(x: Ref<P, A>, y: Ref<P>): Ref<P, A> {
  return x
}

function main() {
  let a: P = { x: 1 }
  let b: P = { x: 2 }
  const f = first(a, b)
  b.x = 5
  print(f.x)
  a.x = 3
  print(a.x, b.x)
}
// expect: 1
// expect: 3 5
// case: lifetime_copy_arg
type A = { kind: "a"; x: i64 }
type B = { kind: "b"; x: i64; y: i64 }

function idi(k: Ref<i64>): Ref<i64> {
  return k
}

// A field every member holds is lent where the member the union holds keeps it.
function shared(u: Ref<A | B>): Ref<i64> {
  return idi(u.x)
}

function main() {
  const us: (A | B)[] = [{ kind: "a", x: 1 }, { kind: "b", x: 2, y: 3 }]
  print(shared(us[0]), shared(us[1]))
}
// expect: 1 2
// case: lifetime_field_end
// A field is lent where it lives when the argument stores it as exactly the type borrowed,
// even when an object on the way there is stored wider.
function fx<T extends { o: { x: i64 } }>(p: Ref<T>): Ref<i64> {
  return p.o.x
}

function main() {
  const w = { o: { x: 3, q: 9 } }
  print(fx(w))
}
// expect: 3
// case: lifetime_holds_temporary
class P {
  x = 0
}

function bad(q: Ref<P>): Ref<P> {
  const r: Ref<P> = new P()
  return r
}

function main() {}
// error: 'r' would keep borrowing this temporary, which is gone once its statement ends
// case: lifetime_interface_param
class P {
  x = 0
}

interface V {
  pick(x: Ref<P>): Ref<P>
}

class C {
  pick<A extends Lifetime>(x: Ref<P, A>): Ref<P, A> {
    return x
  }
}

function h<T extends V>(v: Ref<T>): i64 {
  const p = new P()
  return v.pick(p).x
}

function main() {
  print(h(new C()))
}
// error: returns a reference tied to lifetime 'A' of a parameter
// case: lifetime_local
class P {
  x = 0
}

function bad(r: Ref<P>): Ref<P> {
  const p: P = { x: r.x }
  return p
}

function main() {}
// error: can't return a reference to 'p', which belongs to this function and is gone once it returns
// case: lifetime_more
// Two implicit parameters, references through a reference parameter's fields, inference
// through Ref<T, A>, and an interface method whose lifetime is written differently.
class P {
  x = 0
}

class H {
  p = new P()
}

class Inner {
  v = 0
}

class Mid {
  inner = new Inner()
  pick(): Ref<Inner> {
    return this.inner
  }
}

class Holder {
  mid = new Mid()
}

function second<A extends Lifetime>(p: Ref<{ x: i64 }>, q: Ref<{ x: i64 }, A>): Ref<{ x: i64 }, A> {
  return q
}

function field(h: Ref<H>): Ref<P> {
  const r: Ref<P> = h.p
  return r
}

function deep(h: Ref<Holder>): Ref<Inner> {
  const r = h.mid.pick()
  return r
}

function pick<A extends Lifetime, T>(c: boolean, a: Ref<T, A>, b: Ref<T, A>): Ref<T, A> {
  return c ? a : b
}

interface Same {
  same(o: Ref<P>): boolean
}

class Cmp {
  x = 1
  same<A extends Lifetime>(o: Ref<P, A>): boolean {
    return o.x === this.x
  }
}

function check(s: Ref<Same>, p: Ref<P>): boolean {
  return s.same(p)
}

function main() {
  let h = new H()
  h.p.x = 5
  let hold = new Holder()
  hold.mid.inner.v = 6
  const one = { x: 1 }
  const two = { x: 2 }
  print(second(one, two).x, field(h).x, deep(hold).v, pick(false, 3, 4), check(new Cmp(), h.p))
}
// expect: 2 5 6 4 false
// case: lifetime_nothing
class P {
  x = 0
}

function make(): Ref<P> {
  const p: P = { x: 1 }
  return p
}

function main() {}
// error: this function returns a reference but borrows nothing it could point into
// case: lifetime_owned_param
class P {
  x = 0
}

function bad(r: Ref<P>, q: P): Ref<P> {
  return q
}

function main() {}
// error: can't return a reference to 'q', which belongs to this function
// case: lifetime_param_field
function inner(p: Ref<{ o: { x: i64 } }>): Ref<{ x: i64 }> {
  return p.o
}

function main() {
  const w = { a: 1, o: { x: 3, q: 9 } }
  print(inner(w).x)
}
// error: can't return a reference to a temporary or a copy
// case: lifetime_param_field_exact
// A field read through a reference parameter or a type parameter is lent where it lives when
// the argument stores it as exactly the type borrowed.
class Inner {
  v = 4
}

class Mid {
  inner = new Inner()
  pick(): Ref<Inner> {
    return this.inner
  }
}

function fx(p: Ref<{ x: i64 }>): Ref<i64> {
  return p.x
}

function viaT<T extends { x: i64 }>(p: Ref<T>): Ref<i64> {
  return p.x
}

function deep(p: Ref<{ mid: Mid }>): Ref<Inner> {
  return p.mid.pick()
}

function main() {
  const w = { x: 1, y: 2 }
  const h = { mid: new Mid(), n: 3 }
  print(fx(w), viaT(w), deep(h).v)
}
// expect: 1 1 4
// case: lifetime_param_field_read
// A field read through an object-typed reference parameter lends a copy of the part wanted,
// since the argument may store it differently.
function look(p: Ref<{ o: { x: i64 } }>): i64 {
  const r: Ref<{ x: i64 }> = p.o
  return r.x
}

function main() {
  const w = { a: 1, o: { x: 3, q: 9 }, z: 4 }
  print(look(w))
}
// expect: 3
// case: lifetime_ref_receiver
class Inner {
  v = 0
}

class Mid {
  inner = new Inner()
  pick(): Ref<Inner> {
    return this.inner
  }
}

class Holder {
  mid = new Mid()
}

function main() {
  let h = new Holder()
  const rh: Ref<Holder> = h
  const r = rh.mid.pick()
  h.mid = new Mid()
  print(r.v)
}
// error: cannot change 'h.mid' while 'r' borrows 'h' and is used later
// case: lifetime_super
class Inner {
  v = 7
}

class Base {
  inner = new Inner()
  pick(): Ref<Inner> {
    return this.inner
  }
}

class Derived extends Base {
  swap(this: Mut<this>): i64 {
    const r = super.pick()
    this.inner = new Inner()
    return r.v
  }
}

function main() {
  let d = new Derived()
  print(d.swap())
}
// error: cannot change 'this.inner' while 'r' borrows 'this' and is used later
// case: lifetime_temporary
function bad(r: Ref<i64>): Ref<i64> {
  return 3
}

function main() {}
// error: can't return a reference to a temporary
// case: lifetime_temporary_call
class Inner {
  v = 42
}

class Holder {
  inner = new Inner()
  pick(): Ref<Inner> {
    return this.inner
  }
}

function bad(r: Ref<i64>): Ref<Inner> {
  return new Holder().pick()
}

function main() {}
// error: can't return a reference to a temporary or a copy
// case: lifetime_this
// A method or getter returning a reference borrows from its object, so a field can be read
// without a clone, through a class or an interface.
class Inner {
  v = 0
}

class Holder {
  inner = new Inner()
  n = 1
  get view(): Ref<Inner> {
    return this.inner
  }
  pick(): Ref<Inner> {
    return this.inner
  }
}

interface Viewer {
  pick(): Ref<Inner>
}

function through(v: Ref<Viewer>): i64 {
  return v.pick().v + 1
}

function main() {
  let h = new Holder()
  h.inner.v = 7
  const a = h.view
  const b = h.pick()
  print(a.v, b.v, through(h), h.view.v)
  h.n = 2
  print(h.n)
}
// expect: 7 7 8 7
// expect: 2
// case: lifetime_this_change
class Inner {
  v = 0
}

class Holder {
  inner = new Inner()
  pick(): Ref<Inner> {
    return this.inner
  }
}

function main() {
  let h = new Holder()
  const b = h.pick()
  h.inner = new Inner()
  print(b.v)
}
// error: cannot change 'h.inner' while 'b' borrows 'h' and is used later
// case: lifetime_undeclared
class P {
  x = 0
}

function first(x: Ref<P, A>): Ref<P, A> {
  return x
}

function main() {}
// error: cannot find lifetime 'A'; declare it as '<A extends Lifetime>'
// case: lifetime_union_receiver
class Inner {
  v = 0
}

class Mid {
  inner = new Inner()
  pick(): Ref<Inner> {
    return this.inner
  }
}

class A {
  mid = new Mid()
  a = 1
}

class B {
  mid = new Mid()
  b = 2
  c = 3
}

function main() {
  let u: A | B = new A()
  const r = u.mid.pick()
  u = new B()
  print(r.v)
}
// error: cannot change 'u' while 'r' borrows 'u.mid' and is used later
// case: lifetime_width
// A reference returned from a reference parameter to an object type points at what that
// parameter borrows, whatever wider object it is.
function same(p: Ref<{ x: i64 }>): Ref<{ x: i64 }> {
  return p
}

function main() {
  const wide = { x: 3, y: 4 }
  const narrow = { x: 5 }
  print(same(wide).x, same(narrow).x, wide.y)
}
// expect: 3 5 4
// case: lifetime_wrong_param
class P {
  x = 0
}

function first<A extends Lifetime>(x: Ref<P, A>, y: Ref<P>): Ref<P, A> {
  return y
}

function main() {}
// error: the returned reference points into 'y', but its lifetime ties it to 'x'
// case: lifetime_through_returned_ref
type Item = { n: i64 }
type Shelf = { items: Item[] }

class Store {
  shelf: Shelf = { items: [] }
  shelfOf(this: Mut<this>): Mut<Shelf> {
    return this.shelf
  }
  items(this: Mut<this>): Mut<Item[]> {
    return this.shelfOf().items
  }
  first(this: Mut<this>): Ref<Item> {
    return this.shelfOf().items[0]!
  }
}

function main() {
  let s = new Store()
  s.shelf.items.push({ n: 4 })
  s.shelf.items.push({ n: 6 })
  console.log(s.items().length, s.first().n)
}
// expect: 2 4
// case: lifetime_field_of_owned_result
type Pair = { left: { x: i64 }; right: i64 }

function made(): Pair {
  return { left: { x: 1 }, right: 2 }
}

function bad(p: Ref<Pair>): Ref<{ x: i64 }> {
  return made().left
}

function main() {}
// error: can't return a reference to a temporary or a copy
// case: lifetime_method_through_returned_ref
type Mark = { n: i64 }

class Marks {
  all: Mark[] = []
  at(i: usize): Ref<Mark> {
    return this.all[i]!
  }
}

class Board {
  marks: Marks = new Marks()
  marksOf(this: Mut<this>): Mut<Marks> {
    return this.marks
  }
  mark(this: Mut<this>, i: usize): Ref<Mark> {
    return this.marksOf().at(i)
  }
}

function main() {
  let b = new Board()
  b.marks.all.push({ n: 8 })
  console.log(b.mark(0).n)
}
// expect: 8
// case: lifetime_held_through_returned_ref
type Square = { n: i64 }

class Grid {
  cells: Square[] = []
  at(i: usize): Ref<Square> {
    return this.cells[i]!
  }
}

class Sheet {
  grid: Grid = new Grid()
  gridOf(this: Mut<this>): Mut<Grid> {
    return this.grid
  }
  sum(this: Mut<this>, i: usize): i64 {
    const a = this.gridOf().at(i)
    const total = a.n
    const b: Ref<Square> = this.gridOf().cells[i]!
    return total + b.n
  }
}

function main() {
  let s = new Sheet()
  s.grid.cells.push({ n: 5 })
  console.log(s.sum(0))
}
// expect: 10
// case: lifetime_held_through_returned_ref_conflict
type Slot = { n: i64 }

class Slots {
  all: Slot[] = []
  at(i: usize): Ref<Slot> {
    return this.all[i]!
  }
}

class Rack {
  slots: Slots = new Slots()
  slotsOf(this: Mut<this>): Mut<Slots> {
    return this.slots
  }
  both(this: Mut<this>): i64 {
    const a = this.slotsOf().at(0)
    const b = this.slotsOf().at(1)
    return a.n + b.n
  }
}

function main() {}
// error: cannot use 'this' while 'a' borrows 'this' mutably
// case: lifetime_change_through_returned_ref
type Bin = { items: i64[]; total: i64 }

class Depot {
  bin: Bin = { items: [], total: 0 }
  binOf(this: Mut<this>): Mut<Bin> {
    return this.bin
  }
  add(this: Mut<this>, n: i64): void {
    this.binOf().items.push(n)
    this.binOf().total += n
  }
}

function main() {
  let d = new Depot()
  d.add(3)
  d.add(4)
  d.binOf().total = d.bin.total * 2
  console.log(d.bin.items.length, d.bin.total)
}
// expect: 2 14
// case: lifetime_change_through_returned_shared_ref
type Crate = { items: i64[] }

class Yard {
  crate: Crate = { items: [] }
  crateOf(): Ref<Crate> {
    return this.crate
  }
  add(this: Mut<this>, n: i64): void {
    this.crateOf().items.push(n)
  }
}

function main() {}
// error: is a shared reference ('Ref'), which only reads

// case: lifetime_return_narrowed_union_parts
// A field of a narrowed recursive union, and the narrowed reference itself, are returned
// where they live.
type Tree = { kind: "leaf"; n: i64 } | { kind: "neg"; inner: Tree } | { kind: "pos"; inner: Tree };
function innerOf(t: Ref<Tree>): Ref<Tree> {
  if (t.kind === "neg") return t.inner;
  return t;
}
function show(t: Ref<Tree>): string {
  if (t.kind === "leaf") return `${t.n}`;
  if (t.kind === "neg") return `-(${show(innerOf(t))})`;
  return "+";
}
function main() {
  const t: Tree = { kind: "neg", inner: { kind: "neg", inner: { kind: "leaf", n: 7 } } };
  const once = innerOf(t);
  const twice = innerOf(once);
  console.log(show(t), show(once), show(twice));
  const p: Tree = { kind: "pos", inner: { kind: "leaf", n: 1 } };
  console.log(show(innerOf(p)));
}
// expect: -(-(7)) -(7) 7
// expect: +

// case: lifetime_return_field_of_self_holding_union
// A field typed as a union that holds the field's own object type is returned where it lives,
// with the object type declared before the union.
type Wrap = { kind: "wrap"; value: Item };
type Item = { kind: "num"; n: i64 } | Wrap;
function inner(w: Ref<Wrap>): Ref<Item> { return w.value; }
function main() {
  const w: Wrap = { kind: "wrap", value: { kind: "wrap", value: { kind: "num", n: 3 } } };
  const once = inner(w);
  if (once.kind === "wrap") {
    const twice = inner(once);
    if (twice.kind === "num") console.log(twice.n);
  }
}
// expect: 3

// case: lifetime_unwrapped_optional_field_in_object
// '!' on an optional field reads what it holds where it lives, so a reference to it may be returned.
type L = { v: i64 };
type H = { r: Ref<L> };
type O = { x?: L };
function f(o: Ref<O>): H { return { r: o.x! }; }
function main() {
  const o: O = { x: { v: 7 } };
  console.log(f(o).r.v);
}
// expect: 7

// case: lifetime_unwrapped_optional_element_in_object
// So may one to an element of an array of Options.
type L = { v: i64 };
type H = { r: Ref<L> };
function f(xs: Ref<(L | undefined)[]>, k: usize): H { return { r: xs[k]! }; }
function main() {
  const xs: (L | undefined)[] = [undefined, { v: 7 }];
  console.log(f(xs, 1).r.v);
}
// expect: 7

// case: lifetime_unwrapped_optional_field_returned
// Returned as a reference itself, or a field read through the copy.
type L = { v: i64 };
type M = { l: L };
type O = { x?: M };
function f(o: Ref<O>): Ref<L> { return o.x!.l; }
function main() {
  const o: O = { x: { l: { v: 7 } } };
  console.log(f(o).v);
}
// expect: 7

// case: lifetime_narrowed_recursive_optional_field
// A recursive optional field narrowed by a check is read as a copy too.
type T = { kind: "leaf"; v: i64 } | { kind: "opt"; x?: T };
type H = { r: Ref<T> };
function f(t: Ref<T>, d: Ref<T>): H {
  if (t.kind === "opt" && t.x !== undefined) return { r: t.x! };
  return { r: d };
}
function main() {
  const t: T = { kind: "opt", x: { kind: "leaf", v: 4 } };
  const d: T = { kind: "leaf", v: 0 };
  const h = f(t, d);
  if (h.r.kind === "leaf") console.log(h.r.v);
}
// error: can't return a reference to a temporary or a copy

// case: lifetime_unwrapped_places_still_lent
// A plain field or element is lent where it lives, and a copy unwrapped may be lent to a call.
type L = { v: i64 };
type H = { r: Ref<L> };
type P = { x: L };
function field(p: Ref<P>): H { return { r: p.x }; }
function elem(xs: Ref<L[]>, k: usize): H { return { r: xs[k]! }; }
function get(r: Ref<L>): i64 { return r.v; }
function read(o: Ref<{ x?: L }>): i64 { return get(o.x!) + get(o.x as L); }
function bump(m: Mut<L>): void { m.v += 1; }
function main() {
  const p: P = { x: { v: 1 } };
  const xs: L[] = [{ v: 2 }, { v: 3 }];
  console.log(field(p).r.v, elem(xs, 1).r.v, read({ x: { v: 5 } }));
  let o: { x?: L } = { x: { v: 6 } };
  if (o.x !== undefined) bump(o.x!);
  let zs: L[] = [{ v: 8 }];
  bump(zs[0]!);
  console.log(o.x!.v, zs[0]!.v);
}
// expect: 1 3 10
// expect: 7 9

// case: lifetime_cast_optional_field_in_object
// 'as' out of an Option reads in place as '!' does.
type L = { v: i64 };
type H = { r: Ref<L> };
type O = { x?: L };
function f(o: Ref<O>): H { return { r: o.x as L }; }
function main() {
  const o: O = { x: { v: 7 } };
  console.log(f(o).r.v);
}
// expect: 7

// case: lifetime_cast_optional_field_returned
// Returned as a reference itself, or a field read through the copy.
type L = { v: i64 };
type M = { l: L };
type O = { x?: M };
function f(o: Ref<O>): Ref<L> { return (o.x as M).l; }
function main() {
  const o: O = { x: { l: { v: 7 } } };
  console.log(f(o).v);
}
// expect: 7

// case: lifetime_unwrapped_kept_past_loop
// Each pass unwraps a different Option where it lives, so references to them may be kept.
type L = { v: i64 };
type O = { x?: L };
function main() {
  const os: O[] = [{ x: { v: 1 } }, { x: { v: 2 } }, { x: { v: 3 } }];
  let rs: Ref<L>[] = [];
  for (const o of os) rs.push(o.x!);
  for (const r of rs) console.log(r.v);
}
// expect: 1
// expect: 2
// expect: 3

// case: lifetime_unwrapped_element_kept_past_loop
type L = { v: i64 };
function main() {
  const xs: (L | undefined)[] = [{ v: 1 }, { v: 2 }, { v: 3 }];
  let rs: Ref<L>[] = [];
  for (let k: usize = 0; k < 3; k++) rs.push(xs[k]!);
  for (const r of rs) console.log(r.v);
}
// expect: 1
// expect: 2
// expect: 3

// case: lifetime_unwrapped_kept_in_loop_body
// A reference through '!' or 'as' kept while one pass lasts, or across the passes.
type L = { s: string };
type O = { x?: L };
function main() {
  const o: O = { x: { s: "a" + 1 } };
  const r: Ref<L> = o.x as L;
  const os: O[] = [{ x: { s: "b" + 2 } }, { x: { s: "c" + 3 } }];
  for (const p of os) {
    const q: Ref<L> = p.x!;
    console.log(r.s, q.s);
  }
}
// expect: a1 b2
// expect: a1 c3

// case: lifetime_unwrapped_kept_through_local
// Or kept through a variable of the pass.
type L = { v: i64 };
type O = { x?: L };
function main() {
  const os: O[] = [{ x: { v: 1 } }, { x: { v: 2 } }];
  let rs: Ref<L>[] = [];
  for (const o of os) {
    const r: Ref<L> = o.x as L;
    rs.push(r);
  }
  for (const r of rs) console.log(r.v);
}
// expect: 1
// expect: 2

// case: lifetime_narrowed_field_kept_past_loop
// A field a check narrowed is read where it lives, so it may be kept.
type L = { v: i64 };
type O = { x?: L };
function main() {
  const os: O[] = [{ x: { v: 1 } }, { x: { v: 2 } }, { x: { v: 3 } }];
  let rs: Ref<L>[] = [];
  for (const o of os) if (o.x !== undefined) rs.push(o.x);
  for (const r of rs) console.log(r.v);
}
// expect: 1
// expect: 2
// expect: 3

// case: lifetime_unwrapped_looped_over_per_pass
// A loop over what '!' reads in an enclosing loop's pass.
type Item = { params: usize[] };
function main() {
  const items: (Item | undefined)[] = [{ params: [1, 2] }, { params: [3] }];
  let t: usize = 0;
  for (const n of [0 as usize, 1 as usize]) {
    for (const p of items[n]!.params.values()) t += p;
  }
  console.log(t);
}
// expect: 6

// case: lifetime_unwrapped_kept_by_reassigned_holder
// A holder given a new value that keeps its earlier references keeps each pass's own Option.
type L = { s: string };
type O = { x?: L };
function main() {
  const os: O[] = [{ x: { s: "a" + 1 } }, { x: { s: "b" + 2 } }, { x: { s: "c" + 3 } }];
  let rs: Ref<L>[] = [];
  for (const o of os) rs = [...rs, o.x!];
  let ts: Ref<L>[] = [];
  for (const o of os) ts = [o.x as L, ...ts];
  let pair: [Ref<L>, Ref<L>] = [os[0].x!, os[0].x!];
  for (const o of os) pair = [o.x!, pair[0]];
  console.log(rs[0].s, rs[1].s, rs[2].s, ts[0].s, ts[2].s, pair[0].s, pair[1].s);
}
// expect: a1 b2 c3 c3 a1 c3 b2

// case: lifetime_unwrapped_kept_across_await
// A reference through '!' or 'as' kept across an await or a yield points where the Option lives.
type L = { s: string; v: i64 };
type O = { x?: L };
async function f(os: Ref<O[]>): Promise<void> {
  const r: Ref<L> = os[0].x!;
  const t: Ref<L> = os[1].x as L;
  await yieldNow();
  console.log(r.s, r.v, t.s);
}
function* gen(os: Ref<O[]>): Generator<i64> {
  const r: Ref<L> = os[1].x!;
  yield 0;
  yield r.v;
}
async function main() {
  const os: O[] = [{ x: { s: "a" + 1, v: 7 } }, { x: { s: "b" + 2, v: 8 } }];
  await f(os);
  for (const n of gen(os)) console.log(n);
}
// expect: a1 7 b2
// expect: 0
// expect: 8

// case: lifetime_unwrapped_empty_panics
// '!' on an empty Option panics before anything is lent.
type L = { v: i64 };
type O = { x?: L };
function f(o: Ref<O>): Ref<L> { return o.x!; }
function main() {
  const o: O = {};
  console.log(f(o).v);
}
// panic: called `Option::unwrap()` on a `None` value

// case: lifetime_unwrapped_place_stays_borrowed
// What '!' lends keeps the Option it reads borrowed.
type L = { v: i64 };
type O = { x?: L };
function main() {
  let o: O = { x: { v: 1 } };
  const r: Ref<L> = o.x!;
  o.x = undefined;
  console.log(r.v);
}
// error: cannot change 'o.x' while 'r' borrows 'o.x'

// case: lifetime_union_shared_field_kept
// A field every member of a union holds is read where the member the union holds keeps it, so a
// reference to it may be kept past a loop's pass or an await.
type L = { s: string };
type U = { k: "a"; l: L } | { k: "b"; w: i64; l: L };
function first(u: Ref<U>): Ref<L> { return u.l; }
async function later(u: Ref<U>): Promise<void> {
  const r: Ref<L> = u.l;
  await yieldNow();
  console.log(r.s);
}
async function main() {
  const us: U[] = [{ k: "a", l: { s: "x" + 1 } }, { k: "b", w: 5, l: { s: "y" + 2 } }, { k: "a", l: { s: "z" + 3 } }];
  let rs: Ref<L>[] = [];
  for (const u of us) rs.push(u.l);
  for (let i: usize = 0; i < 3; i++) {
    const r: Ref<L> = us[i].l;
    rs.push(r);
  }
  console.log(rs[0].s, rs[1].s, rs[2].s, rs[3].s, rs[4].s, rs[5].s, first(us[1]).s);
  await later(us[1]);
}
// expect: x1 y2 z3 x1 y2 z3 y2
// expect: y2

// case: lifetime_recursive_unwrapped_kept
// A recursive Option's member is read in its block, through '!' or 'as'.
type L = { v: i64; next?: L };
function main() {
  const l: L = { v: 1, next: { v: 2, next: { v: 3 } } };
  let rs: Ref<L>[] = [];
  rs.push(l.next!);
  rs.push(l.next!.next!);
  rs.push(l.next as L);
  console.log(rs[0].v, rs[1].v, rs[2].v);
}
// expect: 2 3 2

// case: lifetime_union_option_copy_kept_past_loop
// An Option of a union unwraps into a copy laid out as the narrower union, which each pass makes
// again in one place, so a reference to it can't be kept past the pass.
type T = { k: "a"; v: i64 } | { k: "b"; v: i64; w: i64 };
type O = { x?: T };
function main() {
  const os: O[] = [{ x: { k: "a", v: 1 } }, { x: { k: "b", v: 2, w: 0 } }];
  let rs: Ref<T>[] = [];
  for (const o of os) rs.push(o.x!);
  for (const r of rs) console.log(r.v);
}
// error: 'rs' would keep a reference to the copy this reads out of an Option or a union

// case: lifetime_union_option_copy_kept_in_pass
// Used within the pass that made it, it may be kept.
type T = { k: "a"; v: i64 } | { k: "b"; v: i64; w: i64 };
type O = { x?: T };
function show(t: Ref<T>): void { console.log(t.v); }
function main() {
  const os: O[] = [{ x: { k: "a", v: 1 } }, { x: { k: "b", v: 2, w: 0 } }];
  for (const o of os) {
    const r: Ref<T> = o.x!;
    show(r);
  }
}
// expect: 1
// expect: 2

// case: lifetime_union_option_copy_across_await
// A suspended frame doesn't keep the copy.
type T = { k: "a"; v: i64 } | { k: "b"; v: i64; w: i64 };
type O = { x?: T };
async function f(o: Ref<O>): Promise<void> {
  const r: Ref<T> = o.x!;
  await yieldNow();
  console.log(r.v);
}
async function main() {
  const o: O = { x: { k: "a", v: 7 } };
  await f(o);
}
// error: is used after the 'await' below, which doesn't keep the copy

// case: lifetime_union_option_copy_across_yield
type T = { k: "a"; v: i64 } | { k: "b"; v: i64; w: i64 };
type O = { x?: T };
function* gen(o: Ref<O>): Generator<i64> {
  const r: Ref<T> = o.x!;
  yield 0;
  yield r.v;
}
function main() {
  const o: O = { x: { k: "a", v: 7 } };
  for (const n of gen(o)) console.log(n);
}
// error: is used after the 'yield' below, which doesn't keep the copy

// case: lifetime_converted_copy_kept_past_loop
// A place stored as a narrower type than the one borrowed is lent as a converted copy, which each
// pass makes again in one place, so a reference to it can't be kept past the pass.
type A = { kind: "a"; g: string; next: T };
type B = { kind: "b"; g: string; next: T };
type T = A | B | undefined;
type Box = { b: A | B };
function main() {
  const xs: Box[] = [
    { b: { kind: "a", g: "1", next: undefined } },
    { b: { kind: "b", g: "2", next: undefined } },
  ];
  let refs: Ref<T>[] = [];
  for (const x of xs) refs.push(x.b);
  for (const r of refs) console.log(r === undefined ? "none" : r.g);
}
// error: 'refs' would keep a reference to the copy this converts to the type borrowed

// case: lifetime_converted_number_kept_past_loop
type P = { n: i64 };
function main() {
  const xs: P[] = [{ n: 1 }, { n: 2 }];
  let refs: Ref<i64 | undefined>[] = [];
  for (const x of xs) refs.push(x.n);
  for (const r of refs) console.log(r === undefined ? 0 : r);
}
// error: 'refs' would keep a reference to the copy this converts to the type borrowed

// case: lifetime_converted_object_kept_past_loop
// An object lent as one with fewer fields is a copy of those.
type Wide = { a: string; b: string };
type Narrow = { a: string };
function main() {
  const xs: Wide[] = [{ a: "1", b: "x" }, { a: "2", b: "y" }];
  let refs: Ref<Narrow>[] = [];
  for (const x of xs) refs.push(x);
  for (const r of refs) console.log(r.a);
}
// error: 'refs' would keep a reference to the copy this converts to the type borrowed

// case: lifetime_converted_copy_across_yield
type P = { n: i64 };
function* g(p: Ref<P>): Generator<i64> {
  const r: Ref<i64 | undefined> = p.n;
  yield 0;
  yield r === undefined ? 0 : r;
}
function main() {
  const p: P = { n: 1 };
  for (const n of g(p)) console.log(n);
}
// error: a reference to the copy this converts to the type borrowed is used after the 'yield' below

// case: lifetime_converted_copy_used_in_pass
// Used within the pass that made it, it may be kept, and one made in a block outlives the block.
type A = { kind: "a"; g: string; next: T };
type B = { kind: "b"; g: string; next: T };
type T = A | B | undefined;
type Box = { b: A | B };
function show(r: Ref<T>): string {
  return r === undefined ? "none" : r.kind + r.g;
}
function* shown(xs: Ref<Box[]>): Generator<string> {
  for (const x of xs) {
    const r: Ref<T> = x.b;
    const text = show(r);
    yield text;
  }
}
function main() {
  const xs: Box[] = [
    { b: { kind: "a", g: "1", next: undefined } },
    { b: { kind: "b", g: "2", next: undefined } },
  ];
  for (const x of xs) {
    const r: Ref<T> = x.b;
    console.log(show(r));
  }
  for (const s of shown(xs)) console.log(s);
  let refs: Ref<T>[] = [];
  if (xs.length > 1) {
    refs.push(xs[0]!.b);
    refs.push(xs[1]!.b);
  }
  for (const r of refs) console.log(show(r));
}
// expect: a1
// expect: b2
// expect: a1
// expect: b2
// expect: a1
// expect: b2
