// case: error_subclass_and_cause
// expect: 1
// expect: Error zero
// expect: NotFound negative 404
// expect: outer NotFound inner
// expect: 0 Error
class NotFound extends Error {
  code: i64;
  constructor(message: string, code: i64) {
    super(message);
    this.code = code;
    this.name = "NotFound";
  }
}
function find(n: i64): i64 throws NotFound | Error {
  if (n === 0) throw new Error("zero");
  if (n < 0) throw new NotFound("negative", 404);
  return n;
}
function main() {
  for (const n of [1, 0, -1]) {
    try {
      console.log(find(n));
    } catch (e) {
      if (e instanceof NotFound) console.log(e.name, e.message, e.code);
      else console.log(e.name, e.message);
    }
  }
  const inner = new NotFound("inner", 1);
  const outer = new Error("outer", { cause: inner });
  const c = outer.cause;
  if (c !== null) console.log(outer.message, c.name, c.message);
  const plain = new Error();
  console.log(plain.message.length, plain.name);
}
// case: error_dyn_field_boxed
// expect: x x -
interface I { name: string }
class X { name: string = "x"; }
function f(o: { c?: Dyn<I> }): string {
  const c = o.c;
  if (c === null) return "-";
  return c.name;
}
function main() {
  const o: { c: Dyn<I> } = { c: new X() };
  console.log(o.c.name, f({ c: new X() }), f({}));
}
// case: error_cause_not_error_like
// error: type '{ x: i64 }' is not assignable to type 'Dyn<ErrorLike>'
function main() {
  const e = new Error("outer", { cause: { x: 1 } });
}
// case: error_aggregate
// expect: [AggregateError: All promises were rejected] {
// expect:   [errors]: [ [Boom: a], [Boom: b] ]
// expect: }
// expect: AggregateError All promises were rejected 2
class Boom extends Error {
  constructor(m: string) { super(m); this.name = "Boom"; }
}
async function fail(ms: i64, m: string): Promise<string> throws Boom {
  await sleep(ms);
  throw new Boom(m);
}
async function main() {
  try {
    await Promise.any([fail(2, "a"), fail(1, "b")]);
  } catch (e) {
    console.log(e);
    console.log(e.name, e.message, e.errors.length);
  }
}
// case: error_instanceof_subclass
// expect: true true true true
class P { m: string; constructor(m: string) { this.m = m; } }
class C extends P { constructor(m: string) { super(m); } }
class D extends C { constructor() { super("d"); } }
function main() {
  const d = new D();
  const c = new C("c");
  console.log(d instanceof C, d instanceof P, c instanceof P, d instanceof D);
}
// case: error_null_cause
// expect: [Error: x] { [cause]: [Error: root] }
function main() {
  const inner = new Error("in", { cause: new Error("root") });
  const e = new Error("x", { cause: inner.cause });
  console.log(e);
}
// case: error_name_after_super
// expect: [A: a] { code: 1 }
class A extends Error { code: i64; constructor(m: string) { super(m); this.name = "A"; this.code = 1; } }
function main() { console.log(new A("a")); }
// case: error_depth
// expect: Map(1) { 'a' => [Error: in map] }
// expect: { a: { b: { c: [Error: deep] } } }
// expect: { a: { b: { c: [NotFound [Error]: deep] } } }
// expect: { a: { b: { c: [Object] } } }
// expect: [ [ [ [Error: x] ] ] ]
// expect: [ [ [ [Array] ] ] ]
// expect: {
// expect:   a: [Coded [Error]: c] { code: 1, tags: [ 'a', 'b' ] },
// expect:   b: [Coded [Error]: d] {
// expect:     code: 2,
// expect:     tags: [ 'a', 'b' ],
// expect:     [cause]: [NotFound [Error]: q]
// expect:   }
// expect: }
// expect: [
// expect:   [Error: a],
// expect:   [Error: b],
// expect:   [Error: c],
// expect:   [Error: d],
// expect:   [Error: e],
// expect:   [Error: f],
// expect:   [Error: g]
// expect: ]
// expect: [
// expect:   [Coded [Error]: long message here] { code: 1, tags: [ 'a', 'b' ] },
// expect:   [Coded [Error]: another long message] { code: 2, tags: [ 'a', 'b' ] }
// expect: ]
// expect: [Coded [Error]: xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx] {
// expect:   code: 3,
// expect:   tags: [ 'a', 'b' ]
// expect: }
// expect: str [Error: x] 1
// expect: tpl
// expect: Error
// expect: []
class NotFound extends Error { constructor(m: string) { super(m); } }
class Coded extends Error {
  code: i64;
  tags: string[];
  constructor(m: string, code: i64, options?: ErrorOptions) { super(m, options); this.code = code; this.tags = ["a", "b"]; }
}
function main() {
  let m = new Map<string, Error>();
  m.set("a", new Error("in map"));
  console.log(m);
  console.log({ a: { b: { c: new Error("deep") } } });
  console.log({ a: { b: { c: new NotFound("deep") } } });
  console.log({ a: { b: { c: { d: new Error("deeper") } } } });
  console.log([[[new Error("x")]]]);
  console.log([[[[new Error("x")]]]]);
  console.log({ a: new Coded("c", 1), b: new Coded("d", 2, { cause: new NotFound("q") }) });
  console.log([new Error("a"), new Error("b"), new Error("c"), new Error("d"), new Error("e"), new Error("f"), new Error("g")]);
  console.log([new Coded("long message here", 1), new Coded("another long message", 2)]);
  console.log(new Coded("x".repeat(100), 3));
  console.log("str", new Error("x"), 1);
  console.log(`${new Error("tpl").message}`);
  console.log(String(new Error("s").name));
  const xs: Error[] = [];
  console.log(xs);
}
// case: error_multiline
// expect: {
// expect:   a: [Error: line1
// expect:   line2]
// expect: }
// expect: [
// expect:   [Error: l1
// expect:   l2],
// expect:   1
// expect: ]
// expect: [C [Error]: x
// expect: y] {
// expect:   code: 1
// expect: }
// expect: {
// expect:   a: {
// expect:     b: [C [Error]: p
// expect:     q] {
// expect:       code: 1
// expect:     }
// expect:   }
// expect: }
// expect: [Error: o] {
// expect:   [cause]: [Error: c1
// expect:   c2]
// expect: }
// expect: [
// expect:   [
// expect:     [Error: deep
// expect:     msg]
// expect:   ]
// expect: ]
class C extends Error { code: i64; constructor(m: string) { super(m); this.code = 1; } }
function main() {
  console.log({ a: new Error("line1\nline2") });
  console.log([new Error("l1\nl2"), 1]);
  console.log(new C("x\ny"));
  console.log({ a: { b: new C("p\nq") } });
  console.log(new Error("o", { cause: new Error("c1\nc2") }));
  console.log([[new Error("deep\nmsg")]]);
  const m = new Map<string, Error>();
}
// case: error_cause_other_dyn
interface Rich extends ErrorLike { code(): i64; }
class R { name: string = "R"; message: string = "rich"; code(): i64 { return 9; } }
function main() {
  const r: Dyn<Rich> = new R();
  console.log(new Error("outer", { cause: r }));
}
// error: a 'Dyn<Rich>' can't become a 'Dyn<ErrorLike>' yet; box the value it was made from
// case: error_own_type_error_class
// expect: mine bad
// A program's own TypeError class is the one it names, beside the prelude's.
class TypeError { constructor(public why: string) {} }
function main() {
  console.log("mine", new TypeError("bad").why);
}
// case: error_own_type_error_class_http
// expect: mine bad
// expect: 200
// A program's own TypeError class works beside the HTTP library, which keeps std's.
class TypeError { constructor(public why: string) {} }
async function main(): Promise<void> {
  console.log("mine", new TypeError("bad").why);
  console.log(new Response("hi").status);
}
// case: error_own_type_error_function
// expect: mine 2
// A program's own TypeError function is the one it calls.
function TypeError(n: i64): string { return "mine " + n; }
function main() {
  console.log(TypeError(2));
}
// case: error_own_type_error_function_http
// expect: mine 2
// expect: 200
// A program's own TypeError function works beside the HTTP library.
function TypeError(n: i64): string { return "mine " + n; }
async function main(): Promise<void> {
  console.log(TypeError(2));
  console.log(new Response("hi").status);
}
// case: error_own_type_error_type
// expect: 3
// A program's own TypeError type is the one it names.
type TypeError = { code: i64 };
function main() {
  const e: TypeError = { code: 3 };
  console.log(e.code);
}
// case: error_own_type_error_type_http
// expect: 3
// expect: 200
// A program's own TypeError type works beside the HTTP library.
type TypeError = { code: i64 };
async function main(): Promise<void> {
  const e: TypeError = { code: 3 };
  console.log(e.code);
  console.log(new Response("hi").status);
}
// case: error_own_type_error_const
// expect: 5
// A program's own TypeError constant is the one it names.
const TypeError = 5;
function main() {
  console.log(TypeError);
}
// case: error_own_type_error_const_http
// expect: 5 200
// A program's own TypeError constant works beside the HTTP library, which keeps std's.
const TypeError = 5;
async function main(): Promise<void> {
  console.log(TypeError, new Response("hi").status);
}
// case: error_stack
// stderr: Error: deep
// stderr:     at inner (error_stack.fsh:7:10)
// stderr:     at outer (error_stack.fsh:10:13)
// stderr:     at main (error_stack.fsh:14:17)
// An Error records where it was made, innermost first, each frame at the call it was making.
function inner(): Error {
  return new Error("deep");
}
function outer(): Error {
  const e = inner();
  return e;
}
function main() {
  console.error(outer().stack);
}
// case: error_stack_subclass
// expect: 3
// stderr: Boom: bad
// stderr:     at Boom.constructor (error_stack_subclass.fsh:12:5)
// stderr:     at thrower (error_stack_subclass.fsh:17:9)
// stderr:     at main (error_stack_subclass.fsh:21:5)
// stderr: Error
// stderr:     at main (error_stack_subclass.fsh:26:17)
// A subclass's stack is headed by the name and message it has when read, and an Error with no
// message by its name alone.
class Boom extends Error {
  constructor(message: string) {
    super(message);
    this.name = "Boom";
  }
}
function thrower(): void throws Boom {
  throw new Boom("bad");
}
function main() {
  try {
    thrower();
  } catch (b) {
    console.error(b.stack);
    console.log(b.stack.split("\n").length - 1);
  }
  console.error(new Error().stack);
}
// case: error_stack_limit
// expect: 11
// expect:     at down (error_stack_limit.fsh:6:13)
// Only the innermost 10 frames are kept, as V8 keeps by default.
function down(n: i64): Error {
  if (n === 0) return new Error("bottom");
  const e = down(n - 1);
  return e;
}
function main() {
  const lines = down(30).stack.split("\n");
  console.log(lines.length);
  console.log(lines[10]!.replace(/\(.*\//, "("));
}
// case: error_stack_type_error
// expect: TypeError: wrong
// expect: 2
// TypeError records its stack too.
function main() {
  const lines = new TypeError("wrong").stack.split("\n");
  console.log(lines[0]!);
  console.log(lines.length);
}
// case: error_stack_release
// mode: release
// expect: Error: deep
// expect: Boom
// A release build keeps no frames, so a stack is its header alone.
class Boom extends Error {
  constructor() {
    super();
    this.name = "Boom";
  }
}
function main() {
  console.log(new Error("deep").stack);
  console.log(new Boom().stack);
}
// case: error_stack_comptime
// expect: Error: made while compiling
// An Error made while compiling has no frames.
const STACK = comptime new Error("made while compiling").stack;
function main() {
  console.log(STACK);
}
// case: error_is_error
// expect: true true true true true
// expect: false false false false
// expect: true false
// expect: failed: boom
// expect: got: fine
class NotFound extends Error {
  constructor(what: string) {
    super(`${what} not found`);
    this.name = "NotFound";
  }
}

function describe(v: Error | string): string {
  if (Error.isError(v)) return `failed: ${v.message}`;
  return `got: ${v}`;
}

function main() {
  const failure: Error | string = new Error("x");
  const plain: Error | string = "y";
  console.log(Error.isError(new Error("a")), Error.isError(new TypeError("b")), Error.isError(new NotFound("c")), Error.isError(new AggregateError([1])), Error.isError(failure));
  console.log(Error.isError(1), Error.isError("Error"), Error.isError({ name: "Error", message: "m" }), Error.isError(plain));
  const maybe: NotFound | null = new NotFound("d");
  const none: NotFound | null = null;
  console.log(Error.isError(maybe), Error.isError(none));
  console.log(describe(new Error("boom")));
  console.log(describe("fine"));
}
// case: error_is_error_arity
// error: 'Error.isError' takes the value to test
function main() {
  console.log(Error.isError());
}
// case: error_is_error_dyn
// error: keeps no record of its value's class, so 'Error.isError' can't test it
interface Named {
  name: string;
}

class Thing {
  name = "thing";
}

function main() {
  const d: Dyn<Named> = new Thing();
  console.log(Error.isError(d));
}
// case: error_standard_classes
// RangeError, SyntaxError, ReferenceError, URIError and EvalError are Errors by their names.
// expect: RangeError r true true
// expect: SyntaxError s true true
// expect: ReferenceError f true true
// expect: URIError u true true
// expect: EvalError e true true
// expect: [RangeError: plain]
// expect: [SyntaxError: bad] { [cause]: [Error: root] }
// expect: 0 ReferenceError
// expect: SyntaxError: x
function main() {
  const r = new RangeError("r");
  const s = new SyntaxError("s");
  const f = new ReferenceError("f");
  const u = new URIError("u");
  const e = new EvalError("e");
  console.log(r.name, r.message, r instanceof Error, Error.isError(r));
  console.log(s.name, s.message, s instanceof Error, Error.isError(s));
  console.log(f.name, f.message, f instanceof Error, Error.isError(f));
  console.log(u.name, u.message, u instanceof Error, Error.isError(u));
  console.log(e.name, e.message, e instanceof Error, Error.isError(e));
  console.log(new RangeError("plain"));
  console.log(new SyntaxError("bad", { cause: new Error("root") }));
  const empty = new ReferenceError();
  console.log(empty.message.length, empty.name);
  console.log(new SyntaxError("x").stack.split("\n")[0]);
}
// case: error_standard_classes_thrown
// A function throwing two of them is caught and told apart by instanceof.
// expect: range 5 is out of range
// expect: syntax unexpected token
// expect: 1
function parse(n: i64): i64 throws RangeError | SyntaxError {
  if (n > 3) throw new RangeError(String(n) + " is out of range");
  if (n < 0) throw new SyntaxError("unexpected token");
  return n;
}
function main() {
  for (const n of [5, -1, 1]) {
    try {
      console.log(parse(n));
    } catch (e) {
      if (e instanceof RangeError) console.log("range", e.message);
      else console.log("syntax", e.message);
    }
  }
}
// case: error_own_range_error_class
// A program's own RangeError class is the one it names, beside std's for Buffer.
// expect: mine 3
// expect: RangeError ERR_BUFFER_OUT_OF_BOUNDS
class RangeError { constructor(public at: i64) {} }
function main() {
  console.log("mine", new RangeError(3).at);
  try {
    Buffer.from([1, 2]).readUInt32LE(0);
  } catch (e) {
    console.log(e.name, e.code);
  }
}
// case: error_type_error_is_an_error
// expect: type bad true true true
// expect: error plain
// expect: url true true
// expect: both true false
// expect: true false true
function check(n: i64): void throws TypeError | Error {
  if (n === 1) throw new TypeError("bad");
  throw new Error("plain");
}
function told(n: i64): string {
  try {
    check(n);
  } catch (e) {
    if (e instanceof TypeError)
      return `type ${e.message} ${e instanceof Error} ${Error.isError(e)} ${e.name === "TypeError"}`;
    return `error ${e.message}`;
  }
  return "none";
}
function held(u: TypeError | null): boolean { return u instanceof Error; }
function main() {
  console.log(told(1));
  console.log(told(2));
  try {
    new URL("nowhere");
  } catch (e) {
    console.log("url", e instanceof Error, e instanceof TypeError);
  }
  try {
    check(1);
  } catch (e) {
    console.log("both", e instanceof Error, e instanceof RangeError);
  }
  console.log(held(new TypeError("a")), held(null), comptime held(new TypeError("a")));
}
// case: error_type_error_matched
// expect: any bad any plain none
// expect: type bad error plain none
function base(u: TypeError | Error | null): string {
  return match (u) { case Error({ message }) => `any ${message}`, case null => "none" };
}
function own(u: TypeError | Error | null): string {
  return match (u) {
    case TypeError({ message }) => `type ${message}`,
    case Error({ message }) => `error ${message}`,
    case null => "none",
  };
}
function main() {
  console.log(base(new TypeError("bad")), base(new Error("plain")), base(null));
  console.log(own(new TypeError("bad")), own(new Error("plain")), own(null));
}
// case: error_type_error_printed
// expect: [TypeError: bad]
// expect: [TypeError: outer] { [cause]: [Error: root] }
// expect: TypeError: bad
// expect: 1 1 true
class Wrong extends TypeError {}
function frames(stack: string): i64 {
  return stack.split("\n").filter((l) => l.includes("at main")).length as i64;
}
function main() {
  console.log(new TypeError("bad"));
  const e = new TypeError("outer", { cause: new Error("root") });
  console.log(e);
  console.log(new TypeError("bad").stack.split("\n")[0]);
  console.log(frames(new Error("a").stack), frames(new TypeError("b").stack), new Wrong("c") instanceof Error);
}
// case: error_aggregate_is_an_error
// expect: true true true 2 AggregateError
// expect: AggregateError: All promises were rejected
// expect: any true 2 a
function held(u: AggregateError<Error> | null): boolean { return u instanceof Error; }
async function fail(m: string): Promise<i64> throws TypeError { throw new TypeError(m); }
async function main() {
  const e = new AggregateError([new Error("a"), new Error("b")]);
  console.log(e instanceof Error, Error.isError(e), e instanceof AggregateError, e.errors.length, e.name);
  console.log(e.stack.split("\n")[0]);
  try {
    await Promise.any([fail("a"), fail("b")]);
  } catch (x) {
    console.log("any", x instanceof Error, x.errors.length, x.errors[0].message);
  }
}
// case: error_own_type_error_beside_std
// expect: 1 false false
// expect: TypeError true true
class TypeError { m: i64 = 1; }
function held(u: TypeError | null): boolean { return u instanceof Error; }
function main() {
  console.log(new TypeError().m, held(new TypeError()), Error.isError(new TypeError()));
  try {
    new URL("nowhere");
  } catch (e) {
    console.log(e.name, e instanceof Error, Error.isError(e));
  }
}
// case: error_std_module_classes
// expect: JwtError no code true
// expect: RpcError bad -1 true
// expect: [KeyError: short] true
import { JwtError } from "std:auth";
import { RpcError } from "std:jsonrpc";
import { KeyError } from "std:crypto";
function main() {
  const j = new JwtError("code", "no");
  console.log(j.name, j.message, j.code, j instanceof Error);
  const r = new RpcError(-1, "bad");
  console.log(r.name, r.message, r.code, r instanceof Error);
  const k = new KeyError("short");
  console.log(k, k instanceof Error);
}
// case: error_builtin_subclasses
// expect: io true true IoError
// expect: json true true JsonError
// expect: abort true true AbortError
// expect: panic true true TaskPanic
// expect: binary true true BinaryError
// expect: args true true ParseArgsError
// expect: problem true true Problem
import { readFile } from "std:fs/promises";
import { Problem } from "std:problem";
@derive(Binary)
class Num {
  n: i64 = 0;
}
async function boom(): Promise<i64> {
  const xs: i64[] = [];
  return xs[1];
}
async function main() {
  try {
    await readFile("/nope/none/missing_file_f6545", "utf8");
  } catch (e) {
    console.log("io", e instanceof Error, Error.isError(e), e.name);
  }
  try {
    const _v = JSON.parse<i64>("not json");
  } catch (e) {
    console.log("json", e instanceof Error, Error.isError(e), e.name);
  }
  try {
    const c = new AbortController();
    c.abort("stop");
    c.signal.throwIfAborted();
  } catch (e) {
    console.log("abort", e instanceof Error, Error.isError(e), e.name);
  }
  try {
    await spawn(boom()).join();
  } catch (e) {
    console.log("panic", e instanceof Error, Error.isError(e), e.name);
  }
  try {
    const _b = Num.fromBinary([1 as u8]);
  } catch (e) {
    console.log("binary", e instanceof Error, Error.isError(e), e.name);
  }
  const pa = new ParseArgsError("ERR", "bad");
  console.log("args", pa instanceof Error, Error.isError(pa), pa.name);
  const pr = new Problem(404, { detail: "missing" });
  console.log("problem", pr instanceof Error, Error.isError(pr), pr.name);
}
