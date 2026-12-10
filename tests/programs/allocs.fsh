// Programs stating how many heap allocations they make from `main` on, as `// allocs:` checks.
// case: allocs_none
// expect: 42
// allocs: 0
// Numbers and values on the stack allocate nothing.
class Point { constructor(public x: i64, public y: i64) {} }
function main(): void {
  const p = new Point(40, 2);
  console.log(p.x + p.y);
}
// case: allocs_array
// expect: 3
// allocs: 1
// An array literal's elements are one block.
function main(): void {
  const xs: i64[] = [1, 2, 3];
  console.log(xs.length);
}
// case: allocs_loop
// expect: 11
// expect: 12
// expect: 13
// expect: 14
// allocs: 4
// A top-level constant is built before `main`, so only the loop's arrays are counted.
const TABLE: i64[] = [10, 20, 30];
function main(): void {
  for (let i = 0; i < 4; i++) {
    const xs: i64[] = [i, i + 1];
    console.log(xs[1]! + TABLE[0]!);
  }
}
