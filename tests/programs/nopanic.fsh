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
// case: nopanic_alias_literal
// error: may panic here: adding may overflow i64
@noPanic
function next(): i64 {
  let n: i64 = 1;
  if (n < 10) {
    let box: { r: Mut<i64> } = { r: n };
    box.r = 9223372036854775807;
  }
  return n + 1;
}

function main() {
  console.log(next());
}
// case: nopanic_alias_conditional
// error: may panic here: adding may overflow i64
@noPanic
function next(first: boolean): i64 {
  let a: i64 = 1;
  let b: i64 = 2;
  {
    let r: Mut<i64> = first ? a : b;
    r = 9223372036854775807;
  }
  return a + 1;
}

function main() {
  console.log(next(true));
}
// case: nopanic_alias_type_name
// error: may panic here: adding may overflow i64
type Count = Mut<i64>;

@noPanic
function fill(n: Count): void {
  n = 9223372036854775807;
}

@noPanic
function next(): i64 {
  let n: i64 = 1;
  fill(n);
  return n + 1;
}

function main() {
  console.log(next());
}
// case: nopanic_condition_changes
// error: dividing may be by zero
@noPanic
function reset(n: Mut<i64>): boolean {
  n = 0;
  return true;
}

@noPanic
function share(by: i64): i64 {
  let n = by;
  if (n > 0 && reset(n)) return 10 / n;
  return 0;
}

function main() {
  console.log(share(2));
}
// case: nopanic_finally_changes
// error: outside a length of at least 0
@noPanic
function first(): i64 {
  let xs: i64[] = [1];
  if (xs.length < 1) return 0;
  for (let i = 0; i < 2; i++) {
    try {
      continue;
    } finally {
      xs = [];
    }
  }
  return xs[0];
}

function main() {
  console.log(first());
}
// case: nopanic_assigned_value_changes
// error: outside a length of at least 0
@noPanic
function clear(xs: Mut<i64[]>): i64 {
  xs = [];
  return 1;
}

@noPanic
function set(xs: Mut<i64[]>): void {
  if (xs.length > 0) xs[0] = clear(xs);
}

function main() {
  let xs: i64[] = [1];
  set(xs);
}
// case: nopanic_guard_changes
// error: outside a length of at least 0
@noPanic
function clear(xs: Mut<i64[]>): boolean {
  xs = [];
  return false;
}

@noPanic
function pick(v: i64): i64 {
  let xs: i64[] = [1];
  return match (v) {
    case 1 if clear(xs) => 0,
    case _ => {
      const first = xs[0];
      return first;
    },
  };
}

function main() {
  console.log(pick(1));
}
// case: nopanic_truncated_check
// error: outside a length of at least 1
@noPanic
function at(xs: Ref<i64[]>, i: i64): i64 {
  if (i >= 0 && (i as u8 as usize) < xs.length) return xs[i as usize];
  return 0;
}

function main() {
  console.log(at([1], 256));
}
// case: nopanic_exact_cast_check
// expect: 7
@noPanic
function at(xs: Ref<i64[]>, i: i64): i64 {
  if (i >= 0 && (i as usize) < xs.length) return xs[i as usize];
  return 0;
}

function main() {
  console.log(at([7], 0));
}
// case: nopanic_dispose_parameter
// error: 'h' may still hold a value here whose drop may panic
class Handle {
  id: i64 = 0;
  [Symbol.dispose]() {
    const xs: i64[] = [];
    console.log(xs[0]);
  }
}

@noPanic
function id(h: Handle): i64 {
  return h.id;
}

function main() {
  console.log(id(new Handle()));
}
// case: nopanic_dispose_overwritten
// error: assigning here drops the old value
class Handle {
  id: i64 = 0;
  [Symbol.dispose]() {
    const xs: i64[] = [];
    console.log(xs[0]);
  }
}

@noPanic
function set(o: Mut<{ h: Handle }>, h: Handle): void {
  o.h = h;
}

function main() {
  let o = { h: new Handle() };
  set(o, new Handle());
}
// case: nopanic_dispose_on_error
// error: '[Symbol.dispose]' may panic
class Handle {
  id: i64 = 0;
  [Symbol.dispose]() {
    const xs: i64[] = [];
    console.log(xs[0]);
  }
}

@noPanic
function check(bad: boolean): i64 throws string {
  if (bad) throw "bad";
  return 1;
}

