// case: conditional
function classify(n: i64): i64 {
  return n < 0 ? -1 : n === 0 ? 0 : 1
}

function main() {
  const zero = 0
  // Only the chosen side runs, so the division never happens.
  print(zero === 0 ? 0 : 10 / zero)
  print(classify(-5), classify(0), classify(9))
  const big = classify(3) > 0 ? true : false
  print(big)
  let n = 1
  n = n > 0 ? n + 1 : n - 1
  print(n)
}
// expect: 0
// expect: -1 0 1
// expect: true
// expect: 2
// case: conditional_types
function pick(flag: boolean): i64 | boolean {
  return flag ? 1 : false
}

function main() {
  // Sides of different types make a union, as in TypeScript.
  print(true ? 1 : false, pick(false))
  const d = pick(true) === 1 ? "one" : "other"
  print(d)
}
// expect: 1 false
// expect: one
// case: conditional_literal_union
// Each side of a `?:` meets a union of literals on its own, as a literal alone does.
type Loop = "forIn" | "forOf"
function loop(word: string): Loop {
  return word === "in" ? "forIn" : "forOf"
}
function main() {
  const k: Loop = loop("of") === "forOf" ? "forIn" : "forOf"
  print(loop("in"), k)
}
// expect: forIn forIn
// case: conditional_literal_union_unfit
// error: type 'string' is not assignable to type '"a" | "b"'
function main() {
  const n = 1
  const k: "a" | "b" = n === 1 ? "a" : "c"
  print(k)
}
// case: conditional_empty_object_beside_optional_fields
// expect: 7 none
// expect: 1 none
// expect: 12
// `{}` beside a value of a type of optional fields is that type, its fields absent.
class C { n = 0 }
type O = { n?: i64; s?: string };
type Hooks = { after?: (c: Mut<C>) => void; unwound?: (c: Mut<C>) => void };
function shown(given?: O): void {
  const o: O = given !== undefined ? given : {};
  console.log(o.n ?? 7, o.s ?? "none");
}
function run(c: Mut<C>, given?: Hooks): void {
  const hooks: Hooks = given !== undefined ? given : {};
  hooks.after?.(c);
  hooks.unwound?.(c);
}
function main() {
  shown();
  shown({ n: 1 });
  let c = new C();
  run(c);
  run(c, { after: (x) => { x.n += 2; }, unwound: (x) => { x.n += 10; } });
  console.log(c.n);
}
// case: conditional_field_laid_out_by_a_class_argument
type Uid = Brand<string, "Uid">;
class Loud {
  constructor(public n: string) {}
  [Symbol.dispose](): void {
    console.log("loud", this.n);
  }
}
class Soft {
  constructor(public n: string) {}
  [Symbol.dispose](): void {
    console.log("soft", this.n);
  }
}
class Held<T> {
  w: T extends Uid ? Loud : Soft;
  constructor(w: T extends Uid ? Loud : Soft) {
    this.w = w;
  }
}
class Pick<T> {
  w: T extends Map<string, i64> | Uid[] | (() => i64) ? boolean : i64;
  constructor(w: T extends Map<string, i64> | Uid[] | (() => i64) ? boolean : i64) {
    this.w = w;
  }
}
function main(): void {
  console.log(new Pick<Map<string, i64>>(true).w, new Pick<Map<string, string>>(1).w);
  console.log(new Pick<Uid[]>(true).w, new Pick<string[]>(2).w);
  console.log(new Pick<() => i64>(true).w, new Pick<() => string>(3).w);
  const a = { s: new Held<Uid>(new Loud("a")), g: 1 };
  const b = { s: new Held<string>(new Soft("b")), g: 1 };
  console.log(a.s.w.n, b.s.w.n);
}
// expect: true 1
// expect: true 2
// expect: true 3
// expect: a b
// expect: soft b
// expect: loud a

// case: nested_choice_union_numeric_literal
// expect: 4 x 9 4
function pick(u: u8 | string | null, k: boolean): u8 | string {
  const x: u8 | string = u ?? (k ? 4 : "x");
  return x;
}
function main(): void {
  console.log(pick(null, true), pick(null, false), pick(9 as u8, false), pick(null, true));
}

// case: ref_choice_and_nullish_structural
// expect: 1 2
// expect: 10 11
type P = { x: i64 };
function orRef(a: Ref<P> | null, b: Ref<P>): i64 {
  const r = a ?? b;
  return r.x;
}
function pickMut(k: i64, a: Mut<P>, b: Mut<P>): void {
  const m: Mut<P> = k > 0 ? a : b;
  m.x += 9;
}
function main(): void {
  let p1: P = { x: 1 };
  let p2: P = { x: 2 };
  console.log(orRef(p1, p2), orRef(null, p2));
  pickMut(1, p1, p2);
  pickMut(0, p1, p2);
  console.log(p1.x, p2.x);
}

// case: conditional_empty_array_spread
// expect: [ 'a', 'b' ] [] [ 'a', 'b' ]
function spreadIt(c: boolean, v: Ref<string[]>): string[] {
  return [...(c ? [] : v)];
}
function spreadRev(c: boolean, v: Ref<string[]>): string[] {
  return [...(c ? v : [])];
}
function main(): void {
  const xs = ["a", "b"];
  console.log(spreadIt(false, xs), spreadIt(true, xs), spreadRev(true, xs));
}

// case: conditional_between_plain_object_params
// expect: 1 2 1 3
type P = { v: i64 };
type Q = { v: i64; w: i64 };
function sameParam(k: boolean, a: P, b: P): i64 {
  return (k ? a : b).v;
}
function diffParam(k: boolean, a: P, b: Q): i64 {
  return (k ? a : b).v;
}
function main(): void {
  console.log(
    sameParam(true, { v: 1 }, { v: 2 }),
    sameParam(false, { v: 1 }, { v: 2 }),
    diffParam(true, { v: 1 }, { v: 3, w: 4 }),
    diffParam(false, { v: 1 }, { v: 3, w: 4 }),
  );
}
