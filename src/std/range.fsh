// The integers from `start` toward `end`, `end` left out, as TC39's Iterator.range counts them:
// with no step, by 1 up or down toward `end`; a step pointing away from `end` gives nothing.
// ponytail: a range ending within one step of i64's bounds overflows its last step; check before
// stepping if ranges that close to the bounds are needed.
function* range(start: i64, end: i64, step?: i64): Generator<i64> {
  const up = end > start;
  const by = step ?? (up ? 1 : -1);
  if (by === 0 && start !== end) panic("range's step can't be zero");
  if (up ? by < 0 : by > 0) return;
  let v = start;
  while (up ? v < end : v > end) {
    yield v;
    v += by;
  }
}
