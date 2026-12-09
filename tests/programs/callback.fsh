// case: callback_index_type
// error: 'forEach' passes its callback an 'i64' here, not an 'i32'
function main() { [1, 2, 3].forEach((x, i: i32) => console.log(i)); }
// case: callback_widen
// expect: 1,1 10,20 0,1
// expect: a
// expect: 1
// expect: 2
// expect: 5,6
// A callback's parameter may widen what it is passed, a literal or an enum member to its base,
// or a value into a union, since each value is converted on the way in.
type K = "a" | "b";
type D = 1 | 2;
enum C { R, G }
function main() {
  const ks: K[] = ["a", "b"];
  const ds: D[] = [1, 2];
  console.log(ks.map((x: string) => x.length).join(), ds.map((x: i64) => x * 10).join(), [C.R, C.G].map((c: i64) => c).join());
  let zs: K[] = ["b", "a"];
  zs.sort((a: string, b: string) => a < b ? -1 : 1);
  console.log(zs[0]);
  [1, 2].forEach((x: i64 | null) => console.log(x ?? -1));
  console.log([4, 5].map((x: i64 | string) => typeof x === "string" ? 0 : x + 1).join());
}
// case: callback_conversions
// expect: 1,2,3
// expect: true|false
// expect: 1.5 2 null
// expect: 0.25 3
// `String`, `Number` and `parseFloat` given by name convert each element, passed it alone.
function main() {
  const xs: i64[] = [1, 2, 3];
  console.log(xs.map(String).join(","));
  console.log([true, false].map(String).join("|"));
  const ns = ["1.5", "2", "x"].map(Number);
  console.log(ns[0] ?? -1, ns[1] ?? -1, ns[2]);
  const fs = ["0.25", "3"].map(parseFloat);
  console.log(fs[0] ?? -1, fs[1] ?? -1);
}
// case: callback_boolean_refused
// error: 'Boolean' as a callback tests truthiness, which Fish doesn't have
function main() {
  const xs: (string | null)[] = ["a", null];
  console.log(xs.filter(Boolean).length);
}
// case: callback_parseint_refused
// error: 'parseInt' as a callback is passed the index as its radix
function main() {
  console.log(["1", "2"].map(parseInt).length);
}
// case: callback_conversion_shadowed
// expect: n1
// A function of the program's own named like a conversion is that function.
function String(n: i64): string { return `n${n}`; }
function main() {
  console.log([1].map(String).join());
}
