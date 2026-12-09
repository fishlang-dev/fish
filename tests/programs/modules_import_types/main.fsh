// expect: 3 4 7
// expect: 10 hi 2
// expect: 6 5
// An import type names a type another module exports, its type arguments and a path through a
// namespace included, and `typeof` one reads an exported value's type, as TypeScript does, each
// resolved while compiling. A name written twice is imported once.
type Pair = import("./other").Pair;
function sum(p: import("./other").Pair): i64 {
  return p.left + p.right;
}
function main() {
  const p: Pair = { left: 3, right: 4 };
  console.log(p.left, p.right, sum(p));
  const b: import("./other").Box<string> = { value: "hi" };
  const n: import("./other").Shapes.Size = { width: 10 };
  const twice: typeof import("./other").twice = (x: i64): i64 => x * 2;
  console.log(n.width, b.value, twice(1));
  const add: typeof import("./other")["add"] = (a: i64, c: i64): i64 => a + c;
  const items: import("./other").Box<import("./other").Pair>[] = [{ value: { left: 1, right: 5 } }];
  console.log(add(2, 4), items[0]!.value.right);
}
