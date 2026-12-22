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

// case: callback_optional_parameter
// expect: -1
// expect: 4
// expect: none 2
// expect: -1
// expect: 7
// A call may leave out the optional parameters a function type ends with, stored or not.
function each(cb: (x?: i64) => void) {
  cb();
  cb(4);
}
function two(cb: (a: string, b?: i64) => string): string {
  return cb("none");
}
type Held = { cb: (x?: i64) => void };
function main() {
  each((x?: i64) => console.log(x ?? -1));
  console.log(two((a: string, b?: i64) => `${a} ${b ?? 2}`));
  const held: Held = { cb: (x?: i64) => console.log(x ?? -1) };
  held.cb();
  held.cb(7);
}

// case: callback_defaulted_extra_parameter
// expect: 1 2
// expect: 1 3
function each(cb: (x: i64) => void) {
  cb(1);
}
function main() {
  const f = (x: i64, y: i64 = 2): void => console.log(x, y);
  each(f);
  const g = (x: i64, y?: i64): void => console.log(x, y ?? 3);
  each(g);
}

// case: callback_required_parameter_left_out
// error: expected 1 argument, but got 0
function each(cb: (x: i64) => void) {
  cb();
}
function main() {
  each((x: i64) => console.log(x));
}
