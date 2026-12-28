// case: generic_alias_arguments
type Pair<T> = { first: T; second: T }

function main() {
  const p: Pair = { first: 1, second: 2 }
}
// error: type 'Pair' expects 1 type argument, but got 0
// case: generic_bound
interface Shape {
  area(): i64
}

function total<S extends Shape>(s: S): i64 {
  return s.area()
}

function main() {
  print(total({ x: 1 }))
}
// error: type '{ x: i64 }' does not satisfy the constraint 'Shape': method 'area' is missing in type '{ x: i64 }' but required in type 'Shape'
// case: generic_bound_calls
// A call made inside an instance with one of its type parameters is typed as the definition
// typed it, and values of a type parameter go wherever the concrete type is declared.
interface H {
  a: i64 | boolean
}
class F {
  a = false
}
class G {
  get a(): boolean {
    return true
  }
}
function same<T extends H>(t: T): T {
  return t
}
function inferred<T>(t: T) {
  return t
}
function k<T extends H>(t: T): i64 {
  const r = same(t.clone()).a
  const s = inferred(t).a
  if (typeof r === "boolean") return r ? 1 : 0
  return typeof s === "number" ? r + s : r
}
function e<U extends { a: i64 | boolean }>(u: U): i64 {
  return 1
}
function pass<T extends H>(t: T): i64 {
  return e(same(t))
}
enum Color {
  Red,
  Green,
}
class Box<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  get(): T {
    return this.v.clone()
  }
  with(h: H): i64 {
    const r = h.a
    return typeof r === "number" ? r : 0
  }
}
function keep<T>(t: T): Box<T> {
  return new Box(t)
}
function set<T>(t: T, u: T): T {
  let o = { v: t }
  o.v = u
  return o.v
}
function f<T>(t: T): i64 {
  const b = new Box(t)
  return b.with({ a: true })
}
function main() {
  print(k({ a: 5 }), k(new F()), k(new G()), pass(new F()), pass(new G()))
  print(keep(Color.Green).get() === Color.Green, f(1))
  const u: i64 | boolean = 3
  const w: i64 | boolean = true
  print(set(u, w))
}
// expect: 10 0 1 1 1
// expect: true 0
// expect: true
// case: generic_bound_places
// Writes, receivers and method calls through a type parameter reach the concrete value as
// it is stored, while reading through the bound's types.
class Counter {
  n: i64 = 0
  get twice(): i64 {
    return this.n * 2
  }
  bump(this: Mut<this>): i64 {
    this.n = this.n + 1
    return this.n
  }
}

type Holder = { p: { c: Counter } }

interface Source {
  read(): i64 | boolean
  next(): Shape
}

interface Shape {
  sides: i64
}

class Square {
  sides = 4
  extra = 9
}

class Gate {
  read(): boolean {
    return true
  }
  next(): Square {
    return new Square()
  }
}

class Dial {
  read(): i64 {
    return 7
  }
  next(): Square {
    return new Square()
  }
}

function touch(h: Holder): i64 {
  let x = h
  x.p.c.n = 5
  const a = x.p.c.bump()
  return a * 100 + x.p.c.twice
}

function poll(s: Source): i64 {
  const r = s.read()
  const shape = s.next()
  if (typeof r === "number") return r + shape.sides
  return r ? shape.sides : 0
}

function main() {
  const wide = { p: { a: 1, c: new Counter(), z: 2 } }
  print(touch(wide))
  print(poll(new Gate()), poll(new Dial()))
}
// expect: 612
// expect: 4 11
// case: generic_bound_sites
// A call's view of the type parameters it passed belongs to the instance making it, and an
// inferred return holding a generic class is seen through the caller's parameters.
interface H {
  a: i64
}

class C {
  a: i64 = 7
}

class Box<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
}

function id<T>(t: T): T {
  return t
}

function f<T extends H>(t: T): i64 {
  const r: T = id(t)
  return r.a
}

function mk<T>(t: T) {
  return new Box(t)
}

function k<U extends H>(u: U): i64 {
  return mk(u).v.a
}

function main() {
  print(f(new C()), k(new C()), k({ a: 3 }))
}

// Declared after main, so the definition check of the call inside f comes after its instance.
function later<U extends H>(u: U): i64 {
  return f(u)
}
// expect: 7 7 3
// case: generic_bound_union_write
// A write through a type parameter whose concrete type is a union reaches the field each member holds.
type A = { kind: 1; a: i64 }
type B = { kind: 2; a: i64; b: i64 }

function put<T extends { a: i64 }>(t: T): i64 {
  let x = t
  x.a = 9
  return x.a
}

function main() {
  const x: A | B = { kind: 2, a: 5, b: 1 }
  const y: A | B = { kind: 1, a: 6 }
  print(put(x), put(y))
}
// expect: 9 9
// case: generic_bound_view
// A generic body is checked against its bounds, and every instance reads through them the
// same way, whatever concrete type it holds.
interface H {
  a: i64 | boolean
}

class Num {
  a: i64 = 3
}

class Flag {
  a = true
}

class Lazy {
  get a(): boolean {
    return false
  }
}

function copied(h: H): i64 {
  const x = h
  const r = x.a
  if (typeof r === "number") return r * 10
  return r ? 1 : 0
}

function bounded<T extends { a: i64 | boolean }>(t: T): i64 {
  const r = t.a
  return typeof r === "number" ? r : -1
}

function passed(h: H): i64 {
  return copied(h.clone()) + bounded2(h)
}

function bounded2<T extends H>(t: T): i64 {
  const r = t.a
  return typeof r === "boolean" ? 100 : 200
}

function wider<T extends { p: { a: i64 } }>(t: T, c: boolean): i64 {
  const q = c ? t.p : { a: 1 }
  return q.a
}

