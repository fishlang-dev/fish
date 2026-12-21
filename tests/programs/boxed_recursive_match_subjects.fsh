// case: match_on_a_boxed_option_field_changes_it_in_place
// expect: 102 106
// A field holding its own type keeps its value in a block: a name bound by a match or a
// `matches` on that field points into the block, so a change through it is the list's own.
type L = { v: i64; hits: Cell<i64>; next: L | null };
function mk(v: i64): L {
  return { v, hits: new Cell(0), next: { v: v + 1, hits: new Cell(0), next: null } };
}
function main() {
  const ls = [mk(1), mk(5)];
  for (const l of ls) match (l.next) { case Some(nx) => { nx.hits.set(nx.v); }, case None => {} };
  for (const l of ls) if (l.next matches Some(nx)) nx.hits.set(nx.hits.get() + 100);
  let s = "";
  for (const l of ls) if (l.next !== null) s += `${l.next.hits.get()} `;
  console.log(s.trim());
}
// case: match_on_a_boxed_option_field_kept_from_a_loop
// expect: 2s2,6s6,
// expect: 2s2,6s6,
// expect: 2s2,6s6,
// expect: 3s3,7s7,
// References kept from each turn of a loop point at each list's own nodes, whichever pattern
// reached them.
type N = { v: i64; s: string };
type L = { d: N; next: L | null };
function n(v: i64): N { return { v, s: `s${v}` }; }
function mk(i: i64): L {
  return { d: n(i), next: { d: n(i + 1), next: { d: n(i + 2), next: null } } };
}
function shown(rs: Ref<Ref<N>[]>): string {
  let s = "";
  for (const r of rs) s += `${r.v}${r.s},`;
  return s;
}
function main() {
  const ls = [mk(1), mk(5)];
  let a: Ref<N>[] = [];
  for (const l of ls) match (l.next) { case Some(nx) => { a.push(nx.d); }, case None => {} };
  console.log(shown(a));
  let b: Ref<N>[] = [];
  for (const l of ls) match (l.next) { case Some({ d }) => { b.push(d); }, case None => {} };
  console.log(shown(b));
  let c: Ref<N>[] = [];
  for (const l of ls) match (l.next) { case nx: L if nx.d.v > 0 => { c.push(nx.d); }, case _ => {} };
  console.log(shown(c));
  let e: Ref<N>[] = [];
  for (const l of ls)
    if (l.next matches Some(nx)) {
      if (nx.next matches Some(n2)) e.push(n2.d);
    }
  console.log(shown(e));
}
// case: match_on_a_boxed_option_field_returned
// expect: 8s8,
// expect: 8s8,
// A reference kept from a field read through a reference parameter outlives the call.
type N = { v: i64; s: string };
type L = { d: N; next: L | null };
function n(v: i64): N { return { v, s: `s${v}` }; }
function mk(i: i64): L {
  return { d: n(i), next: { d: n(i + 1), next: { d: n(i + 2), next: null } } };
}
function smash(i: i64): i64 {
  let t: i64[] = [];
  const q = [i, i + 1, i + 2, i + 3, i, i, i, i];
  for (let j = 0; j < 4; j++) t.push(i * 7 + (j as i64));
  if (i === 0) return t[3]! + q[1]!;
  return smash(i - 1) + t[2]! + q[3]!;
}
function shown(rs: Ref<Ref<N>[]>): string {
  smash(30);
  let s = "";
  for (const r of rs) s += `${r.v}${r.s},`;
  return s;
}
function after(l: Ref<L>): Ref<N>[] {
  let o: Ref<N>[] = [];
  match (l.next) { case Some(nx) => { o.push(nx.d); }, case None => {} };
  return o;
}
class Node {
  d: N;
  next: Node | null;
  constructor(v: i64, next: Node | null) { this.d = n(v); this.next = next; }
  after(): Ref<N>[] {
    let o: Ref<N>[] = [];
    if (this.next matches Some(nx)) o.push(nx.d);
    return o;
  }
}
function main() {
  const l = mk(7);
  console.log(shown(after(l)));
  const x = new Node(7, new Node(8, null));
  console.log(shown(x.after()));
}
// case: match_on_a_boxed_field_of_other_shapes
// expect: 11 12 13 14 15
// An optional field, `| undefined`, a field of a field, two types holding each other and a union
// with a member that isn't empty each keep the value in a block, where the name finds it.
type A = { hits: Cell<i64>; next?: A };
type B = { hits: Cell<i64>; next: B | undefined; z: i64 };
type C = { hits: Cell<i64>; inner: { c: C | null; z: i64 } };
type D = { hits: Cell<i64>; e: E | null };
type E = { hits: Cell<i64>; d: D | null };
type Stop = { stop: true; hits: Cell<i64> };
type V = { hits: Cell<i64>; alt: V | Stop };
function main() {
  const a: A = { hits: new Cell(0), next: { hits: new Cell(1) } };
  const b: B = { hits: new Cell(0), next: { hits: new Cell(2), next: undefined, z: 0 }, z: 0 };
  const c: C = { hits: new Cell(0), inner: { c: { hits: new Cell(3), inner: { c: null, z: 0 } }, z: 0 } };
  const d: D = { hits: new Cell(0), e: { hits: new Cell(4), d: null } };
  const v: V = { hits: new Cell(0), alt: { hits: new Cell(5), alt: { stop: true, hits: new Cell(0) } } };
  match (a.next) { case Some(x) => { x.hits.set(x.hits.get() + 10); }, case None => {} };
  match (b.next) { case Some(x) => { x.hits.set(x.hits.get() + 10); }, case None => {} };
  match (c.inner.c) { case Some(x) => { x.hits.set(x.hits.get() + 10); }, case None => {} };
  match (d.e) { case Some(x) => { x.hits.set(x.hits.get() + 10); }, case None => {} };
  match (v.alt) { case { stop: true } => {}, case { alt, hits } => { hits.set(hits.get() + 10); } };
  let s = "";
  if (a.next !== undefined) s += `${a.next.hits.get()} `;
  if (b.next !== undefined) s += `${b.next.hits.get()} `;
  if (c.inner.c !== null) s += `${c.inner.c.hits.get()} `;
  if (d.e !== null) s += `${d.e.hits.get()} `;
  s += match (v.alt) { case { stop: true } => "", case { alt, hits } => `${hits.get()}` };
  console.log(s);
}
// case: match_binds_a_unions_recursive_member
// expect: 12 23
// expect: 2s2,6s6,
// A union's member holding the union again keeps it in a block, and a name bound to that field
// reads and lends the fields in the block.
type N = { v: i64; s: string };
type Rec =
  | { kind: "leaf"; d: N; hits: Cell<i64> }
  | { kind: "node"; d: N; hits: Cell<i64>; next: Rec; w: string };
