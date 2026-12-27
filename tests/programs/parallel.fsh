// case: parallel_map_order
// expect: 1,4,9,16,25,36,49,64,81,100
// expect: ordered true 1000
async function main() {
  const squares = await parallel([1, 2, 3, 4, 5, 6, 7, 8, 9, 10]).map((x) => x * x);
  console.log(squares.join(","));
  let many: i64[] = [];
  for (let i = 0; i < 1000; i++) many.push(i);
  const doubled = await parallel(many).map((x) => x * 2);
  let ok = true;
  for (let i: usize = 0; i < doubled.length; i++) if (doubled[i] !== (i as i64) * 2) ok = false;
  console.log("ordered", ok, doubled.length);
}
// case: parallel_map_function
// expect: 832040,832040,832040,832040,832040,832040,832040,832040
// expect: 0
function fib(n: i64): i64 {
  return n < 2 ? n : fib(n - 1) + fib(n - 2);
}
async function main() {
  const results = await parallel([30, 30, 30, 30, 30, 30, 30, 30]).map(fib);
  console.log(results.join(","));
  const none: i64[] = [];
  const empty = await parallel(none).map(fib);
  console.log(empty.length);
}
// case: parallel_map_captures
// expect: 3,6,9
// expect: fish-1,fish-2
async function main() {
  const k = 3;
  const words = ["a", "bb", "ccc"];
  const scaled = await parallel(words).map((s) => (s.length as i64) * k);
  console.log(scaled.join(","));
  const label = "fish";
  const named = await parallel([1, 2]).map((n) => `${label}-${n}`);
  console.log(named.join(","));
}
// case: parallel_map_closure_and_function
// expect: 2,4 1,1
// expect: 3
function fib(n: i64): i64 {
  return n < 2 ? n : fib(n - 1) + fib(n - 2);
}
async function main() {
  const doubled = await parallel([1, 2]).map((x) => x * 2);
  const fibs = await parallel([1, 2]).map(fib);
  console.log(doubled.join(","), fibs.join(","));
  for (let i: usize = 0; i < 1; i++) console.log(doubled[i] + fibs[i]);
}
// case: parallel_map_one_worker
// env: FISH_WORKERS=1
// expect: 10,20,30
async function main() {
  const ys = await parallel([1, 2, 3]).map((x) => x * 10);
  console.log(ys.join(","));
}
// case: parallel_map_panic
// panic: a task this awaited panicked: index out of bounds: the len is 2 but the index is 5
async function main() {
  const ys = await parallel([0, 1, 5]).map((i) => [10, 20][i as usize]);
  console.log(ys.length);
}
// case: parallel_map_named_type
// expect: 4
async function main() {
  const work: Parallel<string> = parallel(["ab", "cd"]);
  const lengths = await work.map((s) => s.length);
  let total: usize = 0;
  for (const n of lengths) total += n;
  console.log(total);
}
// case: parallel_maps_before_an_indexed_loop
// expect: 2
// expect: 4
// expect: 0
function fib(n: i64): i64 {
  return n < 2 ? n : fib(n - 1) + fib(n - 2);
}
async function main() {
  const empty: i64[] = [];
  const doubled = await parallel([1, 2]).map((x) => x * 2);
  const none = await parallel(empty).map(fib);
  for (let i = 0; i < 2; i++) console.log(doubled[i]);
  console.log(none.length);
}
// case: parallel_map_null_items
// expect: 1000 true
// expect: 143
// Null items are given to the function, and null results kept in their places.
async function main() {
  let xs: (i64 | null)[] = [];
  for (let i = 0; i < 1000; i++) xs.push(i % 7 === 0 ? null : i);
  const same = await parallel(xs.clone()).map((x: i64 | null): i64 | null => x);
  console.log(same.length, same.every((x, i) => x === xs[i as usize]));
  const nulls = await parallel(xs).map((x: i64 | null): boolean => x === null);
  console.log(nulls.filter((x) => x).length);
}
