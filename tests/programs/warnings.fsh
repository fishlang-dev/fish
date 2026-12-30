// Warnings: what a build reports on stderr without failing, for variables and parameters nothing
// reads and statements control never reaches.
// case: warn_unused_variable
// expect: 1
// warning: warn_unused_variable.fsh:6:9: warning[W0001]: unused variable 'unused'; if it's intentional, name it '_unused'
// warning:  6 |   const unused = 2;
function main() {
  const used = 1;
  const unused = 2;
  console.log(used);
}
// case: warn_unused_let_and_loop_variable
// expect: 3
// warning: warn_unused_let_and_loop_variable.fsh:5:7: warning[W0001]: unused variable 'n'
// warning: warn_unused_let_and_loop_variable.fsh:7:14: warning[W0001]: unused variable 'x'
function main() {
  let n = 0;
  let count = 0;
  for (const x of [1, 2, 3]) count++;
  console.log(count);
}
// case: warn_unused_destructured
// expect: 1 3
// warning: warn_unused_destructured.fsh:6:13: warning[W0001]: unused variable 'b'
// warning: warn_unused_destructured.fsh:7:14: warning[W0001]: unused variable 'y'
function main() {
  const o = { x: 3, y: 4 };
  const [a, b] = [1, 2];
  const { x, y } = o;
  console.log(a, x);
}
// case: warn_unused_parameters
// expect: p
// expect: 3
// expect: true
// warning: warn_unused_parameters.fsh:10:24: warning[W0001]: unused parameter 'b'; if it's intentional, name it '_b'
// warning: warn_unused_parameters.fsh:14:25: warning[W0001]: unused parameter 'i'
// warning: warn_unused_parameters.fsh:21:8: warning[W0001]: unused parameter 'n'
// warning: warn_unused_parameters.fsh:23:25: warning[W0001]: unused parameter 'width'
// warning:  23 | function pad(s: string, width: i64 = 4): string { return s; }
// warning:     |                         ^^^^^
function first(a: i64, b: i64): i64 { return a; }
function main() {
  console.log(pad("p"));
  const xs = [1, 2];
  const ys = xs.map((x, i) => x + 1);
  console.log(first(ys[1], 0));
  console.log(new Box(1).less(2) === 0);
}
class Box {
  v: i64;
  constructor(v: i64) { this.v = v; }
  less(n: i64): i64 { return this.v - 1; }
}
function pad(s: string, width: i64 = 4): string { return s; }
// case: warn_none_where_names_are_used_or_required
// expect: 6
// expect: 10 2 5 1 4
// warning: warn_none_where_names_are_used_or_required.fsh:7:9: warning[W0001]: unused variable 'sentinel'
// The one warning is the sentinel's: an underscore, a capture, a shorthand, an export, an
// interface's method and an override all keep their names from warning.
function main() {
  const sentinel = 0;
  const _quiet = 1;
  const captured = 5;
  const add = (n: i64) => n + captured;
  const v = 2;
  const o = { v };
  console.log(add(1));
  const shapes: Dyn<Shape>[] = [new Sq(1)];
  console.log(twice(5, 0), o.v, add(0), shapes[0].area(9), new Big().size(2));
}
export function twice(n: i64, unusedButExported: i64): i64 { return n * 2; }
function _ignored(_n: i64): i64 { return 0; }
interface Shape { area(scale: i64): i64; }
class Sq implements Shape {
  side: i64;
  constructor(side: i64) { this.side = side; }
  area(scale: i64): i64 { return this.side; }
}
class Small { size(by: i64): i64 { return by * 2; } }
class Big extends Small { size(by: i64): i64 { return 4; } }
// case: warn_none_in_macro_code
// expect: 7
// warning: warn_none_in_macro_code.fsh:9:9: warning[W0001]: unused variable 'sentinel'
// What a macro made warns nowhere; the sentinel shows warnings are on.
macro function withHelper(input: AstStmt): Ast[] {
  return [input, quote`function ${ident("helper")}(${ident("skipped")}: i64): i64 { const ${ident("spare")}: i64 = 1; return 7; }`];
}
@withHelper function base(): i64 { return 0; }
function main() {
  const sentinel = 0;
  console.log(helper(base()));
}
// case: warn_unreachable
// expect: 1
// warning: warn_unreachable.fsh:11:5: warning[W0002]: unreachable code after 'return'
// warning:  11 |     console.log("never");
// warning: warn_unreachable.fsh:16:5: warning[W0002]: unreachable code after 'continue'
// warning: warn_unreachable.fsh:20:5: warning[W0002]: unreachable code after 'break'
// warning: warn_unreachable.fsh:26:3: warning[W0002]: unreachable code after 'throw'
// warning: warn_unreachable.fsh:30:3: warning[W0002]: unreachable code after a call that never returns
function f(n: i64): i64 {
  if (n > 0) {
    return 1;
    console.log("never");
    console.log("reported once");
  }
  for (let i = 0; i < 2; i++) {
    continue;
    console.log("skipped");
  }
  while (true) {
    break;
    console.log("left");
  }
  return 0;
}
function _fail(): void throws string {
  throw "no";
  console.log("thrown");
}
function _stop(): void {
  process.exit(0);
  console.log("exited");
}
function main() {
  console.log(f(1));
}
// case: warn_unreachable_hoisted_declarations_ignored
// expect: 2
// warning: warn_unreachable_hoisted_declarations_ignored.fsh:8:3: warning[W0002]: unreachable code after 'return'
// A declaration after a 'return' is hoisted, so it isn't unreachable; the code after it is.
function main() {
  console.log(g());
  return;
  function g(): i64 { return 2; }
  console.log("unreached");
}
// case: warn_unreachable_compound
// expect: 1
// expect: 0
// expect: 3
// expect: zero
// expect: 3
// expect: positive
// expect: default
// expect: 4
// warning: warn_unreachable_compound.fsh:22:3: warning[W0002]: unreachable code after an 'if' whose branches all leave
// warning: warn_unreachable_compound.fsh:33:5: warning[W0002]: unreachable code after an 'if' whose branches all leave
// warning: warn_unreachable_compound.fsh:38:3: warning[W0002]: unreachable code after 'return'
// warning: warn_unreachable_compound.fsh:50:3: warning[W0002]: unreachable code after a 'try' every path of which leaves
// warning: warn_unreachable_compound.fsh:59:3: warning[W0002]: unreachable code after a 'switch' whose cases all leave
// warning: warn_unreachable_compound.fsh:65:3: warning[W0002]: unreachable code after a loop nothing breaks out of
// An 'if' without an 'else', and a loop, switch or labeled block a 'break' leaves, warn of nothing.
function pick(n: i64): i64 {
  if (n > 0) {
    return 1;
  } else {
    return 2;
  }
  console.log("after if");
}
function loop(n: i64): i64 {
  let total = 0;
  for (let i = 0; i < n; i++) {
    if (i % 2 === 0) {
      total += i;
      continue;
    } else {
      break;
    }
    console.log("after branches");
  }
  {
    return total;
  }
  console.log("after block");
}
function risky(n: i64): i64 throws string {
  if (n < 0) throw "negative";
  return n;
}
function guarded(n: i64): i64 {
  try {
    return risky(n);
  } catch {
    return 0;
  }
  console.log("after try");
}
function name(n: i64): string {
  switch (n) {
    case 0:
      return "zero";
    default:
      return "many";
  }
  console.log("after switch");
}
function _spin(): void {
  while (true) {
    process.exit(0);
  }
  console.log("after loop");
}
function kept(n: i64): i64 {
  if (n > 0) {
    console.log("positive");
  }
  while (true) {
    if (n > 1) break;
    return 3;
  }
  switch (n) {
    case 0:
      break;
    default:
      console.log("default");
  }
  outer: {
    if (n > 2) break outer;
    return 4;
  }
  return 5;
}
function main() {
  console.log(pick(1));
  console.log(loop(4));
  console.log(guarded(3));
  console.log(name(0));
  console.log(kept(0));
  console.log(kept(2));
}

