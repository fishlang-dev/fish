// case: generic_unions_attempt
class CompileError {
  constructor(public message: string) {}
}

/** @throws {CompileError} */
type Parse<T> = (c: Mut<Cursor>) => T;

type Node = { kind: "num"; n: i64 } | { kind: "list"; items: Node[] };

class Name {
  constructor(public text: string) {}
}

class Cursor {
  pos: usize = 0;

  attempt<T>(this: Mut<this>, parse: Parse<T>): T | undefined {
    const pos = this.pos;
    try {
      return parse(this);
    } catch (e) {
      this.pos = pos;
      return undefined;
    }
  }
}

function show(n: Ref<Node>): string {
  if (n.kind === "num") return `${n.n}`;
  return `[${n.items.map(show).join(",")}]`;
}

function num(c: Mut<Cursor>, ok: boolean): Node throws CompileError {
  c.pos += 1;
  if (!ok) throw new CompileError("no");
  return { kind: "num", n: c.pos as i64 };
}

function main(): void {
  let c = new Cursor();
  const n = c.attempt((c) => c.pos + 1);
  console.log(n === undefined ? 0 : n!);
  const a = c.attempt((c) => num(c, true));
  console.log(a === undefined ? "none" : show(a), c.pos);
  const b = c.attempt((c) => num(c, false));
  console.log(b === undefined ? "none" : show(b), c.pos);
  const l = c.attempt((c): Node[] => [num(c, true), { kind: "list", items: [num(c, true)] }]);
  console.log(l === undefined ? "none" : l.map(show).join(" "), c.pos);
  const lost = c.attempt((c): Node[] => [num(c, true), num(c, false)]);
  console.log(lost === undefined ? "none" : "some", c.pos);
  const t = c.attempt((c): boolean => {
    if (c.pos > 100) throw new CompileError("far");
    return true;
  });
  console.log(t ?? false);
  const name = c.attempt((c): Name => {
    c.pos = 7;
    return new Name("nm");
  });
  console.log(name?.text ?? "none", c.pos);
  const dropped = c.attempt((c): Name => {
    c.pos = 9;
    const x = new Name("lost");
    if (x.text === "lost") throw new CompileError("x");
    return x;
  });
  console.log(dropped?.text ?? "none", c.pos);
  const s = c.attempt((_c): string | undefined => undefined);
  console.log(s ?? "flat");
}
// expect: 1
// expect: 1 1
// expect: none 1
// expect: 2 [3] 3
// expect: none 3
// expect: true
// expect: nm 7
// expect: none 7
// expect: flat
// case: generic_unions_attempt_release
// mode: release
class CompileError {
  constructor(public message: string) {}
}

/** @throws {CompileError} */
type Parse<T> = (c: Mut<Cursor>) => T;

class Cursor {
  pos: usize = 0;

  attempt<T>(this: Mut<this>, parse: Parse<T>): T | undefined {
    const pos = this.pos;
    try {
      return parse(this);
    } catch (e) {
      this.pos = pos;
      return undefined;
    }
  }
}

function word(c: Mut<Cursor>, ok: boolean): string throws CompileError {
  c.pos += 2;
  if (!ok) throw new CompileError("no");
  return `w${c.pos}`;
}

function main(): void {
  let c = new Cursor();
  console.log(c.attempt((c) => word(c, true)) ?? "none", c.pos);
  console.log(c.attempt((c) => word(c, false)) ?? "none", c.pos);
  const words = c.attempt((c): string[] => [word(c, true), word(c, false)]);
  console.log(words === undefined ? 0 : words.length, c.pos);
  const opt = c.attempt((c): string | null => (c.pos > 0 ? null : "x"));
  console.log(opt ?? "flat");
}
// expect: w2 2
// expect: none 2
// expect: 0 2
// expect: flat
// case: generic_unions_forms
class Box {
  constructor(public n: i64) {}
}

class Slot<T> {
  value: T | null = null;

  put(this: Mut<this>, v: T): void {
    this.value = v;
  }

  take(this: Mut<this>): T | null {
    const v = this.value.clone();
    this.value = null;
    return v;
  }

  has(): boolean {
    return this.value !== null;
  }
}

function first<T>(xs: T[]): T | undefined {
  if (xs.length === 0) return undefined;
  return xs[0]!.clone();
}

function orElse<T>(x: T | null, d: T): T {
  if (x === null) return d;
  return x;
}

function or<T>(x: T | null, d: T): T {
  return x ?? d;
}

function wrap<T>(x: T): T | null {
  let r: T | null = null;
  r = x;
  return r;
}

function nOf<T extends { n: i64 }>(x: T | null): i64 {
  return x?.n ?? -1;
}

function lookup<T>(m: Ref<Map<string, T | null>>, k: string): string {
  return m.get(k) === null ? "missing" : "found";
}

function count<T>(xs: Ref<(T | null)[]>): i64 {
  let n = 0;
  for (const x of xs) if (x !== null) n++;
  return n;
}

function viaClosure<T>(x: T): T | null {
  const f = (y: T): T | null => y;
  return f(x);
}

function main(): void {
  console.log(first([1, 2]) ?? 0, first<string>([]) ?? "empty");
  console.log(orElse(null, "d"), orElse("x", "d"), or<string>(null, "d"));
  const b = wrap(new Box(4));
  console.log(b === null ? -1 : b.n, wrap(true) ?? false);
  const xs = wrap([new Box(1), new Box(2)]);
  console.log(xs === null ? 0 : xs.length);
  console.log(nOf(new Box(3)), nOf<Box>(null));
  let s = new Slot<string>();
  console.log(s.has());
  s.put("one");
  s.put("two");
  console.log(s.has(), s.take() ?? "none", s.take() ?? "none");
  let m = new Map<string, string | null>();
  m.set("a", "A");
  console.log(lookup(m, "a"), lookup(m, "b"));
  const items: (string | null)[] = ["a", null, "b"];
  console.log(count(items));
  console.log(viaClosure([1, 2])?.length ?? 0);
}
// expect: 1 empty
// expect: d x d
// expect: 4 true
// expect: 2
// expect: 3 -1
// expect: false
// expect: true two none
// expect: found missing
// expect: 2
// expect: 2
// case: generic_unions_option_argument
class Box {
  constructor(public n: i64) {}
}

