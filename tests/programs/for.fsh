// case: for
function sum(n: i64): i64 {
  let total = 0
  for (let i = 1; i <= n; i++) total += i
  return total
}

function forever(): i64 {
  for (;;) {}
}

function main() {
  print(sum(10))
  let j = 3
  for (j = 0; j < 2; j += 1) {
    print("j", j)
  }
  print(j)
  for (let i = 0; i < 3; print("update", i++)) {}
  let runs = 0
  do {
    runs++
  } while (false)
  print(runs)
  do runs *= 2; while (runs < 50)
  print(runs)
  const x = 1
  {
    const x = 2
    print(x)
  }
  print(x)
}
// expect: 55
// expect: j 0
// expect: j 1
// expect: 2
// expect: update 0
// expect: update 1
// expect: update 2
// expect: 1
// expect: 64
// expect: 2
// expect: 1
// case: for_of_getter_part
// error: this loop would read from a value made just for it, which is gone before the loop's first pass; give the value a name first, as in 'const xs = ...;'
class G { get nested(): FixedArray<FixedArray<string, 2>, 2> { return [["a" + 1, "b" + 1], ["c" + 1, "d" + 1]]; } }
function main() {
  const g = new G();
  for (const x of g.nested[1]) console.log(x);
}
// case: for_of_getter_part_array
// error: this loop would read from a value made just for it, which is gone before the loop's first pass; give the value a name first, as in 'const xs = ...;'
class G { get arr(): string[][] { return [["e" + 1, "f" + 1]]; } }
function main() {
  const g = new G();
  for (const y of g.arr[0]) console.log(y);
}
// case: for_of_number
function main() {
  const n = 5;
  for (const x of n) console.log(x);
}
// error: 'for...of' needs an array, a Map, a Set, a string, a generator or an iterable class, not 'i64'
// case: for_of_pattern_array
// expect: 1 2
function main() { const grid: i64[][] = [[1, 2]]; for (const [a, b] of grid) console.log(a, b); }
// case: for_of_pattern_default
// expect: 1
// expect: 5 0
// expect: 3 4
// A default in a loop's pattern is taken when its part is null.
type P = { x: i64; y?: i64 };
function main() {
  const ps = [{ x: 1 }];
  for (const { x = 5 } of ps) console.log(x);
  const qs: P[] = [{ x: 5 }, { x: 3, y: 4 }];
  for (const { x, y = 0 } of qs) console.log(x, y);
}
// case: for_of_pattern_generic
// expect: a1
// expect: b2
// A loop pattern in a generic body, checked again for each instance.
function show<T>(xs: [string, T][]) {
  for (const [k, v] of xs) console.log(k);
}
function main() {
  const a: [string, i64][] = [["a" + 1, 1]];
  const b: [string, boolean][] = [["b" + 2, true]];
  show(a);
  show(b);
}
// case: for_of_pattern_let
// expect: a1 2
// expect: b 3
// expect: 1
// A let pattern's parts may change, as their own copies.
function main() {
  const xs: [string, i64][] = [["a" + 1, 1], ["b", 2]];
  for (let [k, v] of xs) {
    v = v + 1;
    console.log(k, v);
  }
  console.log(xs[0][1]);
}
// case: for_of_pattern_missing
// error: property 'z' does not exist on type '{ x: i64 }'
function main() { const ps = [{ x: 1 }]; for (const { z } of ps) console.log(z); }
// case: for_of_pattern_nested
// expect: 1 2 3
// expect: 7 a
// Nested patterns in a loop's head, each destructured in turn.
type Item = { pos: { x: i64; y: string } };
function main() {
  const ps: [[i64, i64], i64][] = [[[1, 2], 3]];
  for (const [[a, b], c] of ps) console.log(a, b, c);
  const items: Item[] = [{ pos: { x: 7, y: "a" } }];
  for (const { pos: { x, y: label } } of items) console.log(x, label);
}
// case: for_of_pattern_rest
// expect: 1 [ 2, 3 ]
// expect: 4 []
// expect: 1 { n: 2, s: 'x' }
// Rest patterns in a loop's head: the array's remaining elements, and the object's other fields.
function main() {
  const grid: i64[][] = [[1, 2, 3], [4]];
  for (const [first, ...more] of grid) console.log(first, more);
  const rows = [{ id: 1, n: 2, s: "x" }];
  for (const { id, ...rest } of rows) console.log(id, rest);
}
// case: for_await_pattern_rest
// expect: a [ 2, 3 ]
// expect: b []
// 'for await' takes the same patterns.
async function* rows(): AsyncGenerator<[string, i64[]]> {
  yield ["a", [2, 3]];
  yield ["b", []];
}
async function main() {
  for await (const [name, [...xs]] of rows()) console.log(name, xs);
}
// case: for_of_pattern_rebind
// expect: 5
// expect: 5
// A borrowed let part may be pointed elsewhere, as a let loop variable may.
class Box { n: i64; constructor(n: i64) { this.n = n; } }
function main() {
  const other = new Box(5);
  let bs: Box[] = [new Box(7)];
  for (let b of bs) { b = other; console.log(b.n); }
  let ps: [Box, string][] = [[new Box(7), "s" + ""]];
  for (let [b, s] of ps) { b = other; console.log(b.n); }
}
// case: for_of_pattern_shadow
// expect: 1
// The loop's body may declare a name its pattern binds.
function main() {
  const xs: [string, i64][] = [["a" + "", 1]];
  for (const [k, v] of xs) { const k = 1; console.log(k); }
}
// case: for_of_patterns
// expect: x1 3
// expect: y2 4
// expect: 30
// expect: 40
// expect: 14
// expect: p1 1
// expect: q2 5
// expect: a1 1
// expect: b2 2
// expect: 7 seven
// expect: 7 2 2
// Patterns in a for...of head: tuple and object elements taken apart, holes and renames, parts
// of borrowed elements borrowed so the arrays stay usable, and a generator's tuples.
class P { x: i64; y: i64; tag: string; constructor(x: i64, y: i64, tag: string) { this.x = x; this.y = y; this.tag = tag; } }
class Box { n: i64; constructor(n: i64) { this.n = n; } }
function* pairs(): Generator<[string, i64]> { yield ["a" + 1, 1]; yield ["b" + 2, 2]; }
function main() {
  const counts: [string, i64][] = [["x" + 1, 3], ["y" + 2, 4]];
  for (const [name, n] of counts) console.log(name, n);
  for (const [, n] of counts) console.log(n * 10);
  const points = [{ x: 1, y: 2 }, { x: 3, y: 4 }];
  let total = 0;
  for (const { x, y } of points) total += x * y;
  console.log(total);
  const ps = [new P(1, 2, "p" + 1), new P(5, 6, "q" + 2)];
  for (const { tag: label, x } of ps) console.log(label, x);
  for (const [k, v] of pairs()) console.log(k, v);
  const boxes: [Box, string][] = [[new Box(7), "seven"]];
  for (const [b, s] of boxes) console.log(b.n, s);
  console.log(boxes[0][0].n, counts.length, ps.length);
}
// case: for_of_ref_result
// expect: a1
// expect: b2
// expect: a1
// expect: b2
// expect: c1
// A loop over what a call returns a reference to reads it where it lives.
class Box { items: FixedArray<string, 2> = ["a" + 1, "b" + 2]; xs: string[] = ["c" + 1]; }
class H { b: Box = new Box(); get(): Ref<Box> { return this.b; } }
function pick(h: Ref<H>): Ref<Box> { return h.b; }
function main() {
  const h = new H();
  for (const x of h.get().items) console.log(x);
  for (const x of pick(h).items) console.log(x);
  for (const x of pick(h).xs) console.log(x);
}
// case: for_of_string
// expect: [a:1][é:1][€:1][😀:2][!:1] 5
// expect: a
// expect: c
// expect: xx
// expect: yy
// for...of over a string gives each code point as a string, as JavaScript's iterator does;
// break and continue work, and a let variable may change.
function main() {
  const s = "aé€😀" + "!";
  let out = "";
  let n = 0;
  for (const ch of s) {
    out += `[${ch}:${ch.length}]`;
    n++;
  }
  console.log(out, n);
  for (const c of "abc") {
    if (c === "b") continue;
    console.log(c);
  }
  let t = "xyz" + 1;
  for (let c of t) {
    if (c === "z") break;
    c = c + c;
    console.log(c);
  }
}
// case: for_of_string_changed
// expect: abcdabcd
// The loop holds its own string, so its variable may change inside it.
function main() {
  let t = "abc" + "d";
  for (const ch of t) { t = t + ch; }
  console.log(t);
}
// case: for_of_string_ref
// expect: 3
// A loop over a string reached through a reference.
function r(s: Ref<string>): i64 { let n = 0; for (const c of s) n++; return n; }
function main() {
  let t = "abc" + "";
  console.log(r(t));
}
// case: for_of_string_surrogates
// expect: 1,1,1,2,
// A lone surrogate is a code point of its own, and a pair is one character.
function main() {
  const s = "a\uD800b😀" + "";
  let lengths = "";
  for (const ch of s) lengths += `${ch.length},`;
  console.log(lengths);
}
// case: for_of_temporary_part
// error: this loop would read from a value made just for it
function mkArr(): string[][] { return [["e" + 1, "f" + 1]]; }
function main() { for (const y of mkArr()[0]) console.log(y); }
// case: for_scope
function main() {
  for (let i = 0; i < 3; i++) {}
  print(i)
}
// error: cannot find name 'i'
// case: for_of_temporary_through_as
// expect: ab
// expect: 1
// expect: cd 1
// expect: ab
// expect: ab 1
function main() {
  const xs = ["a" + "b"];
  const ys = ["c" + "d"];
  for (const s of xs.slice() as string[]) console.log(s);
  console.log(xs.length);
  for (const s of (xs.length > 1 ? xs : ys) as string[]) console.log(s, xs.length);
  for (const s of unsafe { xs.slice() }) console.log(s);
  const k = "a" + "b";
  for (const [x, v] of new Map([[k, 1]]) as Map<string, i64>) console.log(x, v);
}
// case: for_of_temporary_through_satisfies
// expect: ab
// expect: cd
// expect: 1
function main() {
  const xs = ["a" + "b"];
  const ys = ["c" + "d"];
  for (const s of xs.slice() satisfies string[]) console.log(s);
  for (const s of (xs.length > 1 ? xs : ys) satisfies string[]) console.log(s);
  console.log(xs.length);
}
// case: for_comma_heads
// expect: 0 9
// expect: 1 8
// expect: 2 7
// expect: done 3 6
// expect: 1 2
// Comma expressions in a for loop's initializer and update, and as a statement, run in order;
// `continue` still runs every part of the update.
function main() {
  let i = 0;
  let j = 0;
  for (i = 0, j = 9; i < j; i++, j--) {
    if (i === 3) break;
    if (i > 5) continue;
    console.log(i, j);
  }
  console.log("done", i, j);
  let a = 0;
  let b = 0;
  a++, b += 2;
  console.log(a, b);
}
// case: for_comma_continue
// expect: 4 4
function main() {
  let n = 0;
  let k = 0;
  for (let i = 0; i < 4; i++, k++) {
    if (i % 2 === 0) continue;
  }
  for (let i = 0; i < 4; n++, i++) continue;
  console.log(n, k);
}
// case: comma_as_a_value
// error: comma expressions used as values are not supported yet
function main() {
  let a = 0;
  const x = (a++, a);
}
// case: for_of_mut
type Counter = { name: string; count: i64 };
function main() {
  let items: Counter[] = [{ name: "a", count: 1 }, { name: "b", count: 2 }];
  for (const x of mut items) x.count++;
  for (const x of mut items) x.name += "!";
  console.log(items[0]!.name, items[0]!.count, items[1]!.name, items[1]!.count);
  let nums = [1, 2, 3];
  for (const n of mut nums) n *= 10;
  console.log(nums.join(","));
}
// expect: a! 2 b! 3
// expect: 10,20,30
// case: for_of_mut_field
class Team {
  scores: i64[] = [1, 2];
  bump(this: Mut<this>) {
    for (const s of mut this.scores) s += 1;
  }
}
function main() {
  let t = new Team();
  t.bump();
  console.log(t.scores.join(","));
}
// expect: 2,3
// case: for_of_mut_through_param
function zero(xs: Mut<i64[]>) {
  for (const x of mut xs) x = 0;
}
function main() {
  let xs = [4, 5];
  zero(xs);
  console.log(xs.join(","));
}
// expect: 0,0
// case: for_of_mut_name
function main() {
  const mut = [1, 2];
  for (const x of mut) console.log(x);
}
// expect: 1
// expect: 2
// case: for_of_mut_const
function main() {
  const xs = [1, 2];
  for (const x of mut xs) x += 1;  // error: cannot mutably borrow the elements of
}
// case: for_of_mut_shared_ref
function bump(xs: Ref<i64[]>) {
  for (const x of mut xs) x += 1;  // error: shared reference
}
function main() {
  bump([1]);
}
// case: for_of_mut_borrowed
function main() {
  let xs = [1, 2];
  for (const x of mut xs) {
    console.log(xs.length);  // error: a 'for...of' loop is changing 'xs'
    x += 1;
  }
}
// case: for_of_mut_string
function main() {
  let s = "ab";
  for (const c of mut s) console.log(c);  // error: 'for...of mut' lends the elements of an array
}
// case: for_of_outer_variable
// expect: 1
// expect: 3
// expect: last 3
// expect: b
// expect: q
// expect: 1 one
// expect: 2 two
// expect: after 2 two
// expect: 6
class Box { last: string = ""; }
function main() {
  let x = 0;
  const xs = [1, 2, 3];
  for (x of xs) {
    if (x === 2) continue;
    console.log(x);
  }
  console.log("last", x);
  let s = "none";
  const letters = ["a", "b"];
  for (s of letters) {}
  console.log(s);
  let box = new Box();
  const words = ["p", "q"];
  for (box.last of words) {}
  console.log(box.last);
  let n = 0;
  let name = "";
  const pairs: [i64, string][] = [[1, "one"], [2, "two"]];
  for ([n, name] of pairs) console.log(n, name);
  console.log("after", n, name);
  let found: i64 | null = null;
  const more = [5, 6];
  for (found of more) {}
  console.log(found);
}
// case: for_of_outer_const
function main() {
  const x = 0;
  for (x of [1, 2]) {}  // error: is a constant
}
// case: for_of_outer_owned
class P { constructor(public n: i64) {} }
function main() {
  let p = new P(0);
  const ps = [new P(1)];
  for (p of ps) {}  // error: can't move a value out of a reference to it
  console.log(p.n);
}
// case: for_over_a_part_of_what_an_rc_holds
// expect: alpha!alpha!alpha!alpha!alpha!alpha! beta!beta!beta!beta!beta!beta!beta!
// expect: gamma!gamma!gamma!gamma!gamma!gamma! 1
// expect: alpha!alpha!alpha!alpha!alpha!alpha! beta!beta!beta!beta!beta!beta!beta!
type Part = { xs: string[]; m: Map<string, i64> };
type Held = { part: Part; rows: string[][] };

function part(): Part {
  return {
    xs: ["alpha!".repeat(6), "beta!".repeat(7)],
    m: new Map([["gamma!".repeat(6), 1]]),
  };
}

function main(): void {
  const r = new Rc<Held>({ part: part(), rows: [part().xs] });
  let seen: string[] = [];
  for (const x of r.part.xs) {
    // The loop goes over what the field held as it began.
    r.update((h) => { h.part.xs = ["other".repeat(8), "other".repeat(8)]; });
    seen.push(x);
  }
  console.log(seen.join(" "));
  for (const [k, n] of r.part.m) {
    r.update((h) => { h.part.m = new Map([["other".repeat(8), 2]]); });
    console.log(k, n);
  }
  seen = [];
  for (const x of r.rows[0]) {
    r.update((h) => { h.rows = [["other".repeat(8), "other".repeat(8)]]; });
    seen.push(x);
  }
  console.log(seen.join(" "));
}
