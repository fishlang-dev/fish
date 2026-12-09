// case: spread_argument
// error: '...' spreads into an array literal, or as an argument into a rest parameter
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
// error: 'push' takes 'i64' values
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
  const odd: f64[] = [1, NaN, 3];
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