class Slot<T> {
  value: T | null = null;

  put(this: Mut<this>, v: T): void {
    this.value = v;
  }

  has(): boolean {
    return this.value !== null;
  }
}

function orElse<T>(x: T | undefined, d: T): T {
  if (x === undefined) return d;
  return x;
}

function or<T>(x: T | null, d: T): T {
  return x ?? d;
}

function present<T>(x: T | null): boolean {
  return x !== null;
}

function keep<T>(x: T | null): (T | null)[] {
  return [x, null];
}

function main(): void {
  // With T an Option, `T | undefined` is that Option: its empty value is the union's.
  const a: string | null = null;
  console.log(orElse<string | null>(a, "d") ?? "nothing");
  console.log(orElse<string | null>("s", null) ?? "nothing");
  console.log(orElse<string | null>(undefined, null) ?? "nothing");
  console.log(present<string | null>(null), present<i64 | null>(3));
  console.log(or<string | null>(null, "d") ?? "N", or<string | null>(null, null) ?? "N", or<Box | null>(new Box(2), null)?.n ?? 0);
  const k = keep<string | null>("a");
  console.log(k.length, k[0] ?? "N", k[1] ?? "N");
  let o = new Slot<string | null>();
  o.put(null);
  console.log(o.has());
  o.put("x");
  console.log(o.has());
  let u = new Slot<i64 | string>();
  u.put("u");
  console.log(u.has());
}
// expect: d
// expect: s
// expect: nothing
// expect: false true
// expect: d N 2
// expect: 2 a N
// expect: false
// expect: true
// expect: true
// case: generic_unions_option_argument_release
// mode: release
function orElse<T>(x: T | undefined, d: T): T {
  if (x === undefined) return d;
  return x;
}

function main(): void {
  console.log(orElse<string | null>(null, "d") ?? "nothing", orElse<string | null>(undefined, null) ?? "nothing");
  console.log(orElse<i64[]>([1, 2, 3], []).length, orElse<i64[]>(null, [4]).length);
}
// expect: d nothing
// expect: 3 1
// case: generic_unions_concrete_members
class Box {
  constructor(public n: i64) {}
}

type Shape = { kind: "sq"; s: i64 } | { kind: "ci"; r: i64 };

function describe<T>(x: T | string, f: (t: Ref<T>) => string): string {
  if (typeof x === "string") return `text ${x}`;
  return f(x);
}

function orText<T>(x: T | string): T | null {
  if (typeof x === "string") return null;
  return x;
}

function pick<T>(x: T | i64 | null, d: T): T | i64 {
  if (x === null) return d;
  return x;
}

function lit<T>(x: T | "none"): string {
  if (x === "none") return "none";
  return "some";
}

function zero<T>(x: T | 0): string {
  return x === 0 ? "zero" : "T";
}

function holder<T>(v: T): (T | string)[] {
  let xs: (T | string)[] = [];
  xs.push("start");
  xs.push(v);
  return xs;
}

function main(): void {
  console.log(describe(new Box(3), (b) => `box ${b.n}`), describe<Box>("hi", (b) => `box ${b.n}`), describe(5, (n) => `int ${n}`));
  // With T one of the concrete members, the union is just that member.
  console.log(describe<string>("same", (s) => `never ${s}`));
  console.log(orText<string>("s") ?? "null", orText(new Box(2))?.n ?? 0);
  const sh: Shape = { kind: "ci", r: 2 };
  const k = orText(sh);
  console.log(k === null ? "null" : k.kind);
  const p = pick<string>(null, "d");
  console.log(typeof p === "string" ? p : "int", pick<i64>(7, 1));
  const r = pick<boolean>(8, true);
  console.log(typeof r === "boolean" ? "bool" : `${r}`);
  console.log(lit<i64>(3), lit<i64>("none"), lit<string>("none"), lit<string>("x"));
  console.log(zero<i64>(0), zero<i64>(5), zero<string>("a"), zero<string>(0));
  console.log(holder(new Box(1)).length, holder("s").length);
}
// expect: box 3 text hi int 5
// expect: text same
// expect: null 2
// expect: ci
// expect: d 7
// expect: 8
// expect: some none none some
// expect: zero T T zero
// expect: 2 2
// case: generic_unions_concrete_members_release
// mode: release
function lit<T>(x: T | "none"): string {
  if (x === "none") return "none";
  return "some";
}

function orText<T>(x: T | string): T | null {
  if (typeof x === "string") return null;
  return x;
}

function main(): void {
  console.log(lit<i64>(3), lit<i64>("none"), lit<string>("none"), lit<string>("x"));
  console.log(orText<i64>(4) ?? 0, orText<i64>("s") ?? 0, orText<string>("s") ?? "null");
}
// expect: some none none some
// expect: 4 0 null
// case: generic_unions_unwrapped
function bad<T>(x: T | null): T {
  return x;
}

function main(): void {
  console.log(bad<i64>(1));
}
// error: type 'null | T' is not assignable to return type 'T'
// case: generic_unions_narrowed_concrete
function bad<T>(x: T | string): T {
  if (typeof x === "string") return x;
  return x;
}

function main(): void {
  console.log(bad<i64>(1));
}
// error: type 'string' is not assignable to return type 'T'
// case: generic_unions_number_literal
function h<T>(x: T | 0): boolean {
  return x === 0;
}

function sw<T>(x: T | 0 | 1): string {
  switch (x) {
    case 0:
      return "zero";
    case 1:
      return "one";
    default:
      return "T";
  }
}

const folded = comptime h<i32>(0);

