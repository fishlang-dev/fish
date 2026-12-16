// case: union_large_members_held
// expect: f(x)(y,g:0:2:ident) call 2
// expect: if call expr;import; else callf(x)(y,g:0:2:ident) callblock if
// expect: if ident expr;import; else new1
// expect: f(x)(y,g:0:2:ident) true
// expect: one
// expect: first1
// expect: f(x) f
// expect: one1
// expect: expr if 1
// expect: expr;import;
// expect: a2
// expect: 2 import,import
// A recursive union keeps its large members behind a pointer. Nothing a program does can tell, and no block is left behind.
type Ident = { kind: "ident"; name: string };
type Call = {
  kind: "call";
  callee: Expr;
  args: Expr[];
  t1: string;
  t2: string;
  t3: string;
};
type Fn = {
  kind: "fn";
  name: string;
  params: string[];
  body: Stmt[];
  result?: Expr;
};
type Expr = Ident | Call | Fn;
type If = { kind: "if"; cond: Expr; then: Stmt; else?: Stmt };
type Import = {
  kind: "import";
  from: string;
  a: string;
  b: string;
  c: string;
  d: string;
  e: string;
  names: string[];
};
type Eval = { kind: "expr"; expr: Expr };
type Stmt = Eval | If | Import | { kind: "block"; body: Stmt[] };
type Program = { body: Stmt[]; first: Stmt | undefined };
const id = (name: string): Ident => ({ kind: "ident", name });
const call = (callee: Expr, args: Expr[]): Call => ({
  kind: "call",
  callee,
  args,
  t1: "1",
  t2: "2",
  t3: "3",
});
const imp = (from: string): Import => ({
  kind: "import",
  from,
  a: "a",
  b: "b",
  c: "c",
  d: "d",
  e: "e",
  names: ["n"],
});
function text(s: Expr): string {
  if (s.kind === "call") {
    const c = s.callee;
    return `${text(c)}(${s.args.map((a) => text(a.clone())).join()})`;
  }
  if (s.kind === "fn") {
    const r = s.result;
    return `${s.name}:${s.params.length}:${s.body.length}:${r === undefined ? "-" : r.kind}`;
  }
  return s.name;
}
function show(s: Stmt): string {
  if (s.kind === "if") {
    const other = s.else;
    return `if ${s.cond.kind} ${show(s.then)}${other === undefined ? "" : " else " + show(other)}`;
  }
  if (s.kind === "block") {
    let out = "";
    for (const t of s.body) out += t.kind + ";";
    return out;
  }
  if (s.kind === "import") return s.from + s.names.length;
  return s.expr.kind + text(s.expr);
}
const ev = (expr: Expr): Stmt => ({ kind: "expr", expr });
function lent(s: Ref<Stmt>): string {
  return s.kind === "if"
    ? s.cond.kind + lent(s.then)
    : s.kind === "expr"
      ? s.expr.kind
      : s.kind;
}
function asExpr(s: Stmt): Expr | undefined {
  if (s.kind === "expr") return s.expr;
  return undefined;
}
function findImport(p: Ref<Program>): Import | undefined {
  for (const s of p.body) if (s.kind === "import") return s.clone();
  return undefined;
}
function callees(e: Ref<Expr>): i64 {
  let n: i64 = 0;
  if (e.kind === "call") {
    n = 1 + callees(e.callee);
    for (const a of e.args) n += callees(a);
  }
  return n;
}
function strip(e: Expr): Expr {
  if (e.kind === "call") {
    const inner = e.callee;
    return inner;
  }
  return e;
}
function rename(s: Mut<Stmt>): void {
  if (s.kind === "if") {
    s.else = imp("new");
    s.cond = id("c2");
  }
}
function main(): void {
  const c: Expr = call(call(id("f"), [id("x")]), [
    id("y"),
    {
      kind: "fn",
      name: "g",
      params: [],
      body: [imp("m"), ev(id("z"))],
      result: id("r"),
    },
  ]);
  console.log(text(c.clone()), c.kind, callees(c));
  let s: Stmt = {
    kind: "if",
    cond: c.clone(),
    then: { kind: "block", body: [ev(c.clone()), imp("p")] },
    else: ev(c.clone()),
  };
  console.log(show(s.clone()), lent(s), s.kind);
  rename(s);
  console.log(show(s.clone()));
  const e1 = asExpr(ev(c.clone()));
  const e2 = asExpr(imp("q"));
  console.log(e1 === undefined ? "none" : text(e1), e2 === undefined);
  let p: Program = {
    body: [s.clone(), imp("one"), ev(c.clone())],
    first: undefined,
  };
  const found = findImport(p);
  console.log(found !== undefined ? found.from : "-");
  p.first = imp("first");
  const f = p.first;
  console.log(f !== undefined ? show(f) : "-");
  console.log(text(strip(c.clone())), text(strip(strip(c.clone()))));
  const made = p.body.find((x) => x.kind === "import");
  console.log(made !== undefined ? show(made.clone()) : "-");
  const last = p.body.pop();
  const shifted = p.body.shift();
  console.log(last?.kind, shifted?.kind, p.body.length);
  if (s.kind === "if") {
    const t = s.then;
    console.log(show(t));
  }
  let imports = [imp("a1"), imp("a2")];
  const picked = imports.pop();
  console.log(picked !== undefined ? picked.from : "-");
  const all: Stmt[] = [...p.body, ...imports.map((i): Stmt => i.clone())];
  console.log(all.length, all.map((x) => x.kind).join());
}

