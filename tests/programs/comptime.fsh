// case: comptime
// mode: parse
macro function derive(input: Ast): Ast {
  return input
}
function repeat(comptime n: i64, s: string): string {
  comptime {
    assert(n > 0)
  }
  return s
}
const table = comptime buildTable(256)
const size = comptime 4 * 1024
let comptime = 1
let viaCall = comptime(2)
let macro = comptime - 1
// case: comptime_aggregates
// expect: 3 e2 20 1
// expect: 1 25 5
// expect: true
// expect: 7 here
// expect: 6.75 6 0
// expect: 10 -1
// expect: 12.75
// expect: 3 e2 20 1
// expect: 1 25 5
// expect: true
// expect: 7 here
// expect: 6.75 6 0
// expect: 10 -1
// expect: 12.75
// Arrays, objects, instances, enums and Options computed while compiling, baked, and read at
// run time, alongside the same code run at run time.
enum Color { Red, Green, Blue }
enum Shape { Circle(f64), Rect(f64, f64), Dot }
type Entry = { name: string; code: i64; tags: string[] };
class Point {
  x: i64;
  y: i64;
  constructor(x: i64, y: i64) { this.x = x; this.y = y; }
  sum(): i64 { return this.x + this.y; }
}
class Labeled extends Point {
  label: string;
  constructor(x: i64, y: i64, label: string) { super(x, y); this.label = label; }
}
function table(): Entry[] {
  let out: Entry[] = [];
  for (let i = 0; i < 3; i++) out.push({ name: "e" + String(i), code: i * 10, tags: ["t", String(i)] });
  return out;
}
function squares(n: i64): i64[] {
  let out: i64[] = [];
  for (let i = 1; i <= n; i++) out.push(i * i);
  return out;
}
function pick(n: i64): Color {
  if (n === 0) return Color.Red;
  return n === 1 ? Color.Green : Color.Blue;
}
function shapes(): Shape[] {
  return [Shape.Circle(1.5), Shape.Rect(2, 3), Shape.Dot];
}
function area(s: Ref<Shape>): f64 {
  return match (s) {
    case Shape.Circle(r) => r * r * 3,
    case Shape.Rect(w, h) => w * h,
    case Shape.Dot => 0,
  };
}
function find(name: string): Entry | null {
  for (const e of table()) {
    if (e.name === name) return e.clone();
  }
  return null;
}
function total(): f64 {
  let t: f64 = 0;
  for (const s of shapes()) t += area(s);
  return t;
}
function main() {
  const t = comptime table();
  console.log(t.length, t[2].name, t[2].code, t[1].tags[1]);
  const sq = comptime squares(5);
  console.log(sq[0], sq[4], sq.length);
  const c = comptime pick(2);
  console.log(c === Color.Blue);
  const p = comptime new Labeled(3, 4, "here");
  console.log(p.sum(), p.label);
  const ss = comptime shapes();
  console.log(area(ss[0]), area(ss[1]), area(ss[2]));
  const f = comptime find("e1");
  const g = comptime find("zz");
  console.log(f?.code ?? -1, g?.code ?? -1);
  console.log(comptime total());
  // The same, at run time.
  const t2 = table();
  console.log(t2.length, t2[2].name, t2[2].code, t2[1].tags[1]);
  const sq2 = squares(5);
  console.log(sq2[0], sq2[4], sq2.length);
  console.log(pick(2) === Color.Blue);
  const p2 = new Labeled(3, 4, "here");
  console.log(p2.sum(), p2.label);
  const ss2 = shapes();
  console.log(area(ss2[0]), area(ss2[1]), area(ss2[2]));
  const f2 = find("e1");
  const g2 = find("zz");
  console.log(f2?.code ?? -1, g2?.code ?? -1);
  console.log(total());
}
// case: comptime_backtrace
// error: this comptime code panicked: attempt to divide by zero
// error: note: it panicked here
// error: note: in 'ratio', called here
// error: note: in 'scaled', called here
// A comptime panic lists the comptime calls that led to it, innermost first.
function ratio(a: i64, b: i64): i64 { return a / b; }
function scaled(n: i64): i64 { return ratio(n, 0) * 2; }
function main() { console.log(comptime scaled(3)); }
// case: comptime_backtrace_deep
// error: this comptime code panicked: attempt to divide by zero
// error: note: in 'down', called here
// error: note: in 'down', called here, with 11 calls between this one and the one above left out
// A deep chain keeps five calls at each end and counts the ones between.
function down(n: i64): i64 { return n === 0 ? 1 / n : down(n - 1); }
function main() { console.log(comptime down(20)); }
// case: comptime_backtrace_thrown
// error: this comptime code threw an error it didn't catch
// error: note: in 'parse', called here
// An error comptime code throws and doesn't catch lists its calls too.
function parse(s: string): i64 throws Error {
  if (s === "") throw new Error("empty");
  return 1;
}
function main() { console.log(comptime parse("")); }
// case: comptime_block_break
// error: 'break' can't leave a comptime block
// A comptime block runs while compiling, so nothing in it can jump out to the program.
function main() {
  while (true) {
    comptime { break; }
  }
}
// case: comptime_block_fails
// error: this comptime code threw an error it didn't catch: IoError: SIZE must be at least 4
// A top-level comptime block that throws is a compile error.
const SIZE = 3;
comptime {
  if (SIZE < 4) throw new IoError("SIZE must be at least 4");
}
function main() { console.log(SIZE); }
// case: comptime_block_return
// error: 'return' can't leave a comptime block
// A return in a comptime block would leave while compiling, so it is refused.
function f(): i64 {
  comptime { return 5; }
  return 1;
}
function main() { console.log(f()); }
// case: comptime_const_assign
// error: 'N' is a top-level const, computed while compiling, so it never changes
// A top-level const can't be assigned to.
const N = 3;
function main() { N = 4; }
// case: comptime_const_cycle
// error: 'A' needs its own value to compute its value
// Consts that need each other's values can't be computed.
const A: i64 = B + 1;
const B: i64 = A + 1;
function main() { console.log(A); }
// case: comptime_const_float_optional
// expect: 1.5
// A top-level const's float arithmetic, held in an optional, is computed while compiling.
const HALF: f64 | undefined = 3.0 * 0.5;
function main() { console.log(HALF ?? 0); }
// case: comptime_const_optional
// expect: 1 0 5
// A top-level const leaving out an optional field holds it empty, and comptime code reads it so.
type U = { a?: i64; b: i64 };
const X: U = { b: 1 };
const Y = X.a ?? 5;
function main() { console.log(X.b, X.a ?? 0, Y); }
// case: comptime_const_runtime
// error: 'Promise<TcpListener> throws IoError' can't be computed while compiling
// A comptime value needing run-time work, like a socket, is refused, naming it; a top-level const
// like it is made at start-up instead.
async function main(): Promise<void> {
  const L = comptime TcpListener.bind("127.0.0.1", 0);
}
// case: comptime_consts
// expect: 4 hello world 1048576 16 mul 64 -1
// Top-level consts are computed while compiling and read from any function; comptime blocks
// check things while compiling.
type Op = { name: string; code: i64 };
function ops(): Op[] {
  let out: Op[] = [];
  const names = "add sub mul div".split(" ");
  for (let i = 0; i < names.length; i++) out.push({ name: names[i], code: (i + 1) as i64 * 16 });
  return out;
}
const OPS = ops();
const COUNT = OPS.length;
const GREETING = "hello " + "world";
const LIMIT: u32 = 1 << 20;
const SQUARES: i64[] = [1, 4, 9, 16];
comptime {
  if (COUNT !== 4) throw new IoError("expected four ops");
}
function code(name: string): i64 {
  for (const op of OPS) {
    if (op.name === name) return op.code;
  }
  return -1;
}
function main() {
  comptime {
    let total = 0;
    for (const s of SQUARES) total += s;
    if (total !== 30) throw new IoError("squares");
  }
  console.log(COUNT, GREETING, LIMIT, SQUARES[3], OPS[2].name, code("div"), code("nope"));
}
// case: comptime_depth
// error: this comptime code nests calls more than 1000 deep
// Comptime recursion that never ends stops at the depth limit.
function deep(n: i64): i64 { return deep(n + 1); }
function main() { console.log(comptime deep(0)); }
// case: comptime_depth_kept
// expect: 990
// Plain recursion near the depth limit is computed while compiling.
function deep(n: i64): i64 {
  if (n === 0) return 0;
  return deep(n - 1) + 1;
}
function main() { console.log(comptime deep(990)); }
// case: comptime_depth_nested
// error: this comptime code nests deeper than the compiler's stack holds
// Each call nests statements and expressions, so the stack would end long before the depth limit.
function deep(n: i64): i64 {
  if (n > 0) {
    for (const x of [1]) {
      if (x === 1) {
        for (const y of [x]) {
          if (y === 1) return ((1 + (deep(n - 1) + 1)) - 1);
        }
      }
    }
  }
  return 0;
}
function main() { console.log(comptime deep(990)); }
// case: comptime_depth_release
// mode: release
// expect: 100000
// A call too deep to compute while compiling is left to run time.
function deep(n: i64): i64 {
  if (n === 0) return 0;
  return deep(n - 1) + 1;
}
async function main() { console.log(deep(100000)); }
// case: comptime_depth_nested_release
// mode: release
// expect: 5000 5000
// One whose nested statements would end the compiler's stack is left to run time too, as a
// constant's is.
function deep(n: i64): i64 {
  if (n > 0) {
    for (const x of [1]) {
      if (x === 1) return ((1 + (deep(n - 1) + 1)) - 1);
    }
  }
  return 0;
}
const DEEP = deep(5000);
async function main() { console.log(deep(5000), DEEP); }
// case: comptime_divide
// error: this comptime code panicked: attempt to divide by zero
// Division by zero while compiling is a compile error.
function div(a: i64, b: i64): i64 { return a / b; }
function main() { console.log(comptime div(1, 0)); }
// case: comptime_empty_option
// error: this comptime code panicked: called `Option::unwrap()` on a `None` value
// '!' on an empty Option while compiling panics with Rust's wording, as at run time.
function f(): i64 {
  const o: i64 | null = null;
  return o!;
}
function main() { console.log(comptime f()); }
// case: comptime_empty_loop
// error: this comptime code took more than 10,000,000 steps
// An empty endless loop is stopped by the step limit too.
function main() {
  comptime { for (;;) {} }
}
// case: comptime_finally_panic
// error: this comptime code panicked: index out of bounds
// A panic skips finally, at comptime as at run time, so it is a compile error.
function grab(): i64 {
  const a: i64[] = [1, 2];
  try {
    return a[5];
  } finally {
    return 7;
  }
}
function main() { console.log(comptime grab()); }
// case: comptime_mut_bounds
// error: this comptime code panicked: index out of bounds: the len is 2 but the index is 5
// Lending an element to a Mut checks its index there, at comptime as at run time.
function nothing(m: Mut<i64>) {}
function all(): string {
  let a = [1, 2];
  nothing(a[5]);
  return "done";
}
function main() { console.log(comptime all()); console.log(all()); }
// case: comptime_mut_field
// expect: 11
// expect: 11
// A Mut kept in a field writes through to what it points at, at comptime too.
class D {
  m: Mut<i64>;
  constructor(m: Mut<i64>) { this.m = m; }
  add(this: Mut<this>) { this.m += 10; }
}
function all(): string {
  let x = 1;
  let d = new D(x);
  d.add();
  return `${x}`;
}
function main() { console.log(all()); console.log(comptime all()); }
// case: comptime_mut_let
// expect: 6
// expect: 6
// A Mut kept in a variable writes through, at comptime too.
function all(): string {
  let x = 1;
  let r: Mut<i64> = x;
  r += 5;
  return `${x}`;
}
function main() { console.log(all()); console.log(comptime all()); }
// case: comptime_mut_params
// expect: 101 hi! 3
// expect: 101 hi! 3
// Writes through Mut parameters reach the caller at comptime as at run time.
function poke(m: Mut<i64>) { m += 100; }
function setS(s: Mut<string>) { s = s + "!"; }
function swapArr(a: Mut<i64[]>) { a = [9, 9, 9]; }
type P = { x: i64 };
function t(): string {
  let n = 1;
  poke(n);
  let s = "hi";
  setS(s);
  let a = [1];
  swapArr(a);
  return `${n} ${s} ${a.length}`;
}
function main() { console.log(t()); console.log(comptime t()); }
// case: comptime_mut_retagged
// expect: 11
// expect: 11
// A Mut field of a record retagged for a union field keeps writing through.
type R = { m: Mut<i64>; v: u8 | i64 };
function small(): u8 { return 5; }
function all(): string {
  let x = 1;
  let r: R = { m: x, v: small() };
  r.m += 10;
  return `${x}`;
}
function main() { console.log(all()); console.log(comptime all()); }
// case: comptime_mut_return
// expect: 11
// expect: 11
// A Mut returned from a function writes through, at comptime too.
function pick(a: Mut<i64>): Mut<i64> { return a; }
function all(): string {
  let x = 1;
  let r = pick(x);
  r += 10;
  return `${x}`;
}
function main() { console.log(all()); console.log(comptime all()); }
// case: comptime_mut_shorthand
// expect: 6 17
// expect: 6 17
// A Mut given to a field by shorthand keeps writing through, at comptime too.
type H = { m: Mut<i64> };
type X = { x: Mut<i64> };
function viaParam(m: Mut<i64>) { let h: H = { m }; h.m += 5; }
function all(): string {
  let a = 1;
  viaParam(a);
  let x = 10;
  let hx: X = { x: x };
  hx.x += 7;
  return `${a} ${x}`;
}
function main() { console.log(all()); console.log(comptime all()); }
// case: comptime_mut_this
// expect: 1
// expect: 1
// 'this' lent to a Mut parameter is changed through it, at comptime too.
class C {
  n: i64;
  constructor() { this.n = 0; }
  bumpSelf(this: Mut<this>) { bump(this); }
}
function bump(c: Mut<C>) { c.n += 1; }
function all(): string {
  let c = new C();
  c.bumpSelf();
  return `${c.n}`;
}
function main() { console.log(all()); console.log(comptime all()); }
// case: comptime_mutable_globals
// expect: 8000 9 true
// A top-level const holding an Atomic or a Lock is a global the program changes, from any thread.
const HITS = new Atomic(0);
const NAMES = new Lock(["a"]);
const FLAG = new Atomic(false);
async function work(): Promise<i64> {
  for (let i = 0; i < 1000; i++) HITS.add(1);
  NAMES.update((names) => { names.push("x"); });
  return 0;
}
async function main(): Promise<void> {
  let hs: JoinHandle<i64>[] = [];
  for (let i = 0; i < 8; i++) hs.push(spawn(work()));
  while (hs.length > 0) { const h = hs.pop()!; const r = await h; }
  FLAG.store(true);
  const count = NAMES.update((names) => names.length as i64);
  console.log(HITS.load(), count, FLAG.load());
}
// case: comptime_numbers_strings
// expect: 0.1 0.30000000000000004 1e+21 1.5e-7 0 NaN Infinity -Infinity 123456789012345680000 0.3 Infinity
// expect: 0.1 0.30000000000000004 1e+21 1.5e-7 0 NaN Infinity -Infinity 123456789012345680000 0.3 Infinity
// expect: 9007200328482816 -56 128 -3 -1 4611686018427387904 -4611686018427387904 55 3 0 255
// expect: 9007200328482816 -56 128 -3 -1 4611686018427387904 -4611686018427387904 55 3 0 255
// expect: 14 rld hél llo hé 4 4 2 3 SS école [x] [ab] [abxyzx] -aaa abbc true 56832
// expect: 14 rld hél llo hé 4 4 2 3 SS école [x] [ab] [abxyzx] -aaa abbc true 56832
// expect: false true true
// expect: false true true
// expect: 0 
// expect: 0 
// Floats, conversions and string methods give the same results at comptime as at run time.
function floats(): string {
  const a: f32 = 0.1;
  const b: f64 = 0.1 + 0.2;
  const c: f64 = 1e21;
  const d: f64 = 1.5e-7;
  const z: f64 = -0.0;
  const n: f64 = 0.0 / 0.0;
  const i: f64 = 1.0 / 0.0;
  const big: f64 = 123456789012345680000.0;
  return `${a} ${b} ${c} ${d} ${z} ${n} ${i} ${-i} ${big} ${a * 3} ${1e300 * 1e10}`;
}
function ints(): string {
  const x: i64 = 9007199791611905;
  const f = x as f32;
  const u: u8 = 200;
  const s: i8 = -128;
  const m: i64 = -9223372036854775807 - 1;
  return `${f as i64} ${(u as i8)} ${(s as u8)} ${-7 / 2} ${-7 % 2} ${m >>> 1} ${m >> 1} ${~u} ${(3.9 as i64)} ${(-3.9 as u8)} ${(300.5 as u8)}`;
}
function strs(): string {
  const s = "héllo 😀 wörld";
  const parts = "a,b,,c".split(",");
  const lim = "a,b,c".split(",", 2);
  const e = "😀a".split("");
  return `${s.length} ${s.slice(-3)} ${s.slice(-100, 3)} ${s.substring(5, 2)} ${s.substring(-1, 2)} ${s.indexOf("o", -5)} ${parts.length} ${lim.length} ${e.length} ${"ß".toUpperCase()} ${"ÉCOLE".toLowerCase()} [${" x ".trim()}] [${"ab".padStart(5, "")}] [${"ab".padEnd(6, "xyz")}] ${"aaa".replace("", "-")} ${"abc".replace("b", "$&$&")} ${s.startsWith("é", 1)} ${s.charCodeAt(7)}`;
}
function cmp(): string {
  const a = "￿";
  const b = "😀";
  return `${a < b} ${"Z" < "a"} ${"é" > "z"}`;
}
function iter(): string {
  let n = 0;
  let out = "";
  
  return `${n} ${out}`;
}
function main() {
  console.log(comptime floats());
  console.log(floats());
  console.log(comptime ints());
  console.log(ints());
  console.log(comptime strs());
  console.log(strs());
  console.log(comptime cmp());
  console.log(cmp());
  console.log(comptime iter());
  console.log(iter());
}
// case: comptime_optional_chain
// expect: -1
// expect: -1
// expect: -1
// expect: -1
// expect: -1
// An optional chain on an empty Option is empty at comptime too, running nothing after it.
type In = { c: i64 };
type Out = { b: In };
class K {
  v: i64;
  constructor(v: i64) { this.v = v; }
  get twice(): i64 { return this.v * 2; }
  m(): i64 { return 42; }
  n(): i64 { return this.v; }
}
function chain(): string {
  const o: Out | null = null;
  const k: K | null = null;
  return `${o?.b.c ?? -1}`;
}
function call(): string {
  const k: K | null = null;
  return `${k?.m() ?? -1}`;
}
function call2(): string {
  const k: K | null = null;
  return `${k?.n() ?? -1}`;
}
function getter(): string {
  const k: K | null = null;
  return `${k?.twice ?? -1}`;
}
function main() {
  console.log(chain());

  console.log(call());
  console.log(comptime call());
  console.log(call2());

  console.log(getter());

}
// case: comptime_overflow
// error: this comptime code panicked: attempt to add with overflow
// A panic while compiling is a compile error at the comptime site.
function grow(): i64 { let x: i8 = 100; return (x + 100) as i64; }
function main() { console.log(comptime grow()); }
// case: comptime_param_accessor
// error: an accessor can't take a comptime parameter
// An accessor is given its value at run time.
class C { v: i64 = 0; set x(comptime n: i64) { this.v = n; } }
function main() { let c = new C(); c.x = 5; console.log(c.v); }
// case: comptime_param_async
// expect: 1 20 hi!
// An async function gets an instance per comptime value, which its future's frame holds.
async function g(comptime n: i64, x: i64): Promise<i64> { await sleep(0); return n * x; }
async function loud(comptime s: string): Promise<string> { return s + "!"; }
async function main(): Promise<void> { const a = await g(1, 1); const b = await g(2, 10); console.log(a, b, await loud("hi")); }
// case: comptime_param_async_arrow
// expect: 6 9
// An async arrow taking a comptime parameter is made per value at its direct calls.
async function main(): Promise<void> {
  const times = async (comptime n: i64, x: i64): Promise<i64> => n * x;
  console.log(await times(2, 3), await times(3, 3));
}
// case: comptime_param_generator
// expect: 0 1 2 | 0 1
// A generator's comptime parameter is a constant in each instance, across every next().
function* upTo(comptime n: i64, step: i64): Generator<i64> { for (let i = 0; i < n; i += step) yield i; }
function main() {
  let out = "";
  for (const v of upTo(3, 1)) out = out + `${v} `;
  out = out + "|";
  for (const v of upTo(2, 1)) out = out + ` ${v}`;
  console.log(out);
}
// case: comptime_param_check
// error: this comptime code threw an error it didn't catch: IoError: repeat needs at least one
// A comptime block in a function checks each value its comptime parameter is given.
function repeat(comptime n: i64, s: string): string {
  comptime {
    if (n < 1) throw new IoError("repeat needs at least one");
  }
  return s;
}
function main() { console.log(repeat(0, "x")); }
// case: comptime_param_closure
// expect: 1 20 hi!
// A closure taking a comptime parameter is made per value at its direct calls, and still
// reads what it captures.
function main() {
  const base = 10;
  const f = (comptime n: i64) => n === 1 ? n : n * base;
  const shout = (comptime s: string): string => s + "!";
  console.log(f(1), f(2), shout("hi"));
}
// case: comptime_param_closure_comptime_read
// expect: 300 400
// Comptime code in a closure reads the closure's own comptime parameter.
function main() {
  const table = (comptime k: i64): i64 => comptime k * 100;
  console.log(table(3), table(4));
}
// case: comptime_param_closure_value
// error: functions with comptime parameters used as values are not supported yet
// A closure with a comptime parameter has an instance per value, so no one function to pass.
function apply(f: (n: i64) => i64): i64 { return f(1); }
function main() { console.log(apply((comptime n: i64) => n)); }
// case: comptime_param_nested_function
// expect: ab ababab
// A nested function taking a comptime parameter is made per value, as a top-level one is.
function main() {
  const s = "ab";
  function repeat(comptime n: i64): string {
    let out = "";
    for (let i = 0; i < n; i++) out = out + s;
    return out;
  }
  console.log(repeat(1), repeat(3));
}
// case: comptime_param_closure_arg
// expect: 21 31
// A closure passes its function's comptime parameter on as a comptime argument.
function inner(comptime n: i64): i64 { return n * 10; }
function outer(comptime n: i64): i64 { const f = (x: i64) => inner(n) + x; return f(1); }
function main() { console.log(outer(2), outer(3)); }
// case: comptime_param_closure_read
// expect: 21 31
// Comptime code in a closure reads its function's comptime parameter.
function outer(comptime n: i64): i64 {
  const f = (x: i64) => (comptime n) * 10 + x;
  return f(1);
}
function main() {
  console.log(outer(2), outer(3));
}
// case: comptime_param_default
// expect: 3 5 3
// A call leaving out a comptime parameter with a default passes the default while compiling.
function times(x: i64, comptime n: i64 = 3): i64 {
  return x * n;
}
function main() {
  console.log(times(1), times(1, 5), times(1, 3));
}
// case: comptime_param_default_kinds
// expect: hi! 2 -1 false
// A default may be a string, an array of strings, a negative integer or a boolean.
function shout(s: string, comptime end: string = "!"): string {
  return s + end;
}
function count(comptime names: string[] = ["a", "b"]): i64 {
  return names.length as i64;
}
function low(comptime n: i64 = -1): i64 {
  return n;
}
function flag(comptime on: boolean = false): boolean {
  return on;
}
function main() {
  console.log(shout("hi"), count(), low(), flag());
}
// case: comptime_param_default_method
// expect: 20 30
// A method's comptime parameter takes a default too.
class Scale {
  by(x: i64, comptime k: i64 = 10): i64 {
    return x * k;
  }
}
function main() {
  const s = new Scale();
  console.log(s.by(2), s.by(3));
}
// case: comptime_param_default_after
// expect: 7 9
// A defaulted comptime parameter may follow a comptime one without a default.
function add(comptime a: i64, comptime b: i64 = 5): i64 {
  return a + b;
}
function main() {
  console.log(add(2), add(4));
}
// case: comptime_param_default_comptime_block
// error: this comptime code threw an error it didn't catch: IoError: too many
// A comptime block checks the default as it checks a value passed.
function cap(comptime n: i64 = 100): i64 {
  comptime {
    if (n > 10) throw new IoError("too many");
  }
  return n;
}
function main() {
  console.log(cap());
}
// case: comptime_param_default_literal
// error: a comptime parameter's default is given in place of the argument at each call leaving it out, so it is a literal
// A default that isn't a literal could name something the caller can't see.
const N = 3;
function f(comptime n: i64 = N + 1): i64 {
  return n;
}
function main() {
  console.log(f());
}
// case: comptime_param_default_type
// error: is not assignable to parameter of type 'string'
// A default is checked against its parameter's type as a value passed is.
function f(comptime s: string = 3): string {
  return s;
}
function main() {
  console.log(f());
}
// case: comptime_param_default_order
// error: a parameter with a default has to come after the required ones
// A comptime default comes after the required parameters, as any default does.
function f(comptime n: i64 = 1, x: i64): i64 {
  return n + x;
}
function main() {
  console.log(f(1, 2));
}
// case: comptime_param_dyn
// error: its method 'scaled' takes a comptime parameter, so it has a version per value and no one method a Dyn could call
// A method with a comptime parameter can't be one a Dyn calls.
class Box { scaled(comptime k: i64): i64 { return k; } }
interface Scaler { scaled(k: i64): i64; }
function main() { const d: Dyn<Scaler> = new Box(); console.log(d.scaled(2)); }
// case: comptime_param_enum_call
// expect: LOUD
// A comptime call giving an enum member is a comptime argument.
enum Mode { Plain, Loud }
const L2 = Mode.Loud;
function pick(): Mode { return Mode.Loud; }
function shout(comptime mode: Mode): string { return mode === Mode.Loud ? "LOUD" : "plain"; }
function outer(comptime m: Mode): string { return shout(m); }
function main() { console.log(shout(comptime pick())); }
// case: comptime_param_enum_const
// expect: LOUD
// An enum held by a top-level const is a comptime argument.
enum Mode { Plain, Loud }
const L: Mode = Mode.Loud;
function shout(comptime mode: Mode): string { return mode === Mode.Loud ? "LOUD" : "plain"; }
function main() { console.log(shout(L)); }
// case: comptime_param_enum_forward
// expect: LOUD LOUD LOUD
// An enum member passed on from a comptime parameter is the same argument.
enum Mode { Plain, Loud }
function shout(comptime mode: Mode): string { return mode === Mode.Loud ? "LOUD" : "plain"; }
function outer(comptime m: Mode): string { return shout(m); }
function main() { console.log(shout(Mode.Loud), outer(Mode.Loud), shout(comptime Mode.Loud)); }
// case: comptime_param_export
// error: an exported function can't take a comptime parameter, since its caller gives it run-time values
// An exported function is called from C, with run-time values.
export function lib(comptime n: i64): i64 { return n; }
function main() { console.log(lib(1)); }
// case: comptime_param_foreign
// error: a C function can't take a comptime parameter
// C takes every argument at run time.
declare function abs(comptime n: i32): i32;
function main() { console.log(unsafe { abs(-5) }); }
// case: comptime_param_from
// error: 'ApiError.from' wraps errors as they are raised at run time, so it can't take a comptime parameter
// A From wrapper is given each error as it is raised, at run time.
class DbError { constructor(public code: i64) {} }
class ApiError implements From<i64> {
  constructor(public status: i64) {}
  static from(comptime e: i64): ApiError { return new ApiError(500 + e); }
}
function h(): i64 throws ApiError { throw 3; }
function main() { try { console.log(h()); } catch (e) { console.log(e.status); } }
// case: comptime_param_generic_param
// expect: 13 13
// A generic class's comptime method called through a type-parameter value gets its value.
class G<T> { x: T; constructor(x: T) { this.x = x; } rep(comptime n: i64, y: i64): i64 { return n * y; } }
function use<T>(g: G<T>): i64 { return g.rep(2, 5) + g.rep(3, 1); }
function main() { const g = new G<string>("a"); const h = new G<i64>(1); console.log(use(g), use(h)); }
// case: comptime_param_generic_this
// expect: 10 15
// A generic class's comptime method called through 'this' gets its value.
class G<T> { x: T; constructor(x: T) { this.x = x; } rep(comptime n: i64, y: i64): i64 { return n * y; } twice(): i64 { return this.rep(2, 5); } }
function main() { const g = new G<string>("a"); console.log(g.twice(), g.rep(3, 5)); }
// case: comptime_param_in_progress
// error: this comptime code calls 'h', which is still being checked, so it can't run yet
// A comptime argument can't run a function the checker is still in the middle of.
function rep(comptime n: i64): i64 { return n; }
function h(n: i64): i64 { if (n === 0) return rep(comptime h(1)); const y = n * 10; return y; }
function main() { console.log(h(0)); }
// case: comptime_param_mutual
// expect: 3
// Mutual recursion passing a comptime value on reuses the instances.
function a(comptime n: i64, x: i64): i64 { return x <= 0 ? n : b(n, x - 1); }
function b(comptime n: i64, x: i64): i64 { return a(n, x - 1); }
function main() { console.log(a(3, 4)); }
// case: comptime_param_optional
// expect: 2 2
// A function with a comptime parameter may leave out a trailing optional parameter.
function app(comptime n: i64, s?: string): i64 { return n; }
function main() { console.log(app(2), app(2, "x")); }
// case: comptime_param_recursion
// error: instantiating 'down' never ends: each instance needs another with a different comptime value
// Recursing with a new comptime value each time stops at the instantiation limit.
function down(comptime n: i64): i64 { return n === 0 ? 0 : down(n - 1); }
function main() { console.log(down(3)); }
// case: comptime_param_runtime
// error: 'k' is only known when the program runs, so comptime code can't read it
// A comptime parameter's argument must be known while compiling.
function rep(comptime n: i64): i64 { return n; }
function main() { const k = 3; console.log(rep(k)); }
// case: comptime_param_same_value
// expect: 3
// Recursing with the same comptime value reuses the instance.
function f(comptime n: i64, x: i64): i64 { return x === 0 ? n : f(n, x - 1); }
function main() { console.log(f(3, 4)); }
// case: comptime_param_two_enums
// expect: B.X B.X
// Members of two enums sharing a value compare equal, at comptime as at run time, where literals
// compare by value.
enum A { X, Y }
enum B { X, Y }
function which(comptime v: A | B): string {
  if (v === B.X) return "B.X";
  if (v === A.X) return "A.X";
  return "other";
}
function main() { console.log(which(A.X), which(B.X)); }
// case: comptime_param_type
// error: a comptime parameter takes an integer, a boolean, a string, an enum member or a string array, not 'i64[]'
// A comptime parameter's values must compare, to make one instance per value.
function sum(comptime xs: i64[]): i64 { return 0; }
function main() { console.log(sum([1])); }
// case: comptime_param_union_const
// expect: hi a num
// A union held by a top-level const is a comptime argument.
const U: i64 | string = "hi";
function f(comptime x: i64 | string): string { return typeof x === "string" ? x : "num"; }
function main() { console.log(f(U), f("a"), f(3)); }
// case: comptime_params
// expect: ababab ababababab xx yyy
// expect: HI! hi
// expect: 210 315
// expect: zzz
// A comptime parameter is given while compiling: each value makes an instance in which the
// parameter is a constant, that comptime code reads too.
enum Mode { Plain, Loud }
const TIMES = 2;
function repeat(comptime n: i64, s: string): string {
  comptime {
    if (n < 1) throw new IoError("repeat needs at least one");
  }
  let out = "";
  for (let i = 0; i < n; i++) out = out + s;
  return out;
}
function shout(comptime mode: Mode, s: string): string {
  return mode === Mode.Loud ? s.toUpperCase() + "!" : s;
}
function scaled(comptime k: i64, x: i64): i64 {
  const table = comptime k * 100;
  return x * k + table;
}
function count(): i64 { return later() + 1; }
function later(): i64 { return 2; }
function main() {
  console.log(repeat(3, "ab"), repeat(5, "ab"), repeat(TIMES, "x"), repeat(comptime TIMES + 1, "y"));
  console.log(shout(Mode.Loud, "hi"), shout(Mode.Plain, "hi"));
  console.log(scaled(2, 5), scaled(3, 5));
  console.log(repeat(comptime count(), "z"));
}
// case: comptime_place_order
// expect: 15 21 30 40 2
// expect: 15 21 30 40 2
// A place is found once, before the value: comptime runs assignments in the program's order.
class Ctr {
  n: usize;
  constructor() { this.n = 0; }
  next(this: Mut<this>): usize { this.n += 1; return this.n - 1; }
}
function f(): string {
  let c = new Ctr();
  let a: usize[] = [10, 20, 30, 40];
  a[c.next()] += 5;
  a[c.next()]++;

  return `${a[0]} ${a[1]} ${a[2]} ${a[3]} ${c.n}`;
}
function main() {
  console.log(f());
  console.log(comptime f());
}
// case: comptime_place_value_order
// expect: 1 20 30 40 2
// expect: 1 20 30 40 2
// An index is read before the value assigned to it, at comptime as at run time.
class Ctr {
  n: usize;
  constructor() { this.n = 0; }
  next(this: Mut<this>): usize { this.n += 1; return this.n - 1; }
}
function f(): string {
  let c = new Ctr();
  let a: usize[] = [10, 20, 30, 40];
  a[c.next()] = c.next();
  return `${a[0]} ${a[1]} ${a[2]} ${a[3]} ${c.n}`;
}
function main() {
  console.log(f());
  console.log(comptime f());
}
// case: comptime_print
// note: hi
// note: n = 3 [ 1, 2 ] { a: "x" } true
// expect: table ready
// expect: 1 4
// Comptime code's console.log is a note the build prints at the call; nothing prints at run time.
// A top-level const that prints is made as the program starts instead, so its line is output.
function say(): i64 {
  console.log("hi");
  console.log("n =", 3, [1, 2], { a: "x" }, true);
  return 1;
}
function table(): i64 {
  console.log("table ready");
  return 4;
}
const SIZE = table();
function main() { console.log(comptime say(), SIZE); }
// case: comptime_runtime_local
// error: 'k' is only known when the program runs, so comptime code can't read it
// Comptime code can't read a run-time variable.
function main() { const k = 3; console.log(comptime k + 1); }
// case: comptime_steps
// error: this comptime code took more than 10,000,000 steps
// Comptime code that never ends stops at the step limit.
function spin(): i64 { let n = 0; while (true) { n = n + 1; if (n < 0) return n; } }
function main() { console.log(comptime spin()); }
// case: comptime_throw
// error: this comptime code threw an error it didn't catch: IoError: no such table
// An error thrown while compiling and not caught is a compile error at the comptime site.
function load(): i64 throws IoError {
  throw new IoError("no such table");
}
function main() {
  try {
    console.log(comptime load());
  } catch (e) {
    console.log(e.message);
  }
}
// case: comptime_try
// expect: caught bad 2
// Comptime code may throw and catch errors as values.
function parse(s: string): i64 throws IoError {
  if (s === "bad") throw new IoError("bad");
  return 2;
}
function both(): string {
  let out = "";
  try {
    const n = parse("bad");
    out = "no";
  } catch (e) {
    out = "caught " + e.message;
  }
  try {
    out = out + " " + String(parse("ok"));
  } catch (e) {
    out = "no";
  }
  return out;
}
function main() {
  console.log(comptime both());
}
// case: comptime_union_equality
// expect: five five y y true true
// expect: five five y y true true
// Numbers of different kinds in a union are equal by value, at comptime as at run time.
function small(): u8 { return 5; }
function big(): i64 { return 5; }
function sw(x: u8 | i64): string { switch (x) { case 5: return "five"; default: return "other"; } }
function eqLit(x: u8 | i64): string { return x === 5 ? "y" : "n"; }
function nul(x: u8 | i64 | null): string { const d: i64 = 5; return `${(x ?? d) === d}`; }
function all(): string { return `${sw(small())} ${sw(big())} ${eqLit(small())} ${eqLit(big())} ${nul(small())} ${nul(null)}`; }
function main() { console.log(all()); console.log(comptime all()); }
// case: comptime_union_fields
// expect: true true true true true true true
// expect: true true true true true true true
// A union field of an object keeps its member when the object is baked: an f32's 0.1 isn't an f64's.
function small(): f32 { return 0.1; }
function kind(x: f32 | f64): string { const near: f32 = 0.1; const wide: f64 = 0.1; return `${x === near && x !== wide}`; }
type Rec = { v: f32 | f64 };
type Outer = { r: Rec; vs: (f32 | f64)[] };
class Holder { v: f32 | f64; constructor() { this.v = small(); } }
enum Box { Of(f32 | f64) }
function a(): Rec { return { v: small() }; }
function b(): Rec { const r: Rec = { v: small() }; return r; }
function c(): Holder { return new Holder(); }
function d(): Outer { return { r: { v: small() }, vs: [small()] }; }
function e(): Box { return Box.Of(small()); }
function f(): Rec { let r: Rec = { v: 0.5 as f64 }; r.v = small(); return r; }
function eb(x: Box): string { return match (x) { case Box.Of(v) => kind(v) }; }
function main() {
  console.log(kind(a().v), kind(b().v), kind(c().v), kind(d().r.v), kind(d().vs[0]), eb(e()), kind(f().v));
  const A = comptime a(); const B = comptime b(); const C = comptime c(); const D = comptime d(); const E = comptime e(); const F = comptime f();
  console.log(kind(A.v), kind(B.v), kind(C.v), kind(D.r.v), kind(D.vs[0]), eb(E), kind(F.v));
}
// case: comptime_union_member
// expect: true true true false
// expect: true true true false
// A value entering a union keeps the member its type says, at comptime as at run time.
function mk(): u8 | i64 { const v: u8 = 5; return v; }
function mkf(): f32 | f64 { const v: f32 = 0.1; return v; }
function show(x: u8 | i64): string {
  const big: i64 = 5;
  const small: u8 = 5;
  return `${x === big} ${x === small}`;
}
function showf(x: f32 | f64): string {
  const a: f32 = 0.1;
  const b: f64 = 0.1;
  return `${x === a} ${x === b}`;
}
function main() {
  console.log(show(mk()), showf(mkf()));
  console.log(show(comptime mk()), showf(comptime mkf()));
}
// case: comptime_values
// expect: 75025 n5:-------01234 3.75 200 ABC 1024
// expect: 75025 n5:-------01234 3.75 200 ABC 1024
// `comptime` runs ordinary code while compiling and bakes its value; the same code at run time
// gives the same values.
function fib(n: i64): i64 {
  if (n < 2) return n;
  return fib(n - 1) + fib(n - 2);
}

