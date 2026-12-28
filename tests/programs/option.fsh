// case: option
// An Option is checked with === null or === undefined, which narrow it, and an empty one
// prints null and is "undefined" to typeof.
function find(n: i64): i64 | null {
  if (n < 0) return null
  return n * 2
}
function show(x: i64 | undefined) {
  if (x === undefined) {
    print("nothing")
    return
  }
  print(x + 1)
}
function main() {
  const a = find(3)
  const b = find(-1)
  print(a, b, typeof b === "undefined", typeof a === "number", typeof a === "undefined")
  if (a !== null) print(a + 100)
  show(4)
  show(undefined)
  let c: Option<i64 | null> = null
  print(c === null, c)
  c = 7
  const e: i64 | null = c
  print(c === null, e !== null && e > 5)
  const d: boolean | null = b === null ? true : null
  print(d)
  const u: u8 | null = 200
  print(u)
}
// expect: 6 null true true false
// expect: 106
// expect: 5
// expect: nothing
// expect: true null
// expect: false true
// expect: true
// expect: 200
// case: option_chain
// '?.' reads a field or calls a method through an Option; an empty one gives an empty
// result and skips the rest of the chain, the call included. Every argument runs before
// anything prints.
type Inner = { x: i64 }
type Outer = { inner: Inner; tag?: i64 }
class Acc {
  total = 0
  add(this: Mut<this>, n: i64): i64 {
    this.total += n
    print("add ran")
    return this.total
  }
  get double(): i64 { return this.total * 2 }
}
function main() {
  const some: Outer | null = { inner: { x: 5 } }
  const none: Outer | null = null
  print(some?.inner.x, none?.inner.x, some?.tag, none?.tag)
  const sx = some?.inner.x
  print(sx ?? -1, none?.inner.x ?? -1)
  let a: Acc | null = new Acc()
  print(a?.add(3), a?.add(4), a?.double)
  let b: Acc | null = null
  print(b?.add(1), b?.double)
}
// expect: 5 null null null
// expect: 5 -1
// expect: add ran
// expect: add ran
// expect: 3 7 14
// expect: null null
// case: option_chain_narrowed
// A method called through '?.' on a narrowed variable changes the variable.
class C { n: i64 = 0; bump(this: Mut<this>) { this.n += 1 } }
class D { m: i64 = 0 }
function main() {
  let x: C | D | null = new C()
  if (x instanceof D) return
  x?.bump()
  x?.bump()
  print(x?.n)
}
// expect: 2
// case: option_chain_not_option
// '?.' reads through an Option.
type P = { x: i64 }
function main() {
  const p: P = { x: 1 }
  print(p?.x)
}
// error: '?.' reads through an Option, and this is a '{ x: i64 }', which is never empty; use '.'
// case: option_chain_reference
// A chain giving a reference gives an Option of it, which borrows what the chain read.
class C {
  n: i64 = 1
  r(): Ref<i64> { return this.n }
}
function main() {
  let o: C | null = new C()
  const x = o?.r()
  o = null
  const y: i64 = x!
  print(y)
}
// error: cannot change 'o' while 'x' borrows 'o' and is used later
// case: option_condition
// An Option isn't a condition.
function main() {
  const x: i64 | null = 1
  if (x) print(x)
}
// error: condition must be a boolean, not the Option 'i64 | null'; check it with '!== null'
// case: option_default
// '??' gives a default only when an Option is empty, and runs it only then; '!' takes the
// value out, and panics when there is none.
function find(n: i64): i64 | null {
  if (n < 0) return null
  return n
}
function loud(n: i64): i64 {
  print("default ran")
  return n
}
function main() {
  print(find(3) ?? 0, find(-1) ?? 0)
  print(find(5) ?? loud(9))
  print(find(-5) ?? loud(9))
  const both = find(-1) ?? find(2)
  print(both, find(-1) ?? find(-2))
  const w: u8 | null = null
  print(w ?? 255)
  print(find(4)!)
  print(find(-4)!)
}
// expect: 3 0
// expect: 5
// expect: default ran
// expect: 9
// expect: 2 null
// expect: 255
// expect: 4
// panic: called `Option::unwrap()` on a `None` value
// case: option_default_lend
// So would lending through '??'.
class C { n: i64 = 0 }
function set(c: Mut<C>) { c.n = 9 }
function main() {
  let o: C | null = new C()
  const d = new C()
  set(o ?? d)
  print(o?.n)
}
// error: can't lend this mutably through '??', which would lend a copy
// case: option_default_moves
// 'a ?? b' hands over what a holds.
class P { x: i64; constructor(x: i64) { this.x = x } }
export function take(p: P) { print(p.x) }
function main() {
  const o: P | null = new P(1)
  take(o ?? new P(2))
  take(o ?? new P(3))
}
// error: 'o' was moved, so it can't be used here
// case: option_default_mutate
// A mutating call through '??' would change a copy.
class C { n: i64 = 0; next(this: Mut<this>): i64 { this.n += 1; return this.n } }
function main() {
  let o: C | null = new C()
  print((o ?? new C()).next())
  print((o ?? new C()).next())
  print(o?.n)
}
// error: can't call 'next' through '??', which would change a copy
// case: option_default_nested_mutate
// So would one through nested '??'s.
class C { n: i64 = 0; next(this: Mut<this>): i64 { this.n += 1; return this.n } }
function main() {
  let o: C | null = null
  let p: C | null = new C()
  print(((o ?? p) ?? new C()).next())
  print(p?.n)
}
// error: can't call 'next' through '??', which would change a copy
// case: option_default_not_option
// '??' needs an Option on its left.
function main() {
  const n = 5
  print(n ?? 1)
}
// error: the left side of '??' is a 'i64', which is never empty
// case: option_null_equal
// Two empty values are equal.
function main() { const v: null = null; print(v === null) }
// expect: true
// case: option_null_into_value
// Only an Option can be empty.
function main() {
  const v: i64 = null
}
// error: type 'null' is not assignable to type 'i64'
// case: option_read_borrowed
// Reading through '!' and '??' on a borrowed Option is fine.
class P { x: i64; constructor(x: i64) { this.x = x } }
function look(o: Ref<P | null>): i64 { return o!.x + (o ?? new P(1)).x }
function num(o: Ref<i64 | null>): i64 { return o! + (o ?? 1) }
function main() {
  let o: P | null = new P(5)
  const d = new P(1)
  let n: i64 | null = 4
  print(look(o), num(n))
}
// expect: 10 8
// case: option_read_through
// Reading through '!' and '??' doesn't change anything, so it is allowed.
class C { n: i64 = 0; next(this: Mut<this>): i64 { this.n += 1; return this.n }; peek(): i64 { return this.n } }
type H = { c: C | null }
function look(c: Ref<C>): i64 { return c.n }
function main() {
  const o: C | null = new C()
  const d = new C()
  print(look(o!), (o ?? d).n, (o ?? d).peek(), o!.peek(), o!.n)
  const h: H = { c: new C() }
  print(look(h.c!), h.c!.peek())
  print(o?.n, d.n)
}
// expect: 0 0 0 0 0
// expect: 0 0
// expect: 0 0
// case: option_references
// Options through references: written, cleared, narrowed and read with '??'.
type P = { x: i64; o?: i64 }
function setO(p: Mut<P>, v: i64) { p.o = v }
function clear(k: Mut<i64 | null>) { k = null }
function put(k: Mut<i64 | null>, v: i64) { k = v }
function bumpIf(k: Mut<i64 | null>) { if (k !== null) k = k + 1 }
function read(k: Ref<i64 | null>): i64 { return k ?? -1 }
function main() {
  let p: P = { x: 1 }
  setO(p, 5)
  print(p.o)
  let n: i64 | null = 3
  bumpIf(n)
  print(n, read(n))
  clear(n)
  print(n, read(n))
  put(n, 8)
  print(n)
}
// expect: 5
// expect: 4 4
// expect: null -1
// expect: 8
// case: option_unchecked
// An Option's value is used once it is checked.
function main() {
  const x: i64 | null = 1
  print(x + 1)
}
// error: operator '+' can't use the Option 'i64 | null' until it is checked
// case: option_unwrap_borrowed
// 'x!' reads x, which a mutable loan forbids.
function main() {
  let o: i64 | null = 1
  const m: Mut<i64 | null> = o
  print(o!)
  m = null
  print(o)
}
// error: cannot use 'o' while 'm' borrows 'o' mutably and is used later
// case: option_unwrap_conditional_lend
// And a mutable lend of a '!' inside a '?:'.
class C { n: i64 = 0 }
function set(c: Mut<C>) { c.n = 9 }
function main() {
  let o: C | null = new C()
  set(true ? o! : new C())
  print(o?.n)
}
// error: can't lend this mutably through '!', which would lend a copy
// case: option_unwrap_lend
// Lending mutably through '!' would lend a copy.
class C { n: i64 = 0 }
function set(c: Mut<C>) { c.n = 9 }
function main() {
  let o: C | null = new C()
  set(o!)
  print(o?.n)
}
// error: can't lend this mutably through '!', which would lend a copy
// case: option_unwrap_moves
// 'x!' hands over what x holds.
class P { x: i64; constructor(x: i64) { this.x = x } }
export function take(p: P) { print(p.x) }
function main() {
  const o: P | null = new P(1)
  take(o!)
  take(o!)
}
// error: 'o' was moved, so it can't be used here
// case: option_unwrap_mutate
// A change through '!' would change a copy.
class P {
  x: i64
  constructor(x: i64) { this.x = x }
  bump(this: Mut<this>) { this.x += 1 }
}
function main() {
  const o: P | null = new P(1)
  o!.bump()
  print(o?.x)
}
// error: can't call 'bump' through '!', which would change a copy
// case: option_unwrap_nested_mutate
// A change through two '!'s would change a copy too.
class C { n: i64 = 0; next(this: Mut<this>): i64 { this.n += 1; return this.n } }
type W = { c: C | null }
function main() {
  let w: W | null = { c: new C() }
  print(w!.c!.next())
  print(w?.c?.n)
}
// error: can't call 'next' through '!', which would change a copy
// case: option_unwrap_not_option
// A '!' on a value that can't be empty is that value.
function main() {
  const n = 5
  print(n!)
}
// expect: 5
// case: option_unwrap_out_of_borrow
// '!' can't move a value out of an Option a reference borrows.
class P { x: i64; constructor(x: i64) { this.x = x } }
export function take(p: P): i64 { return p.x }
function steal(o: Ref<P | null>): i64 {
  return take(o!) + take(o!)
}
function steal2(o: Mut<P | null>): i64 {
  const a = o ?? new P(0)
  const b = o ?? new P(0)
  return a.x + b.x
}
function main() {
  let o: P | null = new P(5)
  print(steal(o), steal2(o))
  print(o?.x)
}
// errors: 2
// error: option_unwrap_out_of_borrow.fsh:5:15: error[E0202]: can't move a value out of a reference to it, which only borrows it
// error: option_unwrap_out_of_borrow.fsh:8:13: error[E0202]: can't move a value out of a reference to it, which only borrows it
// case: option_unwrap_temporary
// A temporary unwrapped with '!' may be changed.
class C { n: i64 = 0; next(this: Mut<this>): i64 { this.n += 1; return this.n } }
function make(): C | null { return new C() }
function plain(): C { return new C() }
function main() {
  print(plain().next())
  print(make()?.next())
  print(make()!.next())
}
// expect: 1
// expect: 1
// expect: 1