class Box<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  get(): T {
    return this.v.clone()
  }
}

function boxed<T extends { a: i64 | boolean }>(t: T): i64 {
  const b = new Box(t)
  const r = b.get().a
  return typeof r === "number" ? r : -1
}

function main() {
  print(copied(new Num()), copied(new Flag()), copied(new Lazy()), copied({ a: 4 }))
  print(bounded({ a: 9 }), bounded({ a: true }), bounded(new Num()))
  print(passed(new Num()), passed(new Lazy()))
  print(wider({ p: { a: 5, b: 6 } }, true), wider({ p: { a: 5, b: 6 } }, false))
  print(boxed({ a: 8 }), boxed({ a: false }), boxed(new Flag()))
}
// expect: 30 1 0 40
// expect: 9 -1 3
// expect: 230 100
// expect: 5 1
// expect: 8 -1 -1
// case: generic_class_arguments
class Box<T> {
  constructor(public value: T) {}
}

function main() {
  const b: Box<i64, boolean> = new Box(1)
}
// error: type 'Box' expects 1 type argument, but got 2
// case: generic_class_bound
interface Measured {
  size(): i64
}

class Sized<T extends Measured> {
  constructor(public item: T) {}
}

function main() {
  new Sized(1)
}
// error: type 'i64' does not satisfy the constraint 'Measured': method 'size' is missing in type 'i64' but required in type 'Measured'
// case: generic_class_bound_view
// A bounded generic class's members read its type parameters through their bounds, in every
// instance of the class.
interface H {
  a: i64 | boolean
}
class F {
  a = false
}
class Holder<T extends H> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  num(): i64 {
    const r = this.v.a
    if (typeof r === "number") return r
    return r ? 1 : 0
  }
  again(): Holder<T> {
    return new Holder(this.v.clone())
  }
  view(): T {
    return this.v.clone()
  }
  get val(): T {
    return this.v.clone()
  }
  called(): i64 {
    const r = this.view().a
    if (typeof r === "number") return r
    const s = this.val.a
    return s === r ? 10 : 20
  }
}
class Obj<T extends { a: i64 | boolean }> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  num(): i64 {
    const r = this.v.a
    return typeof r === "number" ? r : -1
  }
}
function main() {
  print(new Holder(new F()).num(), new Holder({ a: 6 }).again().num(), new Obj({ a: false }).num(), new Obj({ a: 2 }).num())
  print(new Holder(new F()).called(), new Holder({ a: 3 }).called(), new Holder({ a: true }).called())
}
// expect: 0 6 -1 2
// expect: 10 3 10
// case: generic_class_deeper
interface I {
  wrap(): I
}

class Box<T> {
  constructor(public t: T) {}

  wrap(): Box<Box<T>> {
    return new Box(this)
  }
}

function use(i: I): i64 {
  return 1
}

function main() {
  print(use(new Box(1)))
}
// error: never ends
// case: generic_class_many_users
// Many generic classes naming one generic class in their members' parameters share its
// definition's placeholders, so they don't count as instances that never end.
class Box<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
}

class C0<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 0
  }
}

class C1<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 1
  }
}

class C2<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 2
  }
}

class C3<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 3
  }
}

class C4<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 4
  }
}

class C5<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 5
  }
}

class C6<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 6
  }
}

class C7<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 7
  }
}

class C8<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 8
  }
}

class C9<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 9
  }
}

class C10<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 10
  }
}

class C11<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 11
  }
}

class C12<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 12
  }
}

class C13<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 13
  }
}

class C14<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 14
  }
}

class C15<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 15
  }
}

class C16<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 16
  }
}

class C17<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 17
  }
}

class C18<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 18
  }
}

class C19<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 19
  }
}

class C20<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 20
  }
}

class C21<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 21
  }
}

class C22<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 22
  }
}

class C23<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 23
  }
}

class C24<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 24
  }
}

class C25<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 25
  }
}

class C26<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 26
  }
}

class C27<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 27
  }
}

class C28<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 28
  }
}

class C29<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 29
  }
}

class C30<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 30
  }
}

class C31<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 31
  }
}

class C32<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 32
  }
}

class C33<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 33
  }
}

class C34<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 34
  }
}

class C35<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 35
  }
}

class C36<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 36
  }
}

class C37<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 37
  }
}

class C38<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 38
  }
}

class C39<T> {
  v: T
  constructor(v: T) {
    this.v = v
  }
  m(b: Box<T>): i64 {
    return 39
  }
}

function main() {
  print(new C0(1).m(new Box(2)), new C39(true).m(new Box(false)))
}
// expect: 0 39
// case: generic_class_param_view
// A generic class member's parameter typed with the class's type parameter reads through its
// bound in every instance, as at the definition, whatever object type the class holds.
interface H {
  a: i64 | boolean
}

class Holder<T extends H> {
  v: T
  n: i64
  constructor(v: T) {
    const r = v.a
    this.n = typeof r === "number" ? r : -1
    this.v = v
  }
  mk(t: T): i64 {
    const r = t.a
    return typeof r === "number" ? r : -1
  }
  wrapped(o: { w: T }): i64 {
    const r = o.w.a
    return typeof r === "number" ? r : -2
  }
}

function g<U extends H>(u: U): i64 {
  return new Holder(u.clone()).mk(u)
}

function main() {
  const h = new Holder({ a: true })
  print(h.n, h.mk({ a: false }), h.wrapped({ w: { a: false } }), g({ a: true }))
  const k = new Holder({ a: 4 })
  print(k.n, k.mk({ a: 6 }), k.wrapped({ w: { a: 8 } }), g({ a: 9 }))
}
// expect: -1 -1 -2 -1
// expect: 4 6 8 9
// case: generic_class_recursive
class Node<T> {
  constructor(public value: T, public next: Node<T>) {}
}

