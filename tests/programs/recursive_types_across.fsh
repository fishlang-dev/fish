// case: recursive_type_given_as_another
// expect: { up: { up: null, v: 'b' }, v: 'a' }
// expect: { up: { up: null, v: 'b' }, v: 'a' }
// expect: { up: { up: null, v: 'b' }, v: 'a' }
type A = { v: "a" | "b"; up: A | null };
type B = { v: string; up: B | null };
const mk = (): A => ({ v: "a", up: { v: "b", up: null } });
type C = { v: string; up: C | null };
function main(): void {
  const b: B = mk();
  console.log(b);
  const c: C = b;
  console.log(c);
  console.log(mk() as B);
}
// case: recursive_types_compared
// expect: true true false
// expect: false false true
// expect: true false
// expect: true true
// expect: true 1 true
type A = { v: "a" | "b"; up: A | null };
type B = { v: string; up: B | null };
const mk = (): A => ({ v: "a", up: { v: "b", up: null } });
const same = (): B => ({ v: "a", up: { v: "b", up: null } });
const other = (): B => ({ v: "a", up: null });
function main(): void {
  const a = mk();
  const b = same();
  console.log(a === b, b === a, a !== b);
  console.log(a === other(), other() === a, a !== other());
  const some: A | null = [1].length === 1 ? mk() : null;
  const none: B | null = [1].length === 1 ? null : same();
  console.log(some === b, some === none);
  const x = { n: 1, t: mk() };
  const y = { n: 1, t: same() };
  console.log(x === y, [mk() as B].includes(b));
  const list: B[] = [other(), same()];
  console.log(
    list.includes(mk() as B),
    list.indexOf(mk() as B),
    list.some((t) => t === mk()),
  );
}
// case: recursive_types_differing_in_name_only
// expect: { up: { up: null, v: 2 }, v: 1 }
// expect: { up: null, v: 5 } { up: null, v: 5 }
// expect: true false
// expect: 4 3
type P = { v: i64; up: P | null };
type Q = { v: i64; up: Q | null };
const mk = (): P => ({ v: 1, up: { v: 2, up: null } });
function main(): void {
  let q: Q = mk();
  console.log(q);
  q = { v: 5, up: null };
  const p: P = q.clone();
  console.log(p, q);
  console.log(p === q, mk() === q);
  let all: Q[] = [];
  for (let i: i64 = 0; i < 4; i++) {
    const one: P = { v: i, up: null };
    all.push(one);
  }
  console.log(all.length, all[3]!.v);
}
// case: recursive_type_dropping_a_field
// expect: {"v":"aaaaaaaaaaaaaaaaaaaa","up":{"v":"b","up":null}}
// expect: {"v":"aaaaaaaaaaaaaaaaaaaa","up":{"v":"b","up":null}}
// expect: true true
type A = { v: string; x: string; up: A | null };
type B = { v: string; up: B | null };
const mk = (): A => ({
  v: "a".repeat(20),
  x: "x".repeat(20),
  up: { v: "b", x: "", up: null },
});
function made(): B {
  const a = mk();
  return a;
}
function main(): void {
  let b: B = mk();
  console.log(JSON.stringify(b));
  b = made();
  console.log(JSON.stringify(b));
  console.log(b === mk(), mk() === b);
}
// case: recursive_type_put_into_places
// expect: ab ab ab
// expect: ab ab
// expect: ab
// expect: ab z
// expect: 3 ab
type A = { v: "a" | "b"; up: A | null };
type B = { v: string; up: B | null };
const mk = (): A => ({ v: "a", up: { v: "b", up: null } });
type Box = { t: B; n: i64 };
class Held {
  t: B = mk();
  u: B | null;
  constructor(u: B) {
    this.u = u;
  }
}
const show = (b: Ref<B>): string => `${b.v}${b.up === null ? "" : b.up.v}`;
function main(): void {
  const t = mk();
  const a = mk();
  let box: Box = { t, n: 1 };
  const spread: Box = { ...{ t: mk(), n: 2 } };
  const first = show(box.t);
  box.t = a;
  console.log(first, show(box.t), show(spread.t));
  let held = new Held(mk());
  held.t = mk();
  console.log(show(held.t), held.u === null ? "" : show(held.u));
  const byName = new Map<string, B>([["k", mk()]]);
  for (const b of byName.values()) console.log(show(b));
  let some: B | null = null;
  some ??= mk();
  const o: A | null = [1].length === 1 ? null : mk();
  const chosen: B = o ?? { v: "z", up: null };
  console.log(show(some), show(chosen));
  let all: B[] = [mk(), { v: "z", up: null }];
  all.push(mk());
  console.log(all.length, show(all[2]!));
}
// case: recursive_type_lent_as_another
// expect: 2 2 1
// expect: a a
// expect: 2 2 2
type A = { v: "a" | "b"; up: A | null };
type B = { v: string; up: B | null };
const mk = (): A => ({ v: "a", up: { v: "b", up: null } });
const len = (b: Ref<B>): i64 => (b.up === null ? 1 : 1 + len(b.up));
function main(): void {
  const a = mk();
  console.log(len(a), len(a as B), a.up === null ? 0 : len(a.up));
  const r: Ref<B> = a;
  console.log(r.v, a.v);
  let lengths: i64[] = [];
  for (let i = 0; i < 3; i++)
    lengths.push(len({ v: "a", up: { v: "b", up: null } }));
  console.log(lengths[0]!, lengths[1]!, lengths[2]!);
}
// case: recursive_type_through_calls
// expect: ab
// expect: ab ab
// expect: ab
// expect: caught late
type A = { v: "a" | "b"; up: A | null };
type B = { v: string; up: B | null };
const mk = (): A => ({ v: "a", up: { v: "b", up: null } });
interface Maker {
  get(): B;
}
class Made {
  get(): A {
    return mk();
  }
}
const show = (b: Ref<B>): string => `${b.v}${b.up === null ? "" : b.up.v}`;
function late(n: i64): B throws Error {
  const a = mk();
  if (n > 0) throw new Error("late");
  return a;
}
function* each(): Generator<B> {
  yield mk();
}
async function later(): Promise<B> {
  return mk();
}
async function main(): Promise<void> {
  const maker: Dyn<Maker> = new Made();
  console.log(show(maker.get()));
  const make: () => B = mk;
  for (const b of each()) console.log(show(make()), show(b));
  const waited = await later();
  console.log(show(waited));
  try {
    console.log(show(late(1)));
  } catch (e) {
    console.log("caught", e.message);
  }
}
// case: recursive_unions_given_as_another
// expect: (a b)
// expect: a
// expect: (b a)
// expect: true
type A = { k: "leaf"; v: "a" | "b" } | { k: "node"; l: A; r: A };
type B = { k: "leaf"; v: string } | { k: "node"; l: B; r: B };
const mk = (): A => ({
  k: "node",
  l: { k: "leaf", v: "a" },
  r: { k: "leaf", v: "b" },
});
function text(t: Ref<B>): string {
  return t.k === "leaf" ? t.v : `(${text(t.l)} ${text(t.r)})`;
}
function main(): void {
  const b: B = mk();
  console.log(text(b));
  const a = mk();
  if (a.k === "node") {
    const l: B = a.l;
    console.log(text(l));
  }
  const c = mk();
  switch (c.k) {
    case "node": {
      const { l, r } = c;
      const turned: B = { k: "node", l: r, r: l };
      console.log(text(turned));
      break;
    }
    case "leaf":
      break;
  }
  console.log(mk() === b);
}
// case: mutually_recursive_types_given_as_another
// expect: { g: { f: { g: null, n: 'b' } }, n: 'a' }
// expect: { g: { h: { f: [Object] } }, n: 'a' }
// expect: { up: { up: { up: null, v: 3 }, v: 2 }, v: 1 }
// expect: [ 'a', [ 'b', null ] ]
// expect: { up: { up: null, v: 'b' }, v: 'a' }
type F = { n: "a" | "b"; g: G | null };
type G = { f: F | null };
type T = { n: string; g: U | null };
type U = { f: T | null };
type R1 = { n: "a" | "b"; g: R2 | null };
type R2 = { h: R3 | null };
type R3 = { f: R1 | null };
type S1 = { n: string; g: S2 | null };
type S2 = { h: S3 | null };
type S3 = { f: S1 | null };
type Two = { v: i64; up: { v: i64; up: Two | null } | null };
type One = { v: i64; up: One | null };
type X = ["a" | "b", X | null];
type Y = [string, Y | null];
type List<V> = { v: V; up: List<V> | null };
function main(): void {
  const f: F = { n: "a", g: { f: { n: "b", g: null } } };
  const t: T = f;
  console.log(t);
  const r: R1 = { n: "a", g: { h: { f: { n: "b", g: null } } } };
  const s: S1 = r;
  console.log(s);
  const two: Two = { v: 1, up: { v: 2, up: { v: 3, up: null } } };
  const one: One = two;
  console.log(one);
  const x: X = ["a", ["b", null]];
  const y: Y = x;
  console.log(y);
  const l: List<"a" | "b"> = { v: "a", up: { v: "b", up: null } };
  const m: List<string> = l;
  console.log(m);
}
// case: recursive_class_given_as_an_object_type
// expect: {"v":"a","up":{"v":"b","up":null}}
class A {
  v: string;
  up: A | null;
  constructor(v: string, up: A | null) {
    this.v = v;
    this.up = up;
  }
}
type B = { v: string; up: B | null };
function main(): void {
  const b: B = new A("a", new A("b", null));
  console.log(JSON.stringify(b));
}
// case: recursive_types_in_comptime
// expect: a b true
// expect: a b true
type A = { v: "a" | "b"; up: A | null };
type B = { v: string; up: B | null };
const mk = (): A => ({ v: "a", up: { v: "b", up: null } });
function text(): string {
  const b: B = mk();
  const same: B = { v: "a", up: { v: "b", up: null } };
  return `${b.v} ${b.up?.v ?? ""} ${mk() === same}`;
}
const early: string = comptime text();
function main(): void {
  console.log(early);
  console.log(text());
}
// case: recursive_type_never_copied
// expect: 1
// expect: closed
// expect: closed
class D {
  [Symbol.dispose](): void {
    console.log("closed");
  }
}
type P = { v: i64; d: D; up: P | null };
type Q = { v: i64; d: D; up: Q | null };
function main(): void {
  const p: P = { v: 1, d: new D(), up: { v: 2, d: new D(), up: null } };
  const q: Q = p;
  console.log(q.v);
}
// case: recursive_type_never_copied_into_another
// error: becomes a '{ d: D; up: null | B; v: string }' only by being copied, and it holds a value that is never copied; declare both with one type
class D {
  [Symbol.dispose](): void {
    console.log("closed");
  }
}
type A = { v: "a" | "b"; d: D; up: A | null };
type B = { v: string; d: D; up: B | null };
function main(): void {
  const a: A = { v: "a", d: new D(), up: null };
  const b: B = a;
  console.log(b.v);
}

