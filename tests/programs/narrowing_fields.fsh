// case: narrowing_fields
class Node {
  value: i64
  next: Node | null
  constructor(value: i64, next: Node | null) {
    this.value = value
    this.next = next
  }
  cut(this: Mut<this>) {
    this.next = null
  }
  bump(this: Mut<this>) {
    this.value = this.value + 10
  }
}
function reset(n: Mut<Node>) {
  n.next = null
}
type Box = { label: string | null; n: i64 }
function show(n: Ref<Node>) {
  print(n.value)
}
function shout(s: Mut<string>) {
  s = s + "!"
}
function clear(o: Mut<string | null>) {
  o = null
}
function main() {
  let n = new Node(1, new Node(2, null))
  // A field checked against null reads as its member, a place inside the union.
  if (n.next !== null) {
    n.next.value = 5
    print(n.next.value)
    // Lent as the member the check left, it keeps that member.
    n.next.bump()
    print(n.next.value)
    show(n.next)
  }
  let b: Box = { label: "hi", n: 1 }
  if (b.label !== null) {
    shout(b.label)
    print(b.label)
    // Lent mutably as declared, it is lent whole, and the check is forgotten.
    clear(b.label)
  }
  print(b.label === null)
  print(n.next === null || n.next.value > 1)
}
// expect: 5
// expect: 15
// expect: 15
// expect: hi!
// expect: true
// expect: true
// case: narrowing_fields_discriminants
type Ref1 = { kind: "ref"; name: string }
type Lit = { kind: "lit"; value: i64 }
type Param = { constraint: Ref1 | Lit | null }
type Outer = { inner: { label: string | null; size: i64 | string } }

