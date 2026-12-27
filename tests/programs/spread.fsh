// case: spread_argument
// error: a spread argument fills only a rest parameter
function f(a: i64, b: i64): i64 { return a + b; }
function main() {
  const xs = [1, 2];
  console.log(f(...xs));
}
// case: spread_arrays
// expect: 1,2,3,1,2 2
// expect: 1 9 3
// expect: m1,m2,x a|€|b g1,g2
// expect: 3,1 2 k,j
// expect: 3 3
// expect: only
// Spreads of arrays (cloned, or taken over when made for the spread), strings, generators,
// Maps and Sets, typed by their elements or by the array they go into.
class P { n: i64; constructor(n: i64) { this.n = n; } }
function* gen(): Generator<string> { yield "g" + 1; yield "g2"; }
function make(): string[] { return ["m" + 1, "m2"]; }
function main() {
  const a = [1, 2];
  const b = [...a, 3, ...a];
  console.log(b.join(), a.length);
  let ps = [new P(1), new P(2)];
  let qs = [...ps, new P(3)];
  qs[0].n = 9;
  console.log(ps[0].n, qs[0].n, qs.length);
  console.log([...make(), "x"].join(), [..."a€b"].join("|"), [...gen()].join());
  const m = new Map([["k", 1], ["j", 2]]);
  const s = new Set([3, 1, 3]);
  console.log([...s].join(), [...m].length, [...m.keys()].join());
  const bytes: u8[] = [1, 2];
  const more = [...bytes, 3];
  const ns: (i64 | null)[] = [...a, null];
  console.log(more.length, ns.length);
  const empty: string[] = [];
  console.log([...empty, "only"].join());
}
// case: spread_fixed_params
// error: a spread argument fills only a rest parameter, as in 'function f(...xs: T[])', since an array's length isn't known while compiling
function f(a: i64, b: i64): i64 { return a + b; } function main() { const xs = [1, 2]; console.log(f(...xs)); }
// case: spread_generator_moved
// error: 'g' was moved
function* gen(): Generator<i64> { yield 1; } function main() { let g = gen(); const xs = [...g]; g.next(); }
// case: spread_moves
// expect: 2 1
// A spread of a named array clones it, which stays usable and changes apart from the copy.
function main() {
  let xs = ["a" + 1];
  const ys = [...xs];
  xs.push("b");
  console.log(xs.length, ys.length);
}
// case: spread_number
// error: '...' spreads an array, a string, a generator, a Map, a Set or an iterable class, not 'i64'
function main() { const n = 5; console.log([...n].length); }
// case: spread_order
// expect: 1,2,3,3
// expect: 3 1 2
// expect: 1,2,0
// A spread is cloned when the literal reaches it, before a later part moves or changes it.
function eat(a: i64[]): i64 { return a.length as i64; }
function setFirst(xs: Mut<i64[]>): i64 { xs[0] = 99; return 0; }
class B { items: i64[]; constructor() { this.items = [1, 2]; } grow(this: Mut<this>): i64 { for (let i = 0; i < 100; i++) this.items.push(i); this.items = [7]; return 0; } }
function main() {
  let xs = [1, 2, 3];
  console.log([...xs, eat(xs)].join());
  let b = new B();
  const ys = [...b.items, b.grow()];
  console.log(ys.length, ys[0], ys[1]);
  let zs = [1, 2];
  console.log([...zs, setFirst(zs)].join());
}
// case: spread_push
// expect: 1,2,3,4 2,3
// expect: 0,5,1,2,3,4
// expect: 0,5,1,2,3,4,0,5,1,2,3,4
// expect: a,b,c,x,y 0
// expect: m,a
function main() {
  let xs = [1];
  const ys = [2, 3];
  xs.push(...ys, 4);
  console.log(xs.join(), ys.join());
  xs.unshift(0, ...[5]);
  console.log(xs.join());
  xs.push(...xs);
  console.log(xs.join());
  let words = ["a", "b"];
  const none: string[] = [];
  words.push(..."c", ...new Set(["x", "y"]), ...none);
  console.log(words.join(), none.length);
  let front = ["a"];
  front.unshift(..."m");
  console.log(front.join());
}
// case: spread_push_owned
// expect: 3 a b c
// expect: 2
class Item { name: string; constructor(name: string) { this.name = name; } clone(): Item { return new Item(this.name); } }
function main() {
  let items = [new Item("a")];
  const more = [new Item("b"), new Item("c")];
  items.push(...more);
  console.log(items.length, items[0].name, items[1].name, items[2].name);
  console.log(more.length);
}
// case: spread_push_wrong_type
// error: type 'string' is not assignable to type 'i64'
function main() { let xs = [1]; const ys = ["a"]; xs.push(...ys); }
// case: spread_push_const
// error: cannot push to 'xs' because it is a constant
function main() { const xs = [1]; const ys = [2]; xs.push(...ys); }
// case: spread_math
// expect: 9 1 9.5 -2
// expect: 7 -Infinity Infinity
// expect: NaN 3
function main() {
  const xs = [4, 9, 1];
  const fs: f64[] = [1.5, 9.5, -2];
  const none: f64[] = [];
  console.log(Math.max(...xs), Math.min(...xs), Math.max(...fs), Math.min(...fs));
  console.log(Math.max(...xs.slice(1, 1), 7), Math.max(...none), Math.min(...none));
  const odd: f64[] = [1, Number.NaN, 3];
  console.log(Math.max(...odd), Math.max(...[3]));
}
// case: spread_math_empty
// panic: 'Math.max' of no numbers
function main() {
  const xs: i64[] = [];
  console.log(Math.max(...xs));
}
// case: spread_math_strings
// error: 'Math.max' takes numbers, not 'string'
function main() { const xs = ["a"]; console.log(Math.max(...xs)); }
// case: spread_print
// expect: a b c
// expect: 1 2 3 x
// expect: x 1 2
// expect: x y
// expect: 
// expect: [ 1 ] [ 2, 3 ]
// expect: h i
// expect: true false
// stderr: e 1 2
function main() {
  const xs = ["a", "b", "c"];
  const ns = [1, 2];
  const none: i64[] = [];
  console.log(...xs);
  console.log(...ns, 3, "x");
  console.log("x", ...none, ...ns);
  console.log(...none, "x", ...none, "y", ...none);
  console.log(...none);
  const nested = [[1], [2, 3]];
  console.log(...nested);
  print(..."hi");
  console.log(...[true, false]);
  console.error("e", ...ns);
}
// case: spread_wider
// error: type 'string' is not assignable to type 'i64'
function main() { const xs = ["a"]; const ys: i64[] = [...xs]; }
// case: spread_replaces_a_field_with_a_disposer
// expect: 2 1 s1
// expect: drop 1
// expect: 3 2 s1
// expect: 4 5 s5
// expect: 6 9 s1
// expect: drop 6
// expect: drop 4
// expect: drop 3
// expect: drop 2
// expect: drop 1
// expect: caught
// expect: drop 7
// expect: end
class Loud {
  k: i64;
  constructor(k: i64) {
    this.k = k;
  }
  [Symbol.dispose](): void {
    console.log("drop", this.k);
  }
}
type Held = { loud: Loud; n: i64; s: string };
function held(k: i64): Held {
  return { loud: new Loud(k), n: k, s: `s${k}` };
}
function shown(h: Ref<Held>): void {
  console.log(h.loud.k, h.n, h.s);
}
function borrowed(h: Ref<Held>, loud: Loud): Held {
  return { ...h, loud };
}
function failing(): Loud throws Error {
  throw new Error("no");
}
function kept(): void {
  const a = held(1);
  const b = { ...a, loud: new Loud(2) };
  shown(b);
  const c = { ...borrowed(a, new Loud(1)), loud: new Loud(3), n: 2 };
  shown(c);
  const d = { ...a, ...{ n: 5, s: "s5" }, loud: new Loud(4) };
  shown(d);
  const e = { ...b, loud: new Loud(6), ...{ n: 9 } };
  shown(e);
}
function main(): void {
  kept();
  const f = held(7);
  try {
    const g = { ...f, loud: failing() };
    shown(g);
  } catch {
    console.log("caught");
  }
  const { loud } = f;
  {
    const _done = loud;
  }
  console.log("end");
}
// case: spread_keeps_a_field_with_a_disposer
// error: can't clone a 'Loud': it has a '[Symbol.dispose]' method
class Loud {
  k: i64 = 1;
  [Symbol.dispose](): void {
    console.log("drop", this.k);
  }
}
function main(): void {
  const a = { loud: new Loud(), n: 1 };
  const b = { ...a, n: 2 };
  console.log(b.n);
}
// case: spread_replaces_an_instance_field_with_a_disposer
// expect: 2 4 1
// expect: true 3 0 2
// expect: drop 6
// expect: 8 7
// expect: drop 8
// expect: drop 4
// expect: drop 5
// expect: drop 3
// expect: drop 2
// expect: drop 1
class Loud {
  k: i64;
  constructor(k: i64) {
    this.k = k;
  }
  [Symbol.dispose](): void {
    console.log("drop", this.k);
  }
}
class Holder {
  loud: Loud = new Loud(1);
  n: i64 = 4;
}
type Maybe = { loud: Loud | null; all: Loud[]; n: i64 };
function swapped<T>(o: Ref<{ v: T; n: i64 }>, v: T): { v: T; n: i64 } {
  return { ...o, v };
}
function main(): void {
  const h = new Holder();
  const a = { ...h, loud: new Loud(2) };
  console.log(a.loud.k, a.n, h.loud.k);
  const m: Maybe = { loud: new Loud(3), all: [new Loud(4), new Loud(5)], n: 3 };
  const b: Maybe = { ...m, loud: null, all: [] };
  console.log(b.loud === null, b.n, b.all.length, m.all.length);
  const g = swapped({ v: new Loud(6), n: 7 }, new Loud(8));
  console.log(g.v.k, g.n);
}
// case: spread_choice_of_refined_arrays
// expect: [ 'x' ] [ 'q' ]
// expect: [ 'q', 'z' ] [ 'x', 'z' ]
// expect: 3 2
// expect: [ 'x', 'y' ] [ 'q' ]
// expect: x q
// expect: [ 'k1' ] [ 'k1', 'k1' ]
// expect: [ 'q' ] [ 'w' ]
type Short = string & MaxLength<60>;
type Id = Brand<string, "Id">;
function made(c: boolean, v: Short): string[] {
  return [...(c ? ["x"] : [v])];
}
function mixed(c: boolean, v: Short): string[] {
  const r = [...(c ? [v] : ["x"]), "z"];
  return r;
}
function count(...xs: string[]): usize {
  return xs.length;
}
function passed(c: boolean, v: Short): usize {
  return count("a", ...(c ? ["x", "y"] : [v]));
}
function pushed(c: boolean, v: Short): string[] {
  const some = c ? ["x", "y"] : [v];
  let r: string[] = [];
  r.push(...some);
  return r;
}
function twice(xs: Ref<string[] | Short[]>): string[] {
  return [...xs, ...xs];
}
function whole(xs: string[] | Short[]): string[] {
  return [...xs];
}
function branded(c: boolean, v: Short, w: Id): string[] {
  return [...(c ? [v] : [w])];
}
function main() {
  const v = "q" as Short;
  console.log(made(true, v), made(false, v));
  console.log(mixed(true, v), mixed(false, v));
  console.log(passed(true, v), passed(false, v));
  console.log(pushed(true, v), pushed(false, v));
  console.log(...(true ? ["x"] : [v]), ...(false ? ["x"] : [v]));
  console.log(whole(["k" + 1]), twice(["k" + 1]));
  console.log(branded(true, v, "w" as Id), branded(false, v, "w" as Id));
}
// case: spread_choice_into_refined
// error: type 'string | string & MaxLength<60>' is not assignable to type 'string & MaxLength<60>'
type Short = string & MaxLength<60>;
function made(c: boolean, xs: string[], v: Short): Short[] {
  return [...(c ? xs : [v])];
}
function main() {
  console.log(made(true, ["x"], "q" as Short));
}