// case: option_object_literal_fields
type Note = { message: string; start: usize; end: usize };
function endOf(n: Note | undefined): usize { return n === undefined ? 0 : n.end; }
function main() {
  console.log(endOf({ message: "x", start: 6, end: 7 }));
  console.log(endOf(undefined));
}
// expect: 7
// expect: 0
// case: option_unwrap_element_lend
// So would lending an element of an array of Options through '!'.
type L = { v: i64 };
function bump(m: Mut<L>): void { m.v += 1; }
function main() {
  let xs: (L | undefined)[] = [{ v: 7 }];
  bump(xs[0]!);
  console.log(xs[0]!.v);
}
// error: can't lend this mutably through '!', which would lend a copy
// case: option_unwrap_narrowed_recursive_lend
// And lending a narrowed recursive optional field, which is read as a copy.
type T = { kind: "leaf"; v: i64 } | { kind: "opt"; x?: T };
function bump(m: Mut<T>): void { if (m.kind === "leaf") m.v += 1; }
function main() {
  let t: T = { kind: "opt", x: { kind: "leaf", v: 4 } };
  if (t.kind === "opt" && t.x !== undefined) bump(t.x!);
  if (t.kind === "opt" && t.x !== undefined && t.x.kind === "leaf") console.log(t.x.v);
}
// error: can be lent mutably
// case: option_chain_index
// '?.[i]' indexes what an Option holds; an empty one gives an empty result without running the
// index, and an index link chains on.
function at(i: usize): usize { print("index ran"); return i }
function main() {
  const some: i64[] | null = [1, 2, 3]
  const none: i64[] | null = null
  print(some?.[at(1)], none?.[at(0)])
  const s: string | null = "abc"
  const n: string | null = null
  print(s?.[2], n?.[0])
  const words: string[] | null = ["ab", "cde"]
  const empty: string[] | null = null
  print(words?.[1].length, empty?.[0].length)
}
// expect: index ran
// expect: 2 null
// expect: c null
// expect: 3 null
// case: option_chain_index_out_of_bounds
// A link that finds its array still checks the index.
function main() {
  const some: i64[] | null = [1]
  print(some?.[3])
}
// panic: index out of bounds: the len is 1 but the index is 3
// case: option_chain_index_move_refused
// error: out through '?.' is not supported yet, since an element is moved out of an array only as a clone
function main() {
  const some: i64[][] | null = [[1]]
  const first = some?.[0]
}
// case: option_chain_array_methods
// An array's methods are called through '?.' as other methods are; a change reaches the array the
// Option holds.
function main() {
  let some: i64[] | null = [1, 2, 3]
  let none: i64[] | null = null
  print(some?.map((x) => x * 2), none?.map((x) => x * 2))
  print(some?.includes(2), some?.indexOf(3), some?.join("-"), none?.join("-"))
  print(some?.filter((x) => x > 1).length, some?.find((x) => x > 5), some?.slice(1))
  some?.push(4)
  none?.push(4)
  print(some?.length, some?.at(-1), none?.at(0), some?.pop())
  some?.sort((a, b) => b - a)
  print(some, some?.toReversed(), some?.concat([9]))
}
// expect: [ 2, 4, 6 ] null
// expect: true 2 1-2-3 null
// expect: 2 null [ 2, 3 ]
// expect: 4 4 null 4
// expect: [ 3, 2, 1 ] [ 1, 2, 3 ] [ 3, 2, 1, 9 ]
// case: option_chain_array_helper_refused
// error: optional chains calling 'entries' on arrays are not supported yet
function main() {
  const some: i64[] | null = [1]
  const e = some?.entries()
}
// case: option_chain_generator
// An Option can't hold a generator yet, so there is none for 'g?.next()' to run.
// error: unions holding generators are not supported yet
function* count(): Generator<i64> {
  yield 1
}
function pick(on: boolean) {
  return on ? count() : null
}
function main() {
  let g = pick(true)
  console.log(g?.next())
}
// case: option_chain_dyn
// A method is called through an Option of a Dyn, changing the value the Dyn holds.
interface Shape {
  area(): i64;
  grow(this: Mut<this>, by: i64): void;
}
class Square implements Shape {
  constructor(public side: i64) {}
  area(): i64 { return this.side * this.side }
  grow(this: Mut<this>, by: i64): void { this.side += by }
}
function main() {
  let d: Dyn<Shape> | null = new Square(2)
  let none: Dyn<Shape> | null = null
  console.log(d?.area(), none?.area())
  d?.grow(1)
  none?.grow(1)
  console.log(d?.area())
}
// expect: 4 null
// expect: 9
// case: option_chain_interior
// An Atomic's, a Cell's and a Lock's methods are called through '?.' on the one the Option holds.
function main() {
  const a: Atomic<i64> | null = new Atomic(1)
  const c: Option<Cell<i64>> = new Cell(10)
  const l: Lock<i64> | null = new Lock(100)
  const none: Atomic<i64> | null = null
  console.log(a?.add(2), a?.load(), none?.load())
  c?.set(11)
  console.log(c?.get(), c?.replace(12), c?.get())
  console.log(l?.update((v) => { v += 1; return v + 0 }), l?.tryLock((v) => v + 0))
}
// expect: 1 3 null
// expect: 11 11 12
// expect: 101 101
// case: option_fallback_other_type
// A '??' whose fallback is another type gives the union of what the Option holds and the fallback.
class Named {
  constructor(public name: string) {}
}
function first(names: Ref<Named[]>, n: string): Ref<Named> | null {
  for (const x of names) if (x.name === n) return x
  return null
}
function pick(maybe: string | null, other: i64 | null): string | i64 | null {
  return maybe ?? other
}
function main() {
  const xs = [1, 2, 3]
  const found = xs.find((x) => x > 1) ?? "none"
  const missing = xs.find((x) => x > 5) ?? "none"
  console.log(found, missing, typeof found, typeof missing)
  const words = ["a" + "b", "c" + "d"]
  const w = words.find((s) => s === "cd") ?? -1
  const v = words.find((s) => s === "zz") ?? -1
  console.log(w, v, typeof w === "string", typeof v === "number")
  const named = [new Named("x"), new Named("y")]
  const name = first(named, "y") ?? false
  const none = first(named, "q") ?? false
  if (typeof name === "boolean") console.log("no name")
  else console.log(name.name)
  console.log(none)
  console.log(pick(null, null), pick(null, 4), pick("s", 4))
}
// expect: 2 none number string
// expect: cd -1 true true
// expect: y
// expect: false
// expect: null 4 s
// case: option_fallback_empty_array
// An empty array literal after '??' takes the array the Option holds, so the result is never empty.
function rolesOf(roles: string[] | null): string[] | null {
  return roles ?? []
}
function main() {
  const some: i64[] | null = null
  const xs = some ?? []
  console.log(xs.length, rolesOf(null), rolesOf(["a" + "b"]))
}
// expect: 0 [] [ 'ab' ]
// case: option_ref_fallback_nullable_place
// An Option of a reference given a nullable place as its fallback lends it, as the Option itself.
type Inner = { kind: string; n: i64 }
type Outer = { kind: string; callee: Inner }
function keeper(e: Ref<Outer>, object: Ref<Inner> | undefined): i64 {
  const k = object ?? (e.callee.kind === "super" ? e.callee : undefined)
  if (k === undefined) return 0
  return k.n
}
function main() {
  const o: Outer = { kind: "call", callee: { kind: "super", n: 3 } }
  const p: Outer = { kind: "call", callee: { kind: "name", n: 4 } }
  console.log(keeper(o, undefined), keeper(p, undefined), keeper(p, o.callee))
  console.log(o.callee.n)
}
// expect: 3 0 3
// expect: 3
// case: nullish_literal_choices
// A `?:` or match of only literals takes the number type the Option holds, as one literal does.
// expect: 2 1.5 7 4
// expect: 5 2 5 5
function n(k: i64): i32 | null {
  return k > 0 ? 5 : null;
}
function main(): void {
  for (const k of [0, 1]) {
    const one: i32 = n(k) ?? (k > 5 ? 1 : 2);
    const two: f64 = (k > 0 ? null : 1.5) ?? (k > 5 ? 1 : 2);
    const three: i32 | string = n(k) ?? (k > 0 ? 6 : 7);
    const four: i32 =
      n(k) ??
      match (k) {
        case 0 => 4,
        case _ => 3,
      };
    console.log(one, two, three, four);
  }
}