// Through '?.' an empty field has no kind, so it isn't "ref".
function first(p: Param): string {
  if (p.constraint?.kind === "ref" && p.constraint.name.length > 0) return p.constraint.name
  return "none"
}
function total(p: Ref<Param>): i64 {
  return p.constraint !== null && p.constraint.kind === "lit" ? p.constraint.value : 0
}
function size(o: Mut<Outer>): usize {
  if (o.inner.label === null) return 0
  return o.inner.label.length
}
function kind(p: Param): string {
  if (p.constraint === null) return "empty"
  switch (p.constraint.kind) {
    case "ref":
      return p.constraint.name
    case "lit":
      return `${p.constraint.value}`
  }
  return "?"
}
function main() {
  print(first({ constraint: { kind: "ref", name: "T" } }), first({ constraint: null }), first({ constraint: { kind: "lit", value: 4 } }))
  // A wider object stores the field as its own type, read as the parameter declares it.
  const w = { constraint: null, extra: 1 }
  const v = { constraint: { kind: "ref" as const, name: "V" }, extra: 2 }
  print(first(w), first(v))
  const lit: Param = { constraint: { kind: "lit", value: 4 } }
  print(total(lit), kind(lit), kind({ constraint: { kind: "ref", name: "R" } }), kind({ constraint: null }))
  let o: Outer = { inner: { label: "four", size: 2 } }
  print(size(o))
  print(typeof o.inner.size === "number" ? o.inner.size + 1 : 0)
  const p: Param = { constraint: { kind: "lit", value: 9 } }
  if (p.constraint === null || p.constraint.kind === "ref") return
  print(p.constraint.value)
}
// expect: T none none
// expect: none V
// expect: 4 4 R empty
// expect: 4
// expect: 3
// expect: 9
// case: narrowing_fields_this
type Leaf = { kind: "leaf"; v: i64 }
type Pair = { kind: "pair"; a: i64; b: i64 }
class Slot {
  item: Leaf | Pair | null
  name: string | i64
  constructor(item: Leaf | Pair | null) {
    this.item = item
    this.name = 0
  }
  sum(): i64 {
    if (this.item === null) return 0
    if (this.item.kind === "leaf") return this.item.v
    return this.item.a + this.item.b
  }
  clear(this: Mut<this>) {
    this.item = null
  }
  take(this: Mut<this>): i64 {
    if (this.item !== null && this.item.kind === "leaf") {
      const v = this.item.v
      this.clear()
      return v
    }
    return 0
  }
  label(): string {
    return typeof this.name === "string" ? this.name : `#${this.name}`
  }
}
function main() {
  print(new Slot({ kind: "leaf", v: 4 }).sum(), new Slot({ kind: "pair", a: 1, b: 2 }).sum(), new Slot(null).sum())
  print(new Slot(null).label())
  let s = new Slot({ kind: "leaf", v: 7 })
  print(s.take(), s.sum())
}
// expect: 4 3 0
// expect: #0
// expect: 7 0
// case: narrowing_fields_checked_in_loop
class Node {
  value: i64
  next: Node | null
  constructor(value: i64, next: Node | null) {
    this.value = value
    this.next = next
  }
  cut(this: Mut<this>) {
    this.next = null
  }
  bump(this: Mut<this>) {
    this.value = this.value + 10
  }
}
function reset(n: Mut<Node>) {
  n.next = null
}
function main() {
  let n = new Node(1, new Node(2, null))
  // A check inside the loop holds until the change after it.
  for (let i = 0; i < 2; i++) {
    if (n.next !== null) {
      print(n.next.value)
      reset(n)
    }
  }
  print(n.next === null)
}
// expect: 2
// expect: true
// case: narrowing_fields_written
class Node {
  value: i64
  next: Node | null
  constructor(value: i64, next: Node | null) {
    this.value = value
    this.next = next
  }
  cut(this: Mut<this>) {
    this.next = null
  }
  bump(this: Mut<this>) {
    this.value = this.value + 10
  }
}
function reset(n: Mut<Node>) {
  n.next = null
}
function main() {
  let n = new Node(1, new Node(2, null))
  if (n.next !== null) {
    n.next = null
    print(n.next.value)
  }
}
// error: 22:11: error[E0502]: property 'value' does not exist on type 'null | Node'
// case: narrowing_fields_root_written
class Node {
  value: i64
  next: Node | null
  constructor(value: i64, next: Node | null) {
    this.value = value
    this.next = next
  }
  cut(this: Mut<this>) {
    this.next = null
  }
  bump(this: Mut<this>) {
    this.value = this.value + 10
  }
}
function reset(n: Mut<Node>) {
  n.next = null
}
function main() {
  let n = new Node(1, new Node(2, null))
  if (n.next !== null) {
    n = new Node(3, null)
    print(n.next.value)
  }
}
// error: 22:11: error[E0502]: property 'value' does not exist on type 'null | Node'
// case: narrowing_fields_root_lent
class Node {
  value: i64
  next: Node | null
  constructor(value: i64, next: Node | null) {
    this.value = value
    this.next = next
  }
  cut(this: Mut<this>) {
    this.next = null
  }
  bump(this: Mut<this>) {
    this.value = this.value + 10
  }
}
function reset(n: Mut<Node>) {
  n.next = null
}
function main() {
  let n = new Node(1, new Node(2, null))
  if (n.next !== null) {
    reset(n)
    print(n.next.value)
  }
}
// error: 22:11: error[E0502]: property 'value' does not exist on type 'null | Node'
// case: narrowing_fields_mutating_method
class Node {
  value: i64
  next: Node | null
  constructor(value: i64, next: Node | null) {
    this.value = value
    this.next = next
  }
  cut(this: Mut<this>) {
    this.next = null
  }
  bump(this: Mut<this>) {
    this.value = this.value + 10
  }
}
function reset(n: Mut<Node>) {
  n.next = null
}
function main() {
  let n = new Node(1, new Node(2, null))
  if (n.next !== null) {
    n.cut()
    print(n.next.value)
  }
}
// error: 22:11: error[E0502]: property 'value' does not exist on type 'null | Node'
// case: narrowing_fields_closure_before
class Node {
  value: i64
  next: Node | null
  constructor(value: i64, next: Node | null) {
    this.value = value
    this.next = next
  }
  cut(this: Mut<this>) {
    this.next = null
  }
  bump(this: Mut<this>) {
    this.value = this.value + 10
  }
}
function reset(n: Mut<Node>) {
  n.next = null
}
function main() {
  let n = new Node(1, new Node(2, null))
  const h = () => {
    n.next = null
  }
  if (n.next !== null) {
    h()
    print(n.next.value)
  }
}
// error: 25:11: error[E0502]: property 'value' does not exist on type 'null | Node'
// case: narrowing_fields_closure_inside
class Node {
  value: i64
  next: Node | null
  constructor(value: i64, next: Node | null) {
    this.value = value
    this.next = next
  }
  cut(this: Mut<this>) {
    this.next = null
  }
  bump(this: Mut<this>) {
    this.value = this.value + 10
  }
}
function reset(n: Mut<Node>) {
  n.next = null
}
function main() {
  let n = new Node(1, new Node(2, null))
  if (n.next !== null) {
    const h = () => {
      n.cut()
    }
    h()
    print(n.next.value)
  }
}
// error: 25:11: error[E0502]: property 'value' does not exist on type 'null | Node'
// case: narrowing_fields_nested_function
class Node {
  value: i64
  next: Node | null
  constructor(value: i64, next: Node | null) {
    this.value = value
    this.next = next
  }
  cut(this: Mut<this>) {
    this.next = null
  }
  bump(this: Mut<this>) {
    this.value = this.value + 10
  }
}
function reset(n: Mut<Node>) {
  n.next = null
}
function main() {
  let n = new Node(1, new Node(2, null))
  function h() {
    n.next = null
  }
  if (n.next !== null) {
    h()
    print(n.next.value)
  }
}
// error: 25:11: error[E0502]: property 'value' does not exist on type 'null | Node'
// case: narrowing_fields_assigned_in_loop
class Node {
  value: i64
  next: Node | null
  constructor(value: i64, next: Node | null) {
    this.value = value
    this.next = next
  }
  cut(this: Mut<this>) {
    this.next = null
  }
  bump(this: Mut<this>) {
    this.value = this.value + 10
  }
}
function reset(n: Mut<Node>) {
  n.next = null
}
function main() {
  let n = new Node(1, new Node(2, null))
  if (n.next !== null) {
    for (let i = 0; i < 2; i++) {
      print(n.next.value)
      n.next = null
    }
  }
}
// error: 22:13: error[E0502]: property 'value' does not exist on type 'null | Node'
// case: narrowing_fields_lent_in_loop
class Node {
  value: i64
  next: Node | null
  constructor(value: i64, next: Node | null) {
    this.value = value
    this.next = next
  }
  cut(this: Mut<this>) {
    this.next = null
  }
  bump(this: Mut<this>) {
    this.value = this.value + 10
  }
}
function reset(n: Mut<Node>) {
  n.next = null
}
function main() {
  let n = new Node(1, new Node(2, null))
  if (n.next !== null) {
    for (let i = 0; i < 2; i++) {
      print(n.next.value)
      reset(n)
    }
  }
}
// error: 23:13: error[E0109]: can't mutably borrow 'n' here: earlier in this loop a field it reaches was read as narrowed by what was known before the loop
// case: narrowing_fields_member_lent_in_loop
class Node {
  value: i64
  next: Node | null
  constructor(value: i64, next: Node | null) {
    this.value = value
    this.next = next
  }
  cut(this: Mut<this>) {
    this.next = null
  }
  bump(this: Mut<this>) {
    this.value = this.value + 10
  }
}
function reset(n: Mut<Node>) {
  n.next = null
}
function main() {
  let n = new Node(1, new Node(2, new Node(3, null)))
  if (n.next !== null && n.next.next !== null) {
    for (let i = 0; i < 2; i++) {
      print(n.next.next.value)
      n.next.cut()
    }
  }
}
// error: 23:7: error[E0109]: can't call 'cut' on 'n.next' here
// case: narrowing_fields_written_in_branch
class Node {
  value: i64
  next: Node | null
  constructor(value: i64, next: Node | null) {
    this.value = value
    this.next = next
  }
  cut(this: Mut<this>) {
    this.next = null
  }
  bump(this: Mut<this>) {
    this.value = this.value + 10
  }
}
function reset(n: Mut<Node>) {
  n.next = null
}
function main() {
  let n = new Node(1, new Node(2, null))
  if (n.next === null) return
  if (n.value > 0) {
    n.next = null
  }
  print(n.next.value)
}
// error: 24:9: error[E0502]: property 'value' does not exist on type 'null | Node'
// case: narrowing_fields_mutating_this
type Leaf = { kind: "leaf"; v: i64 }
class Slot {
  item: Leaf | null
  constructor(item: Leaf | null) {
    this.item = item
  }
  clear(this: Mut<this>) {
    this.item = null
  }
  take(this: Mut<this>): i64 {
    if (this.item !== null) {
      this.clear()
      return this.item.v
    }
    return 0
  }
}
function main() {}
// error: 13:14: error[E0502]: property 'v' does not exist on type 'null | { kind: "leaf"; v: i64 }'
// case: narrowing_fields_predicates
class A { a: i64; constructor() { this.a = 1 } }
class B { b: i64; constructor() { this.b = 2 } }
type H = { x: A | B; y: i64 | string; z: { kind: "p"; p: i64 } | { kind: "q"; q: i64 } | null }
function isA(v: Ref<A | B>): v is A {
  return v instanceof A
}
function f(h: H): i64 {
  let s = 0
  if (h.x instanceof A) s = s + h.x.a
  if (isA(h.x)) s = s + h.x.a * 10
  if (!(typeof h.y === "string")) s = s + h.y
  if (h.z?.kind !== "q") return s
  return s + h.z.q
}
function main() {
  print(f({ x: new A(), y: 5, z: { kind: "q", q: 100 } }), f({ x: new B(), y: "s", z: null }))
}
// expect: 116 0
// case: narrowing_fields_wrong_predicate
class A { a: i64; constructor() { this.a = 1 } }
class B { b: i64; constructor() { this.b = 2 } }
type H = { x: A | B; y: i64 | string; z: { kind: "p"; p: i64 } | { kind: "q"; q: i64 } | null }
function isA(v: Ref<A | B>): v is A {
  return true
}
function f(h: H): i64 {
  let s = 0
  if (h.x instanceof A) s = s + h.x.a
  if (isA(h.x)) s = s + h.x.a * 10
  if (!(typeof h.y === "string")) s = s + h.y
  if (h.z?.kind !== "q") return s
  return s + h.z.q
}
function main() {
  print(f({ x: new B(), y: "s", z: null }))
}
// panic: the type predicate 'isA' said 'h.x' is 'A', but it holds a 'B'
// case: narrowing_fields_destructured
type P = { a: string | null; b: i64 }
function main() {
  let p: P = { a: "x", b: 1 }
  if (p.a !== null) {
    [p.a, p.b] = [null, 2]
    print(p.a.length)
  }
}
// error: 6:11: error[E0502]: property 'length' does not exist on type 'null | string'
// case: narrowing_fields_updated
// '+=' and '++' read a narrowed field and write it back as the same member.
type P = { a: string | null; b: i64 | null }
function main() {
  let p: P = { a: "x", b: 1 }
  if (p.a !== null && p.b !== null) {
    p.b++
    p.a += "y"
    print(p.a, p.b)
  }
}
// expect: xy 2
// case: narrowing_fields_super_call
type Leaf = { kind: "leaf"; v: i64 }
class Base {
  item: Leaf | string | null
  constructor() { this.item = { kind: "leaf", v: 7 } }
  reset(this: Mut<this>) { this.item = "gone" + "!" }
}
class Kid extends Base {
  constructor() { super() }
  go2(this: Mut<this>): i64 {
    if (this.item !== null && typeof this.item !== "string") {
      super.reset()
      return this.item.v
    }
    return 0
  }
}
function main() {
  let k = new Kid()
  print(k.go2())
}
// error: 12:14: error[E0502]: property 'v' does not exist on type 'null | string | { kind: "leaf"; v: i64 }'
// case: narrowing_fields_super_call_in_loop
type Leaf = { kind: "leaf"; v: i64 }
class Base {
  item: Leaf | string | null
  constructor() { this.item = { kind: "leaf", v: 7 } }
  reset(this: Mut<this>) { this.item = "gone" + "!" }
}
class Kid extends Base {
  constructor() { super() }
  go(this: Mut<this>): i64 {
    let t = 0
    if (this.item !== null && typeof this.item !== "string") {
      let i = 0
      while (i < 2) { t += this.item.v; super.reset(); i++ }
    }
    return t
  }
}
function main() {
  let k = new Kid()
  print(k.go())
}
// error: 13:41: error[E0109]: can't call 'reset' on 'this' here
// case: narrowing_fields_generator_method
type Leaf = { kind: "leaf"; v: i64 }
class Box {
  item: Leaf | null
  constructor() { this.item = { kind: "leaf", v: 7 } }
  *drain(this: Mut<this>): Generator<i64> {
    this.item = null
    yield 1
  }
  go(this: Mut<this>): i64 {
    if (this.item !== null) {
      for (const _x of this.drain()) {}
      return this.item.v
    }
    return 0
  }
}
function main() {
  let b = new Box()
  print(b.go())
}
// error: 12:14: error[E0502]: property 'v' does not exist on type 'null | { kind: "leaf"; v: i64 }'
// case: narrowing_fields_awaited
type Leaf = { kind: "leaf"; v: i64 }
class Box {
  item: Leaf | null
  constructor() { this.item = { kind: "leaf", v: 7 } }
  async clear(this: Mut<this>): Promise<void> {
    this.item = null
  }
  async go(this: Mut<this>): Promise<i64> {
    if (this.item !== null) {
      await sleep(1)
      const v = this.item.v
      await this.clear()
      return v + this.item.v
    }
    return 0
  }
}
async function main() {
  let b = new Box()
  const v = await b.go()
  print(v)
}
// error: 13:18: error[E0502]: property 'v' does not exist on type 'null | { kind: "leaf"; v: i64 }'
// case: narrowing_fields_awaited_runs
type Leaf = { kind: "leaf"; v: i64 }
class Box {
  item: Leaf | null
  constructor() { this.item = { kind: "leaf", v: 7 } }
  async clear(this: Mut<this>): Promise<void> {
    this.item = null
  }
  async go(this: Mut<this>): Promise<i64> {
    if (this.item !== null) {
      await sleep(1)
      const v = this.item.v
      await this.clear()
      return v
    }
    return 0
  }
}
async function main() {
  let b = new Box()
  const v = await b.go()
  print(v)
}
// expect: 7
// case: narrowing_fields_setter
type Leaf = { kind: "leaf"; v: i64 }
class A {
  item: Leaf | string | null
  n: i64
  constructor() { this.item = { kind: "leaf", v: 7 }; this.n = 0 }
  set x(v: i64) { this.n = v; this.item = "gone" + "!" }
}
function main() {
  let a = new A()
  if (a.item !== null && typeof a.item !== "string") { a.x = 3; print(a.item.v) }
}
// error: 10:71: error[E0502]: property 'v' does not exist on type 'null | string | { kind: "leaf"; v: i64 }'
// case: narrowing_fields_setter_on_this
type Leaf = { kind: "leaf"; v: i64 }
class A {
  item: Leaf | string | null
  n: i64
  constructor() { this.item = { kind: "leaf", v: 7 }; this.n = 0 }
  set x(v: i64) { this.n = v; this.item = "gone" + "!" }
  go(this: Mut<this>): i64 {
    if (this.item !== null && typeof this.item !== "string") { this.x = 3; return this.item.v }
    return 0
  }
}
function main() { let a = new A(); print(a.go()) }
// error: 8:83: error[E0502]: property 'v' does not exist on type 'null | string | { kind: "leaf"; v: i64 }'
// case: narrowing_fields_setter_on_field_of_this
type Leaf = { kind: "leaf"; v: i64 }
class In {
  item: Leaf | string | null
  constructor() { this.item = { kind: "leaf", v: 7 } }
  set x(v: i64) { this.item = "gone" + "!" }
}
class A {
  inner: In
  constructor() { this.inner = new In() }
  go(this: Mut<this>): i64 {
    if (this.inner.item !== null && typeof this.inner.item !== "string") { this.inner.x = 3; return this.inner.item.v }
    return 0
  }
}
function main() { let a = new A(); print(a.go()) }
// error: 11:101: error[E0502]: property 'v' does not exist on type 'null | string | { kind: "leaf"; v: i64 }'
// case: narrowing_fields_setter_updated
type Leaf = { kind: "leaf"; v: i64 }
class A {
  item: Leaf | string | null
  n: i64
  constructor() { this.item = { kind: "leaf", v: 7 }; this.n = 0 }
  get x(): i64 { return this.n }
  set x(v: i64) { this.n = v; this.item = "gone" + "!" }
}
function main() {
  let a = new A()
  if (a.item !== null && typeof a.item !== "string") { a.x += 1; print(a.item.v) }
}
// error: 11:72: error[E0502]: property 'v' does not exist on type 'null | string | { kind: "leaf"; v: i64 }'
// case: narrowing_fields_setter_updated_by_increment
type Leaf = { kind: "leaf"; v: i64 }
class A {
  item: Leaf | string | null
  n: i64
  constructor() { this.item = { kind: "leaf", v: 7 }; this.n = 0 }
  get x(): i64 { return this.n }
  set x(v: i64) { this.n = v; this.item = "gone" + "!" }
}
function main() {
  let a = new A()
  if (a.item !== null && typeof a.item !== "string") { a.x += 1 }
  let b = new A()
  if (b.item !== null && typeof b.item !== "string") { b.x++; print(b.item.v) }
}
// error: 13:69: error[E0502]: property 'v' does not exist on type 'null | string | { kind: "leaf"; v: i64 }'
// case: narrowing_fields_setter_in_closure
type Leaf = { kind: "leaf"; v: i64 }
class A {
  item: Leaf | string | null
  n: i64
  constructor() { this.item = { kind: "leaf", v: 7 }; this.n = 0 }
  set x(v: i64) { this.n = v; this.item = "gone" + "!" }
}
function main() {
  let a = new A()
  if (a.item !== null && typeof a.item !== "string") {
    const f = () => { a.x = 3 }
    f()
    print(a.item.v)
  }
}
// error: 13:11: error[E0502]: property 'v' does not exist on type 'null | string | { kind: "leaf"; v: i64 }'
// case: narrowing_fields_null_discriminant
type Ok = { value: i64; error: null }
type Err = { value: null; error: string }
type Res = Ok | Err
type A = { tag: i64; note: string | null }
type B = { tag: string; note: null }
function show(res: Res): string {
  if (res.error === null) return `ok ${res.value}`
  return `err ${res.error.length}`
}
function shown(res: Res): string {
  if (res.value !== undefined) return `ok ${res.value + 1}`
  return `err ${res.error}`
}
function maybe(res: Res | null): i64 {
  if (res?.error === null) return 0
  return res.error.length as i64
}
function mixed(x: A | B): string {
  if (x.note === null) return "maybe"
  return `a ${x.tag + 1}`
}
function main() {
  print(show({ value: 3, error: null }), show({ value: null, error: "bad" }))
  print(shown({ value: 3, error: null }), shown({ value: null, error: "bad" }))
  print(maybe(null), maybe({ value: 1, error: null }), maybe({ value: null, error: "four" }))
  print(mixed({ tag: 1, note: "n" }), mixed({ tag: 1, note: null }), mixed({ tag: "s", note: null }))
}
// expect: ok 3 err 3
// expect: ok 4 err bad
// expect: 0 0 4
// expect: a 2 maybe maybe
// case: narrowing_fields_null_nullable
type A = { tag: i64; note: string | null }
type B = { tag: string; note: null }
function mixed(x: A | B): i64 {
  if (x.note === null) return x.tag + 1
  return 0
}
function main() {
  print(mixed({ tag: 1, note: null }))
}
// error: 4:31: error[E0103]: operator '+' cannot be applied to types 'i64 | string' and 'i64'
// case: narrowing_fields_ended_by_the_value_assigned
// errors: 8
type Shape =
  | { kind: "text"; body: string; lines: string[]; width: i64 }
  | { kind: "gap"; height: i64 };