function main(): void {
  // A literal meeting `T | 0` with T a number type is that number, as with `i32 | 0`.
  console.log(h<f64>(0), h<u8>(0), h<i32>(0), h<i64>(0), h<i32>(7 as i32), h<string>("x"));
  console.log(sw<i64>(0), sw<i64>(1), sw<i64>(2), sw<i32>(0), sw<i32>(1 as i32), sw<i32>(5 as i32), sw<string>(0), sw<string>("x"));
  console.log(folded);
}
// expect: true true true true false false
// expect: zero one T zero one T zero T
// expect: true
// case: generic_unions_number_literal_release
// mode: release
function h<T>(x: T | 0): boolean {
  return x === 0;
}

function main(): void {
  console.log(h<f64>(0), h<u8>(0), h<i32>(0), h<i64>(0), h<u8>(3 as u8));
}
// expect: true true true true false
// case: generic_unions_awaited
async function get<T>(x: T, ok: boolean): Promise<T | null> {
  if (ok) return x;
  return null;
}

async function chain<T>(x: T | null, d: T): Promise<T> {
  const r = await get<T | null>(x, true);
  if (r === null) return d;
  return r;
}

async function main(): Promise<void> {
  const a = await chain<string>(null, `d${0}`);
  const b = await chain<string>(`s${1}`, "d");
  const c = await chain<string | null>(null, `e${0}`);
  const d = await chain<string | null>(null, null);
  console.log(a, b);
  console.log(c ?? "N", d ?? "N");
}
// expect: d0 s1
// expect: e0 N
// case: generic_unions_compare_placeholder
function same<T>(x: T | null, y: T): boolean {
  return x === y;
}

function zero<T>(x: T | 0, y: T): boolean {
  return x === y;
}

function main(): void {
  console.log(same<string>("a", "a"), same<string>("a", "b"), same<i64>(null, 1), same<string | null>(null, null), same<i64 | string>(2, "2"));
  console.log(zero<string>(0, "x"), zero<i64>(0, 0));
}
// expect: true false false true false
// expect: false true
// case: generic_unions_number_literal_union_argument
function h<T>(x: T | 0): boolean {
  return x === 0;
}

function concrete(x: f64 | null | 0): boolean {
  return x === 0;
}

function sw<T>(x: T | 0 | 1): string {
  switch (x) {
    case 0:
    case 1:
      return "small";
    default:
      return "T";
  }
}

function fall<T>(x: T | 0): string {
  let s = "";
  switch (x) {
    case 0:
      s += "z";
    default:
      s += "d";
  }
  return s;
}

const folded = comptime h<f64 | null>(0);

function main(): void {
  // With T a union, `T | 0` is the union it flattens into, read as written out by hand.
  console.log(h<f64 | null>(0), h<f64 | null>(0.0), h<i32 | null>(0), h<f64 | null>(null), concrete(0), concrete(0.0));
  console.log(h<i32 | string>(0), h<i32 | string>(0 as i32), h<i32 | string>("a"));
  console.log(h<5>(0), h<5>(5), h<0>(0), h<bigint>(0), h<bigint>(0n), h<boolean>(0), h<boolean>(true));
  console.log(sw<i32 | string>(1), sw<i32 | string>(1 as i32), sw<i32 | string>(2 as i32), sw<i32 | string>("q"), sw<f64 | null>(1), sw<f64 | null>(null));
  console.log(fall<i32 | string>(0), fall<i32 | string>("a"), fall<f64>(0));
  console.log(folded);
}
// expect: true true true false true true
// expect: true true false
// expect: true false true true false true false
// expect: small small T T small T
// expect: zd d zd
// expect: true
// case: generic_unions_number_literal_union_argument_release
// mode: release
function h<T>(x: T | 0): boolean {
  return x === 0;
}

function main(): void {
  console.log(h<f64 | null>(0), h<i32 | string>(0), h<i32 | string>("a"), h<u8 | null>(null));
}
// expect: true true false false
// case: generic_unions_promise_parameter
async function get<T>(x: T): Promise<T | null> {
  return x;
}

async function none<T>(): Promise<T | null> {
  return null;
}

async function take<T>(p: Promise<T | null>, d: T): Promise<T> {
  const r = await p;
  if (r === null) return d;
  return r;
}

class Box<T> {
  v: T;

  constructor(v: T) {
    this.v = v;
  }

  async refill(this: Mut<this>, p: Promise<T | null>, d: T): Promise<void> {
    const r = await p;
    if (r === null) {
      this.v = d;
      return;
    }
    this.v = r;
  }
}