// case: union_large_members_narrowed
// expect: drop one
// expect: 3
// expect: drop two
// expect: one+
// expect: three 1
// expect: 2
// expect: drop three
// expect: drop four
// expect: true
// expect: drop six
// expect: 1 true
// expect: seven
// expect: wide 2
// expect: drop eight
// expect: 1
// expect: 2 g1,g2
// expect: g1
// expect: drop nine
// expect: ten
// expect: drop l
// expect: 2
// expect: 1
// expect: copy
// expect: copy
// expect: 0
// expect: end
// expect: drop r
// expect: drop eight~
// expect: drop seven
// expect: drop five
// expect: drop one+
// Narrowing a value or taking a member out of it frees the block the member was kept in.
class Handle {
  constructor(public name: string) {}
  [Symbol.dispose](this: Mut<this>): void {
    console.log("drop", this.name);
  }
}
type T =
  | { kind: "a"; n: i64 }
  | { kind: "b"; s: string }
  | { kind: "c"; l: T; r: T }
  | {
      kind: "big";
      h: Handle;
      a: string;
      b: string;
      c: string;
      d: string;
      e: string;
      f: string;
      kids: T[];
    }
  | {
      kind: "wide";
      a: string;
      b: string;
      c: string;
      d: string;
      e: string;
      f: string;
      g: string;
      h: string;
      kids: T[];
    };
type Big = Extract<T, { kind: "big" }>;
type Wide = Extract<T, { kind: "wide" }>;
const big = (name: string, kids: T[]): T => ({
  kind: "big",
  h: new Handle(name),
  a: "a",
  b: "b",
  c: "c",
  d: "d",
  e: "e",
  f: "f",
  kids,
});
const wide = (g: string, kids: T[]): T => ({
  kind: "wide",
  a: "a",
  b: "b",
  c: "c",
  d: "d",
  e: "e",
  f: "f",
  g,
  h: "h and some more text than fits inline",
  kids,
});
function count(t: Ref<T>): i64 {
  if (t.kind === "big" || t.kind === "wide") {
    let n: i64 = 1;
    for (const k of t.kids) n += count(k);
    return n;
  }
  return t.kind === "c" ? count(t.l) + count(t.r) : 1;
}
function handle(t: T): Handle | undefined {
  if (t.kind === "big") return t.h;
  return undefined;
}
function toBig(t: T): Big | undefined {
  if (t.kind === "big") return t;
  return undefined;
}
function keep(t: T, yes: boolean): T | undefined {
  if (yes) return t;
  return undefined;
}
function either(t: T): Big | Wide | undefined {
  if (t.kind === "big" || t.kind === "wide") return t;
  return undefined;
}
function relabel(t: Mut<T>): void {
  if (t.kind === "big") t.h = new Handle(t.h.name + "+");
}
async function pass(t: T): Promise<T> {
  await sleep(1);
  if (t.kind === "big") {
    const h = t.h;
    await sleep(1);
    return big(h.name + "~", []);
  }
  return t;
}
type P =
  | { kind: "a"; n: i64 }
  | { kind: "b"; s: string }
  | { kind: "c"; l: P; r: P }
  | {
      kind: "wide";
      a: string;
      b: string;
      c: string;
      d: string;
      e: string;
      f: string;
      g: string;
      h: string;
      kids: P[];
    };
type PWide = Extract<P, { kind: "wide" }>;
const pw = (g: string, kids: P[]): P => ({
  kind: "wide",
  a: "a",
  b: "b",
  c: "c",
  d: "d",
  e: "e",
  f: "f",
  g,
  h: "h and some more text than fits inline",
  kids,
});
function isWide(t: Ref<P>): t is PWide {
  return t.kind === "wide";
}
async function main(): Promise<void> {
  let t = big("one", [big("two", []), { kind: "a", n: 1 }]);
  relabel(t);
  console.log(count(t));
  const h = handle(t);
  console.log(h !== undefined ? h.name : "-");
  const b = toBig(big("three", [big("four", [])]));
  if (b !== undefined) {
    console.log(b.h.name, b.kids.length);
    const back: T = b;
    console.log(count(back));
  }
  console.log(toBig({ kind: "a", n: 2 }) === undefined);
  const k = keep(big("five", []), true)!;
  console.log(count(k), keep(big("six", []), false) === undefined);
  const as1 = keep(big("seven", []), true) as Big;
  console.log(as1.h.name);
  const e = either(wide("w", [{ kind: "a", n: 1 }]));
  if (e !== undefined) {
    const whole: T = e;
    console.log(whole.kind, count(whole));
  }
  const p = await pass(big("eight", [{ kind: "b", s: "x" }]));
  console.log(count(p));
  const xs: P[] = [
    pw("g1", []),
    { kind: "a", n: 3 },
    pw("g2", [{ kind: "a", n: 4 }]),
  ];
  const ws = xs.filter(isWide);
  console.log(ws.length, ws.map((w) => w.g).join());
  const f = xs.find(isWide);
  console.log(f !== undefined ? f.g : "-");
  let slot: T = { kind: "a", n: 9 };
  slot = big("nine", []);
  slot = wide("ten", []);
  console.log(slot.kind === "wide" ? slot.g : "-");
  let nest: T = { kind: "c", l: big("l", []), r: big("r", []) };
  if (nest.kind === "c") {
    nest.l = { kind: "a", n: 0 };
  }
  console.log(count(nest));
  const take = (): i64 => count(slot);
  console.log(take());
  for (const x of xs)
    if (x.kind === "wide") {
      const w: P = { ...x.clone(), g: "copy" };
      console.log(w.kind === "wide" ? w.g : "");
    }
  const { kids } = as1;
  console.log(kids.length);
  console.log("end");
}