function label(n: i64): string {
  let s = "";
  for (let i = 0; i < n; i++) s = s + String(i);
  return `n${n}:` + s.padStart(12, "-");
}

function main() {
  const f = comptime fib(25);
  const l = comptime label(5);
  const half = comptime 7.5 / 2;
  const big: u8 = comptime 200;
  console.log(f, l, half, big, comptime "abc".toUpperCase(), comptime 1 << 10);
  const small: u8 = 200;
  console.log(fib(25), label(5), 7.5 / 2, small, "abc".toUpperCase(), 1 << 10);
}
// case: comptime_assert_passing
// expect: 6
function factorial(n: i64): i64 {
  assert(n >= 0, "n is not negative");
  return n === 0 ? 1 : n * factorial(n - 1);
}
const six = comptime factorial(3);
function main() {
  console.log(six);
}
// case: comptime_assert_message
// error: comptime_assert_message.fsh:4:3: error[E1101]: n is positive, not -1
// error: while running this comptime code
function positive(n: i64): i64 {
  assert(n > 0, "n is positive, not " + String(n));
  return n;
}
const n = comptime positive(-1);
function main() {
  console.log(n);
}
// case: comptime_assert_without_message
// error: comptime_assert_without_message.fsh:4:5: error[E1101]: assertion failed: n > 0
function repeat(comptime n: i64, s: string): string {
  comptime {
    assert(n > 0)
  }
  return s;
}
function main() {
  console.log(repeat(0, "a"));
}
// case: comptime_assert_message_only_on_failure
// expect: 1
function boom(): string {
  const xs: i64[] = [];
  return String(xs[1]);
}
function one(): i64 {
  assert(true, boom());
  return 1;
}
const v = comptime one();
function main() {
  console.log(v);
}

