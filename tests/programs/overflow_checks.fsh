// `--release --overflow-checks` keeps arithmetic overflow panics in an optimized build, where a
// plain release build wraps.
// case: overflow_checks_add
// mode: release
// mode: overflow-checks
// panic: attempt to add with overflow
function bump(n: i64): i64 { return n + 1; }
function main() {
  console.log(bump(9223372036854775807));
}

// case: overflow_checks_narrow
// mode: release
// mode: overflow-checks
// expect: 254
// panic: attempt to multiply with overflow
function main() {
  let x: u8 = 127;
  x = x * 2;
  console.log(x);
  const y: u8 = 200;
  console.log(y * 2);
}

// case: overflow_checks_shift
// mode: release
// mode: overflow-checks
// panic: attempt to shift left with overflow
function main() {
  const amount: i64 = 64;
  console.log(1 << amount);
}

// case: overflow_checks_off_wraps
// mode: release
// expect: -9223372036854775808
function bump(n: i64): i64 { return n + 1; }
function main() {
  console.log(bump(9223372036854775807));
}

// case: overflow_checks_methods_unchanged
// mode: release
// mode: overflow-checks
// expect: -128 null
function main() {
  const max: i8 = 127;
  console.log(max.wrappingAdd(1), max.checkedAdd(1));
}
