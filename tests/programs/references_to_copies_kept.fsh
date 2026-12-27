// case: narrowed_reference_returned_as_option
// error: can't return a reference to a temporary or a copy
// The narrowed union is a copy converted from the one the parameter refers to.
function some<A extends Lifetime>(x: Ref<string | i64 | undefined, A>): Ref<string | i64, A> | undefined {
  if (x !== undefined) return x;
  return undefined;
}
function main(): void {
  const v: string | i64 | undefined = "hello";
  const r = some(v);
  if (r !== undefined && typeof r === "string") console.log(r);
}
// case: narrowed_type_parameter_kept_as_union
// error: 'out' would keep a reference to the copy this converts
// With 'T' a union, 'T | undefined' is one flattened union, so a narrowed element is a copy.
type P = { a: i64 } | { b: string };
function some<T, A extends Lifetime>(xs: Ref<(T | undefined)[], A>): Ref<T, A>[] {
  let out: Ref<T, A>[] = [];
  for (const x of xs) if (x !== undefined) out.push(x);
  return out;
}
function main(): void {
  const xs: (P | undefined)[] = [{ a: 6 }, undefined, { a: 7 }];
  let s = "";
  for (const r of some(xs)) if ("a" in r) s += `${r.a} `;
  console.log(s);
}
// case: map_values_reference_returned
// error: 'out' would keep borrowing this temporary
type N = { v: i64 };
function go(m: Ref<Map<string, { d: N }>>): Ref<N>[] {
  let out: Ref<N>[] = [];
  for (const x of m.values()) out.push(x.d);
  return out;
}
function main() {
  let m = new Map<string, { d: N }>();
  m.set("a", { d: { v: 1 } });
  console.log(go(m).map((r) => `${r.v}`).join(","));
}
// case: temporary_loop_element_kept
// error: 'out' would keep borrowing this temporary
type F = { k: i64 };
function mk(): F[] { return [{ k: 1 }]; }
function main() {
  let out: Ref<F>[] = [];
  for (const u of mk()) out.push(u);
  console.log(`${out[0]!.k}`);
}
// case: temporary_loop_field_kept
// error: 'out' would keep borrowing this temporary
type N = { v: i64 };
type F = { d: N; k: i64 };
function mk(): F[] { return [{ d: { v: 7 }, k: 1 }]; }
function main() {
  let out: Ref<N>[] = [];
  for (const { d } of mk()) out.push(d);
  console.log(`${out[0]!.v}`);
}
// case: temporary_loop_left_by_outer_break
// error: 'out' would keep borrowing this temporary
type F = { k: i64 };
function mk(): F[] { return [{ k: 1 }, { k: 2 }]; }
function main() {
  let out: Ref<F>[] = [];
  outer: while (true) {
    for (const u of mk()) { out.push(u); break outer; }
  }
  console.log(`${out[0]!.k}`);
}
// case: temporary_loop_left_by_outer_continue
// error: 'out' would keep borrowing this temporary
type F = { k: i64 };
function mk(): F[] { return [{ k: 1 }, { k: 2 }]; }
function main() {
  let out: Ref<F>[] = [];
  outer: for (let i = 0; i < 2; i++) {
    for (const u of mk()) { out.push(u); continue outer; }
  }
  console.log(`${out[0]!.k} ${out[1]!.k}`);
}
// case: temporary_loop_left_by_throw
// error: 'out' would keep borrowing this temporary
type N = { v: i64 };
function main() {
  let m = new Map<string, { d: N }>();
  m.set("a", { d: { v: 1 } });
  let out: Ref<N>[] = [];
  try {
    for (const x of m.values()) { out.push(x.d); throw new Error("e"); }
  } catch (e) {}
  console.log(`${out[0]!.v}`);
}
// case: narrowed_reference_kept_in_option_variable
// error: can't return a reference to a temporary or a copy
function some<A extends Lifetime>(x: Ref<string | i64 | undefined, A>): Ref<string | i64, A> | undefined {
  let r: Ref<string | i64, A> | undefined = undefined;
  if (x !== undefined) r = x;
  return r;
}
function main() {
  const v: string | i64 | undefined = "hello";
  const r = some(v);
  if (r !== undefined && typeof r === "string") console.log(r);
}
// case: narrowed_type_parameter_stored_in_field
// error: can't return a reference to a temporary or a copy
type P = { a: i64 } | { b: string };
type Hold<T, A extends Lifetime> = { r: Ref<T, A> | undefined };
function some<T, A extends Lifetime>(x: Ref<T | undefined, A>): Hold<T, A> {
  let h: Hold<T, A> = { r: undefined };
  if (x !== undefined) h.r = x;
  return h;
}
function main() {
  const x: P | undefined = { a: 6 };
  const h = some(x);
  const r = h.r;
  if (r !== undefined && "a" in r) console.log(`${r.a}`);
}
// case: narrowed_reference_through_option_parameter
// error: can't return a reference to a temporary or a copy
// Met as an Option of a reference, the argument is still the narrowed copy.
function id<A extends Lifetime>(y: Ref<string | i64, A> | undefined): Ref<string | i64, A> | undefined { return y; }
function some<A extends Lifetime>(x: Ref<string | i64 | undefined, A>): Ref<string | i64, A> | undefined {
  if (x !== undefined) return id(x);
  return undefined;
}
function main(): void {
  const v: string | i64 | undefined = "hello";
  const r = some(v);
  if (r !== undefined && typeof r === "string") console.log(r);
}
// case: narrowed_reference_through_option_parameter_kept
// error: can't return a reference to a temporary or a copy
function id<A extends Lifetime>(y: Ref<string | i64, A> | undefined): Ref<string | i64, A> | undefined { return y; }
function some<A extends Lifetime>(x: Ref<string | i64 | undefined, A>): Ref<string | i64, A>[] {
  let out: Ref<string | i64, A>[] = [];
  if (x !== undefined) { const y = id(x); if (y !== undefined) out.push(y); }
  return out;
}
function main(): void {
  const v: string | i64 | undefined = "hello";
  const o = some(v);
  const r = o[0]!;
  if (typeof r === "string") console.log(r);
}
// case: narrowed_reference_through_option_parameter_stored_in_field
// error: can't return a reference to a temporary or a copy
function id<A extends Lifetime>(y: Ref<string | i64, A> | undefined): Ref<string | i64, A> | undefined { return y; }
type Holder<A extends Lifetime> = { r: Ref<string | i64, A> | undefined };
function some<A extends Lifetime>(x: Ref<string | i64 | undefined, A>): Holder<A> {
  let h: Holder<A> = { r: undefined };
  if (x !== undefined) h.r = id(x);
  return h;
}
function main(): void {
  const v: string | i64 | undefined = "hello";
  const h = some(v);
  const r = h.r;
  if (r !== undefined && typeof r === "string") console.log(r);
}
// case: narrowed_reference_through_method_option_parameter
// error: can't return a reference to a temporary or a copy
class H { pick<A extends Lifetime>(y: Ref<string | i64, A> | undefined): Ref<string | i64, A> | undefined { return y; } }
function some<A extends Lifetime>(x: Ref<string | i64 | undefined, A>): Ref<string | i64, A> | undefined {
  const h = new H();
  if (x !== undefined) return h.pick(x);
  return undefined;
}
function main(): void {
  const v: string | i64 | undefined = "hello";
  const r = some(v);
  if (r !== undefined && typeof r === "string") console.log(r);
}
// case: narrowed_reference_through_constructor_option_parameter
// error: can't return a reference to a temporary or a copy
class Keep<A extends Lifetime> { r: Ref<string | i64, A> | undefined; constructor(y: Ref<string | i64, A> | undefined) { this.r = y; } }
function some<A extends Lifetime>(x: Ref<string | i64 | undefined, A>): Keep<A> {
  if (x !== undefined) return new Keep(x);
  return new Keep(undefined);
}
function main(): void {
  const v: string | i64 | undefined = "hello";
  const k = some(v);
  const r = k.r;
  if (r !== undefined && typeof r === "string") console.log(r);
}
// case: narrowed_reference_through_generic_option_parameter
// error: can't return a reference to a temporary or a copy
function opt<T, A extends Lifetime>(y: Ref<T, A> | undefined): Ref<T, A> | undefined { return y; }
function some<A extends Lifetime>(x: Ref<string | i64 | undefined, A>): Ref<string | i64, A> | undefined {
  if (x !== undefined) return opt(opt(x));
  return undefined;
}
function main(): void {
  const v: string | i64 | undefined = "hello";
  const r = some(v);
  if (r !== undefined && typeof r === "string") console.log(r);
}
// case: narrowed_reference_through_option_parameter_chosen
// error: can't return a reference to a temporary or a copy
function id<A extends Lifetime>(y: Ref<string | i64, A> | undefined): Ref<string | i64, A> | undefined { return y; }
function some<A extends Lifetime>(x: Ref<string | i64 | undefined, A>): Ref<string | i64, A> | undefined {
  return x !== undefined ? id(undefined) ?? id(x) : undefined;
}
function main(): void {
  const v: string | i64 | undefined = "hello";
  const r = some(v);
  if (r !== undefined && typeof r === "string") console.log(r);
}
// case: narrowed_reference_through_option_parameter_beside_another
// error: can't return a reference to a temporary or a copy
function either<A extends Lifetime>(a: Ref<string | i64, A>, b: Ref<string | i64, A> | undefined): Ref<string | i64, A> { return b ?? a; }
function some<A extends Lifetime>(d: Ref<string | i64, A>, x: Ref<string | i64 | undefined, A>): Ref<string | i64, A> {
  if (x !== undefined) return either(d, x);
  return d;
}
function main(): void {
  const v: string | i64 | undefined = "hello";
  const d: string | i64 = 1;
  const r = some(d, v);
  if (typeof r === "string") console.log(r);
}
// case: narrowed_reference_through_option_parameter_yielded
// error: can't yield a reference to a temporary or a copy
function id<A extends Lifetime>(y: Ref<string | i64, A> | undefined): Ref<string | i64, A> | undefined { return y; }
function* each<A extends Lifetime>(x: Ref<string | i64 | undefined, A>): Generator<Ref<string | i64, A> | undefined> {
  if (x !== undefined) yield id(x);
}
function main(): void {
  const v: string | i64 | undefined = "hello";
  for (const r of each(v)) if (r !== undefined && typeof r === "string") console.log(r);
}
// case: narrowed_reference_through_option_parameter_kept_across_runs
// error: 'prev' would keep a reference to the copy this converts
function id<A extends Lifetime>(y: Ref<string | i64, A> | undefined): Ref<string | i64, A> | undefined { return y; }
function some<A extends Lifetime>(x: Ref<string | i64 | undefined, A>): i64 {
  let prev: Ref<string | i64, A> | undefined = undefined;
  let n: i64 = 0;
  for (let i: i64 = 0; i < 2; i++) {
    if (x !== undefined) { const y = id(x); if (prev !== undefined && y !== undefined) n += 1; prev = y; }
  }
  return n;
}
function main(): void {
  const v: string | i64 | undefined = "hello";
  console.log(`${some(v)}`);
}
// case: narrowed_reference_field_returned_as_option
// error: can't return a reference to a temporary or a copy
// A field holding a reference is narrowed as a variable is: read as a copy of what it refers to.
type B<A extends Lifetime> = { r: Ref<string | i64 | undefined, A> };
function some<A extends Lifetime>(b: B<A>): Ref<string | i64, A> | undefined {
  if (b.r !== undefined) return b.r;
  return undefined;
}
function main(): void {
  const v: string | i64 | undefined = "hello";
  const r = some({ r: v });
  if (r !== undefined && typeof r === "string") console.log(r);
}
// case: narrowed_reference_field_through_reference_parameter
// error: can't return a reference to a temporary or a copy
function idp<A extends Lifetime>(y: Ref<string | i64, A>): Ref<string | i64, A> { return y; }
type B<A extends Lifetime> = { r: Ref<string | i64 | undefined, A> };
function some<A extends Lifetime>(b: B<A>): Ref<string | i64, A> | undefined {
  if (b.r !== undefined) return idp(b.r);
  return undefined;
}
function main(): void {
  const v: string | i64 | undefined = "hello";
  const r = some({ r: v });
  if (r !== undefined && typeof r === "string") console.log(r);
}
// case: narrowed_reference_field_of_this_kept
// error: can't return a reference to a temporary or a copy
class K<A extends Lifetime> {
  r: Ref<string | i64 | undefined, A>;
  constructor(r: Ref<string | i64 | undefined, A>) { this.r = r; }
  all(): Ref<string | i64, A>[] {
    let out: Ref<string | i64, A>[] = [];
    if (this.r !== undefined) out.push(this.r);
    return out;
  }
}
function main(): void {
  const v: string | i64 | undefined = "hello";
  const k = new K(v);
  const r = k.all()[0]!;
  if (typeof r === "string") console.log(r);
}