// case: or_else_choice_with_one_side_that_fits
// expect: 5 q 8
// expect: null four 7
// expect: x q x
// expect: a b q a
// expect: made q given
// expect: b2 q a0
type Tagged = { k: "a" | "b"; l: string[] };

class Named {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
}

function number(u: i32 | null, c: boolean, s: string): string {
  const r = u ?? (c ? 5 : s);
  return `${r}`;
}

function empty(u: u8 | null, c: boolean): string {
  const r = u ?? (c ? null : "four");
  return r === null ? "null" : `${r}`;
}

function literal(u: "x" | null, c: boolean, s: string): string {
  return u ?? (c ? "x" : s);
}

function nested(u: "a" | "b" | null, c: boolean, d: boolean, s: string): string {
  return u ?? (c ? (d ? "a" : "b") : s);
}

function instance(u: Named | null, c: boolean, s: string): string {
  const r = u ?? (c ? new Named("made") : s);
  return typeof r === "string" ? r : r.name;
}

function object(u: Tagged | null, c: boolean, s: string): string {
  const r = u ?? (c ? { k: "b", l: [s + "1", s + "2"] } : s);
  return typeof r === "string" ? r : `${r.k}${r.l.length}`;
}

function main(): void {
  console.log(number(null, true, "q"), number(null, false, "q"), number(8, true, "q"));
  console.log(empty(null, true), empty(null, false), empty(7, true));
  console.log(literal(null, true, "q"), literal(null, false, "q"), literal("x", true, "q"));
  console.log(
    nested(null, true, true, "q"),
    nested(null, true, false, "q"),
    nested(null, false, true, "q"),
    nested("a", false, true, "q"),
  );
  console.log(
    instance(null, true, "q"),
    instance(null, false, "q"),
    instance(new Named("given"), true, "q"),
  );
  console.log(
    object(null, true, "q"),
    object(null, false, "q"),
    object({ k: "a", l: [] }, true, "q"),
  );
}