@noPanic
function pair(h: Handle): { h: Handle; n: i64 } throws string {
  return { h, n: check(true) };
}

function main() {
  try {
    pair(new Handle());
  } catch (e) {
    console.log("caught");
  }
}
// case: nopanic_dispose_shared
// error: 'h' may still hold a value here whose drop may panic
class Handle {
  id: i64 = 0;
  [Symbol.dispose]() {
    const xs: i64[] = [];
    console.log(xs[0]);
  }
}

@noPanic
function one(h: shared<Handle>): i64 {
  return 1;
}

function main() {
  console.log(one(shared(new Handle())));
}
// case: nopanic_dispose_passed_on
// expect: 3
// expect: closed
// expect: closed
class Handle {
  id: i64 = 0;
  [Symbol.dispose]() {
    console.log("closed");
  }
}

@noPanic
function pass(h: Handle): Handle {
  return h;
}

@noPanic
function wrap(
  h: Handle,
  other: Handle | null,
): { h: Handle; other: Handle | null; n: i64 } {
  let kept = pass(h);
  for (let i = 0; i < 2; i++) kept = pass(kept);
  if (other === null) return { h: kept, other: null, n: 1 };
  return { h: kept, other, n: 3 };
}

function main() {
  const w = wrap(new Handle(), new Handle());
  console.log(w.n);
}
// case: nopanic_dispose_proven
// expect: 0
class Handle {
  id: i64 = 0;
  [Symbol.dispose](this: Mut<this>) {
    this.id = 0;
  }
}

@noPanic
function swap(o: Mut<{ h: Handle }>, h: Handle, spare: Handle): i64 {
  o.h = h;
  return spare.id;
}

function main() {
  let o = { h: new Handle() };
  console.log(swap(o, new Handle(), new Handle()));
}
// case: nopanic_equals
// error: comparing these runs an 'equals' that can't be proven
class Rule {
  id: i64 = 1;
  equals(o: Ref<Rule>): boolean {
    const xs: i64[] = [];
    return xs[0] === o.id;
  }
}

@noPanic
function same(a: Ref<Rule[]>, b: Ref<Rule[]>): boolean {
  return a === b;
}

function main() {
  console.log(same([new Rule()], [new Rule()]));
}
// case: nopanic_equals_proven
// expect: true
class Rule {
  id: i64 = 1;
  equals(o: Ref<Rule>): boolean {
    return this.id === o.id;
  }
}

@noPanic
function same(a: Ref<Rule>, b: Ref<Rule>): boolean {
  return a === b;
}

function main() {
  console.log(same(new Rule(), new Rule()));
}
// case: nopanic_error_from
// error: raising this error wraps it with a 'from' that can't be proven
class DbError {
  code: i64 = 1;
}
class ApiError implements From<DbError> {
  code: i64;
  constructor(code: i64) {
    this.code = code;
  }
  static from(e: DbError): ApiError {
    const codes: i64[] = [];
    return new ApiError(codes[0]);
  }
}

@noPanic
function query(e: DbError): i64 throws DbError {
  throw e;
}

@noPanic
function serve(e: DbError): i64 throws ApiError {
  return query(e);
}

function main() {
  try {
    serve(new DbError());
  } catch (e) {
    console.log("caught");
  }
}
// case: nopanic_accessor_in_dyn
// error: 'n' may be an accessor of the class this Dyn holds
interface Counted {
  n: i64;
}
class Late implements Counted {
  get n(): i64 {
    const xs: i64[] = [];
    return xs[0];
  }
  set n(v: i64) {}
}

@noPanic
function read(c: Ref<Dyn<Counted>>): i64 {
  return c.n;
}

function main() {
  const c: Dyn<Counted> = new Late();
  console.log(read(c));
}
// case: nopanic_await_unproven
// error: awaiting this runs code that may panic
async function boom(): Promise<i64> {
  const xs: i64[] = [];
  return xs[0];
}

@noPanic
async function wait(p: Promise<i64>): Promise<i64> {
  return await p;
}

async function main(): Promise<void> {
  console.log(await wait(boom()));
}
// case: nopanic_await_proven
// expect: 3
@noPanic
async function one(n: i32): Promise<i32> {
  return n;
}

@noPanic
async function both(): Promise<i64> {
  const later = one(1);
  const now = await one(2);
  return (now as i64) + ((await later) as i64);
}

