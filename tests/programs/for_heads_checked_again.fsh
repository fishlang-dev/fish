// case: for_head_names_checked_again
// expect: 3
// expect: 4
// expect: 6
// A loop head declaring several names is checked again with its function: once a name's type
// comes from a later use, and for each instance of a generic function.
function count<T>(xs: Ref<T[]>): i64 {
  let t = 0;
  for (let i = 0, j = xs.length as i64; i < j; i++) t += 1;
  return t;
}
function pairs(xs: Ref<i64[]>): i64 {
  let t = 0;
  outer: for (let i = 0, j = xs.length - 1, step = 1; i < j; i += step, j--) {
    if (xs[i] === 0) continue outer;
    t += 2;
  }
  return t;
}
function main() {
  const xs = [1, 2, 3];
  let t = 0;
  for (let i = 0, n = xs.length; i < n; i++) t += 1;
  console.log(t);
  console.log(count(["a", "b", "c", "d"]));
  console.log(pairs([1, 2, 3, 4, 5, 6]));
}
// case: for_head_pattern_checked_again
// expect: 6 11
// A pattern in the head is taken apart into declarations of its own, wherever it stands in it.
function sum<T>(_v: T, o: { lo: i64; hi: i64 }): i64 {
  let t = 0;
  for (let i = 0, { lo, hi } = o; i < hi; i++) t += lo;
  return t;
}
function first<T>(_v: T, o: { lo: i64; hi: i64 }): i64 {
  let t = 0;
  for (let { lo, hi } = o, i = 0; i < hi; i++) t += lo + i;
  return t;
}
function main() {
  console.log(sum("s", { lo: 2, hi: 3 }), first(1, { lo: 5, hi: 2 }));
}
// case: for_head_pattern_typed_by_its_use
// expect: 16
// A plain function is checked again too, once a use types one of its bindings.
function plain(xs: Ref<i64[]>): i64 {
  let t = 0;
  for (let i = 0, n = 2, [a, b] = [3, 4]; i < n; i++) t += a + b;
  for (let j = 0, n = xs.length; j < n; j++) t += 1;
  return t;
}
function main() { console.log(plain([1, 2])); }