// case: or_else_choice_of_unlike_values
// Each side of a choice after `??` keeps its own type beside the others: a class, a reference, a
// `Dyn` and a string.
// expect: nab ab ab
// expect: ab q w
// expect: ab w ab w
// expect: Q4 q dyn
type Short = string & MaxLength<60>;

class Named {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
}

class Tagged extends Named {
  tag: string;
  constructor(name: string) {
    super(name);
    this.tag = name + "m";
  }
}

class Other {
  text: string;
  constructor(text: string) {
    this.text = text;
  }
}

interface Shape {
  area(): i64;
}

class Square implements Shape {
  side: i64;
  constructor(side: i64) {
    this.side = side;
  }
  area(): i64 {
    return this.side;
  }
}

class Label implements Shape {
  text: string;
  constructor(text: string) {
    this.text = text;
  }
  area(): i64 {
    return this.text.length as i64;
  }
}

function moved(u: Short | null, c: boolean, v: Short, a: Named): string {
  const r = u ?? (c ? a : v);
  return typeof r === "string" ? r : r.name;
}

function classes(u: Named | null, c: boolean, s: string): string {
  const r = u ?? (c ? new Tagged(s) : new Other(s));
  return r instanceof Named ? r.name : r.text;
}

function lent(u: Ref<Named> | null, c: boolean, a: Ref<Named>, w: string): string {
  const r = u ?? (c ? a : w);
  return typeof r === "string" ? r : r.name;
}

function found(xs: Ref<Map<string, Named>>, c: boolean, w: string): string {
  const r = xs.get("z") ?? (c ? new Named("ab") : w);
  return typeof r === "string" ? r : r.name;
}

function boxed(u: Dyn<Shape> | null, c: boolean, s: string): string {
  const r = u ?? (c ? new Square(4) : s);
  return typeof r === "string" ? r : r instanceof Square ? `Q${r.side}` : "dyn";
}

function main(): void {
  const v = "ab".slice(0, 2) as Short;
  console.log(
    moved(null, true, v, new Named("n" + v)),
    moved(null, false, v, new Named("n")),
    moved(v, false, v, new Named("n")),
  );
  console.log(classes(null, true, "ab"), classes(null, false, "q"), classes(new Named("w"), false, "q"));
  const a = new Named("ab");
  const none = new Map<string, Named>();
  console.log(lent(null, true, a, "w"), lent(null, false, a, "w"), found(none, true, "w"), found(none, false, "w"));
  console.log(boxed(null, true, "q"), boxed(null, false, "q"), boxed(new Label("abc"), false, "q"));
}