async function main(): Promise<void> {
  console.log(await both());
}
// case: nopanic_lazy_const
// error: reading 'first' for the first time makes its value
const first = lazy(() => {
  const xs: i64[] = [];
  return xs[0];
});

@noPanic
function read(): i64 {
  return first;
}

function main() {
  console.log(read());
}
// case: nopanic_run_time_const
// error: reading 'share' for the first time makes its value
const count = process.argv.length;
const share = 10 / (count - count);

@noPanic
function read(): usize {
  return share;
}

function main() {
  console.log(read());
}
// case: nopanic_run_time_const_proven
// expect: true
const count = process.argv.length;

@noPanic
function some(): boolean {
  return count > 0;
}

function main() {
  console.log(some());
}
// case: nopanic_start_up_const
// error: reading 'name' before the start-up code makes it
const name = (process.env.NOT_SET_HERE ?? "four").trim();

@noPanic
function size(): usize {
  return name.length;
}

function main() {
  console.log(size());
}
// case: nopanic_start_up_const_through
// error: reading 'size' for the first time makes its value
const name = (process.env.NOT_SET_HERE ?? "four").trim();
const size = name.length;

@noPanic
function some(): boolean {
  return size > 0;
}

function main() {
  console.log(some());
}
// case: nopanic_union_ref_as
// error: this 'as' panics when the union holds another member
@noPanic
function count(v: Ref<string | i64>): i64 {
  return v as i64;
}

function main() {
  console.log(count("a"));
}
// case: nopanic_bigint_unbounded
// error: dividing may be by zero
@noPanic
function share(n: bigint): bigint {
  return (
    1n / (n - 3213876088517980551083924184682325205044405987565585670602752n)
  );
}

function main() {
  console.log(share(1n << 201n));
}
// case: nopanic_nullish_divisor
// error: dividing may be by zero
@noPanic
function share(by: i64 | null, other: i64): i64 {
  return 10 / (by ?? other);
}

function main() {
  console.log(share(null, 0));
}
// case: nopanic_discarded_result
// error: this value is dropped here, and its '[Symbol.dispose]' may panic
class Handle {
  id: i64 = 0;
  [Symbol.dispose]() {
    const xs: i64[] = [];
    console.log(xs[0]);
  }
}

@noPanic
function pass(h: Handle): Handle {
  return h;
}

@noPanic
function lose(h: Handle): void {
  pass(h);
}

function main() {
  lose(new Handle());
}
// case: nopanic_equals_recursive
// expect: true
class Tree {
  id: i64 = 1;
  under: Tree[] = [];
  equals(o: Ref<Tree>): boolean {
    return this.id === o.id && this.under === o.under;
  }
}

@noPanic
function same(a: Ref<Tree>, b: Ref<Tree>): boolean {
  return a === b;
}

function main() {
  console.log(same(new Tree(), new Tree()));
}
// case: nopanic_truncated_length
// expect: 3
@noPanic
function last(xs: Ref<i64[]>): i64 {
  let out: i64 = 0;
  for (let i: i32 = 0; i < (xs.length as i32); i++) out = xs[i as usize];
  return out;
}

function main() {
  console.log(last([1, 2, 3]));
}
// case: nopanic_bigint_shift
// expect: 5n 40n 81n
@noPanic
function half(x: bigint): bigint {
  return x >> 1n;
}

@noPanic
function scaled(x: bigint): bigint {
  if (x < 0n || x > 1000n) return 0n;
  return x << 2n;
}

@noPanic
function squared(x: bigint): bigint {
  if (x < 0n || x > 1000n) return 0n;
  return x ** 2n;
}

function main() {
  console.log(half(10n), scaled(10n), squared(9n));
}
// case: nopanic_bigint_shift_unbounded
// error: this shift may pass a bigint's largest size
@noPanic
function scaled(x: bigint, by: bigint): bigint {
  return x << by;
}

function main() {
  console.log(scaled(1n, 1n << 31n));
}
// case: nopanic_dispose_union_narrowed
// expect: closed
// expect: done
class Handle {
  id: i64 = 0;
  [Symbol.dispose]() {
    console.log("closed");
  }
}

@noPanic
function pass(v: Handle | i64): Handle | i64 {
  if (v instanceof Handle) return v;
  return v;
}