// case: union_large_members_passed
// expect: t00
// expect: t10
// expect: b0 1
// expect: b1 1
// expect: l00
// expect: l10
// expect: false b0
// expect: true
// expect: m
// expect: fallback
// expect: m
// expect: m - 1
// expect: z x y true
// expect: p true true 0
// expect: true true c3
// expect: c1
// expect: c2
// expect: true
// expect: c4
// expect: s u0
// expect: 10,21
// expect: leaf again1
// expect: leaf false
// expect: t20,t10,t00
// expect: r0
// expect: r1
// expect: returned end0
// expect: 3
// expect: 2 true
// An Option of a large member makes its block only where it holds one, and a generator's result is read out of its block.
type N =
  | { kind: "leaf"; n: i64 }
  | {
      kind: "big";
      a: string;
      b: string;
      c: string;
      d: string;
      e: string;
      f: string;
      g: string;
      kids: N[];
      left?: N;
    };
type Big = Extract<N, { kind: "big" }>;
const mk = (g: string, kids: N[]): N => ({
  kind: "big",
  a: "a",
  b: "b",
  c: "c",
  d: "d",
  e: "e",
  f: "f",
  g,
  kids,
});
const mb = (g: string): Big => ({
  kind: "big",
  a: "a",
  b: "b",
  c: "c",
  d: "d",
  e: "e",
  f: "f",
  g,
  kids: [mk("k", [])],
});
function* trees(n: i64): Generator<N> {
  for (let i: i64 = 0; i < n; i++) yield mk(`t${i}`, []);
}
function* bigs(n: i64): Generator<Big> {
  for (let i: i64 = 0; i < n; i++) yield mb(`b${i}`);
}
async function* later(n: i64): AsyncGenerator<N> {
  for (let i: i64 = 0; i < n; i++) {
    await sleep(1);
    yield mk(`l${i}`, []);
  }
}
function* counted(n: i64): Generator<Big, N> {
  for (let i: i64 = 0; i < n; i++) yield mb(`r${i}`);
  return mk("end", []);
}
function grow(h: Mut<{ n: N; o: Big | undefined }>): void {
  if (h.o !== undefined) h.o.kids.push({ kind: "leaf", n: 9 });
}
function name(n: Ref<N>): string {
  return n.kind === "big" ? n.g + n.kids.length : "leaf";
}
function maybe(yes: boolean): Big | undefined {
  if (yes) return mb("m");
  return undefined;
}
function text(n: N | string): string {
  return typeof n === "string" ? n : name(n);
}
async function main(): Promise<void> {
  for (const t of trees(2)) console.log(name(t));
  for (const b of bigs(2)) console.log(b.g, b.kids.length);
  for await (const l of later(2)) console.log(name(l));
  let g = bigs(1);
  const first = g.next();
  if (first.done === false) {
    const fv = first.value;
    console.log(first.done, fv.g);
  }
  console.log(g.next().done);
  const m = maybe(true)!;
  console.log(m.g);
  const d = maybe(false) ?? mb("fallback");
  console.log(d.g);
  const d2 = maybe(true) ?? mb("fallback");
  console.log(d2.g);
  console.log(
    maybe(true)?.g ?? "-",
    maybe(false)?.g ?? "-",
    maybe(true)?.kids.length,
  );
  let xs: Big[] = [mb("x"), mb("y"), mb("z")];
  const last = xs.pop();
  const front = xs.shift();
  const at = xs.at(0);
  const none = xs.at(5);
  console.log(last?.g, front?.g, at?.g, none === undefined);
  let by = new Map<string, Big>([["p", mb("p")]]);
  const got = by.get("p");
  const miss = by.get("q");
  console.log(got?.g, miss === undefined, by.delete("p"), by.size);
  const ch = new Channel<Big>(2);
  console.log(
    ch.trySend(mb("c1")) === undefined,
    ch.trySend(mb("c2")) === undefined,
    ch.trySend(mb("c3"))?.g,
  );
  console.log(ch.tryReceive()?.g);
  const r = await ch.receive();
  console.log(r?.g);
  console.log(ch.tryReceive() === undefined);
  await ch.send(mb("c4"));
  ch.close();
  for await (const c of ch) console.log(c.g);
  console.log(text("s"), text(mk("u", [])));
  const kinds = [mk("1", []), mk("2", [mk("3", [])])].map(
    (n) =>
      match (n) {
        case { kind: "big", g, kids } => g + kids.length,
        case _ => "-",
      },
  );
  console.log(kinds.join());
  let hold: { n: N; o: N | undefined } = { n: mk("h", []), o: mk("o", []) };
  hold.o = undefined;
  hold.n = { kind: "leaf", n: 1 };
  hold.o = mb("again");
  console.log(name(hold.n), hold.o !== undefined ? name(hold.o) : "-");
  const { n: inner, ...others } = hold;
  console.log(name(inner), others.o === undefined);
  const s = [...trees(3)].toSorted((a, b) => (name(a) < name(b) ? 1 : -1));
  console.log(s.map((x) => name(x)).join());
  for (const b of counted(2)) console.log(b.g);
  let c = counted(1);
  c.next();
  const end = c.next();
  if (end.done === true) console.log("returned", name(end.value));
  let held: { n: N; o: Big | undefined } = { n: mk("x", []), o: mb("y") };
  if (held.o !== undefined) held.o.kids.push({ kind: "leaf", n: 1 });
  grow(held);
  console.log(held.o?.kids.length);
  let one: Big | undefined = mb("w");
  if (one !== undefined) one.kids.push(mk("k2", []));
  console.log(one?.kids.length, one?.left === undefined);
}

// case: union_large_members_matched
// expect: 2 0
// A match on a reference tells the members apart by the tag, as a match on a value does.
type E =
  | { kind: "int"; value: i64 }
  | { kind: "call"; callee: E; args: E[]; x1: i64; x2: i64; x3: i64; x4: i64 };