// case: warn_unused_throws
// expect: 2 3 4 5 6
// expect: caught bad
// warning: warn_unused_throws.fsh:7:35: warning[W0007]: 'half' declares that it throws, but nothing in it can throw; remove the 'throws' clause
// warning: warn_unused_throws.fsh:10:14: warning[W0007]: 'twice' declares that it throws, but nothing in it can throw; remove the '@throws' tag
// warning: warn_unused_throws.fsh:20:21: warning[W0007]: 'Box.get' declares that it throws, but nothing in it can throw; remove the 'throws' clause
// A function that throws, calls what throws, or rethrows from a catch keeps its clause.
function half(n: i64): i64 throws string {
  return n / 2;
}
/** @throws {string} */
function twice(n: i64): i64 {
  return n * 2;
}
class Box {
  constructor(public v: i64) {}
  get2(): i64 throws string {
    if (this.v < 0) throw "negative";
    return this.v;
  }
  get(): i64 throws string {
    return this.v;
  }
}
function check(n: i64): i64 throws string {
  if (n > 9) throw "bad";
  return n;
}
function viaCall(n: i64): i64 throws string {
  return check(n) + 1;
}
function rethrows(n: i64): i64 throws string {
  try {
    return check(n);
  } catch (e) {
    throw e;
  }
}
function main() {
  try {
    console.log(half(4), new Box(3).get(), viaCall(3), new Box(5).get2(), rethrows(6) + twice(0));
    console.log(rethrows(10));
  } catch (e) {
    console.log("caught", e);
  }
}
// case: warn_unused_throws_signatures_exempt
// expect: 1 2 3
// An exported function's, an interface method's, an override's and an overridden method's clause
// is a signature others match, so none warns.
interface Source {
  read(): i64 throws string;
}
class Fixed implements Source {
  read(): i64 throws string {
    return 1;
  }
}
class Base {
  next(): i64 throws string {
    return 2;
  }
}
class Derived extends Base {
  override next(): i64 throws string {
    return 3;
  }
}
export function api(): i64 throws string {
  return 0;
}
function main() {
  try {
    const s: Source = new Fixed();
    console.log(s.read(), new Base().next(), new Derived().next() + api());
  } catch {
    console.log("unreached");
  }
}
// case: warn_must_use
// expect: 5
// expect: kept
// warning: warn_must_use.fsh:25:3: warning[W0008]: the result of 'checked' is dropped, but '@mustUse' says to use it: a failed check is only in the result
// warning: warn_must_use.fsh:26:3: warning[W0008]: the result of 'Counter.next' is dropped, but '@mustUse' says to use it
// warning: warn_must_use.fsh:27:3: warning[W0008]: the 'Token' 'issue' gives is dropped, but '@mustUse' says to use it: a token unused is a leak
// warning: warn_must_use.fsh:28:3: warning[W0008]: this new 'Token' is dropped, but '@mustUse' says to use it: a token unused is a leak
// A used result, and one 'void' drops on purpose, warn of nothing.
@mustUse("a failed check is only in the result")
function checked(n: i64): boolean {
  return n > 0;
}
class Counter {
  n: i64 = 2;
  @mustUse
  next(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
@mustUse("a token unused is a leak")
class Token {}
function issue(): Token { return new Token(); }
function main() {
  let c = new Counter();
  checked(1);
  c.next();
  issue();
  new Token();
  void checked(2);
  void c.next();
  console.log(c.next());
  if (checked(c.next())) console.log("kept");
}
// case: must_use_marks_functions_and_classes
// error: '@mustUse' marks a function, a method or a class
@mustUse
type Id = i64;
function main() {}
// case: must_use_takes_a_note
// error: '@mustUse' takes at most a note, as in '@mustUse("why")'
@mustUse(1)
function f(): i64 { return 1; }
function main() { console.log(f()); }
// case: warn_suppressed
// expect: 0
// warning: warn_suppressed.fsh:10:3: warning[W0009]: nothing here gives 'must-use', so this doesn't need to turn it off; remove it
// warning: warn_suppressed.fsh:12:3: warning[W0009]: nothing here gives 'unreachable', so this doesn't need to turn it off; remove it
// warning: warn_suppressed.fsh:20:1: warning[W0009]: 'nosuch' names no warning or lint rule
// A comment turns a warning off on the line after it and '@allow' in a whole declaration, by name or
// by code; one turning nothing off is reported.
function main() {
  // fish-ignore-next-line unused
  const a = 1;
  // fish-ignore-next-line W0001, must-use
  const b = keep();
  // fish-ignore-next-line unreachable
  console.log(quiet(1));
}
@allow("unused")
function quiet(x: i64): i64 {
  const c = 3;
  return 0;
}
// fish-ignore-next-line nosuch
function _other() {}
@mustUse
function keep(): i64 { return 1; }

// case: warn_suppression_in_string
// expect: // fish-ignore-next-line unused
// warning: warn_suppression_in_string.fsh:7:9: warning[W0001]: unused variable 'spare'
// A suppression's text inside a string or a template is no comment, so it turns nothing off.
function main() {
  const text = `
// fish-ignore-next-line unused`;
  const spare = 0;
  console.log(text.trim());
}

// case: warn_shadow
// expect: 5
// expect: 6
// expect: 0
// expect: 3
// expect: 3
// warning: warn_shadow.fsh:14:11: warning[W0010]: 'n' shadows a binding of the same name from an outer scope; rename one of them
// warning: warn_shadow.fsh:17:18: warning[W0010]: 'n' shadows a binding of the same name from an outer scope; rename one of them
// warning: warn_shadow.fsh:20:14: warning[W0010]: 'i' shadows a binding of the same name from an outer scope; rename one of them
// fish-warn shadow
// A binding shadowing an outer one warns where the file turns it on; a name starting with '_' doesn't.
function main() {
  const n = 1;
  if (n > 0) {
    const n = 5;
    console.log(n);
  }
  const twice = (n: i64): i64 => n * 2;
  console.log(twice(3));
  for (let i = 0; i < 1; i++) {
    for (let i = 0; i < 1; i++) console.log(i);
  }
  const _n = 2;
  {
    const _n = 3;
    console.log(_n);
  }
  console.log(n + _n);
}

// case: warn_shadow_by_mark
// expect: 2
// expect: 1
// expect: 2
// expect: 1
// warning: warn_shadow_by_mark.fsh:11:11: warning[W0010]: 'x' shadows a binding of the same name from an outer scope
// Shadowing warns only in a declaration '@warn' turns it on in.
@warn("shadow")
function marked(): i64 {
  const x = 1;
  {
    const x = 2;
    console.log(x);
  }
  return x;
}
function unmarked(): i64 {
  const x = 1;
  {
    const x = 2;
    console.log(x);
  }
  return x;
}
function main() {
  console.log(marked());
  console.log(unmarked());
}

// case: warn_could_be_const
// expect: 3 4 hi 2 1 5 7
// warning: warn_could_be_const.fsh:16:7: warning[W0014]: 'total' is never reassigned or changed; declare it with 'const'
// Where the file turns it on, a 'let' nothing assigns, writes a field of, lends mutably or changes
// through a method warns; one 'const' would give a narrower type, as a string literal, doesn't.
// fish-warn prefer-const
class Counter {
  n: i64 = 0;
  bump(this: Mut<this>): void {
    this.n++;
  }
}
function grow(xs: Mut<i64[]>): void {
  xs.push(4);
}
function main() {
  let total = 1 + 2;
  let reassigned = 1;
  reassigned = reassigned + 3;
  let word = "hi";
  let xs = [1];
  grow(xs);
  let c = new Counter();
  c.bump();
  let p = { x: 1 };
  p.x = 5;
  // fish-ignore-next-line prefer-const
  let kept = 7;
  console.log(total, reassigned, word, xs.length, c.n, p.x, kept);
}

// case: warn_could_be_const_off
// expect: 3
// warning: warn_could_be_const_off.fsh:6:7: warning[W0001]: unused variable 'spare'
// A 'let' that could be a 'const' doesn't warn where nothing turns it on.
function main() {
  let total = 1 + 2;
  let spare = 0;
  console.log(total);
}

// case: warn_dead_code
// expect: 3
// warning: warn_dead_code.fsh:13:10: warning[W0015]: function 'helper' is never used; remove it, export it, or name it '_helper'
// warning: function 'countdown' is never used
// warning: class 'Spare' is never used
// warning: type 'Unused' is never used
// warning: interface 'Shape' is never used
// warning: private field '#hidden' is never read; remove it
// warning: private field 'stale' is never read
// warning: private method 'secret' is never used; remove it
// A file-local function, class or type nothing names outside itself warns, and so does a private
// field nothing reads and a private method nothing calls; what is exported, used or named with a
// leading '_' doesn't.
function helper(): i64 {
  return 1;
}
function countdown(n: i64): i64 {
  return n <= 0 ? 0 : countdown(n - 1);
}
class Spare {}
type Unused = { x: i64 };
interface Shape {
  area(): f64;
}
type Point = { x: i64; y: i64 };
class Box {
  #hidden: i64 = 1;
  #shown: i64 = 2;
  private stale: i64;
  constructor(private kept: i64) {
    this.stale = 0;
  }
  private secret(): i64 {
    return 0;
  }
  private used(): i64 {
    return this.#shown + this.kept;
  }
  total(): i64 {
    return this.used();
  }
}
function _meant(): void {}
export function shared(): i64 {
  return 0;
}
function main() {
  const p: Point = { x: 1, y: 2 };
  const b = new Box(0);
  console.log(b.total() + p.x);
}

// case: warn_dead_code_quiet
// expect: true 1
// warning: function 'loud' is never used
// What a test names, what a derive reads and a suppressed declaration don't warn.
@derive(Eq)
class Pair {
  private left: i64;
  constructor(left: i64) {
    this.left = left;
  }
}
function tested(): i64 {
  return 1;
}
test("uses the helper", () => {
  assert(tested() === 1);
});
// fish-ignore-next-line dead-code
function kept(): void {}
function loud(): void {}
function main() {
  console.log(new Pair(1) === new Pair(1), 1);
}

// case: warn_dead_store
// expect: 2
// expect: 1
// expect: 3 7 1 3 5 2
// warning: warn_dead_store.fsh:14:7: warning[W0016]: the value assigned to 'a' here is overwritten before anything reads it
// warning: warn_dead_store.fsh:18:3: warning[W0016]: the value assigned to 'b' here is overwritten before anything reads it
// warning: warn_dead_store.fsh:29:9: warning[W0016]: the value assigned to 't' here is overwritten before anything reads it
// A value every path assigns again before reading it warns; one some path reads, one still unread
// at the end and a suppressed one don't.
function pick(c: boolean): i64 {
  return c ? 1 : 2;
}
function main() {
  const flag = pick(true) === 1;
  let a = 0;
  a = 1 + 2;
  let b = pick(false);
  console.log(b);
  b = 4;
  if (flag) b = 7;
  else b = 8;
  let c = 1;
  if (!flag) c = 2;
  let d = 0;
  for (let k = 0; k < 3; k++) d = d + k;
  let e = 1;
  console.log(e);
  let m = 0;
  while (m < 2) {
    let t = 0;
    t = m;
    m = t + 1;
  }
  // fish-ignore-next-line dead-store
  let h = 0;
  h = 5;
  console.log(a, b, c, d, h, m);
  e = 9;
}

// case: warn_regex_blowup
// expect: false
// expect: false
// expect: true true true true
// expect: ^(b+)+$ ^a+$ 8 7
// warning: warn_regex_blowup.fsh:10:24: warning[W0017]: this regex nests a repeat inside a repeat
// warning: warn_regex_blowup.fsh:18:16: warning[W0017]: this regex has quantifiers whose characters overlap
// Fish runs its own regexes in linear time, so they don't warn; a pattern leaving its engine, as
// a string a file exports or a regex's '.source', does, unless each character matches one way or
// it is suppressed.
export const PATTERN = "^(b+)+$";
export const PLAIN = "^a+$";
function main() {
  const nested = /^(a+)+$/;
  const options = /^(\w|\d)+$/;
  const adjacent = /^\d+\d+$/;
  const split = /^(ab+)*$/;
  const distinct = /^(a|b)+\s*\d+$/;
  const sent = /^\d+\d+$/;
  // fish-ignore-next-line regex-blowup
  const allowed = /^(x+)+$/;
  console.log(nested.test("aaab"));
  console.log(options.test("ab1!"));
  console.log(adjacent.test("12"), split.test("abbab"), distinct.test("ab 12"), allowed.test("xx"));
  console.log(PATTERN, PLAIN, sent.source.length, allowed.source.length);
}

// case: warn_unused_import
// expect: a.txt /tmp true
// warning: warn_unused_import.fsh:6:29: warning[W0013]: unused import 'join'; remove it
// warning: warn_unused_import.fsh:7:10: warning[W0013]: unused import 'arch'
// An imported name nothing in the file uses warns at its specifier; a type-only import, a name
// used only in a type and an import a comment turns off don't.
import { basename, dirname, join } from "node:path";
import { arch, hostname } from "node:os";
import type { FormatInputPathObject } from "node:path";
import { type ParsedPath } from "node:path";
// fish-ignore-next-line unused-import
import { platform } from "node:os";
function show(p: ParsedPath): string { return p.dir; }
function main() {
  const p: ParsedPath = { root: "/", dir: "/tmp", base: "a.txt", ext: ".txt", name: "a" };
  console.log(basename("/tmp/a.txt"), dirname(show(p) + "/x"), hostname().length > 0);
}

// case: warn_recursive_arrow_used
// expect: 120
function main() {
  const fact = (n: i64): i64 => (n <= 1 ? 1 : n * fact(n - 1));
  console.log(fact(5));
}

// case: warn_lost_copy
// expect: 1 1
// expect: 3 9
// warning: warn_lost_copy.fsh:9:7: warning[W0018]: 'p' is a copy of the value in the Map, and its changes are lost
// A copy of a Map's value that is only changed warns; one read or put back afterwards doesn't.
type P = { n: i64; xs: i64[] };
function main() {
  let m = new Map<string, P>();
  m.set("a", { n: 1, xs: [1] });
  let p = m.get("a");
  if (p !== undefined) {
    p.n = 5;
    p.xs.push(2);
  }
  console.log(m.get("a")!.n, m.get("a")!.xs.length);
  let q = m.get("a")!;
  q.n = 3;
  m.set("b", q);
  let r = m.get("a")!;
  r.n = 9;
  console.log(m.get("b")!.n, r.n);
}
// case: warn_must_use_nested
// expect: 1
// warning: warn_must_use_nested.fsh:17:3: warning[W0008]: the result of 'next' is dropped, but '@mustUse' says to use it: it changes nothing
// warning: warn_must_use_nested.fsh:18:3: warning[W0008]: the result of 'pair' is dropped
// warning: warn_must_use_nested.fsh:20:5: warning[W0008]: the result of 'abs' is dropped
@mustUse
declare function abs(x: i32): i32;
function main() {
  @mustUse("it changes nothing")
  function next(n: i64): i64 {
    return n + 1;
  }
  @mustUse
  function pair<T>(x: T): T[] {
    return [x];
  }
  console.log(next(0));
  next(1);
  pair("a");
  unsafe {
    abs(1);
  }
}
// case: warn_unreachable_match_arm
// expect: 1 2 3 4
// warning: warn_unreachable_match_arm.fsh:21:10: warning[W0002]: unreachable match arm; earlier arms already cover every value it matches
// warning: warn_unreachable_match_arm.fsh:28:10: warning[W0002]: unreachable match arm; earlier arms already cover every value it matches
// warning: warn_unreachable_match_arm.fsh:42:10: warning[W0002]: unreachable match arm; earlier arms already cover every value it matches
class A {
  x: i64;
  constructor(x: i64) {
    this.x = x;
  }
}
class B extends A {
  y: i64;
  constructor(x: i64, y: i64) {
    super(x);
    this.y = y;
  }
}
function dup(n: i64): i64 {
  return match (n) {
    case 1 => 1,
    case 1 => 9,
    case _ => 2,
  };
}
function sub(v: A | B): i64 {
  return match (v) {
    case A({ x }) => x,
    case B({ x, y }) => x + y,
  };
}
function okSub(v: A | B): i64 {
  return match (v) {
    case B({ x, y }) => x + y,
    case A({ x }) => x,
  };
}
function guarded(n: i64): i64 {
  return match (n) {
    case 1 if n > 0 => 4,
    case 1 => 5,
    case _ => 6,
    case 2 if n > 0 => 7,
  };
}
function main() {
  console.log(dup(1), sub(new A(2)), okSub(new B(1, 2)), guarded(1));
}

// case: warn_recursive_arrow_nested_only
// A local recursive arrow referenced only from a nested closure is not warned as unused.
// expect: 120
// warning: warn_recursive_arrow_nested_only.fsh:9:9: warning[W0001]: unused variable 'sentinel'
function make(): () => i64 {
  const fact = (n: i64): i64 => (n <= 1 ? 1 : n * fact(n - 1));
  return () => fact(5);
}
function main() {
  const sentinel = 0;
  const run = make();
  console.log(run());
}

// case: warn_deep_copy
// expect: 3 3 3 1 3 3 3 3
// warning: warn_deep_copy.fsh:15:11: warning[W0025]: 'arenas' deep-copies 'i64[]' read through a reference
// warning: warn_deep_copy.fsh:21:9: warning[W0025]: 'items' deep-copies 'i64[]' read through a reference
// warning: warn_deep_copy.fsh:27:7: warning[W0025]: 'copy' deep-copies 'i64[]' read through a reference
type Bag = { items: i64[]; count: i64; pair: { x: i64; y: i64 } };
class View {
  arenas: i64[];
  constructor(arenas: i64[]) { this.arenas = arenas; }
}
class Holder {
  v: View;
  constructor(v: View) { this.v = v; }
  view(this: Ref<this>): Ref<View> { return this.v; }
  bad(this: Ref<this>): i64 {
    const arenas = this.view().arenas;
    return arenas.length as i64;
  }
}
function bagView(r: Ref<Bag>): Ref<Bag> { return r; }
function readBag(r: Ref<Bag>): i64 {
  const items = bagView(r).items;
  const count = bagView(r).count;
  const pair = bagView(r).pair;
  return (items.length as i64) + count - count + pair.x - pair.x;
}
function readLet(r: Ref<Bag>): i64 {
  let copy = bagView(r).items;
  return copy.length as i64;
}
function quietRef(r: Ref<Bag>): i64 {
  const items: Ref<i64[]> = bagView(r).items;
  return items.length as i64;
}
function quietClone(r: Ref<Bag>): i64 {
  const items = bagView(r).items.clone();
  return items.length as i64;
}
function quietIgnore(r: Ref<Bag>): i64 {
  // fish-ignore-next-line deep-copy
  const items = bagView(r).items;
  return items.length as i64;
}
@allow("deep-copy")
function quietAllow(r: Ref<Bag>): i64 {
  const items = bagView(r).items;
  return items.length as i64;
}
function main() {
  const h = new Holder(new View([1, 2, 3]));
  const bag: Bag = { items: [1, 2, 3], count: 7, pair: { x: 1, y: 2 } };
  console.log(
    h.bad(),
    readBag(bag),
    readLet(bag),
    bag.pair.x,
    quietRef(bag),
    quietClone(bag),
    quietIgnore(bag),
    quietAllow(bag),
  );
}