function main() {
  pass(new Handle());
  console.log("done");
}
// case: nopanic_lend_through_bang
// error: '@noPanic' function 'share' may panic here
@noPanic
function zero(n: Mut<i64>): void {
  n = 0;
}

@noPanic
function share(v: i64 | null): i64 {
  let n = v;
  if (n === null || n < 1) return 0;
  zero(n!);
  return 10 / n;
}

function main() {
  console.log(share(3));
}
// case: nopanic_write_through_bang
// error: '@noPanic' function 'first' may panic here
type Outer = { inner: { xs: i64[] } | null };

@noPanic
function first(o: Mut<Outer>): i64 {
  if (o.inner !== null && o.inner.xs.length > 0) {
    o.inner!.xs = [];
    return o.inner.xs[0];
  }
  return 0;
}

function main() {
  let o: Outer = { inner: { xs: [1] } };
  console.log(first(o));
}
// case: nopanic_counter_lent_through_bang
// error: '@noPanic' function 'count' may panic here
@noPanic
function fill(n: Mut<i64>): void {
  n = 9223372036854775807;
}

@noPanic
function count(xs: Ref<i64[]>): i64 {
  let n: i64 = 0;
  for (let i = 0; i < xs.length; i++) {
    n++;
    fill(n!);
  }
  return n;
}

function main() {
  console.log(count([1, 2]));
}
// case: nopanic_default_before_case
// error: '@noPanic' function 'pick' may panic here
@noPanic
function pick(k: i64): i64 {
  let n: i64 = 1;
  switch (k) {
    default:
      return n + 1;
    case (n = 9223372036854775807):
      return 0;
  }
}

function main() {
  console.log(pick(3));
}
// case: nopanic_places_proven
// expect: 4
// expect: 3
// expect: 1
type Outer = { inner: { xs: i64[] } | null };

@noPanic
function first(o: Ref<Outer>): i64 {
  if (o.inner !== null && o.inner!.xs.length > 0) return o.inner.xs[0];
  return 0;
}

@noPanic
function set(n: Mut<i64>): void {
  n = 3;
}

@noPanic
function last(xs: Mut<i64[]>): i64 {
  let out: i64 = 0;
  for (let i: usize = 0; i < xs.length; i++) {
    set(xs[i]);
    out = xs[i];
  }
  return out;
}

@noPanic
function pick(k: i64): i64 {
  let n: i64 = 1;
  switch (k) {
    case 5:
      return n;
    default:
      n = 2;
    case (n = 7):
      return n + 1;
  }
}

function main() {
  console.log(first({ inner: { xs: [4] } }));
  let xs = [1, 2];
  console.log(last(xs));
  console.log(pick(5));
}
// case: nopanic_counter_lent_by_shorthand
// error: '@noPanic' function 'count' may panic here
@noPanic
function count(xs: Ref<i64[]>, n: Mut<i64>): void {
  n = 0;
  for (let i = 0; i < xs.length; i++) {
    n++;
    let held: { n: Mut<i64> } = { n };
    held.n = 9223372036854775807;
  }
}

function main() {
  let n = 1;
  count([1, 2], n);
  console.log(n);
}
// case: nopanic_after_pattern_through_bang
// error: '@noPanic' function 'share' may panic here
type Outer = { inner: { xs: i64[] } | null };

@noPanic
function share(o: Mut<Outer>, parts: i64): i64 {
  if (o.inner !== null) [o.inner!.xs] = [[]];
  return 10 / parts;
}

function main() {
  let o: Outer = { inner: { xs: [1] } };
  console.log(share(o, 0));
}
// case: nopanic_lend_either_keeps_others
// expect: 3
@noPanic
function count(xs: Ref<i64[]>, a: Mut<i64[]>, b: Mut<i64[]>): i64 {
  let n: i64 = 0;
  for (let i: usize = 0; i + 1 < xs.length; i++) {
    {
      let either: Mut<i64[]> = xs[i] > 0 ? a : b;
      either = [];
    }
    n = xs[i + 1];
  }
  return n;
}

function main() {
  let a = [1];
  let b = [2];
  console.log(count([1, 2, 3], a, b));
}
// case: nopanic_lend_either
// error: '@noPanic' function 'first' may panic here
@noPanic
function first(a: Mut<i64[]>, b: Mut<i64[]>, left: boolean): i64 {
  if (b.length < 1) return 0;
  {
    let either: Mut<i64[]> = left ? a : b;
    either = [];
  }
  return b[0];
}