function mref(e: Ref<E>): i64 {
  return match (e) {
    case { kind: "call", args } => args.length as i64,
    case _ => 0,
  };
}
function main(): void {
  const i: E = { kind: "int", value: 4 };
  const c: E = {
    kind: "call",
    callee: i.clone(),
    args: [i.clone(), i.clone()],
    x1: 1,
    x2: 2,
    x3: 3,
    x4: 4,
  };
  console.log(mref(c), mref(i));
}
// case: union_large_members_layout
// mode: llvm
// ir: = type { i32, [5 x i64] }
// ir-not: [13 x i64]
type Tree =
  | { kind: "near"; a: i64; b: i64; c: i64; d: i64; e: i64 }
  | {
      kind: "far";
      left: Tree;
      names: string[];
      a: i64;
      b: i64;
      c: i64;
      d: i64;
      e: i64;
      f: i64;
      g: i64;
      h: i64;
      i: i64;
    };

function depth(t: Ref<Tree>): i64 {
  return t.kind === "far" ? 1 + depth(t.left) : 0;
}

function main() {
  console.log(depth({ kind: "near", a: 1, b: 2, c: 3, d: 4, e: 5 }));
}

// case: union_large_members_lent
// expect: ah1ch1 bh2 ah1 ah1ch1ah1 mh3mh3 mh3
// expect: al1 al1cl1al1 al1al1cl1al1
// expect: al2 al2cl2al2 al2al2cl2al2
// expect: al1 al1cl1al1
// expect: al2 al2cl2al2
// expect: ah1 mh3 bh2
// expect: af1 bf2bf2 mf3mf3 nf4 r
// expect: r r
// expect: 3
// expect: by2 by2by2
// expect: by2 by2
// A large member lent as a wider union is lent from where it lives, and a reference kept by name still reads it.
type A = {
  kind: "a";
  g: string;
  next: T;
  s1: string;
  s2: string;
  s3: string;
  s4: string;
  s5: string;
  s6: string;
};
type B = {
  kind: "b";
  g: string;
  next: T;
  r1: string;
  r2: string;
  r3: string;
  r4: string;
  r5: string;
  r6: string;
};
type C = { kind: "c"; g: string };
type T = A | B | C | undefined;
type W = T | { kind: "w"; inner: T };
type M = {
  kind: "m";
  g: string;
  n1: i64;
  n2: i64;
  n3: i64;
  n4: i64;
  n5: i64;
  n6: i64;
  n7: i64;
};
type N = { kind: "n"; g: string };
type P = M | N;
type R = P | { kind: "r"; of: R[]; one: R | undefined };
const long = " and long enough to be a block of its own";
const a = (g: string): A => ({
  kind: "a",
  g: g + long,
  next: { kind: "c", g: g + long },
  s1: "1",
  s2: "2",
  s3: "3",
  s4: "4",
  s5: "5",
  s6: "6",
});
const b = (g: string): B => ({
  kind: "b",
  g: g + long,
  next: undefined,
  r1: "1",
  r2: "2",
  r3: "3",
  r4: "4",
  r5: "5",
  r6: "6",
});
const m = (g: string): M => ({
  kind: "m",
  g: g + long,
  n1: 1,
  n2: 2,
  n3: 3,
  n4: 4,
  n5: 5,
  n6: 6,
  n7: 7,
});
function name(t: Ref<W>): string {
  return t === undefined
    ? "none"
    : t.kind === "w"
      ? "w" + name(t.inner)
      : t.kind + t.g.slice(0, 2);
}
function ofA(t: Ref<A>): string {
  return name(t) + name(t.next);
}
function ofT(t: Ref<T>): string {
  if (t === undefined) return name(t);
  switch (t.kind) {
    case "a":
      return ofA(t) + name(t);
    case "b":
      return name(t);
    case "c":
      return name(t);
  }
}
function some(t: Ref<A | B>): string {
  return name(t) + ofT(t);
}
function nr(r: Ref<R>): string {
  return r.kind === "r"
    ? "r" + r.of.map((x) => nr(x)).join("")
    : r.kind + r.g.slice(0, 2);
}
function np(p: Ref<P>): string {
  return nr(p) + (p.kind === "m" ? nr(p) : nr(p));
}
type Holder = { a: A; t: T; p: P; list: A[] };
function main(): void {
  const h: Holder = {
    a: a("h1"),
    t: b("h2"),
    p: m("h3"),
    list: [a("l1"), a("l2")],
  };
  console.log(ofA(h.a), ofT(h.t), name(h.a), ofT(h.a), np(h.p), nr(h.p));
  for (const x of h.list) console.log(name(x), ofT(x), some(x));
  for (let i: usize = 0; i < h.list.length; i++)
    console.log(name(h.list[i]!), ofT(h.list[i]!));
  const keep: Ref<W> = h.a;
  const keep2: Ref<R> = h.p;
  const keep3: Ref<W> = h.t;
  console.log(name(keep), nr(keep2), name(keep3));
  console.log(
    name(a("f1")),
    some(b("f2")),
    np(m("f3")),
    nr({ kind: "n", g: "f4" }),
    nr({ kind: "r", of: [], one: undefined }),
  );
  const none: R[] = [];
  const lit = { kind: "r" as const, of: none, one: undefined };
  console.log(nr(lit), nr(lit));
  let n = 0;
  while (nr(h.p).length > 2 && n < 3) n++;
  console.log(n);
  const y: A | B = n > 5 ? a("y1") : b("y2");
  console.log(name(y), some(y));
  if (y.kind === "b") console.log(name(y), ofT(y));
}

// case: union_large_members_shared
// expect: w,z,x,y
// expect: none aa string long enough to own a block a ba string long enough to own a block b
// expect: a string long enough to own a block a a string long enough to own a block b
// A field several members share is read out of whichever block holds it.
type Span = { start: i64; end: i64 };
type Ex =
  | { kind: "int"; value: i64 }
  | {
      kind: "call";
      callee: Ex;
      args: Ex[];
      x1: i64;
      x2: i64;
      x3: i64;
      x4: i64;
    };