type Page = { shape: Shape; size: i64 | string; last: { name: string } | null };
function clear(p: Mut<Page>): string {
  p.shape = { kind: "gap", height: 5 };
  p.size = "none";
  p.last = null;
  return "cleared";
}
function first(p: Mut<Page>): usize {
  clear(p);
  return 0;
}
function count(p: Mut<Page>): i64 {
  clear(p);
  return 1;
}
function assigned(p: Mut<Page>): void {
  // error: this may give 'p.shape' another member, so the check that narrowed it no longer holds where it is used
  if (p.shape.kind === "text") p.shape.body = clear(p);
}
function added(p: Mut<Page>): void {
  // error: this may give 'p.shape' another member
  if (p.shape.kind === "text") p.shape.width += count(p);
}
function updated(p: Mut<Page>): void {
  // error: this may give 'p.size' another member
  if (typeof p.size !== "string") p.size += count(p);
}
function element(p: Mut<Page>): void {
  // error: this may give 'p.shape' another member
  if (p.shape.kind === "text") p.shape.lines[0] = clear(p);
}
function indexed(p: Mut<Page>): void {
  // error: this may give 'p.shape' another member
  if (p.shape.kind === "text") p.shape.lines[first(p)] = "x";
}
function read(p: Mut<Page>): void {
  // error: this may give 'p.shape' another member
  if (p.shape.kind === "text") console.log(p.shape.lines[first(p)]);
}
function present(p: Mut<Page>): void {
  // error: this may give 'p.last' another member
  if (p.last !== null) p.last.name = clear(p);
}
function variable(): void {
  let s: { name: string } | null = { name: "a" };
  const drop = (o: Mut<{ name: string } | null>): string => {
    o = null;
    return "dropped";
  };
  // error: this may give 's' another member
  if (s !== null) s.name = drop(s);
}
function main() {
  let p: Page = { shape: { kind: "gap", height: 1 }, size: 1, last: null };
  assigned(p);
  added(p);
  updated(p);
  element(p);
  indexed(p);
  read(p);
  present(p);
  variable();
}
// case: narrowing_fields_ended_by_a_method_or_an_await
// errors: 3
class Tag {
  #text: string = "t";
  get text(): string {
    return this.#text;
  }
  set text(v: string) {
    this.#text = v;
  }
}
class Shelf {
  tag: Tag | null = new Tag();
}
function strip(s: Mut<Shelf>): string {
  s.tag = null;
  return "stripped";
}
class Box {
  held: { name: string } | null = { name: "a" };
  empty(this: Mut<this>): string {
    this.held = null;
    return "emptied";
  }
  fill(this: Mut<this>): void {
    // error: this may give 'this.held' another member
    if (this.held !== null) this.held.name = this.empty();
  }
}
function relabel(): void {
  let shelf = new Shelf();
  // error: this may give 'shelf.tag' another member
  if (shelf.tag !== null) shelf.tag.text += strip(shelf);
}
async function later(b: Mut<Box>): Promise<string> {
  return b.empty();
}
async function main(): Promise<void> {
  let b = new Box();
  b.fill();
  // error: this may give 'b.held' another member
  if (b.held !== null) b.held.name = await later(b);
  relabel();
}
// case: narrowing_fields_kept_by_the_value_assigned
type Text = { kind: "text"; body: string; lines: string[] };
type Doc = { shape: Text | { kind: "gap"; height: i64 }; size: i64 | string };
function look(d: Ref<Doc>): string {
  return d.shape.kind;
}
function trim(t: Mut<Text>): string {
  return t.lines.pop() ?? "none";
}
function clear(d: Mut<Doc>): string {
  d.shape = { kind: "gap", height: 5 };
  return "cleared";
}
async function wait(s: string): Promise<string> {
  return s;
}
async function main(): Promise<void> {
  let d: Doc = {
    shape: { kind: "text", body: "b", lines: ["x", "y", "z"] },
    size: 1,
  };
  let other: Doc = { shape: { kind: "gap", height: 1 }, size: 2 };
  if (typeof d.size !== "string") d.size += d.size;
  if (d.shape.kind === "text") {
    d.shape.body = look(d);
    d.shape.body += clear(other);
    d.shape.lines[d.shape.lines.length - 2] = trim(d.shape);
    d.shape.lines[0] = await wait(d.shape.body);
    // expect: textcleared [ 'textcleared', 'z' ] 2
    console.log(d.shape.body, d.shape.lines, d.size);
    const body = clear(d);
    if (d.shape.kind === "text") d.shape.body = body;
  }
  // expect: 5
  if (d.shape.kind === "gap") console.log(d.shape.height);
}
// case: narrowing_fields_kept_by_an_element_assigned
// expect: [ 'z!', 'y' ]
// expect: [ { n: 12 } ]
// expect: [ 7, 7 ]
// expect: oldb
type Row = { n: i64 };
type Held = {
  names: string[] | null;
  rows?: Row[];
  mixed: i64[] | string;
  label: string;
};
function relabel(h: Mut<Held>): string {
  h.label = "a";
  return "b";
}
function main(): void {
  let h: Held = {
    names: ["a", "b"],
    rows: [{ n: 1 }],
    mixed: [1, 2],
    label: "old",
  };
  if (h.names !== null) {
    h.names[0] = "z";
    h.names[1] = "y";
    h.names[0] += "!";
  }
  console.log(h.names);
  if (h.rows !== undefined) {
    h.rows[0].n = 5;
    h.rows[0] = { n: h.rows[0].n + 6 };
    h.rows[0].n++;
    console.log(h.rows);
  }
  if (typeof h.mixed !== "string") {
    h.mixed[0] = 7;
    h.mixed[1] = h.mixed[0];
    console.log(h.mixed);
  }
  if (h.label !== "") h.label += relabel(h);
  console.log(h.label);
}
// case: narrowing_fields_ended_before_a_call_in_the_place_runs
// error: this may give 'this.u' another member
class Row {
  t: i64 = 1;
}
class View {
  row: Row = new Row();
  at(this: Mut<this>): Mut<Row> {
    return this.row;
  }
}
type U = { kind: "x"; v: View } | { kind: "y"; a: string; b: i64 };
class Holder {
  u: U = { kind: "x", v: new View() };
  next(this: Mut<this>): i64 {
    this.u = { kind: "y", a: "hello", b: 6 };
    return 5;
  }
  go(this: Mut<this>): void {
    if (this.u.kind === "x") this.u.v.at().t = this.next();
  }
}
function main(): void {
  let h = new Holder();
  h.go();
}
// case: field_of_its_own_nullable_type_checked_for_null
type Link = { v: string; next: Link } | null;