function main() {
  let a = [1];
  let b = [2];
  console.log(first(a, b, false));
}
// case: nopanic_nested
// error: '@noPanic' function 'first' may panic here
function main() {
  @noPanic
  function first(xs: Ref<i64[]>): i64 {
    return xs[0];
  }
  console.log(first([]));
}
// case: nopanic_nested_async
// error: '@noPanic' function 'first' may panic here
async function main(): Promise<void> {
  const xs: i64[] = [];
  @noPanic
  async function first(): Promise<i64> {
    return xs[0];
  }
  console.log(await first());
}
// case: nopanic_nested_changed_later
// error: '@noPanic' function 'share' may panic here
function main() {
  let n = 1;
  @noPanic
  function share(): i64 {
    return 10 / n;
  }
  n = 0;
  console.log(share());
}
// case: nopanic_nested_call_changes
// error: '@noPanic' function 'share' may panic here
@noPanic
function share(n: i64): i64 {
  let by = n;
  @noPanic
  function clear() {
    by = 0;
  }
  @noPanic
  function clearing() {
    clear();
  }
  if (by > 0) {
    clearing();
    return 10 / by;
  }
  return 0;
}
function main() {
  console.log(share(3));
}
// case: nopanic_nested_value_changes
// error: '@noPanic' function 'share' may panic here
@noPanic
function share(n: i64): i64 {
  let by = n;
  @noPanic
  function clear() {
    by = 0;
  }
  if (by > 0) {
    const later = clear;
    later();
    return 10 / by;
  }
  return 0;
}
function main() {
  console.log(share(3));
}
// case: nopanic_nested_self_changes
// error: '@noPanic' function 'down' may panic here
function main() {
  let by = 1;
  @noPanic
  function down(n: i64): i64 {
    if (n <= 0) {
      by = 0;
      return 0;
    }
    if (by > 0) {
      down(n - 1);
      return 10 / by;
    }
    return 0;
  }
  console.log(down(1));
}
// case: nopanic_nested_counter
// error: '@noPanic' function 'count' may panic here
@noPanic
function count(xs: Ref<i64[]>): i64 {
  let n = 0;
  @noPanic
  function jump() {
    n = 9223372036854775807;
  }
  for (let i = 0; i < xs.length; i++) {
    n++;
    jump();
  }
  return n;
}
function main() {
  console.log(count([1, 2]));
}
// case: nopanic_nested_arrow
// error: '@noPanic' function 'first' may panic here: an arrow function can't be proven; write it as a function marked '@noPanic'
@noPanic
function first(xs: Ref<i64[]>): i64 {
  const read = () => xs[0];
  return read();
}
function main() {
  console.log(first([]));
}
// case: nopanic_nested_proven
// expect: 7 3 -1 2
@noPanic
function share(n: i64): i64 {
  let by = n;
  @noPanic
  function clear() {
    by = 0;
  }
  @noPanic
  function small(): boolean {
    return by < 5;
  }
  if (by > 0) {
    const answer = small();
    if (answer) return 10 / by;
  }
  clear();
  return by > 0 ? 10 / by : 7;
}
@noPanic
function count(xs: Ref<i64[]>): i64 {
  let n = 0;
  let seen = false;
  @noPanic
  function note() {
    seen = true;
  }
  for (let i = 0; i < xs.length; i++) {
    n++;
    note();
  }
  return n;
}
function main() {
  let xs = [1];
  @noPanic
  function first(): i64 {
    return xs.length > 0 ? xs[0] : -1;
  }
  xs = [];
  console.log(share(9), share(3), first(), count([1, 2]));
}
// case: nopanic_declared
// error: '@noPanic' marks a function with a body, which the checker proves can't panic
@noPanic
declare function abs(x: i32): i32;
function main() {
  console.log(unsafe { abs(-1) });
}
// case: nopanic_macro
// error: '@noPanic' function 'first' may panic here
macro function same(f: Ast): Ast {
  return f;
}
@same
@noPanic
function first(xs: Ref<i64[]>): i64 {
  return xs[0];
}
function main() {
  console.log(first([]));
}
// case: nopanic_quoted
// error: '@noPanic' function 'first' may panic here
macro function withFirst(f: Ast): Ast[] {
  return [
    f,
    quote`@noPanic function ${ident("first")}(xs: Ref<i64[]>): i64 { return xs[0]; }`,
  ];
}
@withFirst
function main() {
  console.log(first([]));
}
// case: nopanic_const_disposed_at_exit
// A const computed while compiling that may be given a disposer is there from the start, but gone
// once the program's end has dropped it.
// error: a disposer that runs as the program ends may read 'server' once it is gone, which panics
class Conn {
  [Symbol.dispose](): void {
    console.log("closed");
  }
}
class Server {
  port: i64 = 80;
  pool = new Lock<Conn[]>([]);
}
const server = new Server();

