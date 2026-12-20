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
