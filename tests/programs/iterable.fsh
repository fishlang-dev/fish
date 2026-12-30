// case: iterable_method_call
class Bag {
  items: i64[] = [1, 2, 3];
  *[Symbol.iterator](): Generator<i64> { for (const x of this.items) yield x; }
}
function main() {
  const b = new Bag();
  console.log(b[Symbol.iterator]().map((x) => x * 10).toArray());
  let it = b[Symbol.iterator]();
  console.log(it.next());
  console.log(b[Symbol.iterator]().filter((x) => x > 1).toArray());
}
// expect: [ 10, 20, 30 ]
// expect: { done: false, value: 1 }
// expect: [ 2, 3 ]
// case: iterable_plain_method
class Pair {
  a: string = "x";
  b: string = "y";
  *both(): Generator<string> { yield this.a; yield this.b; }
  [Symbol.iterator](): Generator<string> { return this.both(); }
}
function main() {
  const p = new Pair();
  console.log(p[Symbol.iterator]().toArray());
}
// expect: [ 'x', 'y' ]
// case: iterable_missing_method
class Plain { n: i64 = 1; }
function main() {
  const p = new Plain();
  console.log(p[Symbol.iterator]().toArray());
}
// error: 'Plain' has no method '[Symbol.iterator]'
// case: iterable_quoted_name
class Bag {
  "[Symbol.iterator]"(): Generator<i64> { return [1].values(); }
}
function main() {}
// error: E0120
// case: iterable_for_of
class Bag {
  items: string[] = [];
  add(this: Mut<this>, s: string) { this.items.push(s); }
  *[Symbol.iterator](): Generator<string> { for (const s of this.items) yield s; }
}
function show(b: Ref<Bag>) {
  for (const s of b) console.log("ref", s);
}
function main() {
  let b = new Bag();
  b.add("a");
  b.add("b");
  for (const s of b) console.log(s);
  show(b);
  b.add("c");
  console.log([...b]);
  console.log(Array.from(b));
  console.log(Array.from(b, (s) => s + "!"));
  console.log([..."x", ...b].length);
}
// expect: a
// expect: b
// expect: ref a
// expect: ref b
// expect: [ 'a', 'b', 'c' ]
// expect: [ 'a', 'b', 'c' ]
// expect: [ 'a!', 'b!', 'c!' ]
// expect: 4
// case: iterable_inherited
class Base {
  n: i64 = 2;
  *[Symbol.iterator](): Generator<i64> { for (let i = 0; i < this.n; i++) yield i; }
}
class Derived extends Base {
  label: string = "d";
}
function main() {
  const d = new Derived();
  for (const i of d) console.log(d.label, i);
}
// expect: d 0
// expect: d 1
// case: iterable_changed_while_looping
class Bag {
  items: i64[] = [1];
  add(this: Mut<this>, n: i64) { this.items.push(n); }
  *[Symbol.iterator](): Generator<i64> { for (const x of this.items) yield x; }
}
function main() {
  let b = new Bag();
  for (const x of b) b.add(x);
}
// error: 8:22: error[E0203]: cannot mutably lend 'b' while a 'for...of' loop borrows 'b'
// case: iterable_temporary
class Bag {
  items: string[] = [];
  constructor(s: string) { this.items.push(s); }
  *[Symbol.iterator](): Generator<string> { for (const s of this.items) yield s; }
}
function main() {
  for (const s of new Bag("a" + 1)) console.log(s);
}
// error: 7:19: error[E0204]: 'for...of' would keep borrowing this temporary
// case: iterable_temporary_spread
class Bag {
  items: string[] = [];
  constructor(s: string) { this.items.push(s); }
  *[Symbol.iterator](): Generator<string> { for (const s of this.items) yield s; }
}
function main() {
  console.log([...new Bag("a" + 1)]);
  console.log(Array.from(new Bag("b" + 2)));
}
// expect: [ 'a1' ]
// expect: [ 'b2' ]
// case: iterable_generic_class
class Stack<T> {
  items: T[] = [];
  push(this: Mut<this>, x: T) { this.items.push(x); }
  *[Symbol.iterator](): Generator<T> { for (let i = this.items.length; i > 0; i--) yield this.items[i - 1]!.clone(); }
}
class Ids {
  ids: i64[] = [4, 5];
  [Symbol.iterator](): Generator<i64> { return this.ids.values(); }
}
function main() {
  let s = new Stack<string>();
  s.push("a"); s.push("b");
  for (const x of s) console.log(x);
  const m: Mut<Stack<string>> = s;
  for (const x of m) console.log("m", x);
  const ids = new Ids(); for (const i of ids) console.log(i);
  console.log([...new Ids()]);
}
// expect: b
// expect: a
// expect: m b
// expect: m a
// expect: 4
// expect: 5
// expect: [ 4, 5 ]
// case: iterable_parameter
class Bag {
  items: string[] = ["p", "q"];
  *[Symbol.iterator](): Generator<string> { for (const s of this.items) yield s; }
}
function* gen(): Generator<string> { yield "g1"; yield "g2"; }
function count(xs: Iterable<string>): i64 {
  let n = 0;
  for (const x of xs) { console.log(x); n++; }
  return n;
}
function main() {
  const arr = ["a", "b"];
  console.log(count(arr));
  const set = new Set<string>(["s"]);
  console.log(count(set));
  console.log(count(gen()));
  const b = new Bag();
  console.log(count(b));
  console.log(count("hé"));
}
// expect: a
// expect: b
// expect: 2
// expect: s
// expect: 1
// expect: g1
// expect: g2
// expect: 2
// expect: p
// expect: q
// expect: 2
// expect: h
// expect: é
// expect: 2
// case: iterable_interface_and_iterator_types
interface Numbers {
  [Symbol.iterator](): Iterator<i64>;
}
class Evens implements Numbers {
  n: i64 = 3;
  *[Symbol.iterator](): IterableIterator<i64> { for (let i = 0; i < this.n; i++) yield i * 2; }
}
class Table {
  names: string[] = ["x", "y"];
  *keys(): IterableIterator<string> { for (const n of this.names) yield n; }
  [Symbol.iterator](): IterableIterator<string> { return this.keys(); }
}
function total(ns: Ref<Numbers>): i64 {
  let t = 0;
  for (const n of ns) t += n;
  return t;
}
function size<T>(xs: Ref<Iterable<T>>): i64 {
  let n = 0;
  for (const _x of xs) n++;
  return n;
}
function main() {
  const e = new Evens();
  console.log(total(e));
  const t = new Table();
  for (const k of t) console.log(k);
  console.log(size(t), size([1, 2, 3]), size(new Map<string, i64>([["a", 1]])), size(e));
}
// expect: 6
// expect: x
// expect: y
// expect: 2 3 1 3
// case: iterable_parameter_not_iterable
function count(xs: Iterable<string>): i64 {
  let n = 0;
  for (const _x of xs) n++;
  return n;
}
function main() {
  console.log(count(5));
}
// error: 7:21: error[E0101]: argument of type 'i64' is not assignable to parameter of type 'Iterable<string>'
// case: iterable_parameter_wrong_element
function count(xs: Iterable<string>): i64 {
  let n = 0;
  for (const _x of xs) n++;
  return n;
}
function main() {
  console.log(count([1, 2]));
}
// error: it gives 'i64', not 'string'
// case: iterable_parameter_spread
function all(xs: Iterable<string>): string[] {
  return [...xs];
}
function main() {
  console.log(all(["a"]));
}
// expect: [ 'a' ]
// case: iterable_parameter_array_from
class Bag {
  items: string[] = ["p", "q"];
  *[Symbol.iterator](): Generator<string> { for (const s of this.items) yield s; }
}
function* gen(): Generator<i64> { yield 1; yield 2; }
function listed<T>(xs: Iterable<T>): T[] {
  return Array.from(xs);
}
function doubled(xs: Iterable<i64>): i64[] {
  return Array.from(xs, (x) => x * 2);
}
function spread(xs: Ref<Iterable<string>>): string[] {
  return ["<", ...xs, ">"];
}
function lent(xs: Ref<Iterable<string>>): string[] {
  return Array.from(xs);
}
function main() {
  console.log(listed(["a", "b"]), listed(gen()), listed(new Set<i64>([3, 4])), listed("hé"));
  console.log(doubled([5, 6]), doubled(gen()));
  const b = new Bag();
  console.log(listed(b));
  const words = ["x", "y"];
  console.log(spread(words), lent(words), words.length);
}
// expect: [ 'a', 'b' ] [ 1, 2 ] [ 3, 4 ] [ 'h', 'é' ]
// expect: [ 10, 12 ] [ 2, 4 ]
// expect: [ 'p', 'q' ]
// expect: [ '<', 'x', 'y', '>' ] [ 'x', 'y' ] 2
// case: iterable_return_type
function* letters(): Generator<string> { yield "a"; yield "b"; }
function source(): Iterable<string> { return letters(); }
function main() {
  for (const s of source()) console.log(s);
}
// expect: a
// expect: b
// case: iterable_generic_class_in_generic_function
class Wrap<T> {
  items: T[] = [];
  push(this: Mut<this>, x: T) { this.items.push(x); }
  *[Symbol.iterator](): Generator<T> { for (const x of this.items) yield x.clone(); }
}
function cnt<T>(w: Ref<Wrap<T>>): i64 { let n = 0; for (const _ of w) n++; for (const _ of w[Symbol.iterator]()) n++; return n; }
function main() {
  let a = new Wrap<i64>(); a.push(1);
  console.log(cnt(a));
}
// expect: 2
// case: generator_method_of_generic_class_in_generic_function
class Wrap<T> {
  items: T[] = [];
  push(this: Mut<this>, x: T) { this.items.push(x); }
  *each(): Generator<T> { for (const x of this.items) yield x.clone(); }
}
function cnt<T>(w: Ref<Wrap<T>>): i64 { let n = 0; for (const _ of w.each()) n++; return n; }
function main() {
  let a = new Wrap<i64>(); a.push(1);
  console.log(cnt(a));
}
// expect: 1
// case: iterable_parameter_owns_each_value
class P { n: i64 = 0; constructor(n: i64) { this.n = n; } }
class Ps { *[Symbol.iterator](): Generator<P> { yield new P(4); } }
function collect(xs: Iterable<P>): P[] {
  let out: P[] = [];
  for (const x of xs) out.push(x);
  return out;
}
function* g(): Generator<P> { yield new P(3); }
function main() {
  console.log(collect(g()));
  const ps = new Ps();
  console.log(collect(ps));
}
// expect: [ P { n: 3 } ]
// expect: [ P { n: 4 } ]
// case: iterable_infers_from_class
class Stack<T> {
  items: T[] = [];
  push(this: Mut<this>, x: T) { this.items.push(x); }
  *[Symbol.iterator](): Generator<T> { for (const x of this.items) yield x.clone(); }
}
class Rev<T> {
  items: T[] = [];
  push(this: Mut<this>, x: T) { this.items.push(x); }
  *[Symbol.iterator](): Generator<T> { for (let i = this.items.length; i > 0; i--) yield this.items[i-1]!.clone(); }
}
class Base { *[Symbol.iterator](): Generator<string> { yield "base"; } }
class Over extends Base { *[Symbol.iterator](): Generator<string> { yield "over"; } }
function show<T>(xs: Ref<Iterable<T>>) {
  for (const x of xs) console.log(x);
}
function* g(): Generator<i64> { yield 7; }
function main() {
  let a = new Stack<i64>(); a.push(1); a.push(2);
  let s = new Stack<string>(); s.push("x"); s.push("y");
  let r = new Rev<i64>(); r.push(1); r.push(2);
  show(a); show(s); show(r);
  show([3, 4]); show(new Map<string, i64>([["k", 1], ["j", 2]])); show("a😀b"); show(new Set<i64>([9, 8]));
  const b = new Base(); const o = new Over(); show(b); show(o);




}
// expect: 1
// expect: 2
// expect: x
// expect: y
// expect: 2
// expect: 1
// expect: 3
// expect: 4
// expect: [ 'k', 1 ]
// expect: [ 'j', 2 ]
// expect: a
// expect: 😀
// expect: b
// expect: 9
// expect: 8
// expect: base
// expect: over
// case: iterable_string_literals
type Dir = "n" | "s";
function count(xs: Iterable<string>): i64 { let n = 0; for (const _x of xs) n++; return n; }
function opt(xs: Iterable<i64 | null>): i64 { let n = 0; for (const _x of xs) n++; return n; }
function main() {
  const ds: Dir[] = ["n", "s"];
  console.log(count(ds));


}
// expect: 2
// case: iterable_ref_generator
function* g(): Generator<i64> { yield 1; }
function show(xs: Ref<Iterable<i64>>) { for (const x of xs) console.log(x); }
function main() {
  let b = g();
  show(b);
}
// error: 5:8: error[E0206]: an 'Iterable' parameter is looped over, which advances a generator