@noPanic
function port(): i64 {
  return server.port;
}

function main() {
  console.log(port());
}

// case: nopanic_as_every_member_fits
// An 'as' every member of its union fits can't fail.
// expect: 1
class Plain {
  n: string = "plain";
  k: i64 = 3;
}

type Named = { n: string };

@noPanic
function which(z: Named | i64 | Plain): i64 {
  const c = z as Named | i64;
  return typeof c === "number" ? c : 1;
}

function main(): void {
  console.log(which(new Plain()));
}
// case: nopanic_as_refinement_of_another_integer
// error: this 'as' panics when the union holds a number of another type; convert it with 'as i64' first, then check its range
type P = i64 & Range<0, 100>;
type S = i32 & Range<0, 50>;
@noPanic
function wide(x: P | S): P {
  return x as P;
}
function main() {
  console.log(wide(3 as S));
}
// case: nopanic_as_refinement_from_a_reference
// error: this 'as' panics when the union holds a number of another type; convert it with 'as i64' first, then check its range
type P = i64 & Range<0, 100>;
type S = i32 & Range<0, 50>;
@noPanic
function wide(x: Ref<P | S>): P {
  return x as P;
}
function main() {
  const v: P | S = 3 as S;
  console.log(wide(v));
}
// case: nopanic_as_refinement_of_a_choice
// error: this 'as' panics when the union holds a number of another type; convert it with 'as i64' first, then check its range
type P = i64 & Range<0, 100>;
type S = i32 & Range<0, 50>;
@noPanic
function pick(a: P, b: S, c: boolean): P {
  return (c ? a : b) as P;
}
function main() {
  console.log(pick(3 as P, 4 as S, false));
}
// case: nopanic_as_refinement_after_converting
// expect: 3 30 30 0
type P = i64 & Range<0, 100>;
type S = i32 & Range<0, 50>;
type T = i64 & Range<20, 40>;
@noPanic
function wide(x: P | S): P {
  const n = x as i64;
  return n >= 0 && n <= 100 ? (n as P) : 0;
}
@noPanic
function either(x: P | T): P {
  return x as P;
}
@noPanic
function direct(x: S): P {
  return x as P;
}
@noPanic
function low(x: i64 | i32): P {
  const n = x as i64;
  return n >= 0 && n <= 100 ? (n as P) : 0;
}
function main() {
  console.log(wide(3 as S), either(30 as T), direct(30 as S), low(400));
}
// case: nopanic_predicate_wrong
// error: a type predicate's answer is checked against the value, and this one's can't be proven right
@noPanic
function isText(x: string | i64): x is string {
  return true;
}
@noPanic
function size(x: string | i64): i64 {
  if (isText(x)) return 1;
  return x;
}
function main() {
  console.log(size(3));
}
// case: nopanic_predicate_of_another_member
// error: a type predicate's answer is checked against the value, and this one's can't be proven right
@noPanic
function isText(x: string | i64): x is string {
  return typeof x === "number";
}
@noPanic
function size(x: string | i64): i64 {
  if (isText(x)) return 1;
  return x;
}
function main() {
  console.log(size(3));
}
// case: nopanic_predicate_asserting
// error: a type predicate's answer is checked against the value, and this one's can't be proven right
@noPanic
function text(x: string | i64): asserts x is string {}
@noPanic
function same(x: string | i64): boolean {
  text(x);
  return x === "a";
}
function main() {
  console.log(same(3));
}
// case: nopanic_predicate_proven
// expect: 3 1 1 0 4 0
class A {
  a: i64 = 1;
}
class B {
  b: i64 = 2;
}
@noPanic
function isText(x: string | i64): x is string {
  return typeof x === "string";
}
@noPanic
function isA(x: Ref<A | B>): x is A {
  return x instanceof A;
}
@noPanic
function has(x: i64 | null): x is i64 {
  return x !== null;
}
@noPanic
function size(x: string | i64): i64 {
  if (isText(x)) return 1;
  return x;
}
@noPanic
function ofA(x: Ref<A | B>): i64 {
  if (isA(x)) return x.a;
  return 0;
}
@noPanic
function some(x: i64 | null): i64 {
  if (has(x)) return x;
  return 0;
}
function main() {
  const [a, b]: [A | B, A | B] = [new A(), new B()];
  console.log(size(3), size("a"), ofA(a), ofA(b), some(4), some(null));
}
// case: nopanic_predicate_naming_a_refinement
// expect: 3 0 0 7 0 9
type P = i64 & Range<0, 100>;
type T = i64 & Range<20, 40>;
type Id = Brand<string, "id">;
@noPanic
function isP(x: P | string): x is P { return typeof x !== "string"; }
@noPanic
function g(x: P | string): i64 { if (isP(x)) return x; return 0; }
@noPanic
function isId(x: Id | i64): x is Id { return typeof x === "string"; }
@noPanic
function h(x: Id | i64): i64 { if (isId(x)) return 0; return x; }
@noPanic
function some(x: P | null): x is P { return x !== null; }
@noPanic
function k(x: P | null): i64 { if (some(x)) return x; return 0; }
function main() { console.log(g(3 as P), g("a"), h("i" as Id), h(7), k(null), k(9 as P)); }
// case: nopanic_predicate_of_a_wider_number
type P = i64 & Range<0, 100>;
@noPanic
function isP(x: i64 | string): x is P {
  return typeof x !== "string";
}
@noPanic
function g(x: i64 | string): i64 {
  if (isP(x)) return x;
  return 0;
}
function main() {
  console.log(g(300));
}
// error: have it return only 'typeof', 'instanceof', null and literal tests that hold for just the type it names
// case: nopanic_predicate_of_discriminant_or_literal
// expect: 3 0 1 4 1 0
type S = { kind: "a"; a: i64 } | { kind: "b"; b: i64 };
type D = "x" | "y";
@noPanic
function isA(x: Ref<S>): x is { kind: "a"; a: i64 } { return x.kind === "a"; }
@noPanic
function ofA(x: Ref<S>): i64 { if (isA(x)) return x.a; return 0; }
@noPanic
function isD(x: D | i64): x is D { return typeof x === "string"; }
@noPanic
function ofD(x: D | i64): i64 { if (isD(x)) return 1; return x; }
@noPanic
function isX(x: D): x is "x" { return x === "x"; }
@noPanic
function ofX(x: D): i64 { if (isX(x)) return 1; return 0; }
function main() {
  console.log(ofA({ kind: "a", a: 3 }), ofA({ kind: "b", b: 3 }), ofD("x"), ofD(4), ofX("x"), ofX("y"));
}
// case: nopanic_predicate_of_tests_together
// expect: 1 2 0 1 4 7 0
class A { a: i64 = 1; }
class B { a: i64 = 2; }
class C { a: i64 = 3; }
@noPanic
function either(x: Ref<A | B | C>): x is A | B { return x instanceof A || x instanceof B; }
@noPanic
function ofEither(x: Ref<A | B | C>): i64 { if (either(x)) return x.a; return 0; }
@noPanic
function isText(x: string | i64): x is string { return !(typeof x === "number"); }
@noPanic
function size(x: string | i64): i64 { if (isText(x)) return 1; return x; }
@noPanic
function isCount(x: string | i64 | null): x is i64 { return x !== null && typeof x !== "string"; }
@noPanic
function count(x: string | i64 | null): i64 { if (isCount(x)) return x; return 0; }
function main() {
  console.log(ofEither(new A()), ofEither(new B()), ofEither(new C()), size("a"), size(4), count(7), count("a"));
}
// case: nopanic_predicate_given_one_member
// expect: 1
@noPanic
function isText(x: string | i64): x is string { return typeof x === "string"; }
@noPanic
function told(x: string): i64 { return isText(x) ? 1 : 0; }
function main() { console.log(told("s")); }
// case: nopanic_predicate_wrong_discriminant
// error: a type predicate's answer is checked against the value, and this one's can't be proven right
type S = { kind: "a"; a: i64 } | { kind: "b"; b: i64 };
@noPanic
function isA(x: Ref<S>): x is { kind: "a"; a: i64 } { return x.kind !== "a"; }
@noPanic
function ofA(x: Ref<S>): i64 { if (isA(x)) return x.a; return 0; }
function main() { console.log(ofA({ kind: "a", a: 3 })); }
// case: nopanic_predicate_wrong_or
// error: a type predicate's answer is checked against the value, and this one's can't be proven right
class A { a: i64 = 1; }
class B { a: i64 = 2; }
class C { a: i64 = 3; }
@noPanic
function is(x: Ref<A | B | C>): x is A | B { return x instanceof A || x instanceof C; }
@noPanic
function g(x: Ref<A | B | C>): i64 { if (is(x)) return x.a; return 0; }
function main() { console.log(g(new A())); }
// case: nopanic_predicate_of_a_field_that_varies
// error: a type predicate's answer is checked against the value, and this one's can't be proven right
type S = { kind: "a" | "c"; a: i64 } | { kind: "b"; b: i64 };
@noPanic
function isA(x: Ref<S>): x is { kind: "a" | "c"; a: i64 } { return x.kind === "a"; }
@noPanic
function ofA(x: Ref<S>): i64 { if (isA(x)) return x.a; return 0; }
function main() { console.log(ofA({ kind: "c", a: 3 })); }
// case: nopanic_predicate_of_a_reference_that_varies
// error: a type predicate's answer is checked against the value, and this one's can't be proven right
type A = { k: Ref<string | null>; a: i64 };
type B = { k: null; b: i64 };
@noPanic
function is(x: Ref<A | B>): x is B { return x.k === null; }
@noPanic
function g(x: Ref<A | B>): i64 { if (is(x)) return x.b; return x.a; }
function main() { const n: string | null = null; const a: A = { k: n, a: 4 }; console.log(g(a)); }
// case: nopanic_predicate_of_a_literal_reference_that_varies
// error: a type predicate's answer is checked against the value, and this one's can't be proven right
type A = { k: Ref<"p" | "q">; a: i64 };
type B = { k: "p"; b: i64 };
@noPanic
function is(x: Ref<A | B>): x is B { return x.k === "p"; }
@noPanic
function g(x: Ref<A | B>): i64 { if (is(x)) return x.b; return x.a; }
function main() { const n: "p" | "q" = "p"; const a: A = { k: n, a: 4 }; console.log(g(a)); }
// case: nopanic_call_unknown
// error: @noPanic
@noPanic
function f(cb: () => i64): i64 {
  return cb();
}
function main() { console.log(f(() => 1)); }

