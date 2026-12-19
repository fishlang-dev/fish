// `u8.from(x)` gives x when it fits and null when it doesn't, `u8.saturate(x)` clamps it to the
// range, and `x as u8` still keeps the low bits.
// case: integer_from
// expect: 200 null null 0 255
// expect: -128 null 127 null
// expect: null 4294967295 null
// expect: 9223372036854775807 null null -1
// expect: 300 255
function main() {
  const n = 200;
  const big = 300;
  const minus = -1;
  console.log(u8.from(n), u8.from(big), u8.from(minus), u8.from(0), u8.from(255));
  const low: i64 = -128;
  console.log(i8.from(low), i8.from(low - 1), i8.from(127), i8.from(128));
  const top: u64 = 18446744073709551615;
  const word: u32 = 4294967295;
  console.log(u32.from(top), u64.from(word), i64.from(top));
  const max: u64 = 9223372036854775807;
  const neg: i8 = -1;
  console.log(i64.from(max), u64.from(neg), u128.from(neg), i128.from(neg));
  const small: u8 = 255;
  console.log(u16.from(big), u16.from(small));
}

// case: integer_saturate
// expect: 200 255 0 0 255
// expect: -128 -128 127 127
// expect: 4294967295 9223372036854775807 0 0
// expect: 255 -1
function main() {
  const n = 200;
  const big = 300;
  const minus = -1;
  console.log(u8.saturate(n), u8.saturate(big), u8.saturate(minus), u8.saturate(0), u8.saturate(255));
  const low: i64 = -128;
  console.log(i8.saturate(low), i8.saturate(low - 1), i8.saturate(127), i8.saturate(1000));
  const top: u64 = 18446744073709551615;
  const neg: i64 = -5;
  console.log(u32.saturate(top), i64.saturate(top), u64.saturate(neg), usize.saturate(neg));
  const wide: u16 = 255;
  console.log(u8.saturate(wide), i8.saturate(minus));
}

// case: integer_as_truncates
// expect: 44 255 -56
function main() {
  const big = 300;
  const minus = -1;
  const n = 200;
  console.log(big as u8, minus as u8, n as i8);
}

// case: integer_from_match
// expect: byte 7
// expect: too big
function main() {
  for (const v of [7, 1000]) {
    const b = u8.from(v);
    if (b === null) console.log("too big");
    else console.log("byte", b);
  }
}

// case: integer_from_float
// error: 'u8.from' takes an integer, not 'number'; a float converts with 'as'
function main() {
  console.log(u8.from(1.5));
}

// case: integer_from_arity
// error: 'u8.saturate' takes one integer
function main() {
  console.log(u8.saturate(1, 2));
}
