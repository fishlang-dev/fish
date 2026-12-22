// Index checks dropped in a counting loop whose condition proves them, and kept everywhere else.

// case: bounds_checks_dropped
// mode: llvm
// ir-not: panicked at bounds_checks_dropped.fsh:7:12:\0A\00
// ir-not: panicked at bounds_checks_dropped.fsh:8:5:\0A\00
function total(xs: i64[]): i64 {
  let sum = 0;
  for (let i = 0; i < xs.length; i++) {
    sum += xs[i] * 2;
    xs[i] = sum;
  }
  return sum;
}
function main() {
  let xs: i64[] = [1, 2, 3];
  console.log(total(xs));
}

// case: bounds_checks_kept_when_changed
// The body pushes to the array, so the length the condition read can change.
// mode: llvm
// ir: panicked at bounds_checks_kept_when_changed.fsh:7:12:\0A\00
function grow(xs: Mut<i64[]>): i64 {
  let sum = 0;
  for (let i = 0; i < xs.length; i++) {
    sum += xs[i];
    if (sum < 10) xs.push(1);
  }
  return sum;
}
function main() {
  let xs: i64[] = [1, 2, 3];
  console.log(grow(xs));
}

// case: bounds_checks_kept_when_counter_written
// The body moves the counter on, so it can pass the length.
// mode: llvm
// ir: panicked at bounds_checks_kept_when_counter_written.fsh:8:12:\0A\00
function skip(xs: i64[]): i64 {
  let sum = 0;
  for (let i = 0; i < xs.length; i++) {
    i += 1;
    sum += xs[i];
  }
  return sum;
}
function main() {
  console.log(skip([1, 2, 3, 4]));
}

// case: bounds_checks_run
// expect: 12
// expect: 1,4,9
// expect: 3
function main() {
  let xs: i64[] = [1, 2, 3];
  let sum = 0;
  for (let i = 0; i < xs.length; i++) {
    sum += xs[i] * 2;
    xs[i] = sum - xs[i] * 2 + xs[i];
  }
  console.log(sum);
  console.log(xs.join(","));
  let n = 0;
  for (let i: usize = 0; i < xs.length; i++) n += 1;
  console.log(n);
}

// case: bounds_checks_unproven_panics
// A condition that doesn't prove the index leaves its check, which still panics.
// panic: index out of bounds: the len is 3 but the index is 3
function main() {
  const xs: i64[] = [1, 2, 3];
  let sum = 0;
  for (let i = 0; i <= xs.length; i++) sum += xs[i];
  console.log(sum);
}

// case: bounds_checks_dropped_in_nested_functions
// A nested function's own loop over what it captures, and one beside closures and calls that
// don't capture its array, still lose their checks.
// mode: llvm
// ir-not: panicked at bounds_checks_dropped_in_nested_functions.fsh:10:14:\0A\00
// ir-not: panicked at bounds_checks_dropped_in_nested_functions.fsh:16:12:\0A\00
function total(xs: i64[], ys: i64[]): i64 {
  function own(): i64 {
    let sum = 0;
    for (let i = 0; i < xs.length; i++) {
      sum += xs[i];
    }
    return sum;
  }
  let sum = own();
  for (let i = 0; i < ys.length; i++) {
    sum += ys[i] + own();
  }
  return sum;
}
function main() {
  console.log(total([1, 2, 3], [4, 5]));
}