function main() {
  console.log("no instance of it can be built")
}
// expect: no instance of it can be built
// case: generic_class_unending
class Grow<T> {
  constructor(public value: T) {}

  next(): Grow<{ inner: T }> {
    return new Grow({ inner: this.value.clone() })
  }
}

function main() {
  print(new Grow(1).value)
}
// error: never ends
// case: generic_classes
interface Measured {
  size(): i64
}

class Point {
  constructor(public x: i64, public y: i64) {}

  size(): i64 {
    return this.x + this.y
  }
}

class Box<T> {
  count = 1

  constructor(public value: T) {}

  get(): T {
    return this.value.clone()
  }

  set(this: Mut<this>, value: T) {
    this.value = value
    this.count++
  }
}

class Sized<T extends Measured> {
  constructor(public item: T) {}

  total(): i64 {
    return this.item.size() * 10
  }
}

type Labelled<T> = { label: i64; box: Box<T> }

function unbox<T>(b: Box<T>): T {
  return b.get()
}

function main() {
  let a = new Box(5)
  a.set(6)
  const b = new Box<Point>(new Point(1, 2))
  print(a.get(), a.count, b.get().y, b.value.size())
  print(unbox(a), unbox(new Box(true)))
  const l: Labelled<i64> = { label: 1, box: new Box(9) }
  print(l.label, l.box.get())
  print(new Sized(new Point(3, 4)).total())
  const nested = new Box(new Box(7))
  print(nested.get().get())
}
// expect: 6 2 2 3
// expect: 6 true
// expect: 1 9
// expect: 70
// expect: 7
// case: generic_conflict
function same<T>(a: T, b: T): T {
  return a
}

function main() {
  same(1, true)
}
// error: the type argument for 'T' can't be both 'i64' and 'boolean'
// case: generic_default
function id<T = i64>(x: T): T {
  return x
}

function empty<T = string>(): T[] {
  return []
}

function pair<A, B = A[]>(a: A, b: B): B {
  return b
}

function main() {
  print(id(3), id<boolean>(true))
  let e = empty()
  e.push("x")
  print(e.length, e[0])
  print(pair<i64>(1, [2, 3]).length)
}
// expect: 3 true
// expect: 1 x
// expect: 2
// case: generic_default_class
class Stack<T = i64> {
  items: T[] = []
  push(this: Mut<this>, x: T) {
    this.items.push(x)
  }
}

class Keyed<K, V = K> {
  key: K
  value: V
  constructor(key: K, value: V) {
    this.key = key
    this.value = value
  }
}

function size(s: Stack): i64 {
  return s.items.length as i64
}

function main() {
  let s = new Stack()
  s.push(4)
  s.push(5)
  let t: Stack<string> = new Stack<string>()
  t.push("a")
  const k: Keyed<string> = new Keyed<string>("a", "b")
  print(size(s), s.items[1], t.items[0], k.value)
}
// expect: 2 5 a b
// case: generic_default_interface_alias
interface Named<T = string> {
  name: T
}

type Pair<A, B = A> = { first: A; second: B }

function main() {
  const n: Named = { name: "fish" }
  const m: Named<i64> = { name: 7 }
  const p: Pair<i64> = { first: 1, second: 2 }
  const q: Pair<i64, boolean> = { first: 1, second: true }
  print(n.name, m.name, p.second, q.second)
}
// expect: fish 7 2 true
// case: generic_default_order
function f<T = i64, U>(x: U): U {
  return x
}

function main() {}
// error: required type parameter 'U' can't follow one with a default
// case: generic_default_too_few
function f<A, B = A>(a: A, b: B): A {
  return a
}

function main() {
  f<i64, i64, i64>(1, 2)
}
// error: expected 1-2 type arguments, but got 3
// case: generic_explicit_mismatch
function id<T>(x: T): T {
  return x
}

function main() {
  id<boolean>(1)
}
// error: argument of type 'i64' is not assignable to parameter of type 'boolean'
// case: generic_function
// A generic function nothing calls is still checked, and compiles to nothing.
function id<T, U>(x: i64): i64 {
  return x
}

function main() {
  print(id(1))
}
// error: can't infer a type for 'T'; pass the type arguments explicitly
// case: generic_generator_param
// expect: 2 7
// A generic function taking a Generator<T> infers T from what the generator yields.
class P { n: i64; constructor(n: i64) { this.n = n; } }
function collect<T>(g: Generator<T>): T[] {
  let out: T[] = [];
  for (const x of g) out.push(x);
  return out;
}
function* gen(): Generator<P> { yield new P(1); yield new P(7); }
function main() {
  const ps = collect(gen());
  console.log(ps.length, ps[1].n);
}
// case: generic_interface_argument
interface Shape {
  area(): i64
}

function id<T>(x: T): T {
  return x
}

function main() {
  id<Shape>(1)
}
// error: an interface can't be a type argument, since it describes values without being one
// case: generic_member
interface Named {
  name: i64
}

function size<T extends Named>(x: T): i64 {
  return x.size
}

function main() {}
// error: property 'size' does not exist on type 'T'
// case: generic_not_generic
class Point {}

function main() {
  const p: Point<i64> = new Point()
}
// error: type 'Point' is not generic
// case: generic_operator
function add<T>(a: T, b: T): T {
  return a + b
}

function main() {}
// error: operator '+' cannot be applied to types 'T' and 'T'
// case: generic_phantom
interface Getter {
  get(): i64
}

class Tag<T> {
  n: i64 = 7

  get(): i64 {
    return this.n
  }
}

function h<U extends Getter>(u: U): i64 {
  return u.get()
}

function f<T>(x: T): i64 {
  return h(new Tag<T>())
}

