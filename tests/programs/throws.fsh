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
// case: throws_from_object
// A static from taking an object type wraps every error that fits it, as a call to it takes them.
type Failure = { message: string, code?: i64 }
class Refused { constructor(public message: string, public code: i64, public by: string) {} }
class ApiError implements From<Failure> {
  constructor(public text: string) {}
  static from(e: Failure): ApiError {
    if (e.code === 3) console.log(e)
    return new ApiError(`${e.message} ${e.code ?? 0}`)
  }
}
function small(): i64 throws { message: string } { throw { message: "small" } }
function either(n: i64): i64 throws { message: string, code: i64 } | Refused {
  if (n === 1) throw { message: "either", code: 1 }
  throw new Refused("refused", 2, "door")
}
function outer(n: i64): i64 throws ApiError {
  if (n === 0) return small()
  if (n < 3) return either(n)
  throw { message: "thrown", code: 3, list: ["kept"] }
}
function generic<T extends Failure>(e: T): i64 throws ApiError { throw e }
function* count(): Generator<i64> throws { message: string } {
  yield 1
  throw { message: "generated" }
}
function* counted(): Generator<i64> throws ApiError { yield* count() }
async function later(n: i64): Promise<i64> throws { message: string } {
  await sleep(1)
  if (n > 1) throw { message: `later ${n}` }
  return n
}
async function awaited(): Promise<i64> throws ApiError { return await later(2) }
async function grouped(): Promise<i64> throws ApiError {
  const [a, b] = await Promise.all([later(1), later(3)])
  return a + b
}
function mapped(xs: i64[]): i64[] throws ApiError { return xs.map((x) => outer(x)) }
async function main() {
  for (let n: i64 = 0; n < 4; n++) try { outer(n) } catch (e) { print(e.text) }
  try { generic({ message: "generic", code: 4 }) } catch (e) { print(e.text) }
  try { generic({ message: "generic" }) } catch (e) { print(e.text) }
  try { for (const n of counted()) print(n) } catch (e) { print(e.text) }
  try { await awaited() } catch (e) { print(e.text) }
  try { await grouped() } catch (e) { print(e.text) }
  try { mapped([3]) } catch (e) { print(e.text) }
}
// expect: small 0
// expect: either 1
// expect: refused 2
// expect: { code: 3, list: [ 'kept' ], message: 'thrown' }
// expect: thrown 3
// expect: generic 4
// expect: generic 0
// expect: 1
// expect: generated 0
// expect: later 2 0
// expect: later 3 0
// expect: { code: 3, list: [ 'kept' ], message: 'thrown' }
// expect: thrown 3
// case: throws_from_optional
// A static from whose parameter can be left out is given the error, not its default.
class Plain implements From<i64> {
  constructor(public text: string) {}
  static from(e: i64 = 9): Plain { return new Plain(`plain ${e}`) }
}
type Failure = { message: string }
class Given implements From<Failure> {
  constructor(public text: string) {}
  static from(e?: Failure): Given { return new Given(`given ${e?.message ?? "nothing"}`) }
}
function code(): i64 throws i64 { throw 1 }
function failure(): i64 throws Failure { throw { message: "failure" } }
function plain(): i64 throws Plain { return code() }
function given(): i64 throws Given { return failure() }
function main() {
  try { plain() } catch (e) { print(e.text) }
  try { given() } catch (e) { print(e.text) }
}
// expect: plain 1
// expect: given failure
// case: throws_from_endless
// Wrapping an error that holds the one being wrapped never ends.
type Failure = { message: string }
class ApiError implements From<Failure> {
  constructor(public text: string) {}
  static from(e: Failure): ApiError {
    if (e.message.length > 5) return new ApiError(e.message)
    const again = (): i64 throws ApiError => { throw { message: `${e.message}.`, inner: e } }
    try { again() } catch (x) { return x }
    return new ApiError("none")
  }
}
function outer(): i64 throws ApiError { throw { message: "a" } }
function main() { try { outer() } catch (e) { print(e.text) } }
// error: instantiating 'ApiError.static from' never ends: each instance needs another with larger type arguments
// case: throws_from_async_function
// An async function isn't wrapped as a function giving nothing, which only a call starts it for.
class Stopped implements From<() => void> {
  static from(e: () => void): Stopped { e(); return new Stopped() }
}
async function later(): Promise<void> {}
function outer(): i64 throws Stopped { throw later }
function main() {}
// error: this 'throw' throws '() => Promise<void>', which isn't the 'Stopped' that 'outer' throws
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

// case: throws_from_object_drops_the_rest_of_a_union
type Failure = { message: string };

class Held {
  constructor(
    public message: string,
    public lines: string[],
  ) {}
  [Symbol.dispose](this: Mut<this>): void {
    console.log("drop", this.message);
  }
}

class Wrapped implements From<Failure> {
  constructor(public text: string) {}
  static from(e: Failure): Wrapped {
    return new Wrapped(`wrapped ${e.message}`);
  }
}

function either(n: i64): i64 throws { message: string; notes: string[] } | Held {
  if (n === 0) throw { message: "plain", notes: ["a note"] };
  throw new Held("held", ["a line"]);
}

function outer(n: i64): i64 throws Wrapped {
  return either(n);
}