type P = Span &
  (
    | { kind: "ident"; name: string }
    | { kind: "template"; quasis: string[]; holes: P[] }
    | { kind: "regex"; value: Ex; holes: P[] }
    | { kind: "at"; target: P; pattern: P }
    | { kind: "or"; patterns: P[] }
  );
function bindings(p: Ref<P>): Extract<P, { kind: "ident" }>[] {
  switch (p.kind) {
    case "ident":
      return [{ ...p }];
    case "or":
      return bindings(p.patterns[0]!);
    case "template":
    case "regex":
      return p.holes.flatMap((h) => bindings(h));
    case "at":
      return [...bindings(p.target), ...bindings(p.pattern)];
  }
}
type A = {
  kind: "a";
  g: string;
  next: T;
  s1: string;
  s2: string;
  s3: string;
  s4: string;
  s5: string;
};
type B = {
  kind: "b";
  g: string;
  next: T;
  r1: string;
  r2: string;
  r3: string;
  r4: string;
  r5: string;
  r6: string;
};
type T = A | B | { kind: "c"; g: string } | undefined;
type St = { kind: "ret"; value: T } | { kind: "thr"; value: A | B };
const a = (g: string): A => ({
  kind: "a",
  g: g + "a",
  next: { kind: "c", g: g + "c" },
  s1: "1",
  s2: "2",
  s3: "3",
  s4: "4",
  s5: "5",
});
const b = (g: string): B => ({
  kind: "b",
  g: g + "b",
  next: undefined,
  r1: "1",
  r2: "2",
  r3: "3",
  r4: "4",
  r5: "5",
  r6: "6",
});
function text(s: Ref<St>): string {
  const value: Ref<T> = s.value;
  return value === undefined ? "none" : value.kind + value.g;
}
type Part = { g: string };
function part(z: Ref<A | B>): Part {
  return z.clone();
}
function main(): void {
  const id = (name: string): P => ({ start: 1, end: 2, kind: "ident", name });
  const t: P = {
    start: 1,
    end: 2,
    kind: "template",
    quasis: ["a"],
    holes: [id("x"), id("y")],
  };
  const r: P = {
    start: 1,
    end: 2,
    kind: "regex",
    value: { kind: "int", value: 3 },
    holes: [id("z"), t.clone()],
  };
  const at: P = {
    start: 1,
    end: 2,
    kind: "at",
    target: id("w"),
    pattern: r.clone(),
  };
  console.log(
    bindings(at)
      .map((b) => b.name)
      .join(),
  );
  const long = "a string long enough to own a block ";
  console.log(
    text({ kind: "ret", value: undefined }),
    text({ kind: "ret", value: a(long) }),
    text({ kind: "thr", value: b(long) }),
  );
  console.log(part(a(long)).g, part(b(long)).g);
}

// case: union_large_members_nested
// expect: let 2 name end
// A union held in another's block keeps its own large member behind a second pointer.
type Stm =
  | {
      kind: "let";
      names: string[];
      a: string;
      b: string;
      c: string;
      d: string;
      e: string;
    }
  | { kind: "of"; left: Stm | Pat; body: Stm[] }
  | { kind: "end" };
type Pat = { kind: "name"; name: string } | { kind: "list"; of: Pat[] };
function count(s: Ref<Stm>): string {
  return s.kind === "let" ? `let ${s.names.length}` : s.kind;
}
function left(s: Ref<Stm>): string {
  if (s.kind !== "of") return "-";
  if (s.left.kind === "let") return count(s.left);
  if (s.left.kind === "end") return count(s.left);
  return s.left.kind;
}
function main(): void {
  const made: Stm = {
    kind: "let",
    names: ["x", "y"],
    a: "",
    b: "",
    c: "",
    d: "",
    e: "",
  };
  const of: Stm = { kind: "of", left: made, body: [] };
  const name: Stm = {
    kind: "of",
    left: { kind: "name", name: "n" },
    body: [of.clone()],
  };
  console.log(left(of), left(name), left(ended()));
}
function ended(): Stm {
  const end: Stm = { kind: "end" };
  return { kind: "of", left: end, body: [] };
}

// case: union_large_members_c_struct
// mode: llvm
// ir: = type { i32, [9 x i64] }
// A C struct keeps its place in a recursive union, however large, as C code may be lent it there.
@c
class Frame {
  a: i64 = 0;
  b: i64 = 0;
  c: i64 = 0;
  d: i64 = 0;
  e: i64 = 0;
  f: i64 = 0;
  g: i64 = 0;
  h: i64 = 0;
  i: i64 = 0;
}

type Held = Frame | { kind: "more"; next: Held; name: string };

function depth(h: Ref<Held>): i64 {
  return h instanceof Frame ? h.i : 1 + depth(h.next);
}

function main() {
  console.log(depth({ kind: "more", next: new Frame(), name: "a" }));
}

// case: union_large_members_owning_nothing
// mode: llvm
// ir: = type { i32, [9 x i64] }
// A large member that owns nothing is copied freely, so it stays in place.
type Shape =
  | {
      kind: "flat";
      a: i64;
      b: i64;
      c: i64;
      d: i64;
      e: i64;
      f: i64;
      g: i64;
      h: i64;
      i: i64;
    }
  | { kind: "group"; inner: Shape; name: string };

function size(s: Ref<Shape>): i64 {
  return s.kind === "flat" ? s.i : 1 + size(s.inner);
}

function main() {
  const flat: Shape = {
    kind: "flat",
    a: 1,
    b: 2,
    c: 3,
    d: 4,
    e: 5,
    f: 6,
    g: 7,
    h: 8,
    i: 9,
  };
  console.log(size({ kind: "group", inner: flat, name: "a" }));
}

