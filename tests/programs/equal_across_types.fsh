// Values compared by === part by part, where the two sides store one value under different types.
// case: equal_across_types
// expect: true false true true
// expect: false true true false
// expect: true true true true
// expect: false false false true
import { isDeepStrictEqual } from "std:util";
enum Mark { A = "a", B = "b" }
function letter(v: "a" | "b"): string {
  const s: string = v;
  return `${{ q: v } === { q: "a" }} ${{ q: v } !== { q: "a" }} ${{ q: v, n: 1 } === { q: s, n: 1 }} ${isDeepStrictEqual({ q: v }, { q: "a" })}`;
}
function mark(v: Mark, w: boolean, n: i64): string {
  const pair: ["a", i64] = ["a", 1];
  const read: [string, i64] = [v, n];
  const maybe: { q: i64 | null } = { q: n };
  return `${{ o: { q: v } } === { o: { q: Mark.A } }} ${{ on: w } === { on: true }} ${read === pair} ${maybe === { q: n }}`;
}
function main(): void {
  console.log(letter("a"));
  console.log(letter("b"));
  console.log(mark(Mark.A, true, 1));
  console.log(mark(Mark.B, false, 1));
}
// case: equal_across_types_release
// mode: release
// expect: true false true true
// expect: false true true false
// expect: true true true true
// expect: false false false true
import { isDeepStrictEqual } from "std:util";
enum Mark { A = "a", B = "b" }
function letter(v: "a" | "b"): string {
  const s: string = v;
  return `${{ q: v } === { q: "a" }} ${{ q: v } !== { q: "a" }} ${{ q: v, n: 1 } === { q: s, n: 1 }} ${isDeepStrictEqual({ q: v }, { q: "a" })}`;
}
function mark(v: Mark, w: boolean, n: i64): string {
  const pair: ["a", i64] = ["a", 1];
  const read: [string, i64] = [v, n];
  const maybe: { q: i64 | null } = { q: n };
  return `${{ o: { q: v } } === { o: { q: Mark.A } }} ${{ on: w } === { on: true }} ${read === pair} ${maybe === { q: n }}`;
}
function main(): void {
  console.log(letter("a"));
  console.log(letter("b"));
  console.log(mark(Mark.A, true, 1));
  console.log(mark(Mark.B, false, 1));
}
// case: equal_across_types_comptime
// expect: true false true true
// expect: false true true false
// expect: true true true true
// expect: false false false true
import { isDeepStrictEqual } from "std:util";
enum Mark { A = "a", B = "b" }
function letter(v: "a" | "b"): string {
  const s: string = v;
  return `${{ q: v } === { q: "a" }} ${{ q: v } !== { q: "a" }} ${{ q: v, n: 1 } === { q: s, n: 1 }} ${isDeepStrictEqual({ q: v }, { q: "a" })}`;
}
function mark(v: Mark, w: boolean, n: i64): string {
  const pair: ["a", i64] = ["a", 1];
  const read: [string, i64] = [v, n];
  const maybe: { q: i64 | null } = { q: n };
  return `${{ o: { q: v } } === { o: { q: Mark.A } }} ${{ on: w } === { on: true }} ${read === pair} ${maybe === { q: n }}`;
}
const LETTERS = comptime letter("a") + "\n" + letter("b");
const MARKS = comptime mark(Mark.A, true, 1) + "\n" + mark(Mark.B, false, 1);
function main(): void {
  console.log(LETTERS);
  console.log(MARKS);
}
// case: equal_across_union_members
// expect: true true false false false true false false true true true false; true false; true false; true false
type Whole = { q: i64[]; r?: i64 } | null;
type Real = { q: f64[] } | null;
type Text = { q: i64[] } | string;
type Node = { v: i64; next: Node | null };
type RealNode = { v: f64; next: RealNode | null };
type Either = { n: i64 } | { n: f64 };
function whole(q: i64, r: i64 | null): Whole {
  return q === 0 ? null : { q: [q, 2], r };
}
function across(a: Whole, b: Real): string {
  return `${a === b} ${b === a} ${a !== b}`;
}
function texts(a: Whole, b: Text): boolean {
  return a === b;
}
function lists(a: Node | null, b: RealNode | null): boolean {
  return a === b;
}
function same(a: Either, b: Either): boolean {
  return a === b;
}
function all(): string {
  let out = across(whole(1, null), { q: [1.0, 2.0] });
  out += ` ${across(whole(1, 3), { q: [1.0, 2.0] })}`;
  out += ` ${across(whole(1, null), { q: [1.0] })}`;
  out += ` ${across(whole(0, null), null)}`;
  out += `; ${texts(whole(1, null), { q: [1, 2] })} ${texts(whole(1, null), "s")}`;
  out += `; ${lists({ v: 1, next: { v: 2, next: null } }, { v: 1.0, next: { v: 2.0, next: null } })}`;
  out += ` ${lists({ v: 1, next: { v: 2, next: null } }, { v: 1.0, next: null })}`;
  const [x, y, z]: [Either, Either, Either] = [{ n: 1 }, { n: 1.0 }, { n: 1.5 }];
  return `${out}; ${same(x.clone(), y)} ${same(x, z)}`;
}
function main(): void {
  console.log(all());
}
// case: equal_across_union_members_release
// mode: release
// expect: true true false false false true false false true true true false; true false; true false; true false
type Whole = { q: i64[]; r?: i64 } | null;
type Real = { q: f64[] } | null;
type Text = { q: i64[] } | string;
type Node = { v: i64; next: Node | null };
type RealNode = { v: f64; next: RealNode | null };
type Either = { n: i64 } | { n: f64 };
function whole(q: i64, r: i64 | null): Whole {
  return q === 0 ? null : { q: [q, 2], r };
}
function across(a: Whole, b: Real): string {
  return `${a === b} ${b === a} ${a !== b}`;
}
function texts(a: Whole, b: Text): boolean {
  return a === b;
}
function lists(a: Node | null, b: RealNode | null): boolean {
  return a === b;
}
function same(a: Either, b: Either): boolean {
  return a === b;
}
function all(): string {
  let out = across(whole(1, null), { q: [1.0, 2.0] });
  out += ` ${across(whole(1, 3), { q: [1.0, 2.0] })}`;
  out += ` ${across(whole(1, null), { q: [1.0] })}`;
  out += ` ${across(whole(0, null), null)}`;
  out += `; ${texts(whole(1, null), { q: [1, 2] })} ${texts(whole(1, null), "s")}`;
  out += `; ${lists({ v: 1, next: { v: 2, next: null } }, { v: 1.0, next: { v: 2.0, next: null } })}`;
  out += ` ${lists({ v: 1, next: { v: 2, next: null } }, { v: 1.0, next: null })}`;
  const [x, y, z]: [Either, Either, Either] = [{ n: 1 }, { n: 1.0 }, { n: 1.5 }];
  return `${out}; ${same(x.clone(), y)} ${same(x, z)}`;
}
function main(): void {
  console.log(all());
}
// case: equal_across_union_members_comptime
// expect: true true false false false true false false true true true false; true false; true false; true false
type Whole = { q: i64[]; r?: i64 } | null;
type Real = { q: f64[] } | null;
type Text = { q: i64[] } | string;
type Node = { v: i64; next: Node | null };
type RealNode = { v: f64; next: RealNode | null };
type Either = { n: i64 } | { n: f64 };
function whole(q: i64, r: i64 | null): Whole {
  return q === 0 ? null : { q: [q, 2], r };
}
function across(a: Whole, b: Real): string {
  return `${a === b} ${b === a} ${a !== b}`;
}
function texts(a: Whole, b: Text): boolean {
  return a === b;
}
function lists(a: Node | null, b: RealNode | null): boolean {
  return a === b;
}
function same(a: Either, b: Either): boolean {
  return a === b;
}
function all(): string {
  let out = across(whole(1, null), { q: [1.0, 2.0] });
  out += ` ${across(whole(1, 3), { q: [1.0, 2.0] })}`;
  out += ` ${across(whole(1, null), { q: [1.0] })}`;
  out += ` ${across(whole(0, null), null)}`;
  out += `; ${texts(whole(1, null), { q: [1, 2] })} ${texts(whole(1, null), "s")}`;
  out += `; ${lists({ v: 1, next: { v: 2, next: null } }, { v: 1.0, next: { v: 2.0, next: null } })}`;
  out += ` ${lists({ v: 1, next: { v: 2, next: null } }, { v: 1.0, next: null })}`;
  const [x, y, z]: [Either, Either, Either] = [{ n: 1 }, { n: 1.0 }, { n: 1.5 }];
  return `${out}; ${same(x.clone(), y)} ${same(x, z)}`;
}
const ALL = comptime all();
function main(): void {
  console.log(ALL);
}


// case: string_brand_beside_string_enum_equality
// expect: true false true
enum Lv {
  Low = "low",
  High = "high",
}
type PathTag = string & { readonly __brand: "PathTag" };
function eqTag(a: Ref<PathTag | Lv>, b: Ref<PathTag | Lv>): boolean {
  return a === b;
}
function main(): void {
  const a: PathTag | Lv = Lv.Low;
  const b: PathTag | Lv = "low" as PathTag;
  const c: PathTag | Lv = Lv.High;
  console.log(eqTag(a, b), eqTag(a, c), a === "low");
}

// case: array_and_tuple_equal_in_unions
// expect: true false false
function samePair(
  a: Ref<i64[] | string>,
  b: Ref<[i64, i64] | string>,
): boolean {
  return a === b;
}
function main(): void {
  const arr: i64[] | string = [1, 2];
  const tup: [i64, i64] | string = [1, 2];
  const diff: [i64, i64] | string = [1, 3];
  const shortArr: i64[] | string = [1];
  console.log(samePair(arr, tup), samePair(arr, diff), samePair(shortArr, tup));
}