// case: read_through_a_parameter
type Kind = { kind: "a" | "b"; name: string; up: Kind | null };
type Named = { kind: string; name: string; up: Named | null };

function make(): Kind {
  return {
    kind: "a",
    name: "inner".repeat(4),
    up: { kind: "b", name: "outer".repeat(4), up: null },
  };
}

function last(n: Ref<Named>): string {
  return n.up === null ? n.name : last(n.up);
}

function above(n: Named): Named | null {
  return n.up;
}

function matched(n: Ref<Named>): string {
  return match (n) {
    case { up: null } => "none",
    case { up: { name } } if name.length > 90 => "long",
    case { up: { name } } => name,
  };
}

function taken(n: Named): string {
  const { up, name } = n;
  return up === null ? name : up.name;
}

function held(h: { n: Named; s: string }): string {
  return h.n.name + h.s;
}

async function waited(n: Named): Promise<string> {
  await sleep(1);
  const up = n.up;
  await sleep(1);
  return up === null ? "none" : up.name;
}

async function main(): Promise<void> {
  const k = make();
  // expect: outerouterouterouter innerinnerinnerinner
  console.log(last(k), k.name);
  // expect: { kind: 'b', name: 'outerouterouterouter', up: null }
  console.log(above(make()));
  // expect: outerouterouterouter outerouterouterouter
  console.log(matched(k), matched(k));
  // expect: outerouterouterouter
  console.log(taken(make()));
  // expect: innerinnerinnerinner!
  console.log(held({ n: make(), s: "!" }));
  // expect: outerouterouterouter
  console.log(await waited(make()));
}