// case: union_large_members_narrowed_element
// expect: true false
// Narrowing an element that may be missing only looks at it, so nothing is copied and left behind.
type Node =
  | { kind: "num"; n: i64 }
  | { kind: "neg"; op: string; operand: Node }
  | {
      kind: "call";
      name: string;
      args: (Node | undefined)[];
      a: string;
      b: string;
      c: string;
      d: string;
    };

function plain(list: Ref<(Node | undefined)[]>): boolean {
  for (const x of list) {
    if (x === undefined) return false;
    if (!(
      x.kind === "num" ||
      (x.kind === "neg" &&
        (x.op === "+" || x.op === "-") &&
        (x.operand.kind === "num" || x.operand.kind === "call"))
    ))
      return false;
  }
  return true;
}

function main() {
  const call: Node = {
    kind: "call",
    name: "f",
    args: [],
    a: "",
    b: "",
    c: "",
    d: "",
  };
  const first: (Node | undefined)[] = [
    { kind: "neg", op: "-", operand: call.clone() },
    { kind: "num", n: 1 },
  ];
  const second: (Node | undefined)[] = [
    { kind: "neg", op: "!", operand: call },
    undefined,
  ];
  console.log(plain(first), plain(second));
}

// case: union_lent_by_name
// expect: a1 b2 none
// A reference kept by name to a value converted for it still reads that value in later statements.
type A = { kind: "a"; g: string; next: T };
type B = { kind: "b"; g: string; next: T };
type T = A | B | undefined;
type Step = { kind: "ret"; value: T } | { kind: "thr"; value: A | B };

function text(s: Ref<Step>): string {
  const value: Ref<T> = s.value;
  return value === undefined ? "none" : value.kind + value.g;
}

function main() {
  const a: T = { kind: "a", g: "1", next: undefined };
  const b: A | B = { kind: "b", g: "2", next: undefined };
  console.log(
    text({ kind: "ret", value: a }),
    text({ kind: "thr", value: b }),
    text({ kind: "ret", value: undefined }),
  );
}

// case: union_large_members_optional_field_lent
// expect: array(2,a e long enough to own it) none
// expect: array(2,a e long enough to own it)
// expect: array(2,a e long enough to own it) none
// expect: array(2,a e long enough to own it)
// expect: array(2,a e long enough to own it) none
// expect: array(2,a e long enough to own it)
// expect: array(2,a e long enough to own it)
// expect: array(2,a e long enough to own it)
// An optional field holding the union again is lent without leaving a block behind.
type X =
  | { kind: "call"; callee: X; args: X[]; note: string }
  | {
      kind: "array";
      elements: (X | undefined)[];
      e: string;
      f: string;
      g: string;
    }
  | { kind: "opt"; left?: X; right: X | undefined; tag: string; more: string }
  | { kind: "id"; n: string };
function id(n: string): X {
  return { kind: "id", n: n + " long enough to own its block" };
}
function big(n: string): X {
  return {
    kind: "array",
    elements: [id(n), undefined],
    e: n + " e long enough to own it",
    f: "f",
    g: "g",
  };
}
function opt(n: string): X {
  return {
    kind: "opt",
    left: big(n),
    right: undefined,
    tag: n + " tag long enough to own it",
    more: "m",
  };
}
function show(x: Ref<X | undefined>): string {
  if (x === undefined) return "none";
  switch (x.kind) {
    case "call":
      return `call(${show(x.callee)})`;
    case "array":
      return `array(${x.elements.length},${x.e})`;
    case "opt":
      return `opt(${show(x.left)},${show(x.right)})`;
    case "id":
      return x.n;
  }
}
function showX(x: Ref<X>): string {
  return show(x);
}
function main() {
  const o = opt("a");
  if (o.kind === "opt") {
    for (let i = 0; i < 3; i++) {
      console.log(show(o.left), show(o.right));
      const l: Ref<X | undefined> = o.left;
      console.log(show(l));
    }
    if (o.left !== undefined) console.log(showX(o.left));
    console.log(showX(o.left!));
  }
}

// case: union_large_members_taken_out
// expect: opt(array(2,c e long enough to own it),none)
// expect: array(2,a e long enough to own it)
// expect: b long enough to own its block
// expect: array(2,n e long enough to own it)
// Elements asserted or defaulted as they leave an array are owned once.
type X =
  | { kind: "call"; callee: X; args: X[]; note: string }
  | {
      kind: "array";
      elements: (X | undefined)[];
      e: string;
      f: string;
      g: string;
    }
  | { kind: "opt"; left?: X; right: X | undefined; tag: string; more: string }
  | { kind: "id"; n: string };
function id(n: string): X {
  return { kind: "id", n: n + " long enough to own its block" };
}
function big(n: string): X {
  return {
    kind: "array",
    elements: [id(n), undefined],
    e: n + " e long enough to own it",
    f: "f",
    g: "g",
  };
}
function opt(n: string): X {
  return {
    kind: "opt",
    left: big(n),
    right: undefined,
    tag: n + " tag long enough to own it",
    more: "m",
  };
}
function show(x: Ref<X | undefined>): string {
  if (x === undefined) return "none";
  switch (x.kind) {
    case "call":
      return `call(${show(x.callee)})`;
    case "array":
      return `array(${x.elements.length},${x.e})`;
    case "opt":
      return `opt(${show(x.left)},${show(x.right)})`;
    case "id":
      return x.n;
  }
}
function showX(x: Ref<X>): string {
  return show(x);
}
function main() {
  let a: (X | undefined)[] = [big("a"), id("b"), opt("c"), undefined];
  a.pop();
  const x = a.pop()!;
  console.log(showX(x));
  const y = a.shift()!;
  console.log(showX(y));
  const z = a.pop() ?? id("z");
  console.log(showX(z));
  const n = a.pop() ?? big("n");
  console.log(showX(n));
}

