// case: std_internal_import
// error: 2:10: error[E0903]: '__retryDelay' is internal to std:jobs, and only std's own code may use it
import { __retryDelay } from "std:jobs";
function main() { console.log(__retryDelay(1000, 1)); }
// case: std_internal_import_renamed
// error: '__envSet' is internal to std:process
import { __envSet as set } from "node:process";
function main() { set("A", "b"); }
// case: std_internal_import_type
// error: '__retryDelay' is internal to std:jobs
import type { __retryDelay } from "std:jobs";
function main() {}
// case: std_internal_import_inline_type
// error: '__retryDelay' is internal to std:jobs
import { type __retryDelay as R } from "std:jobs";
function main() {}
// case: std_internal_namespace
// error: 3:31: error[E0903]: '__retryDelay' is internal to std:jobs, and only std's own code may use it
import * as jobs from "std:jobs";
function main() { console.log(jobs.__retryDelay(1000, 1)); }
// case: std_internal_reexport
// error: '__retryDelay' is internal to std:jobs
export { __retryDelay as delay } from "std:jobs";
function main() {}
// case: std_internal_dynamic_import
// error: '__retryDelay' is internal to std:jobs
async function main() {
  const { __retryDelay } = await import("std:jobs");
  console.log(__retryDelay(1000, 1));
}
// case: std_internal_import_in_type
// error: '__retryDelay' is internal to std:jobs
function f(r: import("std:jobs").__retryDelay) {}
function main() {}
// case: std_internal_typeof_import
// error: '__retryDelay' is internal to std:jobs
type F = typeof import("std:jobs").__retryDelay;
function main() {}
// case: std_internal_global
// error: 3:16: error[E0401]: '__cronParse' is internal to std, and only std's own code may use it
function main() {
  const cron = __cronParse("* * * * *");
}
// case: std_internal_global_value
// error: '__binTake' is internal to std
function main() {
  const f = __binTake;
}
// case: std_internal_global_type
// error: '__WeakTable' is internal to std
function f(t: __WeakTable<i64>) {}
function main() {}
// case: std_internal_global_new
// error: '__WeakTable' is internal to std
function main() {
  const t = new __WeakTable<i64>();
}
// case: std_internal_global_export
// error: '__cronParse' is internal to std
export { __cronParse as parse };
function main() {}
// case: std_internal_global_shadowed_elsewhere
// error: 4:14: error[E0401]: '__cronParse' is internal to std
function main() {
  { const __cronParse = 1; console.log(__cronParse); }
  const it = __cronParse;
}
// case: std_internal_html
// error: '__htmlFrom' is internal to std
function main() {
  console.log(<p>{__htmlFrom("<b>")}</p>);
}
// case: std_internal_member
// error: '__pem' is internal to std's class 'KeyObject'
import { generateKeyPairSync } from "std:crypto";
function main() {
  console.log(generateKeyPairSync("ed25519").privateKey.__pem());
}
// case: std_internal_member_computed
// error: '__pem' is internal to std's class 'KeyObject'
import { generateKeyPairSync } from "std:crypto";
function main() {
  console.log(generateKeyPairSync("ed25519").privateKey["__pem"]());
}
// case: std_internal_macro
// error: '__cronParse' is internal to std
macro function parser(input: AstStmt): Ast[] {
  return [input, quote`function parsed(): void throws TypeError { const c = __cronParse("* * * * *"); }`];
}
@parser
function main() {}
// case: std_internal_member_computed_comment
// error: 4:15: error[E0709]: property '__pem' is internal to std's class 'KeyObject'
import { generateKeyPairSync } from "std:crypto";
function main() {
  console.log(generateKeyPairSync("ed25519").privateKey["__pem" /* key */]());
}
// case: std_internal_member_computed_const
// error: '__pem' is internal to std's class 'KeyObject'
import { generateKeyPairSync } from "std:crypto";
const NAME = "__pem";
function main() {
  console.log(generateKeyPairSync("ed25519").privateKey[NAME]());
}
// case: std_internal_type_of_the_name
// error: '__traceEnter'
import { span } from "std:trace";
type __traceEnter = i64;
function main() {
  let s = span("one"); s.end();
  __traceEnter([1]);
}
// case: std_internal_interface_of_the_name
// error: '__traceEnter'
import { span } from "std:trace";
interface __traceEnter { id: i64 }
function main() {
  let s = span("one"); s.end();
  __traceEnter([1]);
}
// case: std_internal_macro_beside_a_local
// error: '__traceEnter' is internal to std
import { span } from "std:trace";
macro function entered(input: AstStmt): Ast[] {
  return [input, quote`function ${ident("go")}(): void { ${ident("__traceEnter")}([1]); }`];
}
@entered
function f(): void { const __traceEnter = 1; console.log(__traceEnter); }
function main() { let s = span("one"); s.end(); go(); f(); }
// case: std_internal_macro_beside_a_dropped_name
// error: '__traceEnter' is internal to std
// What a macro names is settled once every macro has run, as another may drop what the file declares.
import { span } from "std:trace";
macro function entered(input: AstStmt): Ast[] {
  return [input, quote`function ${ident("go")}(): void { ${ident("__traceEnter")}([1]); }`];
}
macro function drop(input: AstStmt): Ast[] { return []; }
@drop
function __traceEnter(x: i64[]): void {}
@entered
function f(): void {}
function main() { let s = span("one"); s.end(); go(); }
// case: std_internal_macro_beside_a_renamed_name
// error: '__traceEnter' is internal to std
import { span } from "std:trace";
macro function entered(input: AstStmt): Ast[] {
  return [input, quote`function ${ident("go")}(): void { ${ident("__traceEnter")}([1]); }`];
}
macro function rename(input: AstStmt): AstStmt {
  let d = input;
  if (d.kind === "function") d.name = "other";
  return d;
}
@rename
function __traceEnter(x: i64[]): void {}
@entered
function f(): void {}
function main() { let s = span("one"); s.end(); go(); }
// case: std_internal_macro_renames_what_one_made
// error: '__traceEnter' is internal to std
import { span } from "std:trace";
macro function entered(input: AstStmt): Ast[] {
  return [
    input,
    quote`@rename function ${ident("__traceEnter")}(x: i64[]): void {}`,
    quote`function ${ident("go")}(): void { ${ident("__traceEnter")}([1]); }`,
  ];
}
macro function rename(input: AstStmt): AstStmt {
  let d = input;
  if (d.kind === "function") d.name = "other";
  return d;
}
@entered
function f(): void {}
function main() { let s = span("one"); s.end(); go(); }
// case: std_internal_macro_drops_a_local
// error: '__traceEnter' is internal to std
import { span } from "std:trace";
macro function shorten(input: AstStmt): AstStmt {
  let d = input;
  if (d.kind !== "function") return d;
  const body = d.body ?? [];
  let kept: AstStmt[] = [];
  for (let i: usize = 1; i < body.length; i++) kept.push(body[i].clone());
  d.body = kept;
  return d;
}
macro function entered(input: AstStmt): Ast[] {
  return [input, quote`@shorten function ${ident("go")}(): void { const ${ident("__traceEnter")} = (x: i64[]) => {}; ${ident("__traceEnter")}([1]); }`];
}
@entered
function f(): void {}
function main() { let s = span("one"); s.end(); go(); }
// case: std_internal_macro_spells_the_name
// error: '__traceEnter' is internal to std
import { span } from "std:trace";
macro function entered(input: AstStmt): Ast[] {
  return [input, quote`function ${ident("go")}(): void { ${ident("_" + "_traceEnter")}([1]); }`];
}
@entered
function f(): void {}
function main() { let s = span("one"); s.end(); go(); }
// case: std_internal_macro_member
// error: '__pem' is internal to std's class 'KeyObject'
import { generateKeyPairSync } from "std:crypto";
macro function shown(input: AstStmt): Ast[] {
  return [input, quote`function ${ident("go")}(): string { return generateKeyPairSync("ed25519").privateKey.${ident("__pem")}(); }`];
}
@shown
function f(): void {}
function main() { console.log(go()); }
// case: std_internal_macro_given
// error: '__binTake' is internal to std
macro function kept(input: AstStmt): AstStmt { return input; }
@kept
function f(): void { const t = __binTake; }
function main() { f(); }
// case: std_internal_macro_beside
// error: '__cronParse' is internal to std
macro function kept(input: AstStmt): AstStmt { return input; }
@kept
function f(): void {}
function main() { f(); const cron = __cronParse("* * * * *"); }
// case: std_internal_in_a_macro
// error: '__cronParse' is internal to std
macro function kept(input: AstStmt): AstStmt { const cron = __cronParse("* * * * *"); return input; }
@kept
function f(): void {}
function main() { f(); }
// case: std_internal_written_before_a_macro
// expect: 2 7 3 <p title="x">1</p>
// What the compiler's own decorators and JSX write names std's helpers, and a macro may pass it on.
macro function kept(input: AstStmt): AstStmt { return input; }
@kept
@derive(Binary, MessagePack, Cbor)
class Point { x: i32 = 3; y: i32 = 7; }
@kept
@actor
class Counter { n: i64 = 0; add(k: i64): i64 { this.n += k; return this.n; } }
@kept
function shown(): Html { return <p title="x">{1}</p>; }
async function main(): Promise<void> throws BinaryError {
  const c = new Counter();
  const p = new Point();
  console.log(await c.add(2), Point.fromMessagePack(p.toMessagePack()).y, Point.fromCbor(p.toCbor()).x, shown().toString());
}
// case: std_internal_names_a_macro_declares
// expect: 4 5 9
macro function gen(input: AstStmt): Ast[] {
  return [input, quote`function ${ident("__cronParse")}(): i64 { let __binTake = 4; return __binTake; }`];
}
macro function kept(input: AstStmt): AstStmt { return input; }
@gen
function f(): i64 { return __cronNext(); }
@kept
function __cronNext(): i64 { const __retryDelay = 5; return __retryDelay; }
@kept
function total(): i64 { return __cronParse() + f(); }
function main() { console.log(__cronParse(), f(), total()); }
// case: std_internal_default_function
// expect: 3
export default function __binTake(): i64 { return 3; }
function main() { console.log(__binTake()); }
// case: std_internal_default_class
// expect: 3
export default class __WeakTable { id = 3; }
function main() { console.log(new __WeakTable().id); }
// case: std_internal_own_names
// expect: 3 cron 2 7 8 9 5
// expect: caught 1
// expect: <p class="a">own</p>
// expect: set { __typename: 'User' }
// Names starting '__' that a program declares are its own, those std uses for itself among them, and
// what the compiler writes for JSX, process.env and the rest still reaches std's.
function __cronParse(s: string): i64 { return s.length as i64; }
type __WeakTable<T> = { value: T };
class __Row { __pem: i64 = 2; __compared(): i64 { return this.__pem; } }
enum __Kind { __A = 7 }
function pick<__T>(__cronNext: __T): __T { return __cronNext; }
function main() {
  const t: __WeakTable<string> = { value: "cron" };
  const __binTake = 9;
  const row = new __Row();
  const last = match (row.__compared()) { case __retryDelay => __retryDelay + 3 };
  console.log(__cronParse("abc"), t.value, row.__pem, __Kind.__A, pick(8), __binTake, last);
  try { throw new Error("1"); } catch (__awaited) { console.log("caught", __awaited.message); }
  const p = <p class="a">own</p>;
  console.log(p.toString());
  process.env.FISH_OWN = "set";
  const __typename = "User";
  console.log(process.env.FISH_OWN, { __typename });
}