function chain(n: i64): Link {
  if (n === 0) return null;
  return { v: `n${n}`, next: chain(n - 1) };
}

function early(t: Ref<Link>): string {
  if (t === null) return "-";
  if (t.next === null) return t.v;
  return `${t.v} ${early(t.next)}`;
}

function chosen(t: Ref<Link>): string {
  if (t === null) return "-";
  return `(${t.v} ${t.next === null ? "end" : chosen(t.next)})`;
}

function switched(t: Ref<Link>): i64 {
  if (t === null) return 0;
  switch (t.next) {
    case null:
      return 1;
    default:
      return 1 + switched(t.next);
  }
}

function negated(t: Ref<Link>): i64 {
  if (t !== null && t.next !== null) return 1 + negated(t.next);
  return t === null ? 0 : 10;
}

function extend(t: Mut<Link>): void {
  if (t === null) return;
  if (t.next === null) t.next = { v: "added", next: null };
}

class Holder {
  link: Link;
  constructor(link: Link) {
    this.link = link;
  }
  rest(): string {
    if (this.link === null) return "none";
    if (this.link.next === null) return "one";
    return early(this.link.next);
  }
}

async function later(t: Link): Promise<string> {
  await Promise.resolve(1);
  if (t === null) return "-";
  if (t.next === null) return "last";
  return t.next.v;
}