// case: never_copied_through_a_parameter
class Handle {
  [Symbol.dispose](): void {
    console.log("closed");
  }
}
type Kind = { kind: "a" | "b"; handle: Handle; up: Kind | null };
type Named = { kind: string; handle: Handle; up: Named | null };

function depth(n: Ref<Named>): i64 {
  // error: only by being copied, and it holds a value that is never copied
  return n.up === null ? 1 : 2;
}

function main(): void {
  const k: Kind = { kind: "a", handle: new Handle(), up: null };
  console.log(depth(k));
}

// case: never_copied_in_a_pattern
class Handle {
  [Symbol.dispose](): void {
    console.log("closed");
  }
}
type Kind = { kind: "a" | "b"; handle: Handle; up: Kind | null };
type Named = { kind: string; handle: Handle; up: Named | null };

function above(n: Ref<Named>): string {
  return match (n) {
    case { up: null } => "none",
    // error: only by being copied, and it holds a value that is never copied
    case { up: { kind } } => kind,
  };
}

function main(): void {
  const k: Kind = { kind: "a", handle: new Handle(), up: null };
  console.log(above(k));
}

// case: named_through_a_bound
type Kind = { kind: "a" | "b"; name: string; up: Kind | null };
type Named = { kind: string; name: string; up: Named | null };
interface Holder {
  node: Named;
}