function main() {
  print(f(true))
}
// expect: 7
// case: generic_print
// expect: 1
// expect: { x: [ 'a' ] }
function show<T>(x: T) {
  print(x)
}

function main() {
  show(1);
  show({ x: ["a"] });
}
// case: generic_string_clone
class Box<T> {
  v: T;
  constructor(v: T) {
    this.v = v;
  }
  get(): T {
    return this.v.clone();
  }
}

function main() {
  const b = new Box<string>("g" + 1);
  console.log(b.get(), b.v);
}
// expect: g1 g1
// case: generic_type
function main() {
  let x: Array<i64> = 1
}
// error: type 'i64' is not assignable to type 'i64[]'
// case: generic_type_argument_count
function id<T>(x: T): T {
  return x
}

function main() {
  id<i64, boolean>(1)
}
// error: expected 1 type argument, but got 2
// case: generic_unending
function grow<T>(x: T, n: i64): i64 {
  if (n === 0) return 0
  return grow({ inner: x }, n - 1)
}

function main() {
  print(grow(1, 3))
}
// error: instantiating 'grow' never ends: each instance needs another with larger type arguments
// case: generic_unending_chain
// error: instantiating 'nest' never ends: each instance needs another with larger type arguments
// error: note: the instance of 'nest' with T = 
// error: , where the one before had 
// error: instances between this one and the one above left out
// The error lists the instances that led to it, each type argument shown beside the one it grew from.
function nest<T>(x: T, n: i64): i64 {
  if (n === 0) return 0
  return nest([x], n - 1)
}

function main() {
  print(nest(1, 3))
}
// case: generic_wrap_unending
interface I {
  n(): i64
}

class Wrap<T> {
  constructor(public t: T) {}

  n(): i64 {
    return 1
  }
}

function f(x: I, depth: i64): i64 {
  if (depth === 0) return x.n()
  return f(new Wrap(x), depth - 1)
}