async function main(): Promise<void> {
  const a = await take<string>(get<string>(`a${1}`), "d");
  const b = await take<string | null>(get<string | null>(`b${1}`), "d");
  const c = await take(get<string>(`c${1}`), "d");
  const n = await take(none<string>(), `n${1}`);
  console.log(a, b ?? "N", c, n);
  let box = new Box<string | null>(null);
  await box.refill(get<string | null>(`z${1}`), "d");
  console.log(box.v ?? "N");
  await box.refill(none<string | null>(), `e${2}`);
  console.log(box.v ?? "N");
  let plain = new Box<string>("s");
  await plain.refill(get<string>(`w${3}`), "d");
  console.log(plain.v);
}
// expect: a1 b1 c1 n1
// expect: z1
// expect: e2
// expect: w3
// case: generic_unions_written_f64_covers_number
// A written `f64` member covers an argument's `number`, so `T` is what is left.
function others<T>(x: T | f64): T[] {
  let out: T[] = [];
  if (typeof x !== "number") out.push(x);
  return out;
}
function main() {
  const v: string | number = "a";
  const got: string[] = others(v);
  console.log(got.length, got[0]);
}
// expect: 1 a
// case: generic_unions_every_member_covered
// An argument every written member covers still decides T, written f64 or number alike.
function pick<T>(x: T | f64): T | f64 { return x; }
function pickNumber<T>(x: T | number): T | number { return x; }
function absent<T>(x: T | f64 | null): string { return "ok"; }
function main() {
  console.log(pick(2.5), pickNumber(1.5), absent(2.5));
}
// expect: 2.5 1.5 ok
// case: method_of_a_union_of_classes_made_from_a_type_parameter
class A<T> {
  constructor(public v: T) {}
  get(): T {
    return this.v.clone();
  }
  isA(): this is A<T> {
    return true;
  }
}
class B<T> {
  constructor(public n: i64, public v: T) {}
  get(): T {
    return this.v.clone();
  }
  isA(): this is A<T> {
    return false;
  }
}
function get<T>(x: A<T> | B<T>): T {
  return x.get();
}
function which<T>(x: A<T> | B<T>): string {
  if (x.isA()) return "A";
  return "B";
}
function main(): void {
  console.log(get<i64>(new A<i64>(1)), get<i64>(new B<i64>(0, 2)));
  console.log(get<string>(new A<string>("a")), get<string>(new B<string>(0, "b")));
  console.log(which<i64>(new A<i64>(1)), which<string>(new B<string>(0, "b")));
}
// expect: 1 2
// expect: a b
// expect: A B
// case: value_boxed_into_an_optional_dyn_of_a_type_parameter
interface Get<T> {
  get(): T;
}
class C<T> {
  constructor(public v: T) {}
  get(): T {
    return this.v.clone();
  }
}
class Holder<T> {
  held: Dyn<Get<T>> | undefined;
  constructor(v: T) {
    this.held = new C<T>(v);
  }
}
function boxed<T>(v: T, d: T): T {
  const g: Dyn<Get<T>> | undefined = new C<T>(v);
  return g !== undefined ? g.get() : d;
}
function main(): void {
  console.log(boxed<i64>(1, 2), boxed<string>("a", "b"));
  console.log(new Holder<i64>(4).held?.get(), new Holder<string>("c").held?.get());
}
// expect: 1 a
// expect: 4 c
// case: narrowed_dead_right_side
// The right side of `&&` and `||` isn't compiled where the check on the left rules it out for
// this type argument.
function def<T>(v: T | null, d: T): T {
  if (typeof v === "string" && v === "") return d;
  return v ?? d;
}
function big<T>(v: T | null): boolean {
  return typeof v === "number" && v + 1 > 3;
}
function small<T>(v: T | null): boolean {
  return typeof v !== "number" || !(v + 1 > 3);
}
function long<T>(v: T | null): string {
  return typeof v === "string" && v.length > 2 ? "long" : "short";
}
function listed<T>(v: T | null): string {
  let n = 0;
  while (Array.isArray(v) && n < v.length) n++;
  return `${n}`;
}
function here(v: i64 | null): boolean {
  return typeof v === "string" && v === "";
}
class A {
  x: i64 = 1;
}
function main(): void {
  // expect: d
  console.log(def<string>("", "d"));
  // expect: 4
  console.log(def<string | i64>(4, "d"));
  // expect: d
  console.log(def<string | i64>("", "d"));
  // expect: 5
  console.log(def<i64>(null, 5));
  // expect: 1
  console.log(def<A>(null, new A()).x);
  // expect: true false false false
  console.log(big<i64>(3), big<i64>(2), big<string>("a"), big<i64[]>([1]));
  // expect: false true true true
  console.log(
    small<i64>(3),
    small<i64>(2),
    small<string>("a"),
    small<A>(new A()),
  );
  // expect: long short short short
  console.log(
    long<string>("abc"),
    long<string>("a"),
    long<i64>(4),
    long<A | boolean>(true),
  );
  // expect: 2 0 0
  console.log(listed<i64[]>([1, 2]), listed<i64>(3), listed<string>("ab"));
  // expect: false
  console.log(here(1));
}
// case: narrowed_beside_literals
// A type argument of string literals, or a string enum, reads as a string beside `string`.
enum E {
  X = "x",
  Y = "y",
}
function upper<T>(v: T | string | null): string {
  if (typeof v === "string") return v.toUpperCase();
  return "no";
}
function size<T>(v: T | string): usize {
  return typeof v === "string" ? v.length : 0;
}
function main(): void {
  // expect: A B NO no
  console.log(
    upper<"a" | "b">("a"),
    upper<"a" | "b">("b"),
    upper<"a" | "b">("no"),
    upper<i64>(1),
  );
  // expect: X Q no
  console.log(upper<E>(E.X), upper<E>("q"), upper<E>(null));
  // expect: 1 2 2
  console.log(size<"a" | "b">("a"), size<E>("qq"), size<string | i64>("zz"));
}
// case: narrowed_returned_as_parameter
// A value narrowed to one member of a type argument's union still is that type parameter's.
type Id = string & { readonly __b: "Id" };
class A {
  x: i64 = 1;
}
function kept<T>(v: T | null): T | null {
  if (typeof v === "string") return v;
  if (typeof v === "object") return v;
  return null;
}
function text<T>(v: T, d: T): T {
  return typeof v === "string" ? v : d;
}
function some<T>(v: T | null, d: T): T {
  return typeof v === "string" ? v : d;
}
function main(): void {
  // expect: a 5 b
  console.log(
    text<string | i64>("a", 4),
    text<string | i64>(3, 5),
    text<string>("b", "c"),
  );
  // expect: q r a 4
  console.log(
    some<Id>("q" as Id, "r" as Id),
    some<Id>(null, "r" as Id),
    some<string | i64>("a", 4),
    some<i64>(3, 4),
  );
  // expect: a null null
  console.log(
    kept<string | i64>("a"),
    kept<string | i64>(4),
    kept<string | i64>(null),
  );
  // expect: a null
  console.log(kept<string>("a"), kept<boolean>(true));
  const a = kept<A | string>(new A());
  // expect: 1
  if (a instanceof A) console.log(a.x);
}
// case: narrowed_literals_past_two_checks
// A member another takes in, as `string` does "a", is that one's, so a check ruling the other out
// leaves nothing of it.
enum E {
  X = "x",
  Y = "y",
}
class A {
  x: i64 = 1;
}
function kind<T>(v: T | string): string {
  if (typeof v === "string" || typeof v === "number") return "p";
  return "o";
}
function or<T>(v: T | string, d: T): T {
  if (typeof v === "string") return d;
  return v;
}
function shown<T>(v: T | string | A): string {
  if (typeof v === "string") return v;
  if (v instanceof A) return `${v.x}`;
  const w = v;
  return typeof w;
}
function main(): void {
  // expect: p p o p p
  console.log(
    kind<"a" | "b">("a"),
    kind<"a" | i64>(4),
    kind<"a" | boolean>(true),
    kind<E>(E.X),
    kind<string>("q"),
  );
  // expect: 4 a b 5 l
  console.log(
    or<"a" | i64>(4, "a"),
    or<"a" | i64>("zz", "a"),
    or<"a" | "b">("zz", "b"),
    or<string | i64>("k", 5),
    or<string>("k", "l"),
  );
  // expect: number b 1 y s boolean
  console.log(
    shown<"a" | i64>(4),
    shown<"a" | "b">("b"),
    shown<A>(new A()),
    shown<E>(E.Y),
    shown<A | string>("s"),
    shown<boolean>(true),
  );
}
// case: narrowed_by_typeof_switch
class A {
  x: i64 = 1;
}
function read<T>(v: T | string | null): string {
  switch (typeof v) {
    case "string":
      return v.toUpperCase();
    case "number":
      return "n";
    default:
      return "z";
  }
}
function plain<T>(v: i64 | string, _t: T): string {
  switch (typeof v) {
    case "string":
      return v.toUpperCase();
    default:
      return `${v + 1}`;
  }
}
function main(): void {
  // expect: A S N z
  console.log(
    read<"a" | "b">("a"),
    read<i64>("s"),
    read<string | i64>("n"),
    read<A>(new A()),
  );
  // expect: n n z
  console.log(read<i64>(3), read<"a" | i64>(4), read<string>(null));
  // expect: S 5
  console.log(plain<boolean>("s", true), plain<string>(4, "t"));
}
// case: narrowed_dead_closure
// A closure written where the check leaves nothing is never made.
function sized<T>(v: T | null): string {
  if (typeof v === "string") {
    const w = v;
    const f = () => w.length;
    return `${f()}`;
  }
  return "o";
}
function more<T>(v: T | null): boolean {
  if (typeof v !== "number") return false;
  const w = v;
  const f = () => w + 1 > 3;
  return f();
}
function main(): void {
  // expect: 2 o o
  console.log(sized<string>("ab"), sized<i64>(1), sized<i64[]>([1]));
  // expect: true false false
  console.log(more<i64>(3), more<string>("a"), more<string | i64>(2));
}
// case: narrowed_dead_closure_reads_variable
// A closure written where the check leaves nothing reads what was checked, and never runs.
function among<T>(v: T | null, xs: string[]): boolean {
  return typeof v === "string" && xs.some((n) => n === v);
}
function marked<T>(v: T | null, xs: string[]): string {
  if (typeof v === "string") {
    const g = (): string =>
      xs
        .map((n) => {
          const h = (): string => n + v;
          return h();
        })
        .join();
    return g();
  }
  return "o";
}
function above<T>(v: T | null, xs: i64[]): usize {
  return typeof v === "number" ? xs.filter((n) => n > v).length : 9;
}
function main(): void {
  // expect: true false false
  console.log(
    among<string>("a", ["a"]),
    among<i64>(3, ["a"]),
    among<i64[]>([3], ["a"]),
  );
  // expect: az,bz o
  console.log(marked<string>("z", ["a", "b"]), marked<i64>(3, ["a"]));
  // expect: 2 9
  console.log(above<i64>(1, [1, 2, 3]), above<string>("a", [1]));
}
// case: narrowed_literal_argument_compared
// A type argument that is one literal is compared with others as its definition compared it.
function empty<T>(v: T | null): string {
  if (typeof v === "string" && v === "") return "empty";
  return "o";
}
function full<T>(v: T | null): string {
  return typeof v !== "string" || v !== "" ? "full" : "empty";
}
function field<T>(o: { v: T | null }): string {
  return typeof o.v === "string" && o.v === "" ? "empty" : "o";
}
function chosen<T>(v: T | null): string {
  if (typeof v !== "string") return "o";
  switch (v) {
    case "":
      return "empty";
    case "b":
      return "B";
    default:
      return "d";
  }
}
class Held<T> {
  v: T | null;
  constructor(v: T | null) {
    this.v = v;
  }
  zero(): boolean {
    return typeof this.v === "number" && this.v === 0;
  }
}
function main(): void {
  // expect: o empty o
  console.log(empty<"b">("b"), empty<string>(""), empty<"b" | "c">("c"));
  // expect: full full empty
  console.log(full<"b">("b"), full<i64>(1), full<string>(""));
  // expect: o empty
  console.log(field<"b">({ v: "b" }), field<string>({ v: "" }));
  // expect: B d empty o
  console.log(chosen<"b">("b"), chosen<"c">("c"), chosen<"">(""), chosen(3));
  // expect: false true
  console.log(new Held<3>(3).zero(), new Held<i64>(0).zero());
}
// case: narrowed_unknown_argument
function kind<T>(v: T | null): string {
  if (typeof v === "string") return `s${v.length}`;
  if (typeof v === "number") return `n${v + 1}`;
  if (typeof v === "boolean" && !v) return "F";
  if (typeof v === "boolean") return v ? "T" : "o";
  return "o";
}
function lent<T>(v: Ref<T | null>): string {
  return typeof v === "number" ? "n" : "o";
}
function either<T>(v: T | null, d: T): T {
  if (v !== null) return v;
  return d;
}
function main(): void {
  // expect: s2 n4 T F o
  console.log(
    kind<unknown>("ab"),
    kind<unknown>(3),
    kind<unknown>(true),
    kind<boolean>(false),
    kind<unknown>(null),
  );
  const three: unknown = 3;
  // expect: n
  console.log(lent<unknown>(three));
  // expect: q 1
  console.log(either<unknown>("q", 1), either<unknown>(null, 1));
}
// case: narrowed_into_two_parameters
// A string that both type arguments take is one member of what is returned.
function pick<T, U>(v: T | null, w: U): T | U | null {
  if (typeof v === "string") return v;
  return w;
}
function main(): void {
  // expect: a k true
  console.log(
    pick<string | i64, string | boolean>("a", true),
    pick<string | i64, string | boolean>(4, "k"),
    pick<string | i64, string | boolean>(null, true),
  );
}
// case: narrowed_by_either_of_two_checks
// A value two checks may each narrow is read as what the type argument leaves of either, however
// many of its bound's members it rules out.
class A {
  x: i64 = 1;
  n: string = "a";
}
class B {
  y: string = "bee";
  n: string = "b";
}
class C {
  z: boolean = true;
  n: string = "c";
}
function show(v: string | i64): string {
  return typeof v === "string" ? v : `${v}`;
}
function ab(v: "a" | "b"): string {
  return v + "!";
}
function named<T extends A | B | C>(v: Ref<T>): string {
  if (v instanceof B || v instanceof C) return v.n;
  return `${v.x}`;
}
function shown<T extends string | i64 | boolean>(v: T): string {
  if (typeof v === "string" || typeof v === "number") return show(v);
  return v ? "yes" : "no";
}
function rest<T extends string | i64 | boolean>(v: T): string {
  if (!(typeof v !== "string" && typeof v !== "number")) return show(v);
  return v ? "yes" : "no";
}
function letter<T extends "a" | "b" | "c">(v: T): string {
  if (v === "a" || v === "b") return ab(v);
  return v;
}
function again<T extends string | i64 | boolean>(v: T): string {
  if (typeof v === "boolean" && typeof v === "boolean") return v ? "yes" : "no";
  return show(v);
}
function nested<T extends string | i64 | boolean>(v: T): string {
  if (typeof v === "string" || (typeof v === "number" && v > 3)) return show(v);
  return "small";
}
function cased<T extends string | i64 | boolean>(v: T): string {
  switch (typeof v) {
    case "string":
    case "number":
      return show(v);
    default:
      return v ? "yes" : "no";
  }
}
function past<T extends A | B | C>(v: Ref<T>): string {
  if ((v instanceof A && v instanceof B) || v instanceof B) return "B" + v.n;
  return v.n;
}
function main(): void {
  // expect: s 4 yes no s
  console.log(
    cased<string>("s"),
    cased<string | i64>(4),
    cased<boolean>(true),
    cased<i64 | boolean>(false),
    cased<string | boolean>("s"),
  );
  // expect: a Bb Bb c
  console.log(
    past<A>(new A()),
    past<B>(new B()),
    past<A | B>(new B()),
    past<A | C>(new C()),
  );
  // expect: 1 b b c
  console.log(
    named<A | B>(new A()),
    named<A | B>(new B()),
    named<B>(new B()),
    named<A | B | C>(new C()),
  );
  // expect: s yes 4 no
  console.log(
    shown<string | boolean>("s"),
    shown<i64 | boolean>(true),
    shown<string | i64>(4),
    shown<boolean>(false),
  );
  // expect: s yes 4 no
  console.log(
    rest<string | boolean>("s"),
    rest<i64 | boolean>(true),
    rest<string | i64>(4),
    rest<boolean>(false),
  );
  // expect: a! c b!
  console.log(letter<"a" | "c">("a"), letter<"c">("c"), letter<"b">("b"));
  // expect: s 4 yes
  console.log(again<string>("s"), again<i64>(4), again<string | boolean>(true));
  // expect: s 5 small small
  console.log(
    nested<string>("s"),
    nested<i64>(5),
    nested<i64 | boolean>(2),
    nested<boolean>(true),
  );
}
// case: generic_unions_tag_a_type_argument_lacks
type Dot = { k: "dot"; at: i64 };
type Line = { k: "line"; name: string };
function f<T extends Dot | Line | null>(v: T): string {
  if (v === null) return "null";
  if (v.k !== "line") return `${v.at}`;
  return v.name;
}
function g<T extends Dot | Line | string>(v: T): string {
  if (typeof v === "string") return v;
  if (v.k !== "dot") return v.name;
  return ".";
}
function main(): void {
  // expect: 4 null ab
  console.log(
    f<Dot | null>({ k: "dot", at: 4 }),
    f<Dot | null>(null),
    f<Line>({ k: "line", name: "ab" }),
  );
  // expect: . s cd
  console.log(
    g<Dot | string>({ k: "dot", at: 4 }),
    g<string>("s"),
    g<Line>({ k: "line", name: "cd" }),
  );
}
// case: generic_unions_narrowed_assigned_and_changed
function f<T>(v: T | null): string {
  let c = v;
  if (typeof c === "string") {
    const was = c;
    c = null;
    const shown = () => was + ".";
    return shown() + was;
  }
  return "other";
}
function main(): void {
  // expect: a.a other b.b
  console.log(f<string>("a"), f<i64>(1), f<string | i64>("b"));
}
// case: generic_unions_narrowed_beside_its_type_in_an_array
class A {
  x: i64 = 1;
}
class B {
  y: string = "b";
}
function isA(v: Ref<unknown>): v is A {
  return v instanceof A;
}
class Held<T> {
  items: T[];
  constructor(items: T[]) {
    this.items = items;
  }
}
function byTypeof<T extends string | i64>(v: T | null, d: T): T[] {
  if (typeof v === "string") {
    const a = [v, d];
    return a;
  }
  return [d];
}
function byInstanceof<T extends A | B>(v: T | null, d: T): usize {
  if (v instanceof A) {
    const a = [d, v];
    const held = new Held<T>(a);
    return held.items.length;
  }
  return 1;
}
function byPredicate<T extends A | B>(v: T | null, d: T): T[] {
  if (isA(v)) {
    const a = [v, d];
    return a;
  }
  return [d];
}
function given<T>(xs: Ref<T[]>): usize {
  return xs.length;
}
function ofField<T extends string | i64>(o: Ref<{ v: T | null }>, d: T): usize {
  if (typeof o.v === "string") {
    const a = [o.v, d];
    return given<T>(a);
  }
  return 0;
}
function mixed<T extends string | i64>(v: T | null, d: T, s: string): i64 {
  if (typeof v === "string") {
    const a: (string | T)[] = [s, v, d];
    const b = [s, d];
    const c: (string | T)[] = b;
    return (a.length + c.length) as i64;
  }
  return 0;
}
function main(): void {
  // expect: [ 'a', 'b' ] [ 'b' ] [ 4 ] [ 'a', 4 ]
  console.log(
    byTypeof<string>("a", "b"),
    byTypeof<string>(null, "b"),
    byTypeof<i64>(3, 4),
    byTypeof<string | i64>("a", 4),
  );
  // expect: 2 1 2
  console.log(
    byInstanceof<A>(new A(), new A()),
    byInstanceof<B>(new B(), new B()),
    byInstanceof<A | B>(new A(), new B()),
  );
  // expect: 2 1 2
  console.log(
    byPredicate<A>(new A(), new A()).length,
    byPredicate<B>(new B(), new B()).length,
    byPredicate<A | B>(new A(), new B()).length,
  );
  // expect: 2 0 2 5 0
  console.log(
    ofField<string>({ v: "a" }, "b"),
    ofField<i64>({ v: 1 }, 2),
    ofField<string | i64>({ v: "a" }, 2),
    mixed<string | i64>("a", 2, "s"),
    mixed<i64>(1, 2, "s"),
  );
}
// case: generic_unions_checked_again_after_a_check_that_failed
class C {
  x: i64 = 1;
}
function isC(v: Ref<unknown>): v is C {
  return v instanceof C;
}
function predicate<T extends C | string>(v: T | null): string {
  if (v instanceof C) return "C";
  if (typeof v === "string" || isC(v)) return `${v.length}`;
  return "o";
}
function repeated<T extends C | string>(v: T | null): string {
  if (isC(v)) return "C";
  if (v instanceof C || typeof v === "string") return `${v.length}`;
  return "o";
}
function first<T extends C | string>(v: T | null): string {
  if (typeof v === "string") return v;
  if (v !== null) {
    if (typeof v === "string" || v instanceof C) return `${v.x}`;
  }
  return "o";
}
function changed<T extends C | string>(v: T | null, d: T): string {
  let c = v;
  if (c instanceof C) return "C";
  c = d;
  if (c instanceof C) return `${c.x} again`;
  return "s";
}
function main(): void {
  // expect: 3 C C 2 o
  console.log(
    predicate<string>("abc"),
    predicate<C>(new C()),
    predicate<C | string>(new C()),
    predicate<C | string>("ab"),
    predicate<C>(null),
  );
  // expect: 3 C C 2 o
  console.log(
    repeated<string>("abc"),
    repeated<C>(new C()),
    repeated<C | string>(new C()),
    repeated<C | string>("ab"),
    repeated<C>(null),
  );
  // expect: abc 1 1 ab o
  console.log(
    first<string>("abc"),
    first<C>(new C()),
    first<C | string>(new C()),
    first<C | string>("ab"),
    first<C>(null),
  );
  // expect: 1 again s C
  console.log(
    changed<C | string>("a", new C()),
    changed<string>("a", "b"),
    changed<C>(new C(), new C()),
  );
}
// case: generic_unions_predicate_or_typeof_of_a_whole_argument
function isSN(v: Ref<unknown>): v is string | i64 {
  return typeof v === "string" || typeof v === "number";
}
function f<T>(v: T | null): string {
  if (isSN(v) || typeof v === "number") {
    if (typeof v !== "string") return `${v + 1}`;
    return "s";
  }
  return "o";
}
function main(): void {
  // expect: s 6 5 s o o
  console.log(
    f<string | i64>("pp"),
    f<string | i64>(5),
    f<i64>(4),
    f<string>("q"),
    f<boolean>(true),
    f<string | i64>(null),
  );
}
// case: generic_unions_checked_for_null_again_in_a_field
function isN(v: Ref<unknown>): v is i64 {
  return typeof v === "number";
}
function f<T extends string | i64>(o: Ref<{ v: T | null }>): string {
  if (isN(o.v)) {
    if (o.v === null) return "n";
    return `${o.v + 1}`;
  }
  return "z";
}
function plain(o: Ref<{ v: i64 | null }>): string {
  if (typeof o.v === "number") {
    if (o.v !== null) return `${o.v + 2}`;
    return "n";
  }
  return "z";
}
function main(): void {
  // expect: z z 7 6 z
  console.log(
    f<string>({ v: "s" }),
    f<i64>({ v: null }),
    f<i64>({ v: 6 }),
    plain({ v: 4 }),
    plain({ v: null }),
  );
}

