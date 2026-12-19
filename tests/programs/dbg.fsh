// case: dbg_values
// expect: 6 hi 3 z
// stderr: [dbg_values.fsh:8:13] 1 + 2 = 3
// stderr: [dbg_values.fsh:9:13] "hi" = 'hi'
// stderr: [dbg_values.fsh:10:14] [1, 2, 3] = [ 1, 2, 3 ]
// stderr: [dbg_values.fsh:12:16] p = { x: 1, y: 'z' }
type P = { x: i64; y: string };
function main() {
  const a = dbg(1 + 2) * 2;
  const s = dbg("hi");
  const xs = dbg([1, 2, 3]);
  const p: P = { x: 1, y: "z" };
  const q: P = dbg(p);
  console.log(a, s, xs.length, q.y);
}
// case: dbg_moves
// expect: 2
// stderr: [dbg_moves.fsh:5:16] names = [ 'a', 'b' ]
function main() {
  const names = ["a", "b"];
  const kept = dbg(names);
  console.log(kept.length);
}
// case: dbg_release
// mode: release
// expect: 3
function main() {
  console.log(dbg(1 + 2));
}
// case: dbg_shadowed
// expect: mine 4
function dbg(n: i64): i64 {
  console.log("mine", n);
  return n;
}
function main() {
  dbg(4);
}
// case: dbg_arity
// error: 'dbg' takes the one value to show
function main() {
  dbg(1, 2);
}