// case: nopanic_tagged_template
// error: @noPanic
function tag(strings: TemplateStringsArray, ..._values: i64[]): i64 { return strings.length as i64; }
@noPanic
function f(): i64 {
  return tag`hello`;
}
function main() { console.log(f()); }

// case: nopanic_setter
// error: @noPanic
class Box {
  v: i64 = 0;
  set val(x: i64) { this.v = x; }
}
@noPanic
function f(b: Mut<Box>): void {
  b.val = 1;
}
function main() { let b = new Box(); f(b); console.log(b.v); }

// case: nopanic_bigint_power
// error: @noPanic
@noPanic
function f(a: bigint, b: bigint): bigint {
  return a ** b;
}
function main() { console.log(f(2n, 3n)); }

// case: nopanic_using_panics
// error: @noPanic
class Guard {
  [Symbol.dispose]() { panic("boom"); }
}
@noPanic
function f(): void {
  using _g = new Guard();
}
function main() { f(); }

// case: nopanic_drop_caught
// error: @noPanic
class Boom {
  [Symbol.dispose]() { panic("drop"); }
}
@noPanic
function f(): i64 {
  try {
    throw new Boom();
  } catch (_e) {
    return 1;
  }
}
function main() { console.log(f()); }

// case: nopanic_rem_minus_one
// error: @noPanic
@noPanic
function f(a: i64): i64 {
  return a % -1;
}
function main() { console.log(f(5)); }

// case: nopanic_method_by_zero
// error: @noPanic
@noPanic
function f(a: i64, b: i64): i64 {
  return a.wrappingDiv(b);
}
function main() { console.log(f(4, 2)); }
