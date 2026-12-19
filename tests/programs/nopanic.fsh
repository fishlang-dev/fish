// '@noPanic' functions, proven unable to panic by the ranges of their integers.
// case: nopanic_proven
// expect: 0 255 128 200
// expect: 25 7 0
// expect: 2 7 -1 9
// expect: 3 7 1
// expect: 6 9
// expect: 2166136261 true
type Part = i64 & Range<0, 1000>
type Total = i64 & Range<1, 1000>
type Slot = u8 & Range<0, 15>

@noPanic
function clampByte(x: i64): u8 {
  if (x < 0) return 0;
  if (x > 255) return 255;
  return x as u8;
}

@noPanic
function avgU8(a: u8, b: u8): i64 {
  return ((a as i64) + (b as i64)) / 2;
}

@noPanic
function pct(part: Part, total: Total): i64 {
  return (part * 100) / total;
}

@noPanic
function safeDiv(a: i64, b: i64): i64 {
  if (b === 0) return 0;
  if (b === -1) return 0;
  return a / b;
}

@noPanic
function count(xs: Ref<i64[]>, v: i64): i64 {
  let n = 0;
  for (let i = 0; i < xs.length; i++) {
    if (xs[i] === v) n++;
  }
  return n;
}

@noPanic
function firstOr(xs: Ref<i64[]>, d: i64): i64 {
  if (xs.length > 0) return xs[0];
  return d;
}

@noPanic
function last(xs: Ref<i64[]>): i64 {
  if (xs.length === 0) return -1;
  return xs[xs.length - 1];
}

@noPanic
function rises(xs: Ref<i64[]>): i64 {
  let n = 0;
  for (let i: usize = 0; i + 1 < xs.length; i++) {
    if (xs[i] < xs[i + 1]) n++;
  }
  return n;
}

@noPanic
function digit(c: u8): i64 {
  if (c >= 48 && c <= 57) return (c - 48) as i64;
  return -1;
}

@noPanic
function lookup(table: Ref<i64[]>, k: Slot): i64 {
  if (table.length < 16) return 0;
  return table[k as usize];
}

@noPanic
function each(xs: Ref<i64[]>): i64 {
  let n = 0;
  for (const _x of xs) n++;
  return n;
}

@noPanic
function hash(bytes: Ref<u8[]>): u32 {
  let h: u32 = 2166136261;
  for (let i = 0; i < bytes.length; i++) {
    h = (h ^ (bytes[i] as u32)).wrappingMul(16777619);
  }
  return h;
}

@noPanic
function twice(x: u8): u16 {
  return (clampByte(x as i64) as u16) * 2;
}

@noPanic
function small(x: i64): i64 & Range<0, 10> {
  return Math.min(Math.max(x, 0), 10) as i64 & Range<0, 10>;
}

function main() {
  const xs = [1, 2, 3, 2, 7];
  const table = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15];
  console.log(clampByte(-5), clampByte(300), avgU8(255, 1), twice(100));
  console.log(pct(250, 1000), safeDiv(15, 2), safeDiv(4, 0));
  console.log(count(xs, 2), last(xs), last([]), digit(57));
  console.log(rises(xs), firstOr(xs, 0) + 6, each([5]));
  console.log(lookup(table, 6), small(99) - 1);
  const empty: u8[] = [];
  const one: u8[] = [1];
  const two: u8[] = [2];
  console.log(hash(empty), hash(one) !== hash(two));
}
// case: nopanic_overflow
// error: '@noPanic' function 'addU8' may panic here: adding may overflow u8: its result may be from 0 to 510
@noPanic
function addU8(a: u8, b: u8): u8 {
  return a + b;
}

function main() {
  console.log(addU8(1, 2));
}
// case: nopanic_release
// mode: release
// error: '@noPanic' function 'grow' may panic here: multiplying may overflow i64
@noPanic
function grow(a: i64): i64 {
  return a * 2;
}

function main() {
  console.log(grow(1));
}
// case: nopanic_divide
// error: '@noPanic' function 'div' may panic here: dividing may be by zero
@noPanic
function div(a: i64, b: i64): i64 {
  return a / b;
}