function main() {
  print(f(new Wrap(1), 3))
}
// error: never ends
// case: generic_methods
// expect: n20 40 true
// expect: 20 a
// expect: v 3
// expect: 4 27 abb
class Box<T> {
  value: T;
  constructor(value: T) { this.value = value; }
  map<U>(f: (x: T) => U): Box<U> { return new Box(f(this.value.clone())); }
  pair<U>(other: U): [T, U] { return [this.value.clone(), other]; }
}
class Util {
  static of<V>(v: V): Box<V> { return new Box(v); }
  first<T>(xs: Ref<T[]>): T { return xs[0].clone(); }
  twice<T>(x: T, f: (y: T) => T): T { return f(f(x)); }
}
function main() {
  const b = new Box(20);
  const s = b.map((x) => "n" + x);
  console.log(s.value, b.map((x) => x * 2).value, b.map<boolean>((x) => x > 5).value);
  const p = b.pair("a");
  console.log(p[0], p[1]);
  console.log(Util.of("v").value, Util.of<i64>(3).value);
  const u = new Util();
  console.log(u.first([4, 5]), u.twice(3, (y) => y * 3), u.twice("a", (y) => y + "b"));
}
// case: generic_methods_bounds_and_folds
// expect: i3 16 123 3
// expect: 2 2
interface Named { name(): string }
class Item {
  n: string;
  constructor(n: string) { this.n = n; }
  name(): string { return this.n; }
}
class Store<T> {
  items: T[];
  constructor(items: T[]) { this.items = items; }
  pick<K extends Named>(k: K): string { return k.name() + this.items.length; }
  fold<A>(start: A, f: (acc: A, x: Ref<T>) => A): A {
    let acc = start;
    for (const x of this.items) acc = f(acc, x);
    return acc;
  }
}
function total<T>(s: Ref<Store<T>>): i64 {
  return s.fold(0, (acc, _x) => acc + 1);
}
function main() {
  const s = new Store([1, 2, 3]);
  console.log(s.pick(new Item("i")), s.fold(10, (a, x) => a + x), s.fold("", (a, x) => a + x), total(s));
  const w = new Store(["a", "b"]);
  console.log(w.fold<i64>(0, (a, x) => a + (x.length as i64)), total(w));
}
// case: generic_callbacks_typed_from_arguments
// expect: n2 1
function apply<T, U>(x: T, f: (y: T) => U): U { return f(x); }
function main() {
  console.log(apply(2, (y) => "n" + y), apply("a", (y) => y.length));
}
// case: generic_method_type_argument_count
// error: expected 1 type argument, but got 2
class Box<T> {
  value: T;
  constructor(value: T) { this.value = value; }
  map<U>(f: (x: T) => U): U { return f(this.value.clone()); }
}
function main() {
  console.log(new Box(1).map<i64, string>((x) => x));
}
// case: generic_arrows_and_nested_functions
// expect: 1 s 2 a+b 5
// expect: one 1
// expect: 5
const swap = <A, B>(p: [A, B]): [B, A] => [p[1], p[0]];
function main() {
  const id = <T>(x: T): T => x;
  function pairUp<T>(a: T, b: T): T[] {
    return [a, b];
  }
  const twice = <T,>(x: T, f: (y: T) => T): T => f(f(x));
  console.log(id(1), id("s"), pairUp(1, 2).length, pairUp("a", "b").join("+"), twice(3, (y) => y + 1));
  const s = swap([1, "one"]);
  console.log(s[0], s[1]);
  const inner = () => id(5);
  console.log(inner());
}
// case: generic_arrow_capture
// expect: 3
function main() {
  const k = 3;
  const addK = <T>(x: T): i64 => k;
  console.log(addK(1));
}
// case: generic_arrow_value
// expect: 1 a
function main() {
  const id = <T>(x: T): T => x;
  const f = id;
  console.log(f(1), f("a"));
}
// case: generic_arrow_passed
// expect: 1
function apply(f: (x: i64) => i64): i64 { return f(1); }
function main() {
  console.log(apply(<T>(x: T): T => x));
}
// case: generic_arrow_this
// error: 'get' is generic, so it is made anew for each call and can't use 'this'; pass what it needs as a parameter
class C {
  n: i64 = 1;
  m(): i64 {
    const get = <T>(x: T): i64 => this.n;
    return get(1);
  }
}
function main() {
  console.log(new C().m());
}
// case: generic_callback_parameter_uninferred
// error: can't infer a type for 'T'; pass the type arguments explicitly
function on<T>(h: (e: T) => void): i64 { return 1; }
function main() {
  console.log(on((e) => console.log("hi")));
}
// case: generic_arrow_calls_local_arrow
// expect: local
function id<T>(x: T): T { return x.clone(); }
function pick<T>(x: T): string { return "top"; }
function main() {
  const pick = <T>(x: T): string => "local";
  const twice = <T>(x: T): string => pick(x);
  console.log(twice(true));
}
// case: generic_arrow_refuses_local_const
// error: 'f' is generic, so it is made apart from the function around it and can't use 'K' from there; pass it as a parameter, or declare it at the top level
const K: i64 = 10;
function main() {
  const f = <T>(x: T): i64 => K;
  const K = 5;
  console.log(f(1));
}
// case: generic_arrow_refuses_outer_type
// error: 'keep' is generic, so it is made apart from the function around it and can't use its types; declare it at the top level
function outer<U>(u: U): U {
  const keep = <T>(x: T, y: U): U => y;
  return keep(1, u);
}
function main() { console.log(outer(3), outer("s")); }
// case: generic_async_arrow
// expect: a
async function main() {
  const ag = async <T>(x: T): Promise<T> => x;
  const r = await ag("a");
  console.log(r);
}
// case: generic_arrow_in_async_function
// expect: w
async function work(): Promise<string> {
  const id = <T>(x: T): T => x;
  return id("w");
}
async function main() {
  const s = await work();
  console.log(s);
}
// case: generic_arrow_unused_type_parameter
// expect: 1
function main() {
  const one = <T>(x: T): i64 => 1;
  console.log(one("a"));
}
// case: generic_nested_function_recursion
// expect: 3
function main() {
  function g<T>(x: T, n: i64): i64 { if (n === 0) return 0; return g(x, n - 1) + 1; }
  console.log(g("a", 3));
}
// case: generic_dyn_of_generic_interface
// expect: 1
interface Container<T> { get(): T }
class K<T> implements Container<T> {
  v: T;
  constructor(v: T) { this.v = v; }
  get(): T { return this.v.clone(); }
}
function mk<T>(v: T): Dyn<Container<T>> { return new K(v); }
function main() {
  const d = mk(1);
  console.log(d.get());
}
// case: generic_interface_parameter_infers
// expect: 100
interface Container<T> { get(): T }
class J implements Container<i64> { get(): i64 { return 100; } }
function a<T>(c: Container<T>, d: T): T { return c.get(); }
function main() {
  console.log(a(new J(), 1));
}
// case: generic_self_call
// expect: 3
function deep<U>(u: U, n: i64): i64 { if (n === 0) return 0; return 1 + deep(u, n - 1); }
function main() { console.log(deep("z", 3)); }
// case: generic_method_self_call
// expect: 3 2
class Box<T> {
  value: T;
  constructor(value: T) { this.value = value; }
  deep<U>(u: U, n: i64): i64 { if (n === 0) return 0; return 1 + this.deep(u, n - 1); }
  other<U>(u: U): i64 { return this.deep(u, 2); }
}
function main() { const b = new Box(1); console.log(b.deep("z", 3), b.other(true)); }
// case: generic_recursive_type_argument
// expect: 1
class Node { kids: Node[] = []; n: i64 = 1; }
function count<T>(node: Ref<Node>, tag: T): usize { return node.kids.length; }
function main() {
  let r = new Node();
  r.kids.push(new Node());
  console.log(count(r, true));
}
// case: generic_callback_passed_on
// expect: 2
function walk2<T>(n: i64, visit: () => T): i64 {
  if (n === 0) { visit(); return 0; }
  return 1 + walk2<T>(n - 1, visit);
}
function main() { console.log(walk2(2, () => 5)); }