// case: generic_unions_one_literal_beside_its_type_in_an_array
// expect: [ 'a', 'a' ]
// expect: [ 'a' ]
// expect: [ 'b', 'b' ]
// expect: [ 'b', 'c' ]
// expect: [ 5, 5 ]
// expect: 2
function both<T>(v: T | null, d: T): T[] {
  if (typeof v === "string") return [v, d];
  return [d];
}
function inferred<T>(v: T | null, d: T): T[] {
  if (typeof v === "string") {
    const a = [d, v];
    return a;
  }
  return [d];
}
function counted<T>(v: T | null, d: T): T[] {
  if (typeof v === "number") {
    let a: T[] = [v, d];
    return a;
  }
  return [d];
}

function main(): void {
  console.log(both<"a">("a", "a"));
  console.log(both<"a">(null, "a"));
  console.log(inferred<"b">("b", "b"));
  console.log(both<"b" | "c">("b", "c"));
  console.log(counted<5>(5, 5));
  console.log(both("a", "a").length);
}

// case: generic_unions_narrowed_brand_is_still_its_type
// expect: p q
// expect: p 4
// expect: p 7
// expect: p 8
// expect: [ 'p', 'q' ] [ 7, 8 ]
// expect: p 3
// expect: A { x: 1 } p
type P = string & { readonly __p: "P" };
type Q = i64 & { readonly __q: "Q" };
class A {
  x: i64 = 1;
}
function only<T extends P>(v: T | null, d: T): T {
  if (typeof v === "string") return v;
  return d;
}
function beside<T extends P | i64>(v: T | null, d: T): T {
  if (typeof v === "string") {
    const o: T = v;
    return o;
  }
  return d;
}
function brands<T extends P | Q>(v: T | null, d: T): T {
  let o: T = d;
  if (typeof v === "string") o = v;
  return o;
}
function based<T extends string | Q>(v: T | null, d: T): T {
  if (typeof v === "number") return v;
  return d;
}
function listed<T extends P | Q>(v: T | null, d: T): T[] {
  if (v !== null && typeof v !== "boolean") {
    const a = [v, d];
    return a;
  }
  return [d];
}
function chosen<T extends P | i64>(v: T | null, d: T): T {
  return typeof v === "string" ? v : d;
}
function classed<T extends P | A>(v: T, d: T): T {
  if (v instanceof A) return v;
  return d;
}

