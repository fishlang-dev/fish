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