// case: generic_class_instances_sharing_a_body_spread_a_map
// expect: true
// expect: true
// expect: true
type Named = { name: string };
class Inst<H> {
  host: H;
  constructor(host: H) { this.host = host; }
  all(f: Ref<Named>, given: Map<string, i64>): boolean {
    return f.name.length > 0 && [...given].every(([name, t]) => name.length > 0 && t > 0);
  }
}
function again<T>(h: T, given: Map<string, i64>): boolean {
  return new Inst<T>(h).all({ name: "g" }, given);
}
function main() {
  let m = new Map<string, i64>();
  m.set("a", 2);
  const i = new Inst<string>("h");
  console.log(i.all({ name: "x" }, m.clone()));
  console.log(again(1, m.clone()));
  console.log(i.all({ name: "y", extra: 3 }, m));
}
// case: generic_field_of_a_type_argument_read_whole_leaving_plain_data_dev
// expect: alexander-the-first
// expect: alexander-the-first
// expect: alexander-the-first
// expect: alexander-the-first
// expect: alexander-the-first
// expect: alexander-the-first
// expect: alexander-the-first
// expect: alexander-the-first
// expect: alexander-user
// expect: alexander-at
// expect: alexander-paired
// expect: alexander-the-first
// expect: alexander-the-first
// expect: alexander-the-first
// expect: alexander-the-first
// expect: alexander-the-first
// expect: end
// A field read whole through a type parameter has its bound's type: what the argument's field holds beyond it is plain data, dropped where the value was, whether the value is a variable or made in place.
type Named = { name: string };
class Point {
  x: f64;
  y: f64;
  constructor(x: f64, y: f64) { this.x = x; this.y = y; }
}
class User {
  name: string;
  email: string;
  constructor(k: string) { this.name = k + "-user"; this.email = k + "@example.org"; }
}
class Admin extends User {
  notes: string[];
  constructor(k: string) { super(k); this.notes = [k + "-note"]; }
}
class Holder<T extends { user: { name: string } }> {
  v: T;
  constructor(v: T) { this.v = v; }
  name(): string { return this.v.user.name; }
  user(this: Own<this>): Named { return this.v.user; }
  spare(this: Own<this>): Named { return this.v.user; }
}
function flag(): boolean { return true; }
function key(): string { return flag() ? "alexander" : "bonifatius"; }
function rich(k: string): { user: { name: string; email: string; tags: string[] }; n: i64 } {
  return { user: { name: k + "-the-first", email: k + "@example.org", tags: [k + "-tag"] }, n: 1 };
}
function whole<T extends { user: { name: string } }>(v: T): Named { return v.user; }
function local<T extends { user: { name: string } }>(v: T): string {
  const u = v.user;
  return u.name;
}
function taken<T extends { user: { name: string } }>(v: T): string {
  const { user } = v;
  return user.name;
}
function stored<T extends { user: { name: string } }>(v: T): string {
  let u: Named = { name: key() + "-before" };
  u = v.user;
  return u.name;
}
function listed<T extends { user: { name: string } }>(v: T): Named[] { return [v.user]; }
function later<T extends { user: { name: string } }>(v: T): string {
  const f = (): Named => v.user;
  return f().name;
}
function maybe<T extends { user: { name: string } }>(v: T, all: boolean): Named {
  if (all) return v.user;
  return { name: v.user.name };
}
function first<T extends { pair: [{ name: string }, i64] }>(v: T): Named { return v.pair[0]; }
function made<T extends { user: { name: string } }>(make: () => T): Named { return make().user; }
function pass<T>(v: T): T { return v; }
function passed<T extends { user: { name: string } }>(v: T): Named { return pass(v).user; }
function popped<T extends { user: { name: string } }>(vs: T[]): Named { return vs.pop()!.user; }
function main() {
  const k = key();
  console.log(whole(rich(k)).name);
  console.log(local(rich(k)));
  console.log(taken(rich(k)));
  console.log(stored(rich(k)));
  console.log(listed(rich(k))[0].name);
  console.log(later(rich(k)));
  console.log(maybe(rich(k), true).name);
  console.log(maybe(rich(k), false).name);
  console.log(whole({ user: new Admin(k) }).name);
  console.log(whole({ user: { name: k + "-at", at: new Point(1.5, 2.5), since: new Date(0), kind: "guest" } }).name);
  const pair: [{ name: string; email: string }, i64] = [{ name: k + "-paired", email: k + "@example.org" }, 2];
  console.log(first({ pair }).name);
  console.log(made(() => rich(k)).name);
  console.log(passed(rich(k)).name);
  console.log(popped([rich(k)]).name);
  const h = new Holder(rich(k));
  console.log(h.name());
  console.log(new Holder(rich(k)).user().name);
  console.log("end");
}
// case: generic_field_of_a_type_argument_read_whole_leaving_plain_data_release
// mode: release
// expect: alexander-the-first
// expect: alexander-the-first
// expect: alexander-the-first
// expect: alexander-the-first
// expect: alexander-the-first
// expect: alexander-the-first
// expect: alexander-the-first
// expect: alexander-the-first
// expect: alexander-user
// expect: alexander-at
// expect: alexander-paired
// expect: alexander-the-first
// expect: alexander-the-first
// expect: alexander-the-first
// expect: alexander-the-first
// expect: alexander-the-first
// expect: end
// A field read whole through a type parameter has its bound's type: what the argument's field holds beyond it is plain data, dropped where the value was, whether the value is a variable or made in place.
type Named = { name: string };
class Point {
  x: f64;
  y: f64;
  constructor(x: f64, y: f64) { this.x = x; this.y = y; }
}
class User {
  name: string;
  email: string;
  constructor(k: string) { this.name = k + "-user"; this.email = k + "@example.org"; }
}
class Admin extends User {
  notes: string[];
  constructor(k: string) { super(k); this.notes = [k + "-note"]; }
}
class Holder<T extends { user: { name: string } }> {
  v: T;
  constructor(v: T) { this.v = v; }
  name(): string { return this.v.user.name; }
  user(this: Own<this>): Named { return this.v.user; }
  spare(this: Own<this>): Named { return this.v.user; }
}
function flag(): boolean { return true; }
function key(): string { return flag() ? "alexander" : "bonifatius"; }
function rich(k: string): { user: { name: string; email: string; tags: string[] }; n: i64 } {
  return { user: { name: k + "-the-first", email: k + "@example.org", tags: [k + "-tag"] }, n: 1 };
}
function whole<T extends { user: { name: string } }>(v: T): Named { return v.user; }
function local<T extends { user: { name: string } }>(v: T): string {
  const u = v.user;
  return u.name;
}
function taken<T extends { user: { name: string } }>(v: T): string {
  const { user } = v;
  return user.name;
}
function stored<T extends { user: { name: string } }>(v: T): string {
  let u: Named = { name: key() + "-before" };
  u = v.user;
  return u.name;
}
function listed<T extends { user: { name: string } }>(v: T): Named[] { return [v.user]; }
function later<T extends { user: { name: string } }>(v: T): string {
  const f = (): Named => v.user;
  return f().name;
}
function maybe<T extends { user: { name: string } }>(v: T, all: boolean): Named {
  if (all) return v.user;
  return { name: v.user.name };
}
function first<T extends { pair: [{ name: string }, i64] }>(v: T): Named { return v.pair[0]; }
function made<T extends { user: { name: string } }>(make: () => T): Named { return make().user; }
function pass<T>(v: T): T { return v; }
function passed<T extends { user: { name: string } }>(v: T): Named { return pass(v).user; }
function popped<T extends { user: { name: string } }>(vs: T[]): Named { return vs.pop()!.user; }
function main() {
  const k = key();
  console.log(whole(rich(k)).name);
  console.log(local(rich(k)));
  console.log(taken(rich(k)));
  console.log(stored(rich(k)));
  console.log(listed(rich(k))[0].name);
  console.log(later(rich(k)));
  console.log(maybe(rich(k), true).name);
  console.log(maybe(rich(k), false).name);
  console.log(whole({ user: new Admin(k) }).name);
  console.log(whole({ user: { name: k + "-at", at: new Point(1.5, 2.5), since: new Date(0), kind: "guest" } }).name);
  const pair: [{ name: string; email: string }, i64] = [{ name: k + "-paired", email: k + "@example.org" }, 2];
  console.log(first({ pair }).name);
  console.log(made(() => rich(k)).name);
  console.log(passed(rich(k)).name);
  console.log(popped([rich(k)]).name);
  const h = new Holder(rich(k));
  console.log(h.name());
  console.log(new Holder(rich(k)).user().name);
  console.log("end");
}
// case: generic_const_param
// expect: a 7 true 1 x hi
// A `const` type parameter infers an argument's literal type, as `as const` would give it.
function keep<const T>(x: T): T { return x; }
function name<const N extends string>(n: N): N { return n; }
function main() {
  const a: "a" = keep("a");
  const n: 7 = keep(7);
  const b: true = keep(true);
  const t = keep([1, "x"]);
  const h: "hi" = name("hi");
  console.log(a, n, b, t[0], t[1], h);
}
// case: generic_const_param_literal
// error: argument of type '"b"' is not assignable to parameter of type '"a"'
// What a `const` type parameter inferred is the literal, so another literal doesn't fit.
function keep<const T>(x: T): T { return x; }
function only(x: "a") {}
function main() { only(keep("b")); }
// case: generic_const_param_object
// expect: x 1
// An object literal's fields are inferred read-only and literal.
function keep<const T>(x: T): T { return x; }
function main() {
  const o = keep({ k: "x", n: 1 });
  const k: "x" = o.k;
  console.log(k, o.n);
}
// case: generic_const_param_explicit
// expect: b
// Type arguments written out are used as written.
function keep<const T>(x: T): T { return x; }
function main() {
  let a = keep<string>("a");
  a = "b";
  console.log(a);
}
// case: generic_const_param_class
// error: 'const' type parameters of classes, interfaces and type aliases aren't supported
class Box<const T> { constructor(readonly v: T) {} }
function main() { const b = new Box(1); }
// case: generic_promise_callback
// expect: 6 6
// expect: n3
// A function type giving a Promise of a type parameter takes its type argument, given or inferred.
async function apply<T, R>(x: T, fn: (item: T) => Promise<R>): Promise<R> {
  const v = await fn(x);
  return v;
}
async function double(x: i64): Promise<i64> { return x * 2; }
async function named(x: i64): Promise<string> { return "n" + String(x); }
async function main() {
  const a = await apply<i64, i64>(3, double);
  const b = await apply(3, double);
  console.log(a, b);
  const c = await apply(3, named);
  console.log(c);
}

