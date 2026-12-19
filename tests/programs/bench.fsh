// Top-level bench blocks, which every build leaves out, and blackBox.
// case: benches_left_out
// expect: 3
function add(a: i64, b: i64): i64 {
  return a + b;
}
bench("adds", () => {
  const n: i64 = true;
  add(1, 2);
});
bench("with a function", function () {
  throw new Error("never built");
});
function main() {
  console.log(add(1, 2));
}
// case: benches_left_out_of_release
// mode: release
// expect: ran
bench("x", () => {
  const n: i64 = "no";
});
function main() {
  console.log("ran");
}
// case: bench_without_a_name
// error: bench_without_a_name.fsh:2:1: error[E1106]: a benchmark is written as 'bench("name", () => { ... })' at the top level of a file
bench(1);
function main() {}
// case: bench_without_a_body
// error: bench_without_a_body.fsh:3:1: error[E1106]: a benchmark is written as
function main() {}
bench("a", 2);
// case: bench_taking_parameters
// error: its body taking no parameters
bench("a", (n: i64) => {});
function main() {}
// case: bench_async
// error: a benchmark can't be async; its body runs synchronously, many times over
bench("a", async () => {});
function main() {}
// case: bench_name_with_a_line_break
// error: bench_name_with_a_line_break.fsh:2:7: error[E1106]: a benchmark's name is one line, so it can't hold a line break
bench("two\nlines", () => {});
function main() {}
// case: bench_as_a_local_name
// expect: 4
function main() {
  const bench = (n: i64): i64 => n * 2;
  console.log(bench(2));
}
// case: black_box_gives_values_back
// expect: 42
// expect: fish
// expect: 3 [ 1, 2, 3 ]
// expect: 7
type Point = { x: i64; y: i64 };
function main() {
  console.log(blackBox(42));
  const name = "fish";
  console.log(blackBox(name));
  const list = blackBox([1, 2, 3]);
  console.log(list.length, list);
  const p: Point = { x: 3, y: 4 };
  const q = blackBox(p);
  console.log(q.x + q.y);
}
// case: black_box_in_release
// mode: release
// expect: 4950
function main() {
  let sum: i64 = 0;
  for (let i: i64 = 0; i < 100; i++) sum += blackBox(i);
  console.log(blackBox(sum));
}
// case: black_box_is_an_opaque_call
// mode: llvm
// ir: fsh_rt_black_box
function main() {
  blackBox(1);
}
// case: black_box_own_function
// expect: mine 2
function blackBox(n: i64): string {
  return `mine ${n}`;
}
function main() {
  console.log(blackBox(2));
}
// case: black_box_address_is_std_only
// error: __blackBoxAddress
function main() {
  const n: i64 = 1;
  __blackBoxAddress(n);
}