// case: union_large_members_replaced
// expect: opt(w long enough to own its block,none)
// expect: array(2,a e long enough to own it)
// expect: opt(array(2,a e long enough to own it),none)
// expect: call(array(2,t e long enough to own it))
// expect: call(opt(array(2,u e long enough to own it),none))
// expect: opt(array(2,u e long enough to own it),none)
// A member rebuilt, replaced or moved out of its own field keeps one owner.
type X =
  | { kind: "call"; callee: X; args: X[]; note: string }
  | {
      kind: "array";
      elements: (X | undefined)[];
      e: string;
      f: string;
      g: string;
    }
  | { kind: "opt"; left?: X; right: X | undefined; tag: string; more: string }
  | { kind: "id"; n: string };
function id(n: string): X {
  return { kind: "id", n: n + " long enough to own its block" };
}
function big(n: string): X {
  return {
    kind: "array",
    elements: [id(n), undefined],
    e: n + " e long enough to own it",
    f: "f",
    g: "g",
  };
}
function opt(n: string): X {
  return {
    kind: "opt",
    left: big(n),
    right: undefined,
    tag: n + " tag long enough to own it",
    more: "m",
  };
}
function show(x: Ref<X | undefined>): string {
  if (x === undefined) return "none";
  switch (x.kind) {
    case "call":
      return `call(${show(x.callee)})`;
    case "array":
      return `array(${x.elements.length},${x.e})`;
    case "opt":
      return `opt(${show(x.left)},${show(x.right)})`;
    case "id":
      return x.n;
  }
}
function showX(x: Ref<X>): string {
  return show(x);
}
function main() {
  const a = opt("a");
  const b = a.clone();
  if (b.kind === "opt") {
    const c: X = {
      ...b.clone(),
      tag: "new tag long enough to own it",
      left: id("w"),
    };
    console.log(showX(c));
    console.log(show(b.left));
  }
  console.log(showX(a));
  let t: X = big("t");
  t = { kind: "call", callee: t, args: [a, b.clone()], note: "n" };
  console.log(showX(t));
  if (t.kind === "call") {
    t.callee = opt("u");
    console.log(showX(t));
    t = t.callee;
  }
  console.log(showX(t));
}

// case: union_large_members_converted_temporary
// expect: key long enough to own its block
// A value a call gives, lent as a union keeping it behind a pointer, leaves no block behind.
class Fl {
  text: string;
  value: f64;
  constructor(text: string, value: f64) {
    this.text = text;
    this.value = value;
  }
}
type Spanned<T> = { value: T; start: usize; end: usize };
type Entries = Map<string, { key: Spanned<string>; value: SV }>;
type V = string | i64 | boolean | Fl | Entries | SV[];
type SV = { value: V; start: usize; end: usize };
function f(x: Ref<{ key: Spanned<string>; value: SV } | undefined>): string {
  return x === undefined ? "none" : x.key.value;
}
function d(e: Ref<Entries>): string {
  return f(e.get("k"));
}
function main() {
  let m: Entries = new Map();
  m.set("k", {
    key: { value: "key long enough to own its block", start: 0, end: 1 },
    value: { value: "v value long enough to own its block", start: 0, end: 1 },
  });
  console.log(d(m));
}

// case: union_large_members_from_wider
// expect: 1
// expect: a
// expect: 1
// A value with more fields than the member it goes into gives up the rest.
type X =
  | { kind: "call"; callee: X; args: X[]; note: string }
  | { kind: "id"; n: string };
type R = {
  ir: string[];
  x: X;
  a: string;
  b: string;
  c: i64;
  d: i64;
  e: i64;
  f: i64;
};
function mk(s: string): {
  ir: string[];
  x: X;
  a: string;
  b: string;
  c: i64;
  d: i64;
  e: i64;
  f: i64;
  more: string[];
} {
  return {
    ir: [s + " line long enough to own it"],
    x: { kind: "id", n: s + " id long enough to own it" },
    a: "a",
    b: "b",
    c: 1,
    d: 2,
    e: 3,
    f: 4,
    more: [s + " more long enough to own it"],
  };
}
function main() {
  let made: R | undefined = undefined;
  made = mk("a");
  console.log(made!.ir.length);
  const o: R | undefined = mk("b");
  console.log(o!.a);
  let xs: (R | undefined)[] = [];
  xs.push(mk("c"));
  console.log(xs.length);
}

// case: union_large_members_from_class
// expect: h a long enough to own it z a long enough to own it h a long enough to own it
// expect: c a long enough to own it
// expect: 3 d a long enough to own it yes a long enough to own it true
// expect: yes a long enough to own it h a long enough to own it
// expect: 2
// expect: d a long enough to own it,yes a long enough to own it,-
// expect: {"r":{"ir":["h line long enough to own it"],"x":{"kind":"id","n":"h id long enough to own"},"a":"h a long enough to own it","b":"b","c":1,"d":2,"e":3,"f":4},"q":{"ir":["yes line long enough to own it"],"x":{"kind":"id","n":"yes id long enough to own"},"a":"yes a long enough to own it","b":"b","c":1,"d":2,"e":3,"f":4},"s":"t"}
// expect: {
// expect:   q: {
// expect:     a: 'yes a long enough to own it',
// expect:     b: 'b',
// expect:     c: 1,
// expect:     d: 2,
// expect:     e: 3,
// expect:     f: 4,
// expect:     ir: [ 'yes line long enough to own it' ],
// expect:     x: { kind: 'id', n: 'yes id long enough to own' }
// expect:   },
// expect:   r: {
// expect:     a: 'h a long enough to own it',
// expect:     b: 'b',
// expect:     c: 1,
// expect:     d: 2,
// expect:     e: 3,
// expect:     f: 4,
// expect:     ir: [ 'h line long enough to own it' ],
// expect:     x: { kind: 'id', n: 'h id long enough to own' }
// expect:   },
// expect:   s: 't'
// expect: }
// expect: p2 a long enough to own it
// expect: h a long enough to own it yes a long enough to own it
// Instances, fallbacks and spreads going into a member kept behind a pointer.
type X =
  | { kind: "call"; callee: X; args: X[]; note: string }
  | { kind: "id"; n: string };
