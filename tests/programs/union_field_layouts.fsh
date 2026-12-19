// case: union_field_read_narrower
// expect: 5 p
// expect: 6 q
// expect: 5 p
// expect: 6 q
// A field each member of a union stores as another type, read as the narrower one, is converted
// from whichever member the union holds.
type NS = { names: string[]; n: i64 };
type Wide = { a: string; names: string[]; n: i64; z: string[] };
type A = { a: string; d: Wide };
type B = { d: NS; y: i64 };
function wide(): A | B { return { a: "k", d: { a: "q", names: ["p"], n: 5, z: ["z"] } }; }
function narrow(): A | B { return { d: { names: ["q"], n: 6 }, y: 3 }; }
function take(w: A | B): NS { return w.d; }
function show(x: Ref<NS>): void { console.log(x.n, x.names.join(",")); }
function main() {
  show(take(wide()));
  show(take(narrow()));
  const a = wide();
  const b = narrow();
  const c: NS = a.d;
  const d: NS = b.d;
  show(c);
  show(d);
}
// case: union_field_read_narrower_boxed
// mode: abort
// expect: P
// expect: P n
// expect: B 3
// Members too large to keep in a union that holds itself are behind pointers. Reading one leaks the
// block the read makes, which only 'mode: abort' lets pass.
type N = { p: string; q: string; r: string; s: string; t: string; kids: E[] };
type W = { a: string; p: string; q: string; r: string; s: string; t: string; kids: E[] };
type E = N | W;
type H = { d: N } | { d: W; y: i64 };
type Block = { body: Item[]; file: string; start: i64; end: i64; note: string; extra: i64 };
type Loop = { body: Item[]; file: string; start: i64; end: i64; note: string; extra: i64; again: string };
type Item = Block | Loop | string;
type Stmt = { e: Block; semi: boolean } | { e: Loop };
function wide(): H { return { d: { a: "a", p: "P", q: "q", r: "r", s: "s", t: "t", kids: [] }, y: 1 }; }
function narrow(): H { return { d: { p: "n", q: "q", r: "r", s: "s", t: "t", kids: [] } }; }
function take(h: H): N { return h.d; }
function block(s: Stmt): Block { return s.e; }
function main() {
  console.log(take(wide()).p);
  let xs: N[] = [];
  xs.push(wide().d);
  xs.push(narrow().d);
  console.log(xs.map((x) => x.p).join(" "));
  const b = block({ e: { again: "x", body: [], file: "B", start: 3, end: 4, note: "m", extra: 5 } });
  console.log(b.file, b.start);
}
// case: union_read_as_its_member_drops_the_rest
// expect: drop more
// expect: 1
// expect: 2
// A union made into one of its members drops what a member with more fields leaves.
class Res {
  k: string;
  constructor(k: string) { this.k = k; }
  [Symbol.dispose](): void { console.log(`drop ${this.k}`); }
}
type Plain = { n: i64 };
type More = { n: i64; r: Res };
function plain(u: Plain | More): Plain { return u; }
function main() {
  const a = plain({ n: 1, r: new Res("more") });
  console.log(a.n);
  console.log(plain({ n: 2 }).n);
}
// case: union_read_as_its_never_copied_member
// error: keeps only some fields of a value that is never copied
// A member that is never copied can't leave the rest behind, so the member has to be checked first.
class Res {
  k: string;
  constructor(k: string) { this.k = k; }
  [Symbol.dispose](): void { console.log(`drop ${this.k}`); }
}
type Held = { r: Res };
type Both = { r: Res; also: Res };
function held(u: Held | Both): Held { return u; }
function main() { console.log(held({ r: new Res("kept"), also: new Res("extra") }).r.k); }