// case: generic_wraps_a_callback_forever
// error: never ends
type T = { kind: "leaf"; v: i64 } | { kind: "pair"; a: T[]; b?: T };
function walkT(n: Ref<T>, each: (n: Ref<T>) => boolean): void {
  if (!each(n)) return;
  switch (n.kind) {
    case "leaf":
      break;
    case "pair":
      for (const x of n.a) walkT(x, (m) => each(m));
      if (n.b !== undefined) walkT(n.b!, (m) => each(m));
      break;
  }
}
function main(): void {
  const t: T = { kind: "pair", a: [{ kind: "leaf", v: 1 }, { kind: "pair", a: [{ kind: "leaf", v: 2 }], b: { kind: "leaf", v: 3 } }], b: { kind: "leaf", v: 4 } };
  let sum = 0;
  const f = (n: Ref<T>): boolean => {
    if (n.kind === "leaf") sum += n.v;
    return true;
  };
  walkT(t, f);
  console.log(sum);
}
// case: generic_method_result_of_its_own_class
class Held<G> {
  g: G;
  constructor(g: G) {
    this.g = g;
  }
}
class Box<T> {
  v: T;
  constructor(v: T) {
    this.v = v;
  }
  with<U>(f: (v: T) => U) {
    return f(this.v.clone());
  }
  *pairs<U>(u: U) {
    yield { v: this.v.clone(), u: u.clone() };
  }
  show(): void {
    const w = this.with((x) => new Held(x));
    console.log(w.g);
    for (const p of this.pairs([this.v.clone()])) console.log(p.v, p.u.length);
  }
}
function main(): void {
  new Box("a").show();
  new Box(3).show();
}
// expect: a
// expect: a 1
// expect: 3
// expect: 3 1
// case: generic_pass_bound_with_optional
// A type parameter's value goes where its bound is taken, though its type leaves out a field.
type Small = { message: string; code?: i64 }
type Deep = { small: Small; tag?: string }
class Kept {
  text: string
  constructor(e: Small) { this.text = said(e) }
  add(e: Small): string { return `${this.text} + ${said(e)}` }
  static of(e: Small): Kept { return new Kept(e) }
}
function said(e: Small): string { return `${e.message} ${e.code ?? -1}` }
function deep(e: Deep): string { return `${said(e.small)} ${e.tag ?? "none"}` }
function direct<T extends Small>(x: T): string { return said(x) }
function further<T extends Small>(x: T): string { return direct(x) }
function made<T extends Small>(x: T): string { return Kept.of(x).text }
function added<T extends Small>(x: T): string { return new Kept({ message: "k", code: 1 }).add(x) }
function nested<T extends Deep>(x: T): string { return deep(x) }
type Tagged = { kind: "a"; message: string; code: i64 } | { kind: "b"; message: string }
function main() {
  const tagged: Tagged[] = [{ kind: "a", message: "f", code: 3 }, { kind: "b", message: "f" }]
  for (const x of tagged) print(direct(x.clone()))
  print(direct({ message: "a" }), direct({ message: "a", code: 7 }), direct({ code: 8, extra: true, message: "a" }))
  print(further({ message: "b" }), made({ message: "c" }), added({ message: "d" }))
  print(nested({ small: { message: "e" } }), nested({ small: { message: "e", code: 2 }, tag: "t" }))
}
// expect: f 3
// expect: f -1
// expect: a -1 a 7 a 8
// expect: b -1 c -1 k 1 + d -1
// expect: e -1 none e 2 t

