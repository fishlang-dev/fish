// case: numeric_edges
// expect: 10000000000 0.00001 31 10n 1000 0.5
function main() {
  console.log(1e10, 1E-5, 0x1F, 0b1010n, 1_000, 5e-1);
}
// case: numeric_exponent_operator
function main() {
  const x = 1e*2;
}
// error: digit expected
// case: numeric_exponent_letter
function main() {
  const x = 1ea2;
}
// error: digit expected
// case: numeric_exponent_bare
function main() {
  const x = 1e;
}
// error: digit expected
// case: numeric_exponent_sign
function main() {
  const x = 1e+;
}
// error: digit expected
// case: numeric_hex_empty
function main() {
  const x = 0x;
}
// error: hexadecimal digit expected
// case: numeric_binary_empty
function main() {
  const x = 0b;
}
// error: binary digit expected
// case: numeric_octal_empty
function main() {
  const x = 0o;
}
// error: octal digit expected
// case: numeric_binary_bad_digit
function main() {
  const x = 0b2;
}
// error: binary digit expected
// case: numeric_separator_after_prefix
function main() {
  const x = 0x_1;
}
// error: numeric separators are not allowed here
// case: numeric_separator_trailing
function main() {
  const x = 1_;
}
// error: numeric separators are not allowed here
// case: numeric_separator_doubled
function main() {
  const x = 1__0;
}
// error: multiple consecutive numeric separators are not permitted

// case: numeric_literals_member_after_a_dot
// expect: 1 1.5
function main() {
  console.log(1..toString(), 1.5.toString());
}

// case: numeric_literals_separator_after_zero
// error: a number can't start with an extra '0'
function main() {
  console.log(0_1);
}

// case: numeric_literals_leading_zero
// error: a number can't start with an extra '0'
function main() {
  console.log(00);
}