function make(): Kind {
  return {
    kind: "a",
    name: "inner".repeat(4),
    up: { kind: "b", name: "outer".repeat(4), up: null },
  };
}

function show(n: Ref<Named>): string {
  return n.name + (n.up === null ? "." : show(n.up));
}

function bound<T extends { node: Named }>(h: Ref<T>): string {
  const { node } = h;
  return show(node) + show(node);
}

function held(h: Ref<Holder>): string {
  const node: Ref<Named> = h.node;
  const say = (): string => show(node);
  return say() + say();
}

function parameter({ node: { name, up } }: Ref<Holder>): string {
  return name + (up === null ? "" : show(up));
}

function element(pair: Ref<[Named, string]>): string {
  const [node, end] = pair;
  return show(node) + end;
}

function looped<T extends { node: Named }>(hs: Ref<T[]>): string {
  let out = "";
  for (const { node } of hs) out += show(node);
  return out;
}

function tested(h: Ref<Holder>): string {
  if (h matches { node }) return show(node) + show(node);
  return "none";
}

function main(): void {
  const h = { node: make(), n: 1 };
  // expect: innerinnerinnerinnerouterouterouterouter.innerinnerinnerinnerouterouterouterouter.
  console.log(bound(h));
  // expect: innerinnerinnerinnerouterouterouterouter.innerinnerinnerinnerouterouterouterouter.
  console.log(held(h));
  // expect: innerinnerinnerinnerouterouterouterouter.
  console.log(parameter(h));
  const pair: [Kind, string] = [make(), "!"];
  // expect: innerinnerinnerinnerouterouterouterouter.!
  console.log(element(pair));
  // expect: innerinnerinnerinnerouterouterouterouter.innerinnerinnerinnerouterouterouterouter.
  console.log(looped([{ node: make() }, { node: make() }]));
  // expect: innerinnerinnerinnerouterouterouterouter.innerinnerinnerinnerouterouterouterouter.
  console.log(tested(h));
}

// case: named_across_an_await
type Kind = { kind: "a" | "b"; name: string; up: Kind | null };
type Named = { kind: string; name: string; up: Named | null };
interface Holder {
  node: Named;
}

function show(n: Ref<Named>): string {
  return n.name + (n.up === null ? "." : show(n.up));
}

async function late(h: Holder): Promise<string> {
  return match (h) {
    // error: a reference to the copy this converts to the type borrowed is used after the 'await' below
    case { node } => {
      await sleep(1);
      return show(node);
    },
  };
}

async function main(): Promise<void> {
  const node: Kind = { kind: "a", name: "inner", up: null };
  console.log(await late({ node }));
}