async function main() {
  const three = chain(3);
  console.log(early(three), chosen(three), switched(three), negated(three));
  let one = chain(1);
  const last = (): string =>
    one !== null && one.next === null ? "last" : "more";
  console.log(last(), new Holder(chain(1)).rest(), new Holder(chain(3)).rest());
  extend(one);
  console.log(early(one));
  console.log(await later(chain(1)), await later(chain(2)));
  let count = 0;
  let at = chain(4);
  while (at !== null) {
    count += 1;
    if (at.next === null) break;
    at = at.next;
  }
  console.log(count);
}
// expect: n3 n2 n1 (n3 (n2 (n1 end))) 3 12
// expect: last one n2 n1
// expect: n1 added
// expect: last n1
// expect: 4

// case: recursive_field_with_null_among_its_members
type Tree = { l: Tree; r: Tree; op: string } | string | null;
type Left = { right: Right; n: string } | null;
type Right = { left: Left; m: string } | null;
type Mixed = { next: Mixed | string; v: i64 } | null;
type Cons<T> = { v: T; next: Cons<T> } | null;

function text(t: Ref<Tree>): string {
  if (t === null) return "?";
  if (typeof t === "string") return t;
  if (t.l === null && t.r === null) return t.op;
  if (t.l === null) return t.op + text(t.r);
  return text(t.l) + t.op + text(t.r);
}