function main() {
  console.log(div(4, 2));
}
// case: nopanic_divide_min
// error: dividing may overflow i64: its least value by -1
@noPanic
function div(a: i64, b: i64): i64 {
  if (b === 0) return 0;
  return a / b;
}

function main() {
  console.log(div(4, 2));
}
// case: nopanic_index
// error: '@noPanic' function 'first' may panic here: the index may be 0, outside a length of at least 0
@noPanic
function first(xs: Ref<i64[]>): i64 {
  return xs[0];
}

function main() {
  console.log(first([1]));
}
// case: nopanic_sum
// error: '@noPanic' function 'sum' may panic here: adding may overflow i64
@noPanic
function sum(xs: Ref<i64[]>): i64 {
  let s = 0;
  for (let i = 0; i < xs.length; i++) s += xs[i];
  return s;
}

function main() {
  console.log(sum([1, 2]));
}
// case: nopanic_loop_past_end
// error: '@noPanic' function 'pairs' may panic here: the index may be
@noPanic
function pairs(xs: Ref<i64[]>): i64 {
  let n = 0;
  for (let i = 0; i < xs.length; i++) {
    if (xs[i] === xs[i + 1]) n++;
  }
  return n;
}

function main() {
  console.log(pairs([1, 1]));
}
// case: nopanic_shift
// error: shifting i64 by
@noPanic
function bit(n: i64): i64 {
  return 1 << n;
}

function main() {
  console.log(bit(3));
}
// case: nopanic_unmarked_call
// error: 'helper' isn't '@noPanic', so it may panic; mark it '@noPanic' to have it proven too
function helper(x: i64): i64 {
  return x;
}

@noPanic
function caller(x: i64): i64 {
  return helper(x);
}

function main() {
  console.log(caller(1));
}
// case: nopanic_builtin_call
// error: only '@noPanic' functions and std's integer 'wrapping', 'checked' and 'saturating' methods, 'Math.min' and 'Math.max' may be called in a '@noPanic' function
@noPanic
function shout(x: i64): i64 {
  console.log(x);
  return x;
}

function main() {
  shout(1);
}
// case: nopanic_wrapping_div
// error: 'wrappingDiv' panics on a divisor of zero
@noPanic
function quotient(a: i64, b: i64): i64 {
  return a.wrappingDiv(b);
}

function main() {
  console.log(quotient(4, 2));
}
// case: nopanic_non_null
// error: '!' panics when the value is undefined
@noPanic
function unwrap(x: i64 | undefined): i64 {
  return x!;
}

function main() {
  console.log(unwrap(1));
}
// case: nopanic_refinement
// error: this 'as' panics when the value is outside its refinement, and it may be from 0 to 11
@noPanic
function tenth(x: u8): u8 & Range<0, 10> {
  if (x > 11) return 0 as u8 & Range<0, 10>;
  return x as u8 & Range<0, 10>;
}

function main() {
  console.log(tenth(3));
}
// case: nopanic_assert
// error: this assertion can't be proven to hold
@noPanic
function positive(x: i64): i64 {
  assert(x > 0);
  return x;
}

function main() {
  console.log(positive(1));
}
// case: nopanic_assert_proven
// expect: 6
@noPanic
function positive(x: u8): i64 {
  if (x === 0) return 1;
  assert(x > 0);
  return (x as i64) + 1;
}

function main() {
  console.log(positive(5));
}
// case: nopanic_not_function
// error: '@noPanic' marks a function
@noPanic
type Count = i64;

function main() {
  const c: Count = 1;
  console.log(c);
}
// case: nopanic_remainder_zero
// error: '@noPanic' function 'rem' may panic here: the remainder may be by zero: the divisor may be from 0 to 255; check that it isn't 0 first
@noPanic
function rem(a: u8, b: u8): u8 {
  return a % b;
}

function main() {
  console.log(rem(5, 2));
}
// case: nopanic_increment
// error: '@noPanic' function 'bump' may panic here: adding 1 may overflow u8: its result may be from 1 to 256
@noPanic
function bump(x: u8): u8 {
  let y = x;
  y++;
  return y;
}

function main() {
  console.log(bump(5));
}
