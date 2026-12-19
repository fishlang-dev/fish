// A type mismatch names, as notes, the part of the value's type that kept it from fitting: the
// field, element, union member or return each step turned on, outermost first.
// case: fit_reason_nested_field
// error: is not assignable to type
// error: note: its field 'inner' is
// error: note: its field 'n' is 'string', where
type Inner = { n: i64 };
type Outer = { name: string; inner: Inner };
function main(): void {
  const given = { name: "a", inner: { n: "x" } };
  const o: Outer = given;
  console.log(o.name);
}
// case: fit_reason_missing_field
// error: is not assignable to type
// error: has no field 'age', which
type Person = { name: string; age: i64 };
function main(): void {
  const given = { name: "a" };
  const p: Person = given;
  console.log(p.name);
}
// case: fit_reason_union_member
// error: is not assignable to type 'i64'
// error: note: its member 'string' isn't assignable to 'i64'
function f(x: i64 | string): i64 {
  const y: i64 = x;
  return y;
}
function main(): void {
  console.log(f(1));
}
// case: fit_reason_array_elements
// error: is not assignable to type 'string[]'
// error: note: its elements are 'i64', where 'string[]' holds 'string'
function main(): void {
  const xs: i64[] = [1];
  const ys: string[] = xs;
  console.log(ys.length);
}
// case: fit_reason_callback_return
// error: is not assignable to type
// error: note: it returns 'string', where
function main(): void {
  const f = (x: i64): string => `${x}`;
  const g: (x: i64) => i64 = f;
  console.log(g(1));
}