type R = {
  ir: string[];
  x: X;
  a: string;
  b: string;
  c: i64;
  d: i64;
  e: i64;
  f: i64;
};
class C {
  ir: string[];
  x: X;
  a: string;
  b: string;
  c: i64 = 1;
  d: i64 = 2;
  e: i64 = 3;
  f: i64 = 4;
  more: string[];
  constructor(s: string) {
    this.ir = [s + " line long enough to own it"];
    this.x = { kind: "id", n: s + " id long enough to own" };
    this.a = s + " a long enough to own it";
    this.b = "b";
    this.more = [s + " more long enough to own it"];
  }
}
type H = { r?: R; q: R | undefined; s: string };
function r(s: string): R {
  return {
    ir: [s + " line long enough to own it"],
    x: { kind: "id", n: s + " id long enough to own" },
    a: s + " a long enough to own it",
    b: "b",
    c: 1,
    d: 2,
    e: 3,
    f: 4,
  };
}
function maybe(h: Ref<H>): R {
  return (h.r ?? r("none")).clone();
}
function either(b: boolean): R | undefined {
  return b ? r("yes") : undefined;
}
function main() {
  const h: H = { r: r("h"), q: undefined, s: "s" };
  console.log((h.r ?? r("z")).a, (h.q ?? r("z")).a, maybe(h).a);
  const c: R | undefined = new C("c");
  console.log(c!.a);
  let l: (R | undefined)[] = [];
  l.push(new C("d"));
  l.push(either(true));
  l.push(either(false));
  console.log(l.length, l[0]!.a, l[1]!.a, l[2] === undefined);
  const o: H = { ...h.clone(), q: either(true), s: "t" };
  console.log(o.q!.a, o.r!.a);
  const f = l.filter((x) => x !== undefined);
  console.log(f.length);
  const g = l.map((x) => (x === undefined ? "-" : x.a));
  console.log(g.join(","));
  console.log(JSON.stringify(o));
  console.log(o);
  const p = [r("p1"), r("p2")].find((x) => x.a.startsWith("p2"));
  console.log(p === undefined ? "no" : p.a);
  const { r: rr, q } = o;
  console.log(rr!.a, q!.a);
}

// case: recursive_member_from_wider
// expect: w k long enough to own it
// expect: z k long enough to own it
// expect: c n long enough to own it 1
// A wider value going into a block its type is written to have leaves nothing behind.
type X =
  | { kind: "call"; callee: X; args: X[]; note: string }
  | { kind: "id"; n: string };
type T = { k: string; next?: T; n: i64 };
function wide(s: string): { k: string; next?: T; n: i64; more: string[] } {
  return {
    k: s + " k long enough to own it",
    n: 1,
    more: [s + " more long enough to own it"],
  };
}
function xw(s: string): { kind: "id"; n: string; more: string } {
  return {
    kind: "id",
    n: s + " n long enough to own it",
    more: s + " more long enough to own it",
  };
}
function main() {
  const t: T = { k: "a", next: wide("w"), n: 2 };
  console.log(t.next!.k);
  const w = wide("z");
  const u: T = { k: "b", next: w, n: 3 };
  console.log(u.next!.k);
  const x: X = { kind: "call", callee: xw("c"), args: [xw("d")], note: "n" };
  if (x.kind === "call" && x.callee.kind === "id")
    console.log(x.callee.n, x.args.length);
}

// case: recursive_member_from_wider_places
// expect: p pair long enough to own it p k long enough to own it
// expect: q k long enough to own it
// expect: r k long enough to own it 1
// expect: c k long enough to own it
// expect: l1 k long enough to own it,l2 k long enough to own it,l3 pair long enough to own it
// expect: yes k long enough to own it no k long enough to own it
// expect: m k long enough to own it
// expect: m3 pair long enough to own it m3 k long enough to own it
// Nor does one read from a place, chosen by a condition or put in an array.
type T = { k: string; next?: T; n: i64 };
type W = { k: string; next?: T; n: i64; more: string[] };
class C {
  k: string;
  n: i64 = 1;
  more: string[] = ["class more long enough to own it"];
  next?: T;
  constructor(k: string) {
    this.k = k + " k long enough to own it";
  }
}
function wide(s: string): W {
  return {
    k: s + " k long enough to own it",
    n: 1,
    more: [s + " more long enough to own it"],
  };
}
function pair(s: string): { k: string; next: W; n: i64 } {
  return { k: s + " pair long enough to own it", next: wide(s), n: 4 };
}
function choose(b: boolean): T {
  return b ? wide("yes") : { k: "no", next: wide("no"), n: 1 };
}
function main() {
  const a: T = pair("p");
  console.log(a.k, a.next!.k);
  const held = pair("q");
  const b: T = held;
  console.log(b.next!.k);
  const kept = pair("r");
  const c: T = kept.clone();
  console.log(c.next!.k, kept.next.more.length);
  const d: T = { k: "d", next: new C("c"), n: 1 };
  console.log(d.next!.k);
  let l: T[] = [pair("l1"), wide("l2")];
  l.push({ k: "l3", next: pair("l3"), n: 2 });
  console.log(l.map((x) => (x.next === undefined ? x.k : x.next.k)).join(","));
  console.log(choose(true).k, choose(false).next!.k);
  let m: T = wide("m");
  m = { k: "m2", next: m, n: 1 };
  console.log(m.next!.k);
  m.next = pair("m3");
  console.log(m.next!.k, m.next!.next!.k);
}