function main(): void {
  const p = "p" as P;
  const q = "q" as P;
  console.log(only<P>(p, q), only<P>(null, q));
  console.log(beside<P>(p, q), beside<i64>(3, 4));
  console.log(brands<P>(p, q), brands<Q>(null, 7 as Q));
  console.log(based<string>("s", "p"), based<Q>(8 as Q, 7 as Q));
  console.log(listed<P>(p, q), listed<Q>(7 as Q, 8 as Q));
  console.log(chosen<P>(p, q), chosen<P | i64>(4, 3));
  console.log(classed<A>(new A(), new A()), classed<P>(q, p));
}

// case: generic_unions_narrowed_into_a_field_of_its_type
// expect: s 4 4
// expect: p 4 2
// expect: a 5
// expect: true
type P = string & { readonly __p: "P" };
function held<T extends string | i64>(v: T | null, d: T): T {
  if (typeof v === "string") {
    const o: { t: T } = { t: v };
    return o.t;
  }
  return d;
}
function field<T>(v: T, d: T): T {
  if (typeof v === "number") return d;
  const o = { t: v };
  const w: { t: T } = { t: o.t };
  return w.t;
}
function number<T>(v: T, d: T): T {
  if (typeof v === "number") {
    const o: { t: T } = { t: v };
    return o.t;
  }
  return d;
}
function same<U>(x: U): U {
  return x;
}
function passed<T>(v: T, d: T): T {
  if (typeof v === "string") return same<T>(v);
  return d;
}

