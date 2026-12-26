// Object.is: === with floats compared as SameValue, NaN equal to NaN and -0 apart from 0.
// case: object_is
// expect: true false true false true
// expect: false true true false
// expect: true false
// expect: true false
function main() {
  const nan = 0.0 / 0.0;
  const zero = 0.0;
  const negative = -0.0;
  console.log(Object.is(nan, nan), Object.is(zero, negative), Object.is(1.5, 1.5), nan === nan, zero === negative);
  console.log(Object.is(1, 2), Object.is("a", "a"), Object.is(10n, 10n), Object.is(true, false));
  const f: f32 = -0.0;
  const g: f32 = 0.0;
  console.log(Object.is(f, f), Object.is(f, g));
  const maybe: f64 | null = nan;
  const none: f64 | null = null;
  console.log(Object.is(maybe, nan), Object.is(none, nan));
}
// case: object_is_of_comparisons
// expect: true true true
// expect: true true
// A comparison or a search that is itself compared by Object.is keeps its own meaning.
function main() {
  const nan: f64 | null = 0.0 / 0.0;
  const zero = 0.0;
  const negative = -0.0;
  console.log(Object.is(nan === nan, false), Object.is(zero === negative, true), Object.is(Object.is(zero, negative), false));
  const xs = [negative];
  console.log(Object.is(xs.includes(zero), true), Object.is(xs.indexOf(zero), 0));
}
// case: object_is_objects
// error: 'Object.is' compares by identity, which Fish's values don't have
function main() {
  const a = [1];
  console.log(Object.is(a, [1]));
}
// case: object_is_arguments
// error: 'Object.is' takes 2 arguments
function main() {
  console.log(Object.is(1));
}
