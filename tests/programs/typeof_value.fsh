// case: typeof_value_known
// expect: number string boolean bigint object undefined function
// expect: number
// expect: 1
class Point {
  x: i64 = 0;
}
function main() {
  const n: i64 = 5;
  const s = "hi";
  const b = true;
  const big = 10n;
  const p = new Point();
  const f = (x: i64) => x + 1;
  console.log(typeof n, typeof s, typeof b, typeof big, typeof p, typeof undefined, typeof f);
  const t: string = typeof 1.5;
  console.log(t);
  console.log(typeof p.x === "number" ? 1 : 0);
}
// case: typeof_value_union
// expect: number
// expect: string
// expect: undefined
// expect: num
function describe(v: i64 | string | undefined): string {
  return typeof v;
}
function main() {
  console.log(describe(1));
  console.log(describe("a"));
  console.log(describe(undefined));
  const v: i64 | string = 3;
  switch (typeof v) {
    case "number":
      console.log("num");
      break;
    default:
      console.log("other");
  }
}
// case: typeof_value_generic
// expect: number string object
class Box {
  n: i64 = 1;
}
function name<T>(x: T): string {
  return typeof x;
}
function main() {
  console.log(name(1), name("s"), name(new Box()));
}
// case: typeof_value_computed
function f(): i64 {
  return 1;
}
function main() {
  const t = typeof f();  // error: 'typeof' as a value reads a name, 'this', a field or a literal
}
// case: typeof_value_no_move
// expect: object 3
// expect: number
function main() {
  const xs = [1, 2, 3];
  const t = typeof xs;
  const ys = xs;
  console.log(t, ys.length);
  const v: i64 | f64 = 2;
  console.log(typeof v);
}
// case: typeof_comparison_still_narrows
// expect: a 2
function f(v: string | i64): string {
  if (typeof v === "string") return v;
  return `${v + 1}`;
}
function main() {
  console.log(f("a"), f(1));
}

// case: typeof_value_unknown
// expect: number string
// expect: a number
// expect: a string
function main() {
  const n: unknown = 5;
  const s: unknown = "text";
  console.log(typeof n, typeof s);
  if (typeof n === "number") console.log("a number");
  if (typeof s === "string") console.log("a string");
}