function main() {
  for (const i of [0, 1]) {
    try {
      outer(i);
    } catch (e) {
      console.log(e.text);
    }
  }
}
// expect: wrapped plain
// expect: drop held
// expect: wrapped held
// case: throws_wrapped_while_compiling
// Comptime code wraps an error with its class's static from, once, wherever it is raised.
class DbError { constructor(public message: string) {} }
class ApiError implements From<DbError> {
  constructor(public message: string) {}
  static from(e: DbError): ApiError { return new ApiError(`db: ${e.message}`) }
}
class Failed implements From<ApiError> {
  constructor(public message: string) {}
  static from(e: ApiError): Failed { return new Failed(`failed (${e.message})`) }
}
type Loose = { message: string; code?: i64 }
class Coded implements From<Loose> {
  constructor(public message: string) {}
  static from(e: Loose): Coded { return new Coded(`${e.message} ${e.code ?? -1}`) }
}
class Row {
  constructor(public n: i64) {}
  get id(): i64 throws DbError { return find(this.n) }
}
function find(n: i64): i64 throws DbError {
  if (n > 0) throw new DbError(`no ${n}`)
  return n
}
function* rows(n: i64): Generator<i64> throws DbError { yield 0; yield find(n) }
function called(n: i64): i64 throws ApiError { return 1 + find(n) }
function thrown(n: i64): i64 throws ApiError { throw new DbError(`thrown ${n}`) }
function got(n: i64): i64 throws ApiError { return new Row(n).id }
function read(n: i64): i64 throws ApiError {
  let sum = 0
  for (const x of rows(n)) sum += x
  return sum
}
function finished(n: i64): i64 throws ApiError {
  try { return find(n) } finally { n = 0 }
}
function twice(n: i64): i64 throws Failed { return called(n) }
function coded(n: i64): i64 throws Coded { return find(n) }
function all(n: i64): string {
  let said = ""
  try { called(n) } catch (e) { said += e.message + "; " }
  try { thrown(n) } catch (e) { said += e.message + "; " }
  try { got(n) } catch (e) { said += e.message + "; " }
  try { read(n) } catch (e) { said += e.message + "; " }
  try { finished(n) } catch (e) { said += e.message + "; " }
  try { twice(n) } catch (e) { said += e.message + "; " }
  try { coded(n) } catch (e) { said += e.message }
  return said
}
const made = comptime all(4)
function main() {
  print(all(4))
  print(made)
  // Read once the functions it calls are compiled.
  print(comptime all(5))
}
// expect: db: no 4; db: thrown 4; db: no 4; db: no 4; db: no 4; failed (db: no 4); no 4 -1
// expect: db: no 4; db: thrown 4; db: no 4; db: no 4; db: no 4; failed (db: no 4); no 4 -1
// expect: db: no 5; db: thrown 5; db: no 5; db: no 5; db: no 5; failed (db: no 5); no 5 -1
// case: throws_wrapped_uncaught_while_compiling
// An error comptime code lets out is the wrapped one.
class DbError { constructor(public message: string) {} }
class ApiError implements From<DbError> {
  constructor(public message: string) {}
  static from(e: DbError): ApiError { return new ApiError(`db: ${e.message}`) }
}
function find(): i64 throws DbError { throw new DbError("gone") }
function get(): i64 throws ApiError { return find() }
function main() { print(comptime get()) }
// error: this comptime code threw an error it didn't catch: ApiError: db: gone
// case: throws_function
// A function thrown is a stored callable, which a catch may call, keep and throw again.
class Wrapped implements From<() => string> {
  constructor(public message: string) {}
  static from(e: () => string): Wrapped { return new Wrapped(`wrapped ${e()}`) }
}
interface Job { run(): i64 throws () => string }
class Named { run(): i64 throws () => string { throw () => "method" } }
function hi(): string { return "hi" }
function named(): i64 throws () => string { throw hi }
function owned(n: i64): i64 throws () => string {
  const s = `owned ${n}`
  throw () => s
}
function again(): i64 throws () => string {
  try { return owned(2) } catch (e) { throw e }
}
function given(): i64 throws (n: i64) => string { throw (n) => `given ${n}` }
function passed(f: () => string): i64 throws () => string { throw f }
function wraps(): i64 throws Wrapped { return named() }
async function later(): Promise<i64> throws () => string { throw () => "later" }
function via(job: Job): string {
  try { job.run() } catch (e) { return e() }
  return "none"
}
function calls(f: () => i64 throws () => string): string {
  try { f() } catch (e) { return e() }
  return "none"
}
async function main() {
  try { named() } catch (e) { const f = e; print(f(), f()) }
  let kept: (() => string)[] = []
  try { owned(1) } catch (e) { kept.push(e) }
  print(kept[0]!())
  try { again() } catch (e) { print(e()) }
  try { given() } catch (e) { print(e(3)) }
  try { passed(() => "passed") } catch (e) { print(e()) }
  try { wraps() } catch (e) { print(e.message) }
  try { await later() } catch (e) { print(e()) }
  print(via(new Named()), calls(named))
}
// expect: hi hi
// expect: owned 1
// expect: owned 2
// expect: given 3
// expect: passed
// expect: wrapped hi
// expect: later
// expect: method hi

// case: throws_promise
async function four(): Promise<i64> { await sleep(1); return 4 }
function direct(): i64 throws Promise<i64> { throw four() }
function named(): i64 throws Promise<i64> { const p = four(); throw p }
async function main() {
  try { direct() } catch (e) { print(await e) }
  try { named() } catch (e) { print(await e) }
}
// expect: 4
// expect: 4