function main(): void {
  console.log(
    held<string | i64>("s", 4),
    held<string | i64>(null, 4),
    held<i64>(3, 4),
  );
  console.log(
    field<P | i64>("p" as P, 2),
    number<P | i64>(4, 2),
    number<P | i64>("p" as P, 2),
  );
  console.log(passed<"a">("a", "a"), passed<5>(5, 5));
  console.log(passed<true>(true, true));
}

// case: generic_unions_brand_found_by_a_predicate_in_a_plain_bound
// expect: p q b
// expect: 5 5 7
// expect: [ 'p', 'q' ] [ 5 ] 1
type P = string & { readonly __p: "P" };
function isP(v: Ref<unknown>): v is P {
  return typeof v === "string";
}
function named(p: Ref<P>): i64 {
  return p.length as i64;
}
function f<T extends string | i64 | boolean>(v: T | null, d: T): T {
  if (isP(v)) return v;
  return d;
}
function listed<T extends string | i64>(v: T | null, d: T): T[] {
  if (isP(v)) {
    const a = [v, d];
    return a;
  }
  return [d];
}
function sized<T extends string | i64>(v: T | null): i64 {
  if (isP(v)) return named(v);
  return 0;
}

function main(): void {
  const p = "p" as P;
  const q = "q" as P;
  console.log(f<P>(p, q), f<P>(null, q), f<string>(null, "b"));
  console.log(f<i64>(4, 5), f<i64>(null, 5), f<P | i64>(7, 7));
  console.log(listed<P>(p, q), listed<i64>(4, 5), sized<P>(p) + sized<i64>(4));
}