// case: comptime_argument_tuple_element
// expect: 2
const K: [i64, string] = [1, "a"];
function up(comptime n: i64): i64 { return n + 1; }
function main() {
  console.log(up(K[0]));
}
// case: comptime_maps
// expect: 2 3 false true 10 -1 a=10 c=3 3 1 2 a c d 3 a:10 c:3
// expect: 3 true 1 2 b a c
// A Map, a Set and a dictionary built and read by code run while compiling.
function counts(): string {
  let m = new Map<string, i64>([["a", 1], ["b", 2]]);
  m.set("c", 3);
  m.set("a", 10);
  m.delete("b");
  let s = new Set<i64>([3, 1, 3]);
  s.add(2);
  let out = `${m.size} ${s.size} ${m.has("b")} ${s.has(1)} ${m.get("a") ?? -1} ${m.get("z") ?? -1}`;
  for (const [k, v] of m) out += ` ${k}=${v}`;
  for (const x of s) out += ` ${x}`;
  const ks = [...m.keys(), "d"];
  for (const k of ks) out += ` ${k}`;
  out += ` ${[...s].length}`;
  for (const [k, v] of m.entries()) out += ` ${k}:${v}`;
  return out;
}
function dict(): string {
  let d: Record<string, i64> = { b: 1, "2": 2, a: 3, "1": 4 };
  d["c"] = 5;
  let out = `${d["a"] ?? 0} ${"b" in d}`;
  for (const k of Object.keys(d)) out += ` ${k}`;
  return out;
}
const C = comptime counts();
const D = comptime dict();
function main() {
  console.log(C);
  console.log(D);
}
// case: comptime_map_consts
// expect: 9 5
// expect: 0 0
// expect: 1 1
// expect: 2 4
// expect: 3 9
// expect: 4 16
// expect: minus 1
// expect: 2 0
// expect: 1 two null
// expect: true false
// expect: 2,10,number,bigint i128
// expect: 3
// expect: 6 5
// expect: Map(2) {
// expect:   'add' => { arity: 2, name: 'plus' },
// expect:   'neg' => { arity: 1, name: 'minus' }
// expect: }
// Top-level const Maps, Sets and dictionaries, built at start-up from what comptime made.
enum Color { Red, Green, Blue }
type Op = { name: string; arity: i64 };
function squares(n: i64): Map<i64, i64> {
  let m = new Map<i64, i64>();
  for (let i = 0; i < n; i++) m.set(i, i * i);
  return m;
}
const SQUARES = squares(5);
const OPS = new Map<string, Op>([["add", { name: "plus", arity: 2 }], ["neg", { name: "minus", arity: 1 }]]);
const TAGS = new Map<string, string[]>([["a", ["x", "y"]], ["b", []]]);
const MAYBE = new Map<string, i64 | string | null>([["n", 1], ["s", "two"], ["z", null]]);
const COLORS = new Set<Color>([Color.Red, Color.Blue]);
const LOWERED: Record<string, string> = { number: "f64", "10": "ten", bigint: "i128", "2": "two" };
function main() {
  console.log(SQUARES.get(3) ?? -1, SQUARES.size);
  for (const [k, v] of SQUARES) console.log(k, v);
  const op = OPS.get("neg");
  if (op !== null) console.log(op.name, op.arity);
  console.log(TAGS.get("a")?.length ?? 0, TAGS.get("b")?.length ?? 9);
  console.log(MAYBE.get("n"), MAYBE.get("s"), MAYBE.get("z"));
  console.log(COLORS.has(Color.Blue), COLORS.has(Color.Green));
  console.log(Object.keys(LOWERED).join(","), LOWERED["bigint"] ?? "?");
  const local = comptime squares(3);
  console.log(local.size);
  let copy = SQUARES.clone();
  copy.set(9, 81);
  console.log(copy.size, SQUARES.size);
  console.log(OPS);
}
// case: comptime_map_float_keys
// expect: Map(3) { 0 => 'y', NaN => 'b', 1.5 => 'c' } 3 b y true
// expect: Set(2) { 0, 2.5 } true
// expect: [ 0, NaN, 1.5 ]
// Float keys made while compiling compare as at run time: every NaN is one key, and -0 is 0.
function table(): Map<number, string> {
  const nan: number = 0.0 / 0.0;
  let m = new Map<number, string>();
  m.set(-0.0, "z");
  m.set(nan, "a");
  m.set(-nan, "b");
  m.set(0, "y");
  m.set(1.5, "c");
  return m;
}
function members(): Set<f32> {
  return new Set<f32>([-0.0, 0, 2.5, 2.5]);
}
const T = comptime table();
const S = comptime members();
function main() {
  const nan: number = 0.0 / 0.0;
  console.log(T, T.size, T.get(nan), T.get(0), T.has(-0.0));
  console.log(S, S.has(0));
  console.log(comptime table().keys());
}
// case: comptime_map_const_is_constant
// error: 'set' changes its Map, so call it on a variable or a field
const M = new Map<string, i64>([["a", 1]]);
function main() {
  M.set("b", 2);
}
// case: comptime_pipe
// expect: 12 [ 2, 4, 6 ] 7 hi! 1
// Pipes run while compiling: in a top-level const, a comptime function's body and a comptime
// block, over a value and over a place.
function double(n: i64): i64 { return n * 2; }
function add(a: i64, b: i64): i64 { return a + b; }
function shout(s: string): string { return s + "!"; }
function scaled(xs: i64[]): i64[] {
  let out: i64[] = [];
  for (const x of xs) out.push(x |> double(%));
  return out;
}
const TWELVE = 3 |> add(%, %) |> double(%);
const SCALED = scaled([1, 2, 3]);
function seven(): i64 { return double(3) |> add(%, 1); }
const SEVEN = comptime seven();
const LOUD = "hi" |> shout(%);
function fewer(): usize { return [1, 2] |> %.length - 1; }
function main() {
  comptime {
    const n = 4;
    if ((n |> add(%, %)) !== 8) throw new IoError("pipe");
  }
  const one = comptime fewer();
  console.log(TWELVE, SCALED, SEVEN, LOUD, one);
}
// case: comptime_fixed_array
// expect: 14 9 4 0 4 7 7 11
// FixedArray in comptime: made by a literal and by filled, written, indexed, looped over, copied
// by value and returned to the program as a lookup table.
function squares(): FixedArray<i64, 4> {
  let t: FixedArray<i64, 4> = [0, 1, 2, 3];
  t[2] = 4;
  t[3] = 9;
  return t;
}
function total(t: FixedArray<i64, 4>): i64 {
  let s = 0;
  for (const x of t) s += x;
  return s;
}
function copied(): i64 {
  let a: FixedArray<i64, 2> = [1, 2];
  const b = a;
  a[0] = 10;
  return a[0] + b[0];
}
const SQUARES = squares();
const SEVENS: FixedArray<i64, 3> = FixedArray.filled<i64, 3>(7);
const COPIED = copied();
function main() {
  const sum = comptime total(squares());
  console.log(sum, SQUARES[3], SQUARES[2], SQUARES[0], SQUARES.length, SEVENS[0], SEVENS[2], COPIED);
}
// case: comptime_reflection
// expect: Point i64[] number { x: i64; y: i64 } Box<string>
// expect: x:i64 y:i64
// expect: id:i64 name:string age:i64
// expect: Red,Green,Blue
// expect: Circle,Rect,Dot
// expect: value:string
// Comptime code reads a type's name, its public fields and an enum's members as data.
import { fieldsOf, typeName, variantsOf, type FieldInfo } from "std:comptime";
type Coord = { y: i64; x: i64 };
class Point { x: i64 = 0; y: i64 = 0; }
class Named { id: i64 = 0; name: string = ""; #secret: i64 = 1; private hidden: i64 = 2; }
class Person extends Named { age: i64 = 0; }
class Box<T> { value: T; constructor(value: T) { this.value = value; } }
enum Color { Red, Green, Blue }
enum Shape { Circle(f64), Rect(f64, f64), Dot }
function listed(fields: Ref<FieldInfo[]>): string {
  let out = "";
  for (const f of fields) out += `${out === "" ? "" : " "}${f.name}:${f.type}`;
  return out;
}
function boxFields<T>(): string {
  return comptime listed(fieldsOf<Box<T>>());
}
const COORD_FIELDS = fieldsOf<Coord>();
function main() {
  console.log(comptime typeName<Point>(), comptime typeName<i64[]>(), comptime typeName<f64>(), comptime typeName<Coord>(), comptime typeName<Box<string>>());
  console.log(listed(COORD_FIELDS));
  console.log(comptime listed(fieldsOf<Person>()));
  console.log((comptime variantsOf<Color>()).join(","));
  console.log((comptime variantsOf<Shape>()).join(","));
  console.log(boxFields<string>());
}
// case: comptime_reflection_no_fields
// error: 'fieldsOf' takes an object or class type, and 'i64' has no fields
// fieldsOf refuses a type with no fields.
import { fieldsOf } from "std:comptime";
function main() { console.log((comptime fieldsOf<i64>()).length); }
// case: comptime_reflection_not_enum
// error: 'variantsOf' takes an enum, and 'string' isn't one
// variantsOf refuses a type that isn't an enum.
import { variantsOf } from "std:comptime";
function main() { console.log((comptime variantsOf<string>()).length); }
// case: comptime_reflection_run_time
// panic: typeName runs only while compiling
// Reflection is comptime data: calling it when the program runs panics.
import { typeName } from "std:comptime";
function main() { console.log(typeName<i64>()); }
// case: comptime_own_ident
// expect: Point x
// A program's own ident() leaves std's macro helpers, which std:comptime's declarationOf needs, in.
import { typeName } from "std:comptime";
class Point { x: i64 = 0; }
function ident(name: string): string { return name; }
function main() { console.log(comptime typeName<Point>(), ident("x")); }
// case: comptime_generators
// expect: 45 10 0,2,4 1,2,3,10,20 6
// Comptime code iterates generators: for...of over a call, spread, yield* and a return ending one.
function* range(from: i64, to: i64): Generator<i64> {
  for (let i = from; i < to; i++) yield i;
}
function* evens(limit: i64): Generator<i64> {
  let n = 0;
  while (true) {
    if (n > limit) return;
    yield n;
    n += 2;
  }
}
function* joined(): Generator<i64> {
  yield* range(1, 4);
  yield 10;
  yield 20;
}
function total(): i64 {
  let sum = 0;
  for (const x of range(0, 10)) sum += x;
  return sum;
}
function count(): i64 {
  let n = 0;
  for (const _x of range(0, 10)) n++;
  return n;
}
function listed(): string {
  let out = "";
  for (const x of evens(4)) out += out === "" ? `${x}` : `,${x}`;
  return out;
}
function all(): string {
  const xs = [...joined()];
  let out = "";
  for (const x of xs) out += out === "" ? `${x}` : `,${x}`;
  return out;
}
class Bag {
  items: i64[] = [1, 2, 3];
  *each(): Generator<i64> {
    for (const x of this.items) yield x;
  }
}
function bagged(): i64 {
  const b = new Bag();
  let s = 0;
  for (const x of b.each()) s += x;
  return s;
}
const TOTAL = total();
function main() {
  console.log(TOTAL, comptime count(), comptime listed(), comptime all(), comptime bagged());
}
// case: comptime_generator_kept
// error: 'Generator<i64>' can't be computed while compiling
// What comptime gives the program can't be a generator: comptime has already run it.
function* range(from: i64, to: i64): Generator<i64> {
  for (let i = from; i < to; i++) yield i;
}
function main() {
  for (const x of comptime range(0, 3)) console.log(x);
}
// case: comptime_regex_replace
// error: 'replace' with a regex isn't supported in comptime code yet
function main() {
  console.log(comptime "foo boo".replace(/o/g, "0"));
}
// case: comptime_regex_replace_const
// expect: f00 b00
// What comptime doesn't run yet is computed when the program runs.
const AT_BUILD = "foo boo".replace(/o/g, "0");
function main() {
  console.log(AT_BUILD);
}
// case: comptime_string_replace
// expect: f0o boo
const AT_BUILD = "foo boo".replace("o", "0");
function main() {
  console.log(AT_BUILD);
}
// case: comptime_folded_calls
// mode: release
// expect: 49 true héllo, héllo 2.5 -3
// expect: 7 -3
// A release build runs a pure call with literal arguments while compiling, with no `comptime`
// written, and gives what the call would have.
function square(n: i64): i64 { return n * n; }
function even(n: i64): boolean { return n % 2 === 0; }
function twice(s: string): string { return `${s}, ${s}`; }
function half(x: f64): f64 { return x / 2.0; }
function fib(n: i64): i64 { return n < 2 ? n : fib(n - 1) + fib(n - 2); }
function main() {
  const n = 3;
  console.log(square(7), even(10), twice("héllo"), half(5.0), -n);
  console.log(square(n) - 2, fib(4) - 6);
}
// case: comptime_folded_ir
// mode: llvm
// mode: release
// ir-not: call i64 @"fsh.square"(i64 7)
// ir: call i64 @"fsh.square"(i64 %
// The literal call is folded; the one with a variable argument stays a call.
function square(n: i64): i64 { return n * n; }
function main() {
  const args = process.argv.length as i64;
  console.log(square(7), square(args));
}
// case: comptime_folded_dev_untouched
// mode: llvm
// ir: call i64 @"fsh.square"(i64 7)
// A dev build folds nothing it wasn't asked to.
function square(n: i64): i64 { return n * n; }
function main() {
  console.log(square(7));
}
// case: comptime_folded_panic
// mode: release
// panic: attempt to divide by zero
// A call that would panic isn't folded: it still panics when it runs.
function ratio(a: i64, b: i64): i64 { return a / b; }
function main() {
  console.log(ratio(1, 0));
}
// case: comptime_folded_wraps
// mode: release
// expect: -9223372036854775808
// The interpreter refuses an overflow, so the call runs and wraps as a release build does.
function next(n: i64): i64 { return n + 1; }
function main() {
  console.log(next(9223372036854775807));
}
// case: comptime_folded_io
// mode: release
// expect: hi
// expect: 2
// A call that does what comptime code can't, such as printing, runs at run time.
function noisy(n: i64): i64 {
  console.log("hi");
  return n + 1;
}
function main() {
  console.log(noisy(1));
}
// case: comptime_folded_budget
// mode: release
// expect: 1000000
// A call that runs past the fold's step budget is left to run.
function count(n: i64): i64 {
  let s = 0;
  for (let i = 0; i < n; i++) s += 1;
  return s;
}
function main() {
  console.log(count(1000000));
}
// case: comptime_optional_reference_to_an_object
type O = { x: i64 };
class A {
  x: i64 = 1;
}
type U = string | i64 | O;
function read(v: Ref<O> | undefined): i64 {
  return v === undefined ? -1 : v.x;
}
function list(v: Ref<i64[]> | null): i64 {
  return v === null ? 0 : (v.length as i64);
}
function kind(v: Ref<U> | undefined): string {
  if (v === undefined) return "-";
  return typeof v === "string" ? v : typeof v === "number" ? `${v}` : `o${v.x}`;
}
function bump(v: Mut<A> | null): void {
  let w = v;
  if (w !== null) w.x += 1;
}
function all(): string {
  const o: O = { x: 5 };
  const u: U = { x: 4 };
  let a = new A();
  bump(a);
  bump(null);
  return `${read(o)} ${read(undefined)} ${list([1, 2])} ${list(null)} ${kind(u)} ${kind(undefined)} ${a.x}`;
}
function main(): void {
  const made = comptime all();
  console.log(made, made === all());
}
// expect: 5 -1 2 0 o4 - 2 true
// case: comptime_assigns_through_a_narrowed_reference_field
// expect: new 9 7 1 kept 8 true
type O = { name: string };
type Holder = { o: Mut<O> | null };
type Numbers = { n: Mut<i64> | null; xs: Mut<i64[]> | null };
function put(h: Mut<Holder>, name: string): void {
  if (h.o === null) return;
  h.o = { name };
}
function all(): string {
  let o: O = { name: "old" };
  let other: O = { name: "kept" };
  let n = 1;
  let m = 2;
  let xs = [1, 2];
  {
    let h: Holder = { o: o };
    put(h, "new");
    h.o = other;
    h.o = null;
    put(h, "lost");
  }
  {
    let h: Numbers = { n: n, xs: xs };
    if (h.n !== null) h.n = 9;
    if (h.xs !== null) h.xs = [7];
    h.n = m;
    if (h.n !== null) h.n = 8;
  }
  return `${o.name} ${n} ${xs[0]} ${xs.length} ${other.name} ${m}`;
}
function main(): void {
  const made = comptime all();
  console.log(made, made === all());
}
// case: comptime_object_is
function is(a: f64, b: f64): boolean {
  return Object.is(a, b)
}
function held(a: unknown, b: unknown): boolean {
  return Object.is(a, b)
}
function option(a: f64 | null, b: f64 | null): boolean {
  return Object.is(a, b)
}
function answers(): string {
  const nan: f64 = 0.0 / 0.0
  return `${is(nan, nan)} ${is(0.0, -0.0)} ${is(-0.0, -0.0)} ${is(1.0, 1.0)}\n${held(nan, nan)} ${held(0.0, -0.0)} ${option(nan, nan)} ${option(nan, null)}\n${nan === nan} ${0.0 === -0.0}`
}
const made = comptime answers()
function main() {
  console.log(answers())
  console.log(answers() === made)
}
// expect: true false true true
// expect: true false true false
// expect: false true
// expect: true
// case: comptime_operator_given_to_union
type Part = { a: i64 | null; b: boolean | string; c: bigint | null }
const a: i64 | null = -3
const b: i8 | null = -128
const c: i128 | null = -170141183460469231731687303715884105728
const d: i32 | string = 1 - 4
const e: u8 | null = ~3
const f: boolean | null = !true
const g: bigint | null = -3n
const h: f32 | null = 0.1 + 0.2
const list: (i64 | null)[] = [-1, null, 2 - 5, ~4]
const part: Part = { a: -3, b: !false, c: -4n }
const twice: i64 | null = -(-3)
const shifted: u64 | null = 1 << 63
function i8Of(x: i8 | null): string {
  return x === null ? "none" : `${x}`
}
function i16Of(x: i16 | null): string {
  return x === null ? "none" : `${x}`
}
function i32Of(x: i32 | null): string {
  return x === null ? "none" : `${x}`
}
function i64Of(x: i64 | null): string {
  return x === null ? "none" : `${x}`
}
function i128Of(x: i128 | null): string {
  return x === null ? "none" : `${x}`
}
function u8Of(x: u8 | null): string {
  return x === null ? "none" : `${x}`
}
function u16Of(x: u16 | null): string {
  return x === null ? "none" : `${x}`
}
function u32Of(x: u32 | null): string {
  return x === null ? "none" : `${x}`
}
function u64Of(x: u64 | null): string {
  return x === null ? "none" : `${x}`
}
function u128Of(x: u128 | null): string {
  return x === null ? "none" : `${x}`
}
function f32Of(x: f32, y: f32): f32 | null {
  return x + y
}
function negated(x: i64): i64 | null {
  return -x
}
function doubled(x: i64): i64 | null {
  let y: i64 | null = x * 2
  if (y !== null) {
    y++
    y += 2
  }
  return y
}
function main() {
  console.log(a, b, c, d, e, f, g, h, twice, shifted)
  console.log(list, part)
  console.log(i8Of(-3), i16Of(-3), i32Of(-3), i64Of(-3), i128Of(-3))
  console.log(i8Of(~3), i32Of(1 - 4), u8Of(~3), u16Of(~3), u32Of(4 - 1), u64Of(~3), u128Of(4 - 1))
  console.log(f32Of(0.1, 0.2), negated(3), doubled(4))
}
// expect: -3 -128 -170141183460469231731687303715884105728 -3 252 false -3n 0.3 3 9223372036854775808
// expect: [ -1, null, -3, -5 ] { a: -3, b: true, c: -4n }
// expect: -3 -3 -3 -3 -3
// expect: -4 -3 252 65532 3 18446744073709551612 3
// expect: 0.3 -3 11
// case: comptime_object_is_release
// mode: release
function is(a: f64, b: f64): boolean {
  return Object.is(a, b)
}
function held(a: unknown, b: unknown): boolean {
  return Object.is(a, b)
}
function option(a: f64 | null, b: f64 | null): boolean {
  return Object.is(a, b)
}
function answers(): string {
  const nan: f64 = 0.0 / 0.0
  return `${is(nan, nan)} ${is(0.0, -0.0)} ${is(-0.0, -0.0)} ${is(1.0, 1.0)}\n${held(nan, nan)} ${held(0.0, -0.0)} ${option(nan, nan)} ${option(nan, null)}\n${nan === nan} ${0.0 === -0.0}`
}
const made = comptime answers()
function main() {
  console.log(answers())
  console.log(answers() === made)
}
// expect: true false true true
// expect: true false true false
// expect: false true
// expect: true
// case: comptime_operator_given_to_union_release
// mode: release
type Part = { a: i64 | null; b: boolean | string; c: bigint | null }
const a: i64 | null = -3
const b: i8 | null = -128
const c: i128 | null = -170141183460469231731687303715884105728
const d: i32 | string = 1 - 4
const e: u8 | null = ~3
const f: boolean | null = !true
const g: bigint | null = -3n
const h: f32 | null = 0.1 + 0.2
const list: (i64 | null)[] = [-1, null, 2 - 5, ~4]
const part: Part = { a: -3, b: !false, c: -4n }
const twice: i64 | null = -(-3)
const shifted: u64 | null = 1 << 63
function i8Of(x: i8 | null): string {
  return x === null ? "none" : `${x}`
}
function i16Of(x: i16 | null): string {
  return x === null ? "none" : `${x}`
}
function i32Of(x: i32 | null): string {
  return x === null ? "none" : `${x}`
}
function i64Of(x: i64 | null): string {
  return x === null ? "none" : `${x}`
}
function i128Of(x: i128 | null): string {
  return x === null ? "none" : `${x}`
}
function u8Of(x: u8 | null): string {
  return x === null ? "none" : `${x}`
}
function u16Of(x: u16 | null): string {
  return x === null ? "none" : `${x}`
}
function u32Of(x: u32 | null): string {
  return x === null ? "none" : `${x}`
}
function u64Of(x: u64 | null): string {
  return x === null ? "none" : `${x}`
}
function u128Of(x: u128 | null): string {
  return x === null ? "none" : `${x}`
}
function f32Of(x: f32, y: f32): f32 | null {
  return x + y
}
function negated(x: i64): i64 | null {
  return -x
}
function doubled(x: i64): i64 | null {
  let y: i64 | null = x * 2
  if (y !== null) {
    y++
    y += 2
  }
  return y
}
function main() {
  console.log(a, b, c, d, e, f, g, h, twice, shifted)
  console.log(list, part)
  console.log(i8Of(-3), i16Of(-3), i32Of(-3), i64Of(-3), i128Of(-3))
  console.log(i8Of(~3), i32Of(1 - 4), u8Of(~3), u16Of(~3), u32Of(4 - 1), u64Of(~3), u128Of(4 - 1))
  console.log(f32Of(0.1, 0.2), negated(3), doubled(4))
}
// expect: -3 -128 -170141183460469231731687303715884105728 -3 252 false -3n 0.3 3 9223372036854775808
// expect: [ -1, null, -3, -5 ] { a: -3, b: true, c: -4n }
// expect: -3 -3 -3 -3 -3
// expect: -4 -3 252 65532 3 18446744073709551612 3
// expect: 0.3 -3 11
// case: comptime_operator_given_to_union_overflows
const x: i8 | null = 100 + 100
function main() {
  console.log(x)
}
// error: this comptime code panicked: attempt to add with overflow
// case: comptime_operator_given_to_union_overflows_release
// mode: release
const x: i8 | null = 100 + 100
function main() {
  console.log(x)
}
// error: this comptime code panicked: attempt to add with overflow
// case: comptime_object_is_across_kinds
function same(a: i64 | f64, b: i64 | f64): boolean {
  return Object.is(a, b)
}
function held(a: unknown, b: unknown): boolean {
  return Object.is(a, b)
}
function answers(): string {
  const zero: i64 = 0
  const minus: f64 = -0.0
  const nan: f64 = 0.0 / 0.0
  const most: u128 = 340282366920938463463374607431768211455
  const less: i64 = -1
  return `${same(zero, minus)} ${same(minus, zero)} ${same(zero, 0.0)} ${same(nan, nan)} ${held(zero, minus)} ${held(2, 2.0)} ${held(most, less)}`
}
const made = comptime answers()
function main() {
  console.log(answers(), answers() === made)
}
// expect: false false true true false true false true
// case: comptime_object_is_across_kinds_release
// mode: release
function same(a: i64 | f64, b: i64 | f64): boolean {
  return Object.is(a, b)
}
function held(a: unknown, b: unknown): boolean {
  return Object.is(a, b)
}
function answers(): string {
  const zero: i64 = 0
  const minus: f64 = -0.0
  const nan: f64 = 0.0 / 0.0
  const most: u128 = 340282366920938463463374607431768211455
  const less: i64 = -1
  return `${same(zero, minus)} ${same(minus, zero)} ${same(zero, 0.0)} ${same(nan, nan)} ${held(zero, minus)} ${held(2, 2.0)} ${held(most, less)}`
}
const made = comptime answers()
function main() {
  console.log(answers(), answers() === made)
}
// expect: false false true true false true false true
// case: comptime_loop_over_nulls
function isNull(v: Ref<string | null>): v is null {
  return v === null
}
function answers(): string {
  const o: { v: string | null } = { v: null }
  const m = new Map<string, string | null>([["k", null]])
  let l: (string | null)[] = [o.v.clone(), "on", m.get("k") ?? null, m.get("none") ?? null]
  const last = l.pop()
  l.push(last)
  let nulls = 0
  for (const x of l) if (isNull(x)) nulls++
  let seen = ""
  for (const { v } of [{ v: o.v.clone() }, { v: "b" }]) seen += v ?? "-"
  const [first, second] = l
  return `${nulls} ${seen} ${first === null} ${second === null}`
}
const made = comptime answers()
function main() {
  console.log(answers(), answers() === made)
}
// expect: 3 -b true false true
// case: comptime_loop_over_nulls_release
// mode: release
function isNull(v: Ref<string | null>): v is null {
  return v === null
}
function answers(): string {
  const o: { v: string | null } = { v: null }
  const m = new Map<string, string | null>([["k", null]])
  let l: (string | null)[] = [o.v.clone(), "on", m.get("k") ?? null, m.get("none") ?? null]
  const last = l.pop()
  l.push(last)
  let nulls = 0
  for (const x of l) if (isNull(x)) nulls++
  let seen = ""
  for (const { v } of [{ v: o.v.clone() }, { v: "b" }]) seen += v ?? "-"
  const [first, second] = l
  return `${nulls} ${seen} ${first === null} ${second === null}`
}
const made = comptime answers()
function main() {
  console.log(answers(), answers() === made)
}
// expect: 3 -b true false true
// case: comptime_optional_index_of_null
type Row = { cells: (i64 | null)[] | null }
function first(r: Ref<Row>): i64 {
  return r.cells?.[0] ?? -1
}
const none = comptime first({ cells: null })
const some = comptime first({ cells: [7, null] })
function main() {
  console.log(none, some, first({ cells: null }), first({ cells: [null] }))
}
// expect: -1 7 -1 -1
// case: comptime_optional_index_of_null_release
// mode: release
type Row = { cells: (i64 | null)[] | null }
function first(r: Ref<Row>): i64 {
  return r.cells?.[0] ?? -1
}
const none = comptime first({ cells: null })
const some = comptime first({ cells: [7, null] })
function main() {
  console.log(none, some, first({ cells: null }), first({ cells: [null] }))
}
// expect: -1 7 -1 -1
// case: comptime_number_tests_on_union
function kinds(v: i64 | number | string): string {
  if (typeof v !== "number") return "text"
  return `${Number.isInteger(v)} ${Number.isSafeInteger(v)} ${Number.isFinite(v)} ${Number.isNaN(v)}`
}
function answers(): string {
  const most: i64 = 9223372036854775807
  const three: i64 = 3
  return `${kinds(three)}, ${kinds(most)}, ${kinds(2.5)}, ${kinds(0.0 / 0.0)}, ${kinds("a")}`
}
const made = comptime answers()
function main() {
  console.log(answers(), answers() === made)
}
// expect: true true true false, true false true false, false false true false, false false false true, text true
// case: comptime_number_tests_on_union_release
// mode: release
function kinds(v: i64 | number | string): string {
  if (typeof v !== "number") return "text"
  return `${Number.isInteger(v)} ${Number.isSafeInteger(v)} ${Number.isFinite(v)} ${Number.isNaN(v)}`
}
function answers(): string {
  const most: i64 = 9223372036854775807
  const three: i64 = 3
  return `${kinds(three)}, ${kinds(most)}, ${kinds(2.5)}, ${kinds(0.0 / 0.0)}, ${kinds("a")}`
}
const made = comptime answers()
function main() {
  console.log(answers(), answers() === made)
}
// expect: true true true false, true false true false, false false true false, false false false true, text true
// case: for_of_mut_while_compiling
class Counter { n: i64 = 1; add(this: Mut<this>, k: i64): void { this.n += k; } }
class Team { scores: i64[] = [1, 2]; raise(this: Mut<this>, k: i64): void { for (const s of mut this.scores) s += k; } }
type Shape = { kind: "sq"; side: i64 } | { kind: "name"; text: string };
function shown(xs: Ref<i64[]>): string { let s = ""; for (const x of xs) s += `${x},`; return s; }
function numbers(k: i64): string {
  let xs: i64[] = [1, 2, 3, 4];
  for (const x of mut xs) { if (x === 4) break; if (x === 2) continue; x += k; }
  return shown(xs);
}
function strings(k: i64): string { let xs = ["a", "b"]; for (const x of mut xs) x += `${k}`; return xs[0]! + xs[1]!; }
function instances(k: i64): string {
  let cs = [new Counter(), new Counter()];
  for (const c of mut cs) { c.add(k); c.n *= 2; }
  return `${cs[0]!.n} ${cs[1]!.n}`;
}
function unions(k: i64): string {
  let xs: Shape[] = [{ kind: "sq", side: 1 }, { kind: "name", text: "q" }];
  for (const x of mut xs) { if (x.kind === "sq") x.side += k; else x.text += "!"; }
  let s = "";
  for (const x of xs) s += x.kind === "sq" ? `${x.side}` : x.text;
  return s;
}
function fixed(k: i64): string { let xs: FixedArray<i64, 2>[] = [[1, 2], [3, 4]]; for (const x of mut xs) x[1] += k; return `${xs[0]![1]} ${xs[1]![1]}`; }
function field(k: i64): string { let t = new Team(); t.raise(k); return shown(t.scores); }
function nested(k: i64): string { let xs: i64[][] = [[1, 2], [3]]; for (const r of mut xs) { for (const x of mut r) x += k; r.push(0); } return shown(xs[0]!) + shown(xs[1]!); }
function put(xs: Mut<i64[]>, k: i64): void throws Error { for (const x of mut xs) { x += k; if (x > 4) throw new Error("big"); } }
function thrown(k: i64): string { let xs: i64[] = [1, 2, 3]; let said = ""; try { put(xs, k); } catch (e) { said = e.message; } return said + shown(xs); }
function all(k: i64): string { return `${numbers(k)}|${strings(k)}|${instances(k)}|${unions(k)}|${fixed(k)}|${field(k)}|${nested(k)}|${thrown(k)}`; }
const HELD = comptime all(3);
function main() { console.log(HELD); }
// expect: 4,2,6,4,|a3b3|8 8|4q!|5 7|4,5,|4,5,0,6,0,|big4,5,3,
// case: for_of_mut_folded
// mode: release
class Counter { n: i64 = 1; add(this: Mut<this>, k: i64): void { this.n += k; } }
class Team { scores: i64[] = [1, 2]; raise(this: Mut<this>, k: i64): void { for (const s of mut this.scores) s += k; } }
type Shape = { kind: "sq"; side: i64 } | { kind: "name"; text: string };
function shown(xs: Ref<i64[]>): string { let s = ""; for (const x of xs) s += `${x},`; return s; }
function numbers(k: i64): string {
  let xs: i64[] = [1, 2, 3, 4];
  for (const x of mut xs) { if (x === 4) break; if (x === 2) continue; x += k; }
  return shown(xs);
}
function strings(k: i64): string { let xs = ["a", "b"]; for (const x of mut xs) x += `${k}`; return xs[0]! + xs[1]!; }
function instances(k: i64): string {
  let cs = [new Counter(), new Counter()];
  for (const c of mut cs) { c.add(k); c.n *= 2; }
  return `${cs[0]!.n} ${cs[1]!.n}`;
}
function unions(k: i64): string {
  let xs: Shape[] = [{ kind: "sq", side: 1 }, { kind: "name", text: "q" }];
  for (const x of mut xs) { if (x.kind === "sq") x.side += k; else x.text += "!"; }
  let s = "";
  for (const x of xs) s += x.kind === "sq" ? `${x.side}` : x.text;
  return s;
}
function fixed(k: i64): string { let xs: FixedArray<i64, 2>[] = [[1, 2], [3, 4]]; for (const x of mut xs) x[1] += k; return `${xs[0]![1]} ${xs[1]![1]}`; }
function field(k: i64): string { let t = new Team(); t.raise(k); return shown(t.scores); }
function nested(k: i64): string { let xs: i64[][] = [[1, 2], [3]]; for (const r of mut xs) { for (const x of mut r) x += k; r.push(0); } return shown(xs[0]!) + shown(xs[1]!); }
function put(xs: Mut<i64[]>, k: i64): void throws Error { for (const x of mut xs) { x += k; if (x > 4) throw new Error("big"); } }
function thrown(k: i64): string { let xs: i64[] = [1, 2, 3]; let said = ""; try { put(xs, k); } catch (e) { said = e.message; } return said + shown(xs); }
function all(k: i64): string { return `${numbers(k)}|${strings(k)}|${instances(k)}|${unions(k)}|${fixed(k)}|${field(k)}|${nested(k)}|${thrown(k)}`; }
function main() { console.log(all(3)); }
// expect: 4,2,6,4,|a3b3|8 8|4q!|5 7|4,5,|4,5,0,6,0,|big4,5,3,
// case: generator_read_as_it_yields
class Counter { n: i64 = 1; }
function shown(xs: Ref<i64[]>): string { let s = ""; for (const x of xs) s += `${x},`; return s; }
function* raised(xs: Mut<i64[]>, k: i64): Generator<i64> { for (const x of mut xs) { x += k; yield x; } }
function* passed(xs: Mut<i64[]>, k: i64): Generator<i64> { yield* raised(xs, k); yield 7; }
function* lent(cs: Mut<Counter[]>): Generator<Mut<Counter>> { for (const c of mut cs) { yield c; c.n *= 2; } }
function* failing(k: i64): Generator<i64> throws Error { yield 1; yield 2; if (k > 2) throw new Error("x"); }
function* closing(c: Mut<Counter>, k: i64): Generator<i64> { try { yield 1; yield k; } finally { c.n += k; } }
function* endless(): Generator<i64> { let i: i64 = 0; while (true) { yield i; i++; } }
function stopped(k: i64): string { let xs: i64[] = [1, 2]; let s: i64 = 0; for (const x of passed(xs, k)) { s += x; break; } return `${s} ${shown(xs)}`; }
function whole(k: i64): string { let xs: i64[] = [1, 2]; const got = [0, ...raised(xs, k)]; return shown(got) + shown(xs); }
function between(k: i64): string { let cs = [new Counter(), new Counter()]; for (const c of lent(cs)) c.n += k; return `${cs[0]!.n} ${cs[1]!.n}`; }
function failed(k: i64): i64 { let s: i64 = 0; try { for (const x of failing(k)) s += x; } catch (e) { s += 100; } return s; }
function first(c: Mut<Counter>, k: i64): i64 { for (const x of closing(c, k)) return x + 10; return 0; }
function closed(k: i64): string { let c = new Counter(); const r = first(c, k); return `${r} ${c.n}`; }
function skipped(k: i64): i64 { let s: i64 = 0; outer: for (const x of endless()) { if (x > k) break; for (const y of endless()) { if (y > x) continue outer; s = s * 2 + y; } } return s; }
function all(k: i64): string { return `${stopped(k)}|${whole(k)}|${between(k)}|${failed(k)}|${closed(k)}|${skipped(k)}`; }
const HELD = comptime all(3);
function main() { console.log(HELD); }
// expect: 4 4,2,|0,4,5,4,5,|8 8|103|11 4|203
// case: generator_read_as_it_yields_folded
// mode: release
class Counter { n: i64 = 1; }
function shown(xs: Ref<i64[]>): string { let s = ""; for (const x of xs) s += `${x},`; return s; }
function* raised(xs: Mut<i64[]>, k: i64): Generator<i64> { for (const x of mut xs) { x += k; yield x; } }
function* passed(xs: Mut<i64[]>, k: i64): Generator<i64> { yield* raised(xs, k); yield 7; }
function* lent(cs: Mut<Counter[]>): Generator<Mut<Counter>> { for (const c of mut cs) { yield c; c.n *= 2; } }
function* failing(k: i64): Generator<i64> throws Error { yield 1; yield 2; if (k > 2) throw new Error("x"); }
function* closing(c: Mut<Counter>, k: i64): Generator<i64> { try { yield 1; yield k; } finally { c.n += k; } }
function* endless(): Generator<i64> { let i: i64 = 0; while (true) { yield i; i++; } }
function stopped(k: i64): string { let xs: i64[] = [1, 2]; let s: i64 = 0; for (const x of passed(xs, k)) { s += x; break; } return `${s} ${shown(xs)}`; }
function whole(k: i64): string { let xs: i64[] = [1, 2]; const got = [0, ...raised(xs, k)]; return shown(got) + shown(xs); }
function between(k: i64): string { let cs = [new Counter(), new Counter()]; for (const c of lent(cs)) c.n += k; return `${cs[0]!.n} ${cs[1]!.n}`; }
function failed(k: i64): i64 { let s: i64 = 0; try { for (const x of failing(k)) s += x; } catch (e) { s += 100; } return s; }
function first(c: Mut<Counter>, k: i64): i64 { for (const x of closing(c, k)) return x + 10; return 0; }
function closed(k: i64): string { let c = new Counter(); const r = first(c, k); return `${r} ${c.n}`; }
function skipped(k: i64): i64 { let s: i64 = 0; outer: for (const x of endless()) { if (x > k) break; for (const y of endless()) { if (y > x) continue outer; s = s * 2 + y; } } return s; }
function main() { console.log(`${stopped(3)}|${whole(3)}|${between(3)}|${failed(3)}|${closed(3)}|${skipped(3)}`); }
// expect: 4 4,2,|0,4,5,4,5,|8 8|103|11 4|203
// case: generator_kept_while_changing
function* raised(xs: Mut<i64[]>): Generator<i64> { for (const x of mut xs) { x += 1; yield x; } }
function first(): i64 { let xs: i64[] = [1, 2]; const all = raised(xs); for (const x of all) return x; return 0; }
const N = comptime first(); // error: keeping a generator that throws or changes what it was lent
function main() { console.log(N); }
// case: generator_ends_once_left
class Log { l: string[] = []; }
function said(xs: Ref<string[]>): string { let s = ""; for (const x of xs) s += `${x},`; return s; }
function shown(xs: Ref<i64[]>): string { let s = ""; for (const x of xs) s += `${x},`; return s; }
function* again(c: Mut<Log>): Generator<i64> { for (let i: i64 = 0; i < 3; i++) { try { yield i; } finally { c.l.push(`f${i}`); continue; } } }
function* outer(c: Mut<Log>): Generator<i64> { try { yield* again(c); } finally { c.l.push("o"); } }
function* failing(c: Mut<Log>): Generator<i64> throws Error { try { yield 1; } finally { c.l.push("t"); if (c.l.length > 0) throw new Error("fin"); } }
function* pure(k: i64): Generator<i64> { for (let i: i64 = 0; i < k; i++) { try { yield i; } finally { continue; } } }
function* raised(xs: Mut<i64[]>, k: i64): Generator<i64> { for (const x of mut xs) { x += k; yield x; } }
function broken(): string { let c = new Log(); let s = ""; for (const x of again(c)) { s += `${x}`; if (x === 1) break; } return s + said(c.l); }
function first(c: Mut<Log>): i64 { for (const x of outer(c)) return x + 10; return -1; }
function returned(): string { let c = new Log(); const r = first(c); return `${r}` + said(c.l); }
function fails(x: i64): void throws Error { if (x > 0) throw new Error("body"); }
function run(c: Mut<Log>): string { try { for (const x of failing(c)) fails(x); } catch (e) { return e.message; } return "none"; }
function thrown(): string { let c = new Log(); const r = run(c); return r + said(c.l); }
function labeled(k: i64): string { let s = ""; o: for (const x of pure(k)) { for (const y of pure(k)) { s += `${x}${y} `; if (y === x) continue o; if (x === 2) break o; } } return s; }
function gathered(k: i64): string { let xs: i64[] = [1, 2]; const got = Array.from(raised(xs, k)); return shown(got) + ";" + shown(xs); }
function chosen(k: i64): string { let xs: i64[] = [1, 2]; let ys: i64[] = [3]; let s = ""; for (const x of k > 2 ? raised(xs, k) : raised(ys, k)) { s += `${x}`; break; } return `${s};` + shown(xs) + shown(ys); }
function all(k: i64): string { return `${broken()}|${returned()}|${thrown()}|${labeled(k)}|${gathered(k)}|${chosen(k)}`; }
const HELD = comptime all(3);
function main() { console.log(HELD); console.log(all(parseInt("3") ?? 0)); }
// expect: 01f0,f1,|10f0,o,|bodyt,|00 10 11 20 |4,5,;4,5,|4;4,2,3,
// expect: 01f0,f1,|10f0,o,|bodyt,|00 10 11 20 |4,5,;4,5,|4;4,2,3,
// case: generator_ends_once_left_folded
// mode: release
class Log { l: string[] = []; }
function said(xs: Ref<string[]>): string { let s = ""; for (const x of xs) s += `${x},`; return s; }
function shown(xs: Ref<i64[]>): string { let s = ""; for (const x of xs) s += `${x},`; return s; }
function* again(c: Mut<Log>): Generator<i64> { for (let i: i64 = 0; i < 3; i++) { try { yield i; } finally { c.l.push(`f${i}`); continue; } } }
function* outer(c: Mut<Log>): Generator<i64> { try { yield* again(c); } finally { c.l.push("o"); } }
function* failing(c: Mut<Log>): Generator<i64> throws Error { try { yield 1; } finally { c.l.push("t"); if (c.l.length > 0) throw new Error("fin"); } }
function* pure(k: i64): Generator<i64> { for (let i: i64 = 0; i < k; i++) { try { yield i; } finally { continue; } } }
function* raised(xs: Mut<i64[]>, k: i64): Generator<i64> { for (const x of mut xs) { x += k; yield x; } }
function broken(): string { let c = new Log(); let s = ""; for (const x of again(c)) { s += `${x}`; if (x === 1) break; } return s + said(c.l); }
function first(c: Mut<Log>): i64 { for (const x of outer(c)) return x + 10; return -1; }
function returned(): string { let c = new Log(); const r = first(c); return `${r}` + said(c.l); }
function fails(x: i64): void throws Error { if (x > 0) throw new Error("body"); }
function run(c: Mut<Log>): string { try { for (const x of failing(c)) fails(x); } catch (e) { return e.message; } return "none"; }
function thrown(): string { let c = new Log(); const r = run(c); return r + said(c.l); }
function labeled(k: i64): string { let s = ""; o: for (const x of pure(k)) { for (const y of pure(k)) { s += `${x}${y} `; if (y === x) continue o; if (x === 2) break o; } } return s; }
function gathered(k: i64): string { let xs: i64[] = [1, 2]; const got = Array.from(raised(xs, k)); return shown(got) + ";" + shown(xs); }
function chosen(k: i64): string { let xs: i64[] = [1, 2]; let ys: i64[] = [3]; let s = ""; for (const x of k > 2 ? raised(xs, k) : raised(ys, k)) { s += `${x}`; break; } return `${s};` + shown(xs) + shown(ys); }
function all(k: i64): string { return `${broken()}|${returned()}|${thrown()}|${labeled(k)}|${gathered(k)}|${chosen(k)}`; }
function main() { console.log(all(3)); }
// expect: 01f0,f1,|10f0,o,|bodyt,|00 10 11 20 |4,5,;4,5,|4;4,2,3,
// case: generator_finally_throws_while_compiling
class Log { l: string[] = []; }
function said(xs: Ref<string[]>): string { let s = ""; for (const x of xs) s += `${x},`; return s; }
function* thrower(c: Mut<Log>): Generator<i64> throws Error { try { yield 1; yield 2; } finally { c.l.push("fin"); throw new Error("from finally"); } }
function* again(c: Mut<Log>): Generator<i64> { let i: i64 = 0; while (i < 3) { i += 1; try { yield i; } finally { c.l.push(`fin${i}`); if (i < 3) continue; } } }
function left(c: Mut<Log>, way: i64): i64 throws Error { for (const x of thrower(c)) { if (way === 0) break; if (way === 1) return x; throw new Error("body"); } return 0; }
function run(way: i64): string { let c = new Log(); let s = ""; try { s = `${left(c, way)}`; } catch (e) { s = e.message; } return `${s} ${said(c.l)}`; }
function once(k: i64): string { let c = new Log(); for (const x of again(c)) { if (x < k) break; } return said(c.l); }
function all(k: i64): string { return `${run(k - 3)}|${run(k - 2)}|${run(k - 1)}|${once(k)}`; }
const HELD = comptime all(3);
function main() { console.log(HELD); console.log(all(parseInt("3") ?? 0)); }
// expect: from finally fin,|from finally fin,|body fin,|fin1,
// expect: from finally fin,|from finally fin,|body fin,|fin1,
// case: generator_finally_throws_folded
// mode: release
class Log { l: string[] = []; }
function said(xs: Ref<string[]>): string { let s = ""; for (const x of xs) s += `${x},`; return s; }
function* thrower(c: Mut<Log>): Generator<i64> throws Error { try { yield 1; yield 2; } finally { c.l.push("fin"); throw new Error("from finally"); } }
function* again(c: Mut<Log>): Generator<i64> { let i: i64 = 0; while (i < 3) { i += 1; try { yield i; } finally { c.l.push(`fin${i}`); if (i < 3) continue; } } }
function left(c: Mut<Log>, way: i64): i64 throws Error { for (const x of thrower(c)) { if (way === 0) break; if (way === 1) return x; throw new Error("body"); } return 0; }
function run(way: i64): string { let c = new Log(); let s = ""; try { s = `${left(c, way)}`; } catch (e) { s = e.message; } return `${s} ${said(c.l)}`; }
function once(k: i64): string { let c = new Log(); for (const x of again(c)) { if (x < k) break; } return said(c.l); }
function all(k: i64): string { return `${run(k - 3)}|${run(k - 2)}|${run(k - 1)}|${once(k)}`; }
function main() { console.log(all(3)); }
// expect: from finally fin,|from finally fin,|body fin,|fin1,

// case: comptime_changes_what_a_mut_parameter_is_lent
// mode: release
// expect: 21 101 2 3 11 11101 21 21 21 1101 1120 1120 31 3101 31 7 21 21 1122 11 10
// expect: 21 101 2 3 11 11101 21 21 21 1101 1120 1120 31 3101 31 7 21 21 1122 11 10
// expect: 21 101 2 3 11 11101 21 21 21 1101 1120 1120 31 3101 31 7 21 21 1122 11 10
class Count {
  constructor(public v: i64) {}
  add(this: Mut<this>, k: i64): void {
    this.v += k;
  }
}
class Pair {
  one: Count = new Count(10);
  all: Count[] = [new Count(10), new Count(20)];
  both(this: Mut<this>, k: i64): void {
    bump(this.one!, k);
    put(this.all[1]!, k);
  }
}
class Taken {
  constructor(c: Mut<Count>, k: i64) {
    c.v += k;
  }
}

function bump(c: Mut<Count>, k: i64): void {
  c.v += k;
}
function put(c: Mut<Count>, k: i64): void {
  c = new Count(100 + k);
}
function push(xs: Mut<i64[]>, k: i64): void {
  xs.push(k);
}
function add(n: Mut<i64>, k: i64): void {
  n += k;
}
function second(p: Mut<Pair>): Mut<Count> {
  return p.all[1]!;
}
function itself(p: Mut<Pair>): Mut<Pair> {
  return p;
}
function onward(cs: Mut<Count[]>, k: i64): void {
  bump(cs[1]!, k);
}
function maybe(c: Mut<Count> | null, k: i64): void {
  if (c !== null) c.v += k;
}
function made(k: i64): Count {
  return new Count(k);
}

// Each change is made through a `Mut` parameter given a place written another way.
function change(n: i64, k: i64): i64 {
  let c = new Count(10);
  let d = new Count(20);
  let cs = [new Count(10), new Count(20)];
  let p = new Pair();
  let i: usize = 0;
  if (n === 0) {
    bump(cs[1]!, k);
    return cs[1].v;
  }
  if (n === 1) {
    put(cs[1]!, k);
    return cs[1].v;
  }
  if (n === 2) {
    let xs = [[1], [2]];
    push(xs[1]!, k);
    return xs[1].length as i64;
  }
  if (n === 3) {
    let ns: i64[] = [1, 2];
    add(ns[1]!, k);
    return ns[1];
  }
  if (n === 4) {
    bump(c!, k);
    return c.v;
  }
  if (n === 5) {
    p.both(k);
    return p.one.v * 1000 + p.all[1].v;
  }
  if (n === 6) {
    bump(second(p), k);
    return p.all[1].v;
  }
  if (n === 7) {
    onward(cs, k);
    return cs[1].v;
  }
  if (n === 8) {
    const m: Mut<Count> = cs[1]!;
    m.v += k;
    return cs[1].v;
  }
  if (n === 9) {
    bump(cs[i++]!, k);
    return cs[0].v * 100 + (i as i64);
  }
  if (n === 10) {
    bump(k > 0 ? c! : d!, k);
    return c.v * 100 + d.v;
  }
  if (n === 11) {
    bump((k > 0 ? c : d) as Count, k);
    return c.v * 100 + d.v;
  }
  if (n === 12) {
    bump((c = new Count(30)), k);
    return c.v;
  }
  if (n === 13) {
    bump((cs[i++] = new Count(30)), k);
    return cs[0].v * 100 + (i as i64);
  }
  if (n === 14) {
    (c = new Count(30)).add(k);
    return c.v;
  }
  if (n === 15) {
    let x: i64 = 1;
    add((x += 5), k);
    return x;
  }
  if (n === 16) {
    const _t = new Taken(cs[1]!, k);
    return cs[1].v;
  }
  if (n === 17) {
    maybe(cs[1]!, k);
    return cs[1].v;
  }
  if (n === 18) {
    second(p).add(k);
    itself(p).one.add(k);
    itself(p).all[1]!.v += k;
    return p.one.v * 100 + p.all[1].v;
  }
  if (n === 19) {
    (p = new Pair()).one.add(k);
    return p.one.v;
  }
  bump(made(k)!, k);
  return c.v;
}

function all(k: i64): string {
  let seen = "";
  for (let n = 0; n <= 20; n++) seen += `${change(n, k)} `;
  return seen.trim();
}

function main(): void {
  console.log(all(process.argv.length > 90 ? 2 : 1));
  console.log(all(1));
  console.log(comptime all(1));
}
// case: comptime_leaves_a_lent_cast_to_run_time
// mode: release
// expect: 31 11 11
// A cast lent to a `Mut` whose place isn't known while compiling is lent as the program runs.
class Count {
  constructor(public v: i64) {}
}
type Held = { one: Count };
function bump(c: Mut<Count>, k: i64): void {
  c.v += k;
}
function itself(h: Mut<Held>): Mut<Held> {
  return h;
}
function written(k: i64): i64 {
  let c = new Count(10);
  bump((c = new Count(30)) as Count, k);
  return c.v;
}
function reached(k: i64): i64 {
  let h: Held = { one: new Count(10) };
  bump(itself(h).one as Count, k);
  return h.one.v;
}
function checked(k: i64): i64 {
  let h: Held = { one: new Count(10) };
  bump(itself(h).one satisfies Count, k);
  return h.one.v;
}
function main(): void {
  console.log(`${written(1)} ${reached(1)} ${checked(1)}`);
}
// case: comptime_match_on_large_recursive_member
// A large member of a recursive union is matched the same while compiling as at run time.
// expect: d2 d2 d2 d2 d2 d2 d2
// expect: d2 d2 d2 d2 d2 d2 d2
// expect: aa aa aa aa aa aa aa
// expect: aa aa aa aa aa aa aa
type A = { v: string; k: "a"; next: U | null };
type D = {
  v: string;
  k: "d";
  d1: i64;
  d2: i64;
  d3: i64;
  d4: i64;
  d5: i64;
  d6: i64;
  next: U | null;
};
type U = A | D;
function made(i: i64): U {
  if (i === 1) return { v: "a", k: "a", next: null };
  return {
    v: "d",
    k: "d",
    d1: 2,
    d2: 0,
    d3: 0,
    d4: 0,
    d5: 0,
    d6: 0,
    next: made(1),
  };
}
function isD(t: Ref<U>): t is D {
  return t.k === "d";
}
function named(t: Ref<U>): string {
  return match (t) {
    case { k: "d", d1 } => `d${d1}`,
    case _ => `a${t.v}`,
  };
}
function whole(t: Ref<U | null>): string {
  return match (t) {
    case null => "none",
    case { k: "a", v } => `a${v}`,
    case { d1 } => `d${d1}`,
  };
}
function owned(t: U): string {
  return match (t) {
    case { k: "d", d1: 2, d3 } => `d${d3 + 2}`,
    case { v } => `a${v}`,
  };
}
function either(t: Ref<U>): string {
  if (t matches { k: "d", d1: 2 | 3 }) return "d2";
  return "aa";
}
function typed(t: Ref<U>): string {
  return match (t) {
    case d: D => `d${d.d1}`,
    case a: A => `a${a.v}`,
  };
}
function told(t: Ref<U>): string {
  return isD(t) ? `d${t.d1}` : `a${t.v}`;
}
function keyed(t: Ref<U>): string {
  return "d1" in t ? `d${t.d1}` : `a${t.v}`;
}
function all(i: i64): string {
  const u = made(i);
  const read = `${named(u)} ${whole(u)} ${either(u)} ${told(u)}`;
  return `${read} ${keyed(u)} ${typed(u)} ${owned(u)}`;
}
function now(): i64 {
  return (process.argv.length as i64) - (process.argv.length as i64);
}
function main(): void {
  console.log(comptime all(2));
  console.log(all(2 + now()));
  console.log(comptime all(1));
  console.log(all(1 + now()));
}
// case: comptime_dyn_accessors
// expect: 18 38 78
// expect: 18 9 18
// expect: 109 18 2
// expect: 18
interface Box {
  v: i64;
}
class Doubles implements Box {
  #n: i64 = 0;
  get v(): i64 {
    return this.#n;
  }
  set v(x: i64) {
    this.#n = x * 2;
  }
}
class Plain implements Box {
  v: i64 = 1;
  clone(): Plain {
    let p = new Plain();
    p.v = this.v + 100;
    return p;
  }
}
function set(k: i64): string {
  let b: Dyn<Box> = new Doubles();
  b.v = k;
  const first = b.v;
  b.v += 1;
  const second = b.v;
  b.v++;
  return `${first} ${second} ${b.v}`;
}
function held(k: i64): string {
  let bs: Dyn<Box>[] = [new Doubles(), new Plain()];
  for (let i = 0; i < 2; i++) bs[i].v = k;
  let h: { b: Dyn<Box> } = { b: new Doubles() };
  h.b.v = k;
  return `${bs[0].v} ${bs[1].v} ${h.b.v}`;
}
function copied(k: i64): string {
  let a: Dyn<Box> = new Plain();
  a.v = k;
  let d: Dyn<Box> = new Doubles();
  d.v = k;
  let e = d.clone();
  e.v = 1;
  return `${a.clone().v} ${d.v} ${e.v}`;
}
function maybe(k: i64): string {
  let b: Dyn<Box> | null = k > 0 ? new Doubles() : null;
  if (b === null) return "none";
  b.v = k;
  return `${b.v}`;
}
const A = comptime set(9);
const B = comptime held(9);
const C = comptime copied(9);
const D = comptime maybe(9);
function main() {
  console.log(A);
  console.log(B);
  console.log(C);
  console.log(D);
}

// case: folded_dyn_accessors
// mode: release
// expect: 18 38 78
// expect: 18 9 18
// expect: 109 18 2
// expect: 18
interface Box {
  v: i64;
}
class Doubles implements Box {
  #n: i64 = 0;
  get v(): i64 {
    return this.#n;
  }
  set v(x: i64) {
    this.#n = x * 2;
  }
}
class Plain implements Box {
  v: i64 = 1;
  clone(): Plain {
    let p = new Plain();
    p.v = this.v + 100;
    return p;
  }
}
function set(k: i64): string {
  let b: Dyn<Box> = new Doubles();
  b.v = k;
  const first = b.v;
  b.v += 1;
  const second = b.v;
  b.v++;
  return `${first} ${second} ${b.v}`;
}
function held(k: i64): string {
  let bs: Dyn<Box>[] = [new Doubles(), new Plain()];
  for (let i = 0; i < 2; i++) bs[i].v = k;
  let h: { b: Dyn<Box> } = { b: new Doubles() };
  h.b.v = k;
  return `${bs[0].v} ${bs[1].v} ${h.b.v}`;
}
function copied(k: i64): string {
  let a: Dyn<Box> = new Plain();
  a.v = k;
  let d: Dyn<Box> = new Doubles();
  d.v = k;
  let e = d.clone();
  e.v = 1;
  return `${a.clone().v} ${d.v} ${e.v}`;
}
function maybe(k: i64): string {
  let b: Dyn<Box> | null = k > 0 ? new Doubles() : null;
  if (b === null) return "none";
  b.v = k;
  return `${b.v}`;
}
function main() {
  console.log(set(9));
  console.log(held(9));
  console.log(copied(9));
  console.log(maybe(9));
}

// case: comptime_dyn_getter_alone
// error: cannot set 'v' through a Dyn
interface Box {
  v: i64;
}
class Fixed implements Box {
  get v(): i64 {
    return 3;
  }
}
function set(k: i64): i64 {
  let b: Dyn<Box> = new Fixed();
  b.v = k;
  return b.v;
}
const A = comptime set(9);
function main() {
  console.log(A);
}