// case: iterable_generic_class_handing_on_a_generator
// expect: a 1
// expect: b 2
// expect: 2
class Pairs<K, V> {
  keys: K[] = [];
  vals: V[] = [];
  *entries(): IterableIterator<[K, V]> {
    for (let i = 0; i < this.keys.length; i++) yield [this.keys[i]!.clone(), this.vals[i]!.clone()];
  }
  [Symbol.iterator](): IterableIterator<[K, V]> {
    return this.entries();
  }
}
function main() {
  let p = new Pairs<string, i64>();
  p.keys.push("a");
  p.vals.push(1);
  p.keys.push("b");
  p.vals.push(2);
  for (const [k, v] of p) console.log(k, v);
  console.log(p[Symbol.iterator]().toArray().length);
}

// case: iterable_generic_class_handing_on_a_generator_of_instances
// expect: a 1
// expect: b 2
class Key {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
}
class Pairs<K, V> {
  keys: K[] = [];
  vals: V[] = [];
  *entries(): IterableIterator<[K, V]> {
    for (let i = 0; i < this.keys.length; i++) yield [this.keys[i]!.clone(), this.vals[i]!.clone()];
  }
  [Symbol.iterator](): IterableIterator<[K, V]> {
    return this.entries();
  }
}
function show(p: Ref<Pairs<Key, i64>>) {
  for (const [k, v] of p) console.log(k.name, v);
}
function main() {
  let p = new Pairs<Key, i64>();
  p.keys.push(new Key("a"));
  p.vals.push(1);
  p.keys.push(new Key("b"));
  p.vals.push(2);
  show(p);
}
// case: iterable_gives_itself
class R {
  i: i64 = 0;
  next(this: Mut<this>): i64 | undefined {
    this.i += 1;
    return this.i < 4 ? this.i : undefined;
  }
  [Symbol.iterator](): R { return new R(); }
}
function main() {
  for (const x of new R()) console.log(x);
}
// error: 10:19: error[E0119]: '[Symbol.iterator]' of 'R' has to give a generator, not 'R'
// error: write it as one, as in '*[Symbol.iterator](): Generator<string>
// case: iterable_gives_this
class R {
  i: i64 = 0;
  next(this: Mut<this>): i64 | null {
    this.i += 1;
    return this.i < 4 ? this.i : null;
  }
  [Symbol.iterator](this: Mut<this>): Mut<this> { return this; }
}
function main() {
  let r = new R();
  for (const x of r) console.log(x);
}
// error: error[E0119]: '[Symbol.iterator]' of 'R' has to give a generator, not 'Mut<R>'
// case: iterable_two_give_each_other
class A {
  [Symbol.iterator](): B { return new B(); }
}
class B {
  [Symbol.iterator](): A { return new A(); }
}
function main() {
  for (const x of new A()) console.log(x);
}
// error: error[E0119]: '[Symbol.iterator]' of 'A' has to give a generator, not 'B'
// case: iterable_generic_gives_itself
class Box<T> {
  x: T;
  constructor(x: T) { this.x = x; }
  [Symbol.iterator](): Box<T> { return new Box(this.x.clone()); }
}
function main() {
  for (const x of new Box("a")) console.log(x);
}
// error: error[E0119]: '[Symbol.iterator]' of 'Box<string>' has to give a generator, not 'Box<string>'
// case: iterable_inherited_gives_itself
class R {
  i: i64 = 0;
  next(this: Mut<this>): i64 | undefined {
    this.i += 1;
    return this.i < 4 ? this.i : undefined;
  }
  [Symbol.iterator](): R { return new R(); }
}
class Q extends R {}
function main() {
  for (const x of new Q()) console.log(x);
}
// error: error[E0119]: '[Symbol.iterator]' of 'Q' has to give a generator, not 'R'
// case: iterable_interface_gives_itself
interface Loop {
  [Symbol.iterator](): Loop;
}
function all(l: Loop): void {
  console.log([...l]);
}
function main() {}
// error: has to give a generator, not 'Loop'
// case: iterable_gives_a_class_with_next
class Cursor {
  i: i64 = 0;
  next(this: Mut<this>): i64 | undefined { return undefined; }
}
class Bag {
  [Symbol.iterator](): Cursor { return new Cursor(); }
}
function main() {
  console.log(Array.from(new Bag()));
}
// error: error[E0119]: '[Symbol.iterator]' of 'Bag' has to give a generator, not 'Cursor'
// case: iterable_spread_gives_itself
class R {
  i: i64 = 0;
  next(this: Mut<this>): i64 | undefined {
    this.i += 1;
    return this.i < 4 ? this.i : undefined;
  }
  [Symbol.iterator](): R { return new R(); }
}
function main() {
  console.log([...new R()]);
}
// error: error[E0119]: '[Symbol.iterator]' of 'R' has to give a generator, not 'R'
// case: iterable_from_gives_itself
class R {
  i: i64 = 0;
  next(this: Mut<this>): i64 | undefined {
    this.i += 1;
    return this.i < 4 ? this.i : undefined;
  }
  [Symbol.iterator](): R { return new R(); }
}
function main() {
  console.log(Iterator.from(new R()).toArray());
}
// error: error[E0119]: '[Symbol.iterator]' of 'R' has to give a generator, not 'R'
// case: iterable_yield_star_gives_itself
class R {
  i: i64 = 0;
  next(this: Mut<this>): i64 | undefined {
    this.i += 1;
    return this.i < 4 ? this.i : undefined;
  }
  [Symbol.iterator](): R { return new R(); }
}
function* all(): Generator<i64> { yield* new R(); }
function main() {
  for (const x of all()) console.log(x);
}
// error: error[E0119]: '[Symbol.iterator]' of 'R' has to give a generator, not 'R'
// case: iterable_pattern_gives_itself
class R {
  i: i64 = 0;
  next(this: Mut<this>): i64 | undefined {
    this.i += 1;
    return this.i < 4 ? this.i : undefined;
  }
  [Symbol.iterator](): R { return new R(); }
}
function main() {
  for (const [a, b] of new R()) console.log(a, b);
}
// error: error[E0119]: '[Symbol.iterator]' of 'R' has to give a generator, not 'R'
// case: iterable_destructured_gives_itself
class R {
  i: i64 = 0;
  next(this: Mut<this>): i64 | undefined {
    this.i += 1;
    return this.i < 4 ? this.i : undefined;
  }
  [Symbol.iterator](): R { return new R(); }
}
function main() {
  const [a, b] = new R();
  console.log(a, b);
}
// error: or an array, not 'R'
// case: iterable_map_gives_itself
class R {
  i: i64 = 0;
  next(this: Mut<this>): i64 | undefined {
    this.i += 1;
    return this.i < 4 ? this.i : undefined;
  }
  [Symbol.iterator](): R { return new R(); }
}
function main() {
  console.log(new Map(new R()));
}
// error: 'new Map' takes an array of key and value pairs
// case: iterable_parameter_gives_itself
class R {
  i: i64 = 0;
  next(this: Mut<this>): i64 | undefined {
    this.i += 1;
    return this.i < 4 ? this.i : undefined;
  }
  [Symbol.iterator](): R { return new R(); }
}
function all(xs: Iterable<i64>): void {
  for (const x of xs) console.log(x);
}
function main() {
  all(new R());
}
// error: argument of type 'R' is not assignable to parameter of type 'Iterable<i64>'