function lefts(t: Ref<Left>): string {
  if (t === null) return ".";
  if (t.right === null) return `${t.n}|`;
  return t.n + rights(t.right);
}

function rights(t: Ref<Right>): string {
  if (t === null) return ".";
  if (t.left === null) return `${t.m}|`;
  return t.m + lefts(t.left);
}

function mixed(t: Ref<Mixed>): i64 {
  if (t === null) return 0;
  if (t.next === null) return t.v;
  if (typeof t.next === "string") return 100;
  return t.v + mixed(t.next);
}

function size<T>(t: Ref<Cons<T>>): i64 {
  if (t === null) return 0;
  if (t.next === null) return 1;
  return 1 + size(t.next);
}

function main() {
  const op: Tree = { l: null, r: null, op: "nop" };
  console.log(text({ l: "a", r: { l: null, r: "b", op: "-" }, op: "+" }));
  console.log(text(op));
  console.log(
    lefts({ n: "a", right: { m: "b", left: { n: "c", right: null } } }),
  );
  console.log(lefts({ n: "a", right: { m: "b", left: null } }));
  console.log(mixed({ v: 1, next: { v: 2, next: null } }));
  console.log(mixed({ v: 1, next: "s" }));
  const words: Cons<string> = { v: "a", next: { v: "b", next: null } };
  const numbers: Cons<i64> = { v: 1, next: null };
  console.log(size(words), size(numbers));
}
// expect: a+-b
// expect: nop
// expect: abc|
// expect: ab|
// expect: 3
// expect: 100
// expect: 2 1