// case: generic_lend_leaving_out_optional
type S = { message: string; code?: i64 }
function size(e: Ref<S>): string { return `${e.message.length} ${e.code ?? -1}` }
function bump(e: Mut<S>): void { e.message += "!" }
function lent<T extends S>(x: Ref<T>): string { return size(x) }
function changed<T extends S>(x: Mut<T>): void { bump(x) }
class Box<T extends S> { constructor(public v: T) {} size(): string { return size(this.v) } }
function main() {
  print(lent({ message: "abc" }), lent({ message: "ab", code: 4 }))
  let o = { message: "abc" }
  changed(o)
  print(o.message, new Box({ message: "a" }).size())
}
// expect: 3 -1 2 4
// expect: abc! 1 -1

// case: generic_read_left_out_optional
type S = { message: string; code?: i64; note?: string; deep?: { a: i64 } }
class Box<T extends S> { constructor(public v: T) {} read(): i64 { return this.v.code ?? -7 } }
function said<T extends S>(x: T): T { print("said"); return x }
function defaults<T extends S>(x: T): string { const { code = 42, note = "none" } = x; return `${code} ${note}` }
function deep<T extends S>(x: T): i64 { const { deep } = x; return deep?.a ?? 5 }
function direct<T extends S>(x: T): i64 { return x.code ?? 9 }
function upper<T extends S>(x: Ref<T>): string { return x.note?.toUpperCase() ?? "no note" }
function tested<T extends S>(x: Ref<T>): i64 { if (x.code !== undefined) return x.code; return 0 }
function called<T extends S>(x: T): i64 { return said(x).code ?? 7 }
function raised<T extends S>(x: Mut<T>): string { if (x.code !== undefined) x.code += 1; return `${x.code ?? 0}` }
function pushed<T extends { message: string; tags?: string[] }>(x: Mut<T>): string { x.tags?.push("t"); return (x.tags ?? ["none"]).join("-") }
class Plain { message = "p" }
type Tagged = { kind: "a"; message: string; code: i64; note: string } | { kind: "b"; message: string }
function main() {
  let [bare, listed] = [{ message: "b" }, { message: "b", tags: ["a"] }]
  print(pushed(bare), pushed(listed), direct(new Plain()), upper(new Plain()))
  print(new Box({ message: "b" }).read(), defaults({ message: "b" }), deep({ message: "b" }), direct({ message: "b" }))
  print(upper({ message: "b" }), tested({ message: "b" }), called({ message: "b" }))
  let [none, some] = [{ message: "b" }, { message: "b", code: 1 }]
  print(raised(none), raised(some))
  const tagged: Tagged[] = [{ kind: "a", message: "m", code: 3, note: "n" }, { kind: "b", message: "m" }]
  for (const x of tagged) print(direct(x.clone()), upper(x), tested(x), defaults(x.clone()))
}
// expect: none a-t 9 no note
// expect: -7 42 none 5 9
// expect: said
// expect: no note 0 7
// expect: 0 2
// expect: 3 N 3 3 n
// expect: 9 no note 0 42 none

// case: generic_write_left_out_optional
type S = { message: string; code?: i64 }
function set(e: Mut<S>): void { e.code = 4 }
function f<T extends S>(x: Mut<T>): void { set(x) }
function main() {
  let o = { message: "abc" }
  f(o)
}
// error: cannot assign to 'e.code' here: in this call 'e' is a '{ message: string }', which has no 'code' to change; pass a value whose type has 'code'

// case: generic_lend_left_out_optional_guarded
type S = { message: string; code?: i64; tags?: string[] }
class Plain { message = "p" }
function inc(n: Mut<i64>): void { n += 1 }
function add(t: Mut<string[]>): void { t.push("z") }
function number<T extends S>(x: Mut<T>): void { if (x.code !== undefined) inc(x.code) }
function list<T extends S>(x: Mut<T>): void { if (x.tags !== undefined) add(x.tags) }
function named<T extends S>(x: Mut<T>): void { if (x.tags !== undefined) { const t: Mut<string[]> = x.tags; t.push("k") } }
function through(e: Mut<S>): void { if (e.tags !== undefined) add(e.tags) }
function all<T extends S>(x: Mut<T>): void { number(x); list(x); named(x); through(x) }
function main() {
  let [bare, full, plain] = [{ message: "m" }, { message: "m", code: 1, tags: ["t"] }, new Plain()]
  all(bare)
  all(full)
  all(plain)
  print(bare.message, full.code, full.tags.join("-"), plain.message)
}
// expect: m 2 t-z-k-z p
