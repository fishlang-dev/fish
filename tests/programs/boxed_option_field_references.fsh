// case: boxed_option_field_reference_kept_from_a_loop
// error: 'out' would keep a reference to the copy this reads out of an Option or a union
// A field `next: L | null` of `L` keeps its node in a block, so no place holds the union as a
// `Ref<L | null>` lays it out: a reference to it is to a copy made anew each turn.
type N = { v: i64; s: string };
type L = { d: N; next: L | null };
function n(v: i64): N { return { v, s: `s${v}` }; }
function mk(i: i64): L {
  return { d: n(i), next: { d: n(i + 1), next: null } };
}
function main() {
  let out: Ref<N>[] = [];
  const ls = [mk(1), mk(5)];
  for (const l of ls) {
    const nx: Ref<L | null> = l.next;
    if (nx !== null) out.push(nx.d);
  }
  for (const d of out) console.log(d.s);
}
// case: boxed_option_field_destructured_in_a_loop_kept
// error: 'out' would keep a reference to the copy this reads out of an Option or a union
type N = { v: i64; s: string };
class Node {
  d: N;
  next: Node | null;
  constructor(v: i64, next: Node | null) {
    this.d = { v, s: `s${v}` };
    this.next = next;
  }
}
function main() {
  let out: Ref<N>[] = [];
  const ls = [new Node(1, new Node(2, null)), new Node(5, new Node(6, null))];
  for (const { next } of ls) if (next !== null) out.push(next.d);
  for (const d of out) console.log(d.s);
}
// case: boxed_option_field_destructured_returned
// error: can't return a reference to a temporary or a copy
type N = { v: i64; s: string };
type T = { d: N; l: T | null; r: T | null };
function ds(t: Ref<T>): Ref<N>[] {
  let o: Ref<N>[] = [];
  const { r } = t;
  if (r !== null) o.push(r.d);
  return o;
}
function main() {
  const t: T = { d: { v: 1, s: "a" }, l: null, r: { d: { v: 2, s: "b" }, l: null, r: null } };
  for (const d of ds(t)) console.log(d.s);
}
// case: boxed_option_field_lent_to_a_call_returned
// error: can't return a reference to a temporary or a copy
type N = { v: i64; s: string };
type L = { d: N; next: L | null };
function dOf(o: Ref<L | null>): Ref<N>[] {
  let r: Ref<N>[] = [];
  if (o !== null) r.push(o.d);
  return r;
}
function f(l: Ref<L>): Ref<N>[] {
  return dOf(l.next);
}
function main() {
  const l: L = { d: { v: 1, s: "a" }, next: { d: { v: 2, s: "b" }, next: null } };
  for (const d of f(l)) console.log(d.s);
}
// case: boxed_option_field_reference_used_after_a_yield
// error: a reference to the copy this reads out of an Option or a union is used after the 'yield' below
type N = { v: i64; s: string };
type L = { d: N; next: L | null };
function* g(l: Ref<L>): Generator<string> {
  const nx: Ref<L | null> = l.next;
  yield "a";
  if (nx !== null) yield nx.d.s;
}
function main() {
  const l: L = { d: { v: 1, s: "a" }, next: { d: { v: 2, s: "b" }, next: null } };
  for (const s of g(l)) console.log(s);
}
// case: boxed_option_field_lent_to_moved_generators
// expect: aaa
// expect: s2 s6 s10
// expect: s2 s6 s10
// expect: s2 s6 s10
// The copy a delegated generator borrows is kept in the frame that moves with each generator,
// and a narrowed field or a match on it still points into the node's own block.
type N = { v: i64; s: string };
type L = { d: N; next: L | null };
function n(v: i64): N { return { v, s: `s${v}` }; }
function mk(i: i64): L {
  return { d: n(i), next: { d: n(i + 1), next: null } };
}
function* inner(o: Ref<L | null>): Generator<string> {
  yield "a";
  if (o !== null) yield o.d.s;
}
function* g(l: Ref<L>): Generator<string> {
  yield* inner(l.next);
}
function main() {
  const ls = [mk(1), mk(5), mk(9)];
  let gs = [g(ls[0]!)];
  let t = "";
  const r0 = gs[0]!.next();
  if (r0.done === false) t += r0.value;
  for (let i: usize = 1; i < 3; i++) {
    gs.push(g(ls[i]!));
    const r = gs[i]!.next();
    if (r.done === false) t += r.value;
  }
  console.log(t);
  let u: string[] = [];
  for (let i: usize = 0; i < gs.length; i++) {
    const r = gs[i]!.next();
    if (r.done === false) u.push(r.value);
  }
  console.log(u.join(" "));
  let a: Ref<N>[] = [];
  for (const l of ls)
    if (l.next !== null) {
      const nx: Ref<L> = l.next;
      a.push(nx.d);
    }
  let b: Ref<N>[] = [];
  for (const l of ls) match (l.next) { case Some(nx) => { b.push(nx.d); }, case None => {} };
  console.log(a.map((d) => d.s).join(" "));
  console.log(b.map((d) => d.s).join(" "));
}
