// case: throws_from
// An error the declared type doesn't take is wrapped by a class implementing From for it, when propagating and when thrown.
class DbError {
  constructor(public code: i64) {}
}
class ApiError implements From<DbError>, From<boolean> {
  constructor(public status: i64) {}
  static from(e: DbError | boolean): ApiError {
    if (typeof e === "boolean") return new ApiError(400)
    return new ApiError(500 + e.code)
  }
}
function query(n: i64): i64 throws DbError {
  if (n < 0) throw new DbError(7)
  return n
}
function handler(n: i64): i64 throws ApiError {
  return query(n) * 2
}
function strict(b: boolean): i64 throws ApiError {
  if (b) throw new DbError(1)
  throw true
}
function main() {
  try {
    print(handler(4))
    print(handler(-1))
  } catch (e) {
    print("api", e.status)
  }
  try {
    strict(true)
  } catch (e) {
    print("api", e.status)
  }
  try {
    strict(false)
  } catch (e) {
    print("api", e.status)
  }
}
// expect: 8
// expect: api 507
// expect: api 501
// expect: api 400
// spec: errors.from normative
// case: throws_from_missing
// An error that neither fits nor wraps needs converting.
class ApiError { constructor(public status: i64) {} }
function q(): i64 throws boolean { return 1 }
function h(): i64 throws ApiError {
  return q()
}
function main() {}
// error: 'q' can throw 'boolean', which isn't the 'ApiError' that 'h' throws; convert it, or have 'ApiError' implement 'From<boolean>'
// case: throws_from_no_method
// A class implementing From needs a static from.
class DbError { constructor(public code: i64) {} }
class ApiError implements From<DbError> {
  constructor(public status: i64) {}
}
function q(): i64 throws DbError { return 1 }
function h(): i64 throws ApiError { return q() }
function main() {}
// error: class 'ApiError' implements 'From<DbError>', so it needs 'static from(e: DbError): ApiError'
// case: throws_interface
// A throwing method can't stand in for an interface's.
interface M { m(): i64 }
class A { m(): i64 throws i64 { throw 3 } }
function g<T extends M>(x: T): i64 { return x.m() }
function main() { print(g(new A())) }
// error: method 'm' can throw, and an interface's methods can't declare errors yet
// case: throws_literal
// A literal thrown takes the declared error type.
function g(): i64 throws u8 {
  throw 200
}
function main() throws u8 { print(g()) }
// fails: Error: 200
// case: throws_main_object
// An error that can't be printed shows its type.
class Bad { constructor(public code: i64) {} }
function main() throws Bad {
  throw new Bad(3)
}
// fails: Error: Bad
// case: throws_missing
// 'throw' needs a 'throws' clause.
function f() {
  throw 1
}
function main() {}
// error: 'f' must declare 'throws i64' after its return type to throw here
// spec: errors.throws normative
// case: throws_propagate
// A throwing function's error propagates through a function that declares it, and out of main, which prints it and exits 1.
function parse(n: i64): i64 throws i64 {
  if (n < 0) throw 7
  return n * 2
}
function twice(n: i64): i64 throws i64 {
  const a = parse(n)
  return a + parse(a)
}
class Store {
  limit = 10
  check(n: i64): boolean throws boolean {
    if (n > this.limit) throw false
    return true
  }
}
function main() throws i64 | boolean {
  print(twice(3))
  print(new Store().check(3))
  print(twice(-1))
  print("not reached")
}
// expect: 18
// expect: true
// fails: Error: 7
// spec: errors.propagate normative
// case: throws_unhandled_call
// A call that can throw needs a 'throws' clause or a try/catch.
function g(): i64 throws i64 { return 1 }
function main() {
  print(g())
}
// error: 'main' must declare 'throws i64' after its return type since 'g' can throw 'i64'
// spec: errors.unhandled normative
// case: throws_wrong_type
// A thrown value must fit the declared error type.
function g(): i64 throws u8 {
  throw true
}
function main() {}
// error: this 'throw' throws 'boolean', which isn't the 'u8' that 'g' throws; convert it to 'u8'
// case: throws_constructor
// A constructor checks its arguments and throws before it assigns a field, so a failed 'new'
// leaves nothing built; 'new' is then a fallible call, caught or propagated.
class RangeError {
  constructor(public message: string) {}
}
class Port {
  n: i64;
  label: string;
  constructor(n: i64) throws RangeError {
    if (n < 1 || n > 65535) throw new RangeError("port " + String(n) + " is out of range");
    const label = ":" + String(n);
    this.n = n;
    this.label = label;
    // Caught inside, an error after the fields are set never leaves.
    try {
      if (n === 80) throw new RangeError("default");
    } catch (e) {
      this.label = "";
    }
  }
}
class Named extends Port {
  name: string;
  constructor(name: string, n: i64) throws RangeError {
    super(n);
    this.name = name;
  }
}
function open(n: i64): Port throws RangeError {
  const p = new Port(n);
  return p;
}
function main() {
  try {
    const p = new Port(8080);
    print(p.n, p.label);
    const q = new Port(0);
    print(q.n);
  } catch (e) {
    print(e.message);
  }
  try {
    print(open(80).label.length);
    print(open(70000).n);
  } catch (e) {
    if (e instanceof RangeError) print("open:", e.message);
  }
  try {
    const s = new Named("web", 443);
    print(s.name, s.n);
    const t = new Named("bad", -1);
    print(t.name);
  } catch (e) {
    print("named:", e.message);
  }
}
// expect: 8080 :8080
// expect: port 0 is out of range
// expect: 0
// expect: open: port 70000 is out of range
// expect: web 443
// expect: named: port -1 is out of range
// case: throws_constructor_after_field
// Once a field is assigned, nothing in the constructor may throw out of it.
class A {
  n: i64;
  m: i64;
  constructor(n: i64) throws string {
    this.n = n;
    if (n < 0) throw "negative";
    this.m = n;
  }
}
function main() {}
// error: a constructor can only throw before it assigns its first field
// case: throws_constructor_initializer
// A field initializer counts as assigned before the constructor's body runs.
class A {
  label: string = "a";
  n: i64;
  constructor(n: i64) throws string {
    if (n < 0) throw "negative";
    this.n = n;
  }
}
function main() {}
// error: field initializers count as assigned first
// case: throws_constructor_unhandled
// 'new' of a constructor that throws is a fallible call like any other.
class A {
  n: i64;
  constructor(n: i64) throws string {
    if (n < 0) throw "negative";
    this.n = n;
  }
}
function main() {
  const a = new A(1);
  print(a.n);
}
// error: 'main' must declare 'throws string' after its return type since 'new A' can throw 'string'
// case: throws_array_callback
// Array and Map callback methods propagate what their callback throws.
function parseItem(s: Ref<string>): i64 throws string {
  if (s === "bad") throw "bad item";
  return s.length as i64;
}
function mapAll(xs: Ref<string[]>): i64[] throws string {
  return xs.map((s) => parseItem(s));
}
function main() {
  try {
    print(mapAll(["a", "bc"]));
    print(mapAll(["a", "bad"]));
  } catch (e) {
    print(`caught: ${e}`);
  }
}
// expect: [ 1, 2 ]
// expect: caught: bad item
// case: error_passed_on_with_fewer_fields
// An error handed on as a type with fewer fields drops the others, one a union, a `finally` or a
// callback hands on too, and one with a disposer runs it.
// expect: m1 m2 text0 m4
// expect: disposed m5
// expect: m5
// expect: left
// expect: m6
// expect: inner7 none
type Few = { message: string };
type Many = { message: string; detail: string; list: string[] };
class Held {
  message: string;
  note: string;
  constructor(message: string) {
    this.message = message;
    this.note = `note on ${message}`;
  }
  [Symbol.dispose](this: Mut<this>): void {
    console.log("disposed", this.message);
  }
}
type Outer = { message: string; in: { a: string; b: string } | null };
function many(n: i64): i64 throws Many {
  throw { message: `m${n}`, detail: `detail ${n}`, list: [`item ${n}`] };
}
function passed(n: i64): i64 throws Few {
  return many(n);
}
function called(f: (n: i64) => i64 throws Few, n: i64): i64 throws Few {
  return f(n);
}
function either(n: i64): i64 throws Many | string {
  if (n === 0) throw `text${n}`;
  return many(n);
}
function eitherPassed(n: i64): i64 throws Few | string {
  return either(n);
}
function held(n: i64): i64 throws Held {
  throw new Held(`m${n}`);
}
function heldPassed(n: i64): i64 throws Few {
  return held(n);
}
function finished(n: i64): i64 throws Few {
  try {
    return many(n);
  } finally {
    console.log("left");
  }
}
function nested(n: i64): i64 throws Outer {
  throw {
    message: `m${n}`,
    in: n === 7 ? { a: `inner${n}`, b: `dropped ${n}` } : null,
  };
}
function nestedPassed(n: i64): i64 throws { in: { a: string } | null } {
  return nested(n);
}
function fewOf(f: () => i64 throws Few): string {
  try {
    f();
  } catch (e) {
    return e.message.clone();
  }
  return "";
}
function eitherOf(n: i64): string {
  try {
    eitherPassed(n);
  } catch (e) {
    return typeof e === "string" ? e : e.message;
  }
  return "";
}
function innerOf(n: i64): string {
  try {
    nestedPassed(n);
  } catch (e) {
    return e.in?.a ?? "none";
  }
  return "";
}
function main() {
  console.log(
    fewOf(() => passed(1)),
    fewOf(() => called((n: i64): i64 throws Many => many(n), 2)),
    eitherOf(0),
    eitherOf(4),
  );
  console.log(fewOf(() => heldPassed(5)));
  console.log(fewOf(() => finished(6)));
  console.log(innerOf(7), innerOf(8));
}
// case: awaited_error_passed_on_with_fewer_fields
// expect: m1
// expect: m2
// expect: m3
type Few = { message: string };
type Many = { message: string; detail: string };
async function many(n: i64): Promise<i64> throws Many {
  await sleep(1);
  throw { message: `m${n}`, detail: `detail ${n}` };
}
async function passed(n: i64): Promise<i64> throws Few {
  return await many(n);
}
async function* counted(n: i64): AsyncGenerator<i64> throws Many {
  yield n;
  throw { message: `m${n}`, detail: `detail ${n}` };
}
async function summed(n: i64): Promise<i64> throws Few {
  let total = 0;
  for await (const x of counted(n)) total += x;
  return total;
}
async function all(n: i64): Promise<i64> throws Few {
  const given = await Promise.all([many(n), many(n)]);
  return given[0]!;
}
async function main() {
  try {
    await passed(1);
  } catch (e) {
    console.log(e.message);
  }
  try {
    await summed(2);
  } catch (e) {
    console.log(e.message);
  }
  try {
    await all(3);
  } catch (e) {
    console.log(e.message);
  }
}
