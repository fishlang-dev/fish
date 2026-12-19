// case: generic_spread_then_redundant_mark
// expect: 4 2
// A generic function giving no return type is checked as called before it is checked as written,
// and a '!' that adds nothing asks for that check in the middle of the first.
function setOf(a: string, b: Ref<string[]>): Set<string> {
  let s = new Set<string>();
  for (const x of b) s.add(a + x);
  return s;
}
function main() { console.log(total(1, ["1", "2"]), total("s", ["1"])); }
function total<T>(_v: T, b: Ref<string[]>) {
  const xs: string[] = [...setOf("k", b)];
  let t: usize = 0;
  for (let k: usize = 0; k < xs.length; k++) t += xs[k]!.length;
  return t;
}
// case: generic_method_spread_then_redundant_mark
// expect: 5
// The same in a method taking any object with the fields it reads.
function setOf(a: string, b: Ref<string[]>): Set<string> {
  let s = new Set<string>();
  for (const x of b) s.add(a + x);
  return s;
}
class A {
  go() {
    const k = new K();
    return k.total({ n: 1, m: 2 }, ["1", "2"]);
  }
}
class K {
  c: i64;
  constructor() { this.c = 0; }
  total(o: Ref<{ n: i64 }>, b: Ref<string[]>) {
    const xs = [...new Set<string>([...setOf("k", b), ...setOf("k", b)])];
    let t = o.n as usize;
    for (let k: usize = 0; k < xs.length; k++) t += xs[k]!.length;
    return t;
  }
}
function main() { console.log(new A().go()); }
// case: generic_lowered_then_redundant_mark
// expect: b:2 a1 3,4 7
// Other forms lowered while checking, before and after the '!'.
function pair(): { a: i64; b: i64 } { return { a: 3, b: 4 }; }
function main() { console.log(shown(1, ["a", "b"])); }
function shown<T>(_v: T, xs: Ref<string[]>) {
  const { a, b } = pair();
  const m = new Map<string, i64>([["a", 1], ["b", 2]]);
  let out = "";
  for (const [k, v] of m) if (k === "b") out += `${k}:${v} `;
  for (let i = 0; i < 1; i++) out += xs[0]!;
  const [first, second] = [a, b];
  const all = [...m.values()];
  out += `${all[0]!} ${first},${second}`;
  let sum = 0;
  for (const x of [...m.values(), b]) sum += x;
  return `${out} ${sum}`;
}
// case: generic_spread_then_array_pattern
// expect: 4
// expect: 6
// Taking an array apart reads each element through a '!' the compiler writes, as a field declared
// with one does.
function setOf(b: Ref<string[]>): Set<string> {
  let s = new Set<string>();
  for (const x of b) s.add(x);
  return s;
}
class H { n: string; constructor(n: string) { this.n = n; } }
class Late { n!: string; }
function two(): H[] { return [new H("a"), new H("b")]; }
function main() {
  console.log(parts(1, ["abc", "d"]));
  console.log(late(1, ["abc", "d"]));
}
function parts<T>(_v: T, b: Ref<string[]>) {
  const xs = [...setOf(b)];
  const [first, second] = two();
  return xs.length + first.n.length + second.n.length;
}
function late<T>(_v: T, b: Ref<string[]>) {
  const xs = [...setOf(b)];
  let l = new Late();
  l.n = "four";
  return xs.length + l.n.length;
}
// case: generic_per_instance_spread_then_redundant_mark
// expect: 1
// expect: 3
// A function typed by a key of its argument is checked for each call on a body of its own.
function setOf(b: Ref<string[]>): Set<string> {
  let s = new Set<string>();
  for (const x of b) s.add(x);
  return s;
}
function get<T, K extends keyof T>(v: T, k: K, b: Ref<string[]>): usize {
  const xs = [...setOf(b)];
  const w: T[K] = v[k];
  console.log(w);
  return xs[0]!.length;
}
function main() { console.log(get({ q: 1 }, "q", ["bcd"])); }
