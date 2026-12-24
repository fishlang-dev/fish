// case: optional_reference_chain_reads_a_union
// A link reads what the reference in the Option points to, whichever member it holds.
type S = { kind: "a"; x: i64; t: string } | { kind: "b"; t: string; x: i64 };
class A {
  x: i64 = 1;
}
class C {
  y: string = "c";
  x: i64 = 6;
}
type L = { kind: "n"; t: string; next: L } | { kind: "e"; t: string };
type O = { s: S };
function ref(s: Ref<S> | undefined): void {
  console.log(s?.x, s?.t ?? "none", s?.kind);
}
function mut(s: Mut<S> | undefined): void {
  console.log(s?.x, s?.t ?? "none", s?.t.length);
}
function classes(u: Ref<A | C> | null): void {
  console.log(u?.x);
}
function recursive(l: Ref<L> | null): void {
  console.log(l?.t ?? "none");
}
function inside(o: Ref<O> | undefined): void {
  console.log(o?.s.t ?? "none");
}
function branch(s: Ref<S> | undefined): string {
  switch (s?.kind) {
    case "a":
      return "first";
    case "b":
      return "second";
    default:
      return "none";
  }
}
function main(): void {
  let s: S = { kind: "b", t: `t${1}`, x: 7 };
  ref(s);
  ref(undefined);
  mut(s);
  mut(undefined);
  const c: A | C = new C();
  classes(c);
  classes(null);
  const l: L = { kind: "n", t: `l${1}`, next: { kind: "e", t: "end" } };
  recursive(l);
  recursive(null);
  inside({ s });
  inside(undefined);
  const a: S = { kind: "a", x: 1, t: "" };
  console.log(branch(a), branch({ kind: "b", t: "", x: 2 }), branch(undefined));
}
// expect: 7 t1 b
// expect: null none null
// expect: 7 t1 2
// expect: null none null
// expect: 6
// expect: null
// expect: l1
// expect: none
// expect: t1
// expect: none
// expect: first second none
// case: optional_reference_chain_calls_methods
// A method and a getter get the instance the reference points to.
class Base {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  hey(): string {
    return `hey ${this.name}`;
  }
}
class A extends Base {
  x: i64 = 4;
  get double(): i64 {
    return this.x * 2;
  }
  say(): string {
    return `${this.name}${this.x}`;
  }
  opt(n: i64): string | null {
    return n > 1 ? `o${n}` : null;
  }
  bump(this: Mut<this>): i64 {
    this.x += 1;
    return this.x;
  }
  check(n: i64): string throws Error {
    if (n > 1) throw new Error("too many");
    return "fine";
  }
}
function show(s: Ref<A> | undefined): void {
  console.log(
    s?.say(),
    s?.double,
    s?.hey() ?? "none",
    s?.opt(2),
    s?.opt(1),
    s?.say().length,
  );
  s?.say();
}
function change(given: Mut<A> | undefined): void {
  let s = given;
  s?.bump();
  console.log(s?.bump());
}
function checked(s: Ref<A> | undefined, n: i64): void {
  try {
    console.log(s?.check(n));
  } catch (e) {
    console.log(e.message);
  }
}
function main(): void {
  let a = new A("a");
  show(a);
  show(undefined);
  change(a);
  change(undefined);
  console.log(a.x);
  checked(a, 1);
  checked(a, 2);
  checked(undefined, 2);
}
// expect: a4 8 hey a o2 null 2
// expect: null null none null null null
// expect: 6
// expect: null
// expect: 6
// expect: fine
// expect: too many
// expect: null
// case: optional_reference_chain_reads_a_string
type Named = { text: Ref<string> | undefined };
function show(s: Ref<string> | undefined): void {
  console.log(
    s?.length,
    s?.toUpperCase(),
    s?.slice(1).length,
    s?.trim() ?? "none",
  );
  s?.toUpperCase();
}
function main(): void {
  const s = `text${1}`;
  show(s);
  show(undefined);
  const named: Named = { text: s };
  console.log(named.text?.length, named.text?.slice(4));
}
// expect: 5 TEXT1 4 text1
// expect: null null null none
// expect: 5 1
// case: optional_reference_chain_reads_a_number
function show(f: Ref<f64> | undefined, n: Ref<i64> | undefined): void {
  console.log(
    f?.toFixed(1),
    f?.toPrecision(3) ?? "none",
    n?.toString(),
    n?.toString(2).length,
  );
}
function main(): void {
  const f: f64 = 2.25;
  const n: i64 = 12;
  show(f, n);
  show(undefined, undefined);
}
// expect: 2.3 2.25 12 4
// expect: null none null null
// case: optional_chain_calls_through_a_dyn
interface Named {
  named(n: i64): string;
}
class K implements Named {
  k: string;
  constructor(k: string) {
    this.k = k;
  }
  named(n: i64): string {
    return `${this.k}${n}`;
  }
}
type P = { d: Dyn<Named>; o: Dyn<Named> | null };
function show(p: P | undefined, q: Ref<P> | undefined): void {
  console.log(
    p?.d.named(1),
    p?.o?.named(2) ?? "none",
    q?.d.named(3),
    q?.o?.named(4) ?? "none",
  );
}
function main(): void {
  const q: P = { d: new K("a"), o: null };
  show({ d: new K("b"), o: new K("c") }, q);
  show(undefined, undefined);
}
// expect: b1 c2 a3 none
// expect: null none null none
// case: optional_chain_calls_stored_functions
// A field holding a function is called through a link as it is after a check for null.
type Inner = { cb: () => i64 };
type P = {
  cb: (n: i64) => string;
  go: () => void;
  bad: (n: i64) => string throws Error;
  inner: Inner | null;
};
class K {
  h: () => i64;
  constructor(n: i64) {
    this.h = () => n;
  }
}
function make(k: string): P {
  return {
    cb: (n) => `${k}${n}`,
    go: () => {
      console.log("go", k);
    },
    bad: (n) => {
      if (n > 1) throw new Error("bad");
      return "fine";
    },
    inner: { cb: () => 7 },
  };
}
function owned(p: P | null): void {
  console.log(p?.cb(1), p?.cb(2) ?? "none", p?.cb(3).length, p?.inner?.cb());
  p?.cb(4);
  p?.go();
}
function lent(p: Ref<P> | undefined): void {
  console.log(p?.cb(1), p?.inner?.cb());
  p?.go();
}
function thrown(p: Ref<P> | undefined, n: i64): void {
  try {
    console.log(p?.bad(n));
  } catch (e) {
    console.log(e.message);
  }
}
function inClass(k: Ref<K> | undefined, o: K | undefined): void {
  console.log(k?.h(), o?.h());
}
function main(): void {
  owned(make("k"));
  owned(null);
  const p = make("m");
  lent(p);
  lent(undefined);
  thrown(p, 1);
  thrown(p, 2);
  thrown(undefined, 2);
  const k = new K(6);
  inClass(k, new K(5));
  inClass(undefined, undefined);
}
// expect: k1 k2 2 7
// expect: go k
// expect: null none null null
// expect: m1 7
// expect: go m
// expect: null null
// expect: fine
// expect: bad
// expect: null
// expect: 6 5
// expect: null null
// case: optional_chain_number_text_and_regex
// What these builtins give goes into the chain's Option, as what every other call gives does.
const re = /a(b)/;
type O = { f: f64; g: f32; n: i32 };
function numbers(o: O | null): void {
  console.log(
    o?.f.toFixed(2),
    o?.g.toPrecision(3),
    o?.f.toExponential(1),
    o?.n.toFixed(1) ?? "none",
    o?.f.toFixed(1).length,
  );
  o?.f.toFixed(2);
}
function tested(o: { r: typeof re } | null): void {
  console.log(o?.r.test("ab"), o?.r.test("x") ?? "none");
  if (o?.r.test("ab") === true) console.log("found");
}
function main(): void {
  numbers({ f: 1.256, g: 2.5, n: 3 });
  numbers(null);
  tested({ r: re });
  tested(null);
}
// expect: 1.26 2.50 1.3e+0 3.0 3
// expect: null null null none null
// expect: true false
// expect: found
// expect: null none
// case: optional_reference_typeof_narrows
// 'typeof' looks at what the reference points to, and each branch reads it as what is left.
type U = string | i64 | boolean;
function first(v: Ref<U> | undefined): string {
  if (typeof v === "string") return `string ${v.toUpperCase()}`;
  if (v === undefined) return "nothing";
  if (typeof v === "boolean") return `boolean ${v}`;
  return `number ${v + 1}`;
}
function not(v: Ref<U> | undefined): string {
  if (typeof v !== "string") return "other";
  return v.toUpperCase();
}
function both(v: Ref<U> | undefined): string {
  return typeof v === "string" && v.length > 1 ? `long ${v}` : "short";
}
function or(v: Ref<U> | undefined): string {
  if (typeof v === "string" || typeof v === "number")
    return typeof v === "string" ? v : `${v + 1}`;
  if (typeof v === "undefined") return "nothing";
  return v ? "yes" : "no";
}
function cases(v: Ref<U> | undefined): string {
  switch (typeof v) {
    case "string":
      return `string ${v.length}`;
    case "number":
      return `number ${v + 1}`;
    case "undefined":
      return "nothing";
    default:
      return v ? "yes" : "no";
  }
}
function pass(v: Ref<U> | undefined): string {
  if (typeof v === "string") return "string";
  return first(v);
}
function kept(v: Ref<U> | undefined): Ref<U> | undefined {
  if (typeof v === "string") return undefined;
  return v;
}
function main(): void {
  const s: U = `q${1}`;
  const n: U = 5;
  const b: U = true;
  console.log(first(s), first(n), first(b), first(undefined));
  console.log(not(s), not(n), not(b), not(undefined));
  console.log(both(s), both(n), both(b), both(undefined));
  console.log(or(s), or(n), or(b), or(undefined));
  console.log(cases(s), cases(n), cases(b), cases(undefined));
  console.log(pass(s), pass(n), pass(b), pass(undefined));
  console.log(first(kept(s)), first(kept(n)), first(kept(b)));
}
// expect: string Q1 number 6 boolean true nothing
// expect: Q1 other other other
// expect: long q1 short short short
// expect: q1 6 yes nothing
// expect: string 2 number 6 yes nothing
// expect: string number 6 boolean true nothing
// expect: nothing number 6 boolean true
// case: optional_reference_instanceof_narrows
// So do 'instanceof', 'Array.isArray', 'Error.isError' and 'in'.
class A {
  x: i64 = 1;
}
class B {
  y: i64 = 2;
}
class D extends B {
  z: i64 = 3;
}
class Failed extends Error {
  code: i64 = 9;
}
type M = Map<string, i64> | i64[] | string;
type O = { a: i64 } | { b: i64 };
function classes(v: Ref<A | B | D> | undefined): string {
  if (v instanceof D) return `D${v.z}`;
  if (v instanceof B) return `B${v.y}`;
  if (v instanceof A) return `A${v.x}`;
  return "nothing";
}
function change(v: Mut<A | B> | undefined): void {
  if (v instanceof B) v.y += 5;
  else if (v instanceof A) v.x += 7;
}
function kinds(v: Ref<M> | undefined): string {
  if (v instanceof Map) return `map ${v.size}`;
  if (Array.isArray(v)) return `array ${v.length}`;
  return v ?? "nothing";
}
function failed(v: Ref<Failed | string> | undefined): string {
  return Error.isError(v) ? `error ${v.code}` : "no";
}
function keyed(v: Ref<O> | undefined): string {
  if (v !== undefined && "a" in v) return `a${v.a}`;
  return "no";
}
function main(): void {
  const a: A | B | D = new A();
  const b: A | B | D = new B();
  const d: A | B | D = new D();
  console.log(classes(a), classes(b), classes(d), classes(undefined));
  let one: A | B = new A();
  let two: A | B = new B();
  change(one);
  change(two);
  change(undefined);
  console.log(one instanceof A ? one.x : 0, two instanceof B ? two.y : 0);
  const m: M = new Map<string, i64>();
  const xs: M = [1, 2, 3];
  const s: M = "text";
  console.log(kinds(m), kinds(xs), kinds(s), kinds(undefined));
  const f: Failed | string = new Failed("x");
  const t: Failed | string = "x";
  console.log(failed(f), failed(t), failed(undefined));
  const o: O = { a: 1 };
  const p: O = { b: 1 };
  console.log(keyed(o), keyed(p), keyed(undefined));
}
// expect: A1 B2 D3 nothing
// expect: 8 7
// expect: map 0 array 3 text nothing
// expect: error 9 no no
// expect: a1 no no
// case: optional_reference_field_narrows
// A field read through '?.' and compared rules out an empty Option and the other members.
type S = { kind: "a"; x: i64 } | { kind: "b"; y: string };
function show(v: Ref<S> | undefined): string {
  if (v?.kind === "a") return `x${v.x}`;
  if (v?.kind === "b") return `y${v.y}`;
  return "nothing";
}
function main(): void {
  const a: S = { kind: "a", x: 4 };
  const b: S = { kind: "b", y: `s${1}` };
  console.log(show(a), show(b), show(undefined));
}
// expect: x4 ys1 nothing
// case: optional_reference_narrowed_handed_on
// Narrowed, it still goes on as the reference it was given, not as one to a copy.
type U = string | i64 | boolean;
class A {
  x: i64 = 1;
}
class B {
  y: i64 = 2;
}
function kept(v: Ref<U> | undefined, or: string): Ref<U> | undefined {
  if (typeof v === "string") return undefined;
  if (or === "option") return v;
  if (v === undefined) return undefined;
  return v;
}
function one(v: Ref<A | B> | undefined): Ref<A | B> | undefined {
  if (v instanceof A) return undefined;
  return v;
}
function field(v: Ref<A | B> | undefined): i64 {
  if (v instanceof A) return v.x;
  return v?.y ?? 0;
}
function text(v: Ref<U> | undefined): string {
  if (v === undefined) return "nothing";
  return typeof v === "number" ? `${v}` : "other";
}
function main(): void {
  const s: U = `q${1}`;
  const n: U = 5;
  const [first, second] = [kept(n, "option"), kept(n, "reference")];
  console.log(
    text(first),
    text(second),
    text(kept(s, "option")),
    text(kept(undefined, "option")),
  );
  const a: A | B = new A();
  const b: A | B = new B();
  const left = one(b);
  console.log(
    left instanceof B ? left.y : 0,
    one(a) === undefined,
    field(a),
    field(b),
    field(undefined),
  );
}
// expect: 5 5 nothing nothing
// expect: 2 true 1 2 0
// case: optional_reference_narrowed_copy_returned
// What several members are left of is a copy, which can't be returned as a reference.
type U = string | i64 | boolean;
function left(v: Ref<U> | undefined): Ref<i64 | boolean> | undefined {
  if (typeof v === "string" || v === undefined) return undefined;
  return v;
}
function main(): void {
  const n: U = 5;
  console.log(left(n) === undefined);
}
// error: can't return a reference to a temporary or a copy
// case: optional_reference_typeof_last_member
type U = string | i64;
class P {
  x: i64 = 1;
}
function text(v: Ref<U> | undefined): string {
  if (typeof v === "string") return v;
  if (typeof v === "number") return `${v + 1}`;
  return "none";
}
function single(
  n: Ref<i64> | undefined,
  b: Ref<boolean> | null,
  f: Mut<f64> | undefined,
): void {
  console.log(
    typeof n === "number",
    typeof b === "boolean",
    typeof f === "number",
    typeof n,
  );
  if (typeof n === "number") console.log(n + 1);
}
function instance(p: Ref<P> | null): string {
  return p instanceof P ? `p${p.x}` : "none";
}
function main(): void {
  const s: U = "s";
  const n: U = 4;
  console.log(text(s), text(n), text(undefined));
  let f: f64 = 1.5;
  single(3, false, f);
  single(undefined, null, undefined);
  console.log(instance(new P()), instance(null));
}
// expect: s 5 none
// expect: true true true number
// expect: 4
// expect: false false false undefined
// expect: p1 none
// case: optional_type_parameter_typeof
class Held<T> {
  v: T | null;
  constructor(v: T | null) {
    this.v = v;
  }
  kind(): string {
    if (typeof this.v === "string") return "string";
    if (typeof this.v === "number") return "number";
    return this.v === null ? "null" : "other";
  }
}
function kind<T>(v: T | null): string {
  if (typeof v === "string") return "string";
  if (typeof v === "number") return "number";
  return v === null ? "null" : "other";
}
function lent<T>(v: Ref<T> | null): string {
  if (typeof v === "string") return "string";
  if (typeof v === "number") return "number";
  return v === null ? "null" : "other";
}
function bounded<T extends string | i64>(v: T | null): i64 {
  if (typeof v === "string") return v.length as i64;
  return 0;
}
class A {
  x: i64 = 1;
}
function text<T>(v: T | null): T | null {
  if (typeof v === "string") return v;
  return null;
}
function field<T>(v: T | null): i64 {
  return v instanceof A ? v.x : 0;
}
function count<T>(v: T | null): i64 {
  if (Array.isArray(v)) return 1;
  return v === null ? -1 : 0;
}
function main(): void {
  console.log(text("q"), text(4));
  console.log(
    field(new A()),
    field("a"),
    count<i64[]>([1]),
    count("a"),
    count<string>(null),
  );
  console.log(bounded<string>("abc"), bounded<i64>(4));
  console.log(
    kind("a"),
    kind(5),
    kind(true),
    kind<i64>(null),
    kind<string | i64>(6),
  );
  console.log(
    lent("a"),
    lent(5),
    lent(true),
    lent<i64>(null),
    lent<string | i64>("b"),
  );
  console.log(
    new Held<string>("a").kind(),
    new Held<i64>(5).kind(),
    new Held<i64>(null).kind(),
  );
}
// expect: q null
// expect: 1 0 1 0 -1
// expect: 3 0
// expect: string number other null number
// expect: string number other null string
// expect: string number null
// case: optional_mut_is_forgotten_when_lent
class A {
  t: string = "a";
}
class B {
  n: i64 = 1;
}
type U = A | B;
function replace(u: Mut<U>): void {
  u = new B();
}
function change(g: Mut<U> | null): void {
  let w = g;
  if (w !== null) replace(w);
}
function f(v: Mut<U> | null): void {
  if (v instanceof B) return;
  change(v);
  if (v !== null) console.log(v.t);
}
function main(): void {
  let u: U = new A();
  f(u);
}
// error: property 't' does not exist on type 'A | B'
// case: optional_mut_is_checked_again_when_lent
class A {
  x: i64 = 1;
}
class B {
  n: i64 = 7;
}
type U = A | B;
function replace(u: Mut<U>): void {
  u = new B();
}
function change(g: Mut<U> | null): void {
  let w = g;
  if (w !== null) replace(w);
}
function f(v: Mut<U> | null): void {
  if (v instanceof B) return;
  change(v);
  if (v instanceof B) {
    v.n += 1;
    console.log("B", v.n);
  } else console.log("not B");
}
function main(): void {
  let u: U = new A();
  f(u);
  f(null);
  console.log(u instanceof B);
}
// expect: B 8
// expect: not B
// expect: true