// case: null_field_whose_type_is_a_parameter_or_a_string
type X<T> = { k: 1; f: T | string } | { k: 2; f: null };

function g<T>(x: Ref<X<T>>): string {
  if (x.f === null) return x.k === 1 ? "one" : "two";
  return "some";
}

function main() {
  const a: X<i64 | null> = { k: 1, f: null };
  const b: X<i64 | null> = { k: 2, f: null };
  const c: X<i64 | null> = { k: 1, f: 3 };
  console.log(g<i64 | null>(a), g<i64 | null>(b), g<i64 | null>(c));
}
// expect: one two some

// case: null_field_whose_type_is_a_parameter_or_a_string_keeps_both_members
type X<T> = { k: 1; f: T | string; a: i64 } | { k: 2; f: null; other: i64 };

function g<T>(x: Ref<X<T>>): i64 {
  if (x.f === null) return x.other;
  return -1;
}

function main() {
  const a: X<i64 | null> = { k: 1, f: null, a: 4096 };
  console.log(g<i64 | null>(a));
}
// error: other

// case: null_field_bounded_param_or_string_rules_null_out
// expect: ok none
type Y<T extends i64 | boolean> =
  | { k: 1; f: T | string; a: i64 }
  | { k: 2; f: null; name: string };
function pickY<T extends i64 | boolean>(x: Ref<Y<T>>): string {
  if (x.f === null) return x.name;
  return "none";
}
function main(): void {
  const a: Y<i64> = { k: 2, f: null, name: "ok" };
  const b: Y<i64> = { k: 1, f: 5, a: 1 };
  console.log(pickY<i64>(a), pickY<i64>(b));
}

// case: field_stays_narrowed_after_leaving_branch_assigns_it
// expect: 10 20
type Boxed = { next: i64 | null };
function readAfterLeave(t: Mut<Boxed>, x: i64): i64 {
  if (t.next === null) {
    t.next = x;
    return x;
  }
  return t.next;
}
function main(): void {
  let a: Boxed = { next: null };
  let b: Boxed = { next: 20 };
  console.log(readAfterLeave(a, 10), readAfterLeave(b, 99));
}

// case: field_narrowing_through_interface_parameter
// expect: 7 0
type Node = { next: i64 | null };
interface HasNext {
  next: Node | null;
}
function readNext(h: HasNext): i64 {
  if (h.next === null) return 0;
  return h.next.next ?? 0;
}
function main(): void {
  console.log(readNext({ next: { next: 7 } }), readNext({ next: null }));
}
