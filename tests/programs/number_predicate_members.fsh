// case: number_predicate_other_member
// error: expected a number, but this can be 'number | string'
// A number predicate refuses a union with a member that isn't a number, as it would fail at run time.
function nan(v: string | number): boolean { return Number.isNaN(v); }
function main() { console.log(nan(4), nan("a")); }
// case: number_predicate_boolean_member
// error: narrow it first, as with 'typeof'
function whole(v: boolean | f64): boolean { return Number.isInteger(v); }
function main() { console.log(whole(true)); }
// case: number_predicate_number_members
// expect: false true true
// A union of numbers alone, and a value narrowed to one, are still taken.
function finite(v: i64 | f64): boolean { return Number.isFinite(v); }
function whole(v: 1 | 2): boolean { return Number.isInteger(v); }
function nan(v: string | number): boolean { return typeof v === "number" && Number.isNaN(v); }
function main() { console.log(nan("a"), finite(1.5), whole(2)); }
// case: number_predicate_branded_members
// expect: true false false true
// A branded or refined number is a number, in a union as on its own.
type Id = Brand<i64, "Id">;
function whole(v: Id | f64): boolean { return Number.isInteger(v); }
function nan(v: (i64 & Range<0, 5>) | f64): boolean { return Number.isNaN(v); }
function main() { console.log(whole(3 as Id), whole(1.5), nan(2.5), nan(0.0 / 0.0)); }
// case: number_predicate_branded_string
// error: expected a number, but this can be
// A branded string is not.
type Name = Brand<string, "Name">;
function whole(v: Name | f64): boolean { return Number.isInteger(v); }
function main() { console.log(whole(1.5)); }
// case: number_predicate_generic_members
// expect: false true true
// expect: true
// A type parameter holds numbers when its bound does.
type Id = Brand<f64, "Id">;
function whole<T extends i64 | f64>(v: T | f64): boolean { return Number.isInteger(v); }
class Gauge<T extends Id | f64> {
  last: T | f64;
  constructor(v: T) { this.last = v; }
  ok(): boolean { return Number.isFinite(this.last); }
}
function main() {
  console.log(whole<i64>(1.5), whole<i64>(3 as i64), whole<f64>(2));
  console.log(new Gauge<Id>(1.5 as Id).ok());
}