// case: temporary_loop_of_references_field_kept
// error: 'out' would keep borrowing this temporary
// The elements hold references, and are themselves in the array the call made.
type N = { v: i64 };
type G = { d: N; r: Ref<N> };
function main(): void {
  const ps: N[] = [{ v: 1 }, { v: 2 }];
  let out: Ref<N>[] = [];
  for (const u of ps.map((x): G => ({ d: { v: x.v + 6 }, r: x }))) out.push(u.d);
  console.log(out[0]!.v);
}
// case: temporary_loop_of_references_tuple_part_kept
// error: 'out' would keep borrowing this temporary
type N = { v: i64 };
function main(): void {
  const ps: N[] = [{ v: 1 }, { v: 2 }];
  let out: Ref<N>[] = [];
  for (const [a, b] of ps.map((x): [N, Ref<N>] => [{ v: x.v + 6 }, x])) if (b.v > 0) out.push(a);
  console.log(out[0]!.v);
}
// case: temporary_loop_reference_held_by_an_element_kept
// expect: 1,2
// expect: 2
// expect: 1,2
// A reference an element holds points where it did before the array was made.
type N = { v: i64 };
type G = { d: N; r: Ref<N> };
function later(ps: Ref<N[]>): Ref<N> {
  for (const u of ps.map((x): G => ({ d: { v: x.v + 6 }, r: x }))) if (u.d.v === 8) return u.r;
  return ps[0]!;
}
function main(): void {
  const ps: N[] = [{ v: 1 }, { v: 2 }];
  let out: Ref<N>[] = [];
  for (const u of ps.map((x): G => ({ d: { v: x.v + 6 }, r: x }))) out.push(u.r);
  console.log(out.map((r) => `${r.v}`).join(","));
  console.log(later(ps).v);
  let pairs: Ref<N>[] = [];
  for (const [a, b] of ps.map((x): [N, Ref<N>] => [{ v: x.v + 6 }, x])) if (a.v > 0) pairs.push(b);
  console.log(pairs.map((r) => `${r.v}`).join(","));
}
// case: loop_over_a_reference_a_call_gave_in_a_coroutine
// expect: 7s7,8s8,
// expect: 8s8,
// expect: 7s7,8s8,
// A loop in an async function or a generator reads the array where the reference points, as
// any other function's does.
type N = { v: i64; s: string };
type F = { d: N; k: i64 };
function n(v: i64): N {
  return { v, s: `s${v}` };
}
class Box {
  fs: F[];
  constructor() {
    this.fs = [{ d: n(7), k: 1 }, { d: n(8), k: 1 }];
  }
  all(): Ref<F[]> {
    return this.fs;
  }
}
// Fills what the loop freed, were it to free anything.
function fill(): i64 {
  let total = 0;
  for (let i = 0; i < 8; i++) {
    const fs: F[] = [{ d: n(i + 20), k: 2 }, { d: n(i + 30), k: 2 }];
    total += fs[1]!.d.v;
  }
  return total;
}
function shown(rs: Ref<Ref<N>[]>): string {
  let s = "";
  for (const r of rs) s += `${r.v}${r.s},`;
  return s;
}
function* each(bx: Ref<Box>): Generator<string> {
  let out: Ref<N>[] = [];
  for (const u of bx.all()) match (u) { case { d } => { out.push(d); } };
  yield "";
  fill();
  yield shown(out);
}
async function main(): Promise<void> {
  const bx = new Box();
  let out: Ref<N>[] = [];
  for (const u of bx.all()) out.push(u.d);
  fill();
  console.log(shown(out));
  let one: Ref<N>[] = [];
  for (const u of bx.all()) match (u) { case { d } => { if (d.v === 8) one.push(d); } };
  await sleep(1);
  fill();
  console.log(shown(one));
  for (const s of each(bx)) if (s !== "") console.log(s);
}
// case: temporary_loop_over_a_call_holding_references_kept
// error: 'out' would keep borrowing this temporary
// The array the call made holds references to its argument, and is dropped as the loop ends.
type N = { v: i64 };
type G = { d: N; r: Ref<N> };
function wrap(ps: Ref<N[]>): G[] {
  let o: G[] = [];
  for (const p of ps) o.push({ d: { v: p.v + 6 }, r: p });
  return o;
}
function main(): void {
  const ps: N[] = [{ v: 1 }, { v: 2 }];
  let out: Ref<N>[] = [];
  for (const u of wrap(ps)) out.push(u.d);
  console.log(out[0]!.v);
}
// case: temporary_loop_over_a_call_holding_references_matched
// error: 'out' would keep borrowing this temporary
type N = { v: i64 };
type G = { d: N; r: Ref<N> };
class Box {
  ps: N[];
  constructor() {
    this.ps = [{ v: 1 }, { v: 2 }];
  }
  gs(): G[] {
    let o: G[] = [];
    for (const p of this.ps) o.push({ d: { v: p.v + 6 }, r: p });
    return o;
  }
}
function main(): void {
  const bx = new Box();
  let out: Ref<N>[] = [];
  for (const u of bx.gs()) match (u) { case { d } => { out.push(d); } };
  console.log(out[0]!.v);
}
// case: temporary_loop_element_array_of_a_call_kept
// error: 'out' would keep borrowing this temporary
type N = { v: i64 };
type P = { sub: N };
type G = { d: N; r: Ref<P>; rs: Ref<N>[]; ns: N[] };
function wrap(ps: Ref<P[]>): G[] {
  let o: G[] = [];
  for (const p of ps) o.push({ d: { v: p.sub.v + 6 }, r: p, rs: [p.sub], ns: [{ v: 9 }] });
  return o;
}
function main(): void {
  const ps: P[] = [{ sub: { v: 1 } }, { sub: { v: 2 } }];
  let out: Ref<N>[] = [];
  for (const u of wrap(ps)) out.push(u.ns[0]!);
  console.log(out[0]!.v);
}
// case: temporary_loop_reference_reached_through_an_element_kept
// expect: 1,2
// expect: 1,2
// expect: 1,2
// expect: 2
// What is reached through a reference an element holds lives where that reference points.
type N = { v: i64 };
type P = { sub: N };
type G = { d: N; r: Ref<P>; rs: Ref<N>[] };
function wrap(ps: Ref<P[]>): G[] {
  let o: G[] = [];
  for (const p of ps) o.push({ d: { v: p.sub.v + 6 }, r: p, rs: [p.sub] });
  return o;
}
class Box {
  fs: N[];
  constructor() {
    this.fs = [{ v: 1 }, { v: 2 }];
  }
  all(): Ref<N[]> {
    return this.fs;
  }
}
function main(): void {
  const ps: P[] = [{ sub: { v: 1 } }, { sub: { v: 2 } }];
  let subs: Ref<N>[] = [];
  for (const u of wrap(ps)) subs.push(u.r.sub);
  console.log(subs.map((r) => `${r.v}`).join(","));
  let firsts: Ref<N>[] = [];
  for (const u of wrap(ps)) firsts.push(u.rs[0]!);
  console.log(firsts.map((r) => `${r.v}`).join(","));
  let held: Ref<P>[] = [];
  for (const u of wrap(ps)) held.push(u.r);
  console.log(held.map((r) => `${r.sub.v}`).join(","));
  // A reference the call gave is no temporary: its elements outlive the loop.
  const bx = new Box();
  let kept: Ref<N>[] = [];
  for (const u of bx.all()) if (u.v === 2) kept.push(u);
  console.log(kept.map((r) => `${r.v}`).join(","));
}
// case: references_chosen_by_nullish_stay_places
// A choice between two references to one union lends the place it chose, never a copy of it.
// expect: hello 1 1
// expect: kept given kept
type Text = string | i64;
class Kept<A extends Lifetime> {
  held: Ref<Text, A>;
  constructor(held: Ref<Text, A>) {
    this.held = held;
  }
  or(given: Ref<Text, A> | undefined): Ref<Text, A> {
    return given ?? this.held;
  }
}
function either<A extends Lifetime>(
  a: Ref<Text, A>,
  b: Ref<Text, A> | undefined,
): Ref<Text, A> {
  return b ?? a;
}
function chosen<A extends Lifetime>(
  a: Ref<Text, A>,
  b: Ref<Text, A> | undefined,
  first: boolean,
): { of: Ref<Text, A> } {
  const of: Ref<Text, A> = first ? a : (b ?? b ?? a);
  return { of };
}
function show(t: Ref<Text>): string {
  return typeof t === "string" ? t : `${t}`;
}
function main(): void {
  const word: Text = "hello";
  const one: Text = 1;
  console.log(
    show(either(one, word)),
    show(either(one, undefined)),
    show(chosen(one, word, true).of),
  );
  const [mine, other]: [Text, Text] = ["kept", "given"];
  const kept = new Kept(mine);
  console.log(
    show(kept.or(undefined)),
    show(kept.or(other)),
    show(chosen(mine, undefined, false).of),
  );
}
// case: recursive_references_chosen_by_nullish_stay_places
// expect: P1 Q2w Q2w
// expect: Q2w P1
type P = { v: i64 };
type Q = { v: i64; w: string; next: U | null };
type U = P | Q;
function pick<A extends Lifetime>(
  a: Ref<U, A>,
  b: Ref<U, A> | undefined,
): Ref<U, A> {
  return b ?? a;
}
function nested<A extends Lifetime>(
  a: Mut<U, A>,
  b: Ref<U, A> | undefined,
  c: boolean,
): Ref<U, A> {
  return c ? (b ?? a) : a;
}
function show(t: Ref<U>): string {
  return "w" in t ? `Q${t.v}${t.w}` : `P${t.v}`;
}
function main(): void {
  let p: U = { v: 1 };
  const q: U = { v: 2, w: "w", next: null };
  const lent: Ref<U> = q;
  console.log(
    show(pick(p, undefined)),
    show(pick(p, lent)),
    show(pick(q, undefined)),
  );
  console.log(show(nested(p, lent, true)), show(nested(p, lent, false)));
}