// case: generic_unions_chosen_beside_null
// expect: a null b
// expect: s null null
// expect: 5 null C { x: 1 }
// expect: hi null 4 lo
type P = string & { readonly __p: "P" };
enum H {
  Hi = "hi",
  Lo = "lo",
}
class C {
  x: i64 = 1;
}
function isP(v: Ref<unknown>): v is P {
  return typeof v === "string";
}
function maybe<T>(d: T, n: i64): T | null {
  return n > 0 ? d : null;
}
function text<T>(v: T | null): T | null {
  return typeof v === "string" ? v : null;
}
function other<T extends string | i64>(v: T): T | null {
  const x = typeof v === "string" ? null : v;
  return x;
}
function level<T extends H>(v: T | null, d: T): T | null {
  if (!isP(v)) return null;
  const o: T = v;
  return [o, d].length > 1 ? o : null;
}
function field<T>(v: T, d: T): T {
  if (typeof v === "string") {
    const o: { t: T } = { t: v };
    return o.t;
  }
  return d;
}

function main(): void {
  console.log(maybe("a", 1), maybe("a", 0), maybe<string | i64>("b", 1));
  console.log(text<string | i64>("s"), text<string | i64>(4), text<i64>(4));
  console.log(other<i64>(5), other<string>("s"), maybe(new C(), 1));
  console.log(
    level<H>(H.Hi, H.Lo),
    level<H>(null, H.Lo),
    field<H | i64>(3, 4),
    field<H | i64>(H.Lo, 4),
  );
}