function n(v: i64): N { return { v, s: `s${v}` }; }
function mk(i: i64): Rec {
  return {
    kind: "node",
    d: n(i),
    hits: new Cell(1),
    next: {
      kind: "node",
      d: n(i + 1),
      hits: new Cell(2),
      next: { kind: "leaf", d: n(i + 2), hits: new Cell(3) },
      w: "",
    },
    w: "",
  };
}
function bump(c: Ref<Cell<i64>>, by: i64): void { c.set(c.get() + by); }
function hitsOf(r: Ref<Rec>): i64 {
  return match (r) { case { kind: "leaf", hits } => hits.get(), case { kind: "node", hits } => hits.get() };
}
function main() {
  const r = mk(1);
  match (r) { case { kind: "node", next } => { bump(next.hits, 10); }, case _ => {} };
  if (r.kind === "node")
    match (r.next) { case { kind: "node", next } => { bump(next.hits, 20); }, case _ => {} };
  if (r.kind === "node" && r.next.kind === "node")
    console.log(`${hitsOf(r.next)} ${hitsOf(r.next.next)}`);
  const rs = [mk(1), mk(5)];
  let out: Ref<N>[] = [];
  for (const x of rs) match (x) { case { kind: "node", next } => { out.push(next.d); }, case _ => {} };
  let s = "";
  for (const d of out) s += `${d.v}${d.s},`;
  console.log(s);
}
// case: match_binds_a_recursive_option_inside_a_union
// expect: 2s2,6s6,
// expect: 2s2,6s6,
// A name bound to a union member's field that holds the union or nothing is read once a check
// leaves the union, and an Option pattern on the field reaches into its block.
type N = { v: i64; s: string };
type RU = { kind: "leaf"; d: N } | { kind: "node"; d: N; kid: RU | null };
function n(v: i64): N { return { v, s: `s${v}` }; }
function mk(i: i64): RU { return { kind: "node", d: n(i), kid: { kind: "leaf", d: n(i + 1) } }; }
function shown(rs: Ref<Ref<N>[]>): string {
  let s = "";
  for (const r of rs) s += `${r.v}${r.s},`;
  return s;
}
function main() {
  const xs = [mk(1), mk(5)];
  let a: Ref<N>[] = [];
  for (const x of xs) match (x) { case { kind: "node", kid: Some(k) } => { a.push(k.d); }, case _ => {} };
  console.log(shown(a));
  let b: Ref<N>[] = [];
  for (const x of xs)
    match (x) { case { kind: "node", kid } => { if (kid !== null) b.push(kid.d); }, case _ => {} };
  console.log(shown(b));
}
// case: match_name_into_a_block_then_narrowed
// expect: 2s2,6s6,
// expect: 2s2,6s6,
// expect: 2s2,6s6,
// A name bound to a field kept in a block still points into the block once a check has narrowed
// it, to several of the union's members or to one.
type N = { v: i64; s: string };
type R3 = { kind: "a"; d: N } | { kind: "b"; d: N; k: i64 } | { kind: "c"; d: N; next: R3 };
type K3 = { kind: "a"; d: N } | { kind: "b"; d: N; k: i64 } | { kind: "c"; d: N; kid: K3 | null };
function n(v: i64): N { return { v, s: `s${v}` }; }
function r3(i: i64): R3 {
  return { kind: "c", d: n(i), next: { kind: "c", d: n(i + 1), next: { kind: "b", d: n(i + 2), k: 1 } } };
}
function k3(i: i64): K3 {
  return { kind: "c", d: n(i), kid: { kind: "c", d: n(i + 1), kid: { kind: "b", d: n(i + 2), k: 1 } } };
}
function shown(rs: Ref<Ref<N>[]>): string {
  let s = "";
  for (const r of rs) s += `${r.v}${r.s},`;
  return s;
}
function main() {
  const rs = [r3(1), r3(5)];
  let a: Ref<N>[] = [];
  for (const r of rs)
    match (r) { case { kind: "c", next } => { if (next.kind !== "a") a.push(next.d); }, case _ => {} };
  console.log(shown(a));
  const ks = [k3(1), k3(5)];
  let b: Ref<N>[] = [];
  for (const k of ks)
    match (k) {
      case { kind: "c", kid } => { if (kid !== null && kid.kind !== "a") b.push(kid.d); },
      case _ => {},
    };
  console.log(shown(b));
  let c: Ref<N>[] = [];
  for (const k of ks)
    match (k) {
      case { kind: "c", kid } => { if (kid !== null && kid.kind === "c") c.push(kid.d); },
      case _ => {},
    };
  console.log(shown(c));
}
// case: match_on_a_boxed_field_across_a_pause
// expect: 1 2 7
// expect: 2 7
// expect: 12 12
// Names bound into a block are found there after a generator moved between steps, and after an
// await.
type L = { hits: Cell<i64>; next: L | null };
type Rec = { kind: "leaf"; hits: Cell<i64> } | { kind: "node"; hits: Cell<i64>; next: Rec };
function mk(): L {
  return { hits: new Cell(0), next: { hits: new Cell(0), next: { hits: new Cell(0), next: null } } };
}
function* each(l: Ref<L>): Generator<i64> {
  match (l.next) {
    case Some(nx) => {
      nx.hits.set(nx.hits.get() + 1);
      yield nx.hits.get();
      nx.hits.set(nx.hits.get() + 1);
      yield nx.hits.get();
      if (nx.next matches Some(n2)) {
        n2.hits.set(7);
        yield n2.hits.get();
      }
    },
    case None => {},
  };
}
async function tick(): Promise<void> { await sleep(1); }
function read(c: Ref<Cell<i64>>): i64 { return c.get(); }
function bump(c: Ref<Cell<i64>>, by: i64): void { c.set(c.get() + by); }
async function twice(r: Ref<Rec>): Promise<string> {
  let s = "";
  match (r) {
    case { kind: "node", next } => {
      bump(next.hits, 10);
      s += `${read(next.hits)}`;
      await tick();
      s += ` ${read(next.hits)}`;
    },
    case _ => {},
  };
  return s;
}
async function main() {
  const l = mk();
  let slots = [each(l)];
  let seen: string[] = [];
  for (let i = 0; i < 4; i++) {
    let g = slots.pop()!;
    const r = g.next();
    if (r.done === false) seen.push(`${r.value}`);
    let held = { g };
    slots.push(held.g);
  }
  console.log(seen.join(" "));
  if (l.next !== null && l.next.next !== null)
    console.log(`${l.next.hits.get()} ${l.next.next.hits.get()}`);
  const r: Rec = { kind: "node", hits: new Cell(1), next: { kind: "leaf", hits: new Cell(2) } };
  console.log(await twice(r));
}
// case: match_on_a_boxed_option_field_release
// mode: release
// expect: 102 106
// expect: 12
type L = { v: i64; hits: Cell<i64>; next: L | null };
type Rec = { kind: "leaf"; hits: Cell<i64> } | { kind: "node"; hits: Cell<i64>; next: Rec };
function mk(v: i64): L {
  return { v, hits: new Cell(0), next: { v: v + 1, hits: new Cell(0), next: null } };
}
function bump(c: Ref<Cell<i64>>, by: i64): void { c.set(c.get() + by); }
function hitsOf(r: Ref<Rec>): i64 {
  return match (r) { case { kind: "leaf", hits } => hits.get(), case { kind: "node", hits } => hits.get() };
}
function main() {
  const ls = [mk(1), mk(5)];
  for (const l of ls) match (l.next) { case Some(nx) => { nx.hits.set(nx.v); }, case None => {} };
  for (const l of ls) if (l.next matches Some(nx)) nx.hits.set(nx.hits.get() + 100);
  let s = "";
  for (const l of ls) if (l.next !== null) s += `${l.next.hits.get()} `;
  console.log(s.trim());
  const r: Rec = { kind: "node", hits: new Cell(1), next: { kind: "leaf", hits: new Cell(2) } };
  match (r) { case { kind: "node", next } => { bump(next.hits, 10); }, case _ => {} };
  if (r.kind === "node") console.log(hitsOf(r.next));
}
