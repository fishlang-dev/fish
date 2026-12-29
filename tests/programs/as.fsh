// case: as_non_number
// 'as' converts only between numbers so far.
function main() {
  const x = 1.5
  print(x as boolean)
}
// error: 'number' can't be converted to 'boolean' with 'as', since neither fits the other
// case: as_numbers
// 'as' converts between numbers as Rust's does: truncating or extending integers, rounding
// floats toward zero and saturating, and turning booleans and enum members into numbers.
enum Color { Red = 2, Green = 7 }
function main() {
  const big = 300
  print(300 as u8, big as u8, -1 as u32, -1 as u64, 200 as i8)
  const f = 2.9
  const nan: number = 0 / 0
  print(f as i32, -2.9 as i32, 1e20 as i32, -1e20 as i32, nan as i32, -5.5 as u8)
  print(true as i64, false as u8, Color.Green as i64, Color.Red as number)
  const small: u8 = 250
  print(small as i64 + 10, small as f32 / 3, (7 as number) / 2, 3.75 as f32)
  const q: f32 = 0.1
  print(q as number, 1 as i64 as number)
}
// expect: 44 44 4294967295 18446744073709551615 -56
// expect: 2 -2 2147483647 -2147483648 0 0
// expect: 1 0 7 2
// expect: 260 83.333336 3.5 3.75
// expect: 0.10000000149011612 1
// case: as_angle_numbers
// `<T>x` is the older spelling of `x as T`, binding as a prefix operator does.
class Box { n: i64 = 300 }
function main() {
  const f = 2.9
  const b = new Box()
  print(<u8>300, <i32>f, <i64>true, <u8>b.n, <number><i64>7 / 2)
}
// expect: 44 2 1 44 3.5
// case: as_angle_union
// It narrows and widens unions, and `<const>` keeps literal types, as `as` does.
function describe(v: string | i64): string {
  if (typeof v === "string") return (<string>v).toUpperCase()
  return `${<i64>v + 1}`
}
const KINDS = <const>["a", "b"];
type Kind = typeof KINDS[number];
function main() {
  const k: Kind = "b"
  const wide = <string | i64>"x"
  print(describe("hi"), describe(41), k, KINDS.length, describe(wide))
}
// expect: HI 42 b 2 X
// case: as_angle_error
// Its errors are `as`'s, at the assertion.
function main() {
  const x = 1.5
  print(<boolean>x)
}
// error: as_angle_error.fsh:4:9: error[E0111]: 'number' can't be converted to 'boolean' with 'as', since neither fits the other

// case: as_union_converts_its_numbers
// A cast of a union to a number converts whichever number it holds, as a cast of it alone does.
// expect: 7 9 8
// expect: 7 -1 44
// expect: 3 2 40 -5
// expect: 4 200 0.5
// expect: 8 12 6
// expect: 41 42
// expect: 5 6 true
type Percent = i32 & Range<0, 100>;
type Meters = Brand<i32, "Meters">;
enum Color {
  Red = 3,
  Blue = 4,
}

function wide(u: i32 | null, k: i64): i64 {
  return (u ?? k) as i64;
}

function refined(u: Percent | null, k: i64): i64 {
  return (u ?? k) as i64;
}

function small(x: i32 | i64 | string): u8 {
  return x === "" ? 0 : (x as i64 as u8);
}

function narrower(x: i32 | i64): i16 {
  return x as i16;
}

function whole(x: i64 | f64 | bigint | string | null): i64 {
  return x as i64;
}

function real(x: Color | u8 | f64 | string): f64 {
  return x as f64;
}

function meters(x: Meters | i64 | null): i32 {
  return (x as Meters) as i32;
}

function show(n: Ref<i64>): i64 {
  return n;
}

function lent(x: Ref<i32 | i64 | string>): i64 {
  return show(x as i64);
}

function made(n: i64): string | bigint | i64 {
  return n > 1 ? BigInt(40 + n) : n === 1 ? 41 : `text${n}`;
}

function kept(x: i64 | i32 | boolean): i64 | boolean {
  return typeof x === "boolean" ? x : (x as i64);
}

const FIXED: i64 = comptime whole(6.5);

function main(): void {
  console.log(wide(7, 9), wide(null, 9), refined(8 as Percent, 9));
  console.log(narrower(7 as i32), narrower(65535), small(300));
  console.log(whole(3), whole(2.9), whole(40n), whole(-5));
  console.log(real(Color.Blue), real(200 as u8), real(0.5));
  console.log(meters(8 as Meters), meters(12), FIXED);
  console.log(made(1) as i64, made(2) as i64);
  console.log(lent(5 as i32), kept(6 as i32), kept(true));
}

// case: as_union_stops_at_text
// expect: 5
// panic: 'as i64' failed: union held another member
function whole(x: i32 | i64 | string): i64 {
  return x as i64;
}

function main(): void {
  console.log(whole(5 as i32));
  console.log(whole(`text${process.argv.length}`));
}

// case: as_union_refinement_converts_nothing
// A refinement checks the member it is of: 2.5 made 2 first would pass a check it fails itself.
// expect: 7
// panic: 'as i64 & Range<0, 100>' failed: union held another member
type Percent = i64 & Range<0, 100>;

function percent(x: Percent | f64): i64 {
  return x as Percent;
}

function main(): void {
  console.log(percent(7 as Percent));
  console.log(percent(2.5));
}

// case: as_union_stops_at_boolean
// expect: 5
// panic: 'as i64' failed: union held another member
function whole(x: i32 | i64 | boolean): i64 {
  return x as i64;
}

function main(): void {
  console.log(whole(5 as i32));
  console.log(whole(process.argv.length > 0));
}

// case: as_union_stops_at_absent
// error: 'as i64' failed: union held another member
function whole(x: i32 | i64 | null): i64 {
  return x as i64;
}

function main(): void {
  console.log(comptime whole(null));
}

// case: as_union_unlike_member
// error: 'number | string' can't be converted to 'i64' with 'as', since neither fits the other
function whole(x: f64 | string): i64 {
  return x as i64;
}

function main(): void {
  console.log(whole(1.5));
}

// case: as_choice_literal_beside_text
// A literal chosen inside another choice, or cast to a union, is the number type the cast names.
// expect: 3 4 5
// expect: 4 x
// expect: 4 x 4 4
// expect: 1.5 x
type Small = u8 & Range<0, 100>;

function inner(u: u8 | null, k: boolean): u8 {
  return (u ?? (k ? 4 : "x")) as u8;
}

function outer(u: u8 | null, k: boolean, d: boolean, s: string): u8 {
  return (d ? (u ?? 5) : k ? 4 : s) as u8;
}

function member(c: boolean, u: u8 | string): u8 | string {
  return (c ? 4 : u) as u8 | string;
}

function nested(u: u8 | null, k: boolean, s: string): u8 | string {
  return (u ?? (k ? 4 : s)) as u8 | string;
}

function alone(k: boolean): u8 {
  return (k ? 4 : "x") as u8;
}

function refined(u: Small | null, k: boolean): Small {
  return (u ?? (k ? 4 : "x")) as Small;
}

function real(c: boolean, s: string): f32 | string {
  return (c ? 1.5 : s) as f32 | string;
}

function main(): void {
  console.log(inner(3, true), inner(null, true), outer(null, true, true, "x"));
  console.log(member(true, "x"), member(false, "x"));
  console.log(nested(null, true, "x"), nested(null, false, "x"), alone(true), refined(null, true));
  console.log(real(true, "x"), real(false, "x"));
}

// case: as_union_into_union_converts
// A union with one number type takes any number as that type, and keeps its other members.
// expect: 3 null 4 -1
// expect: 44 abcabc abcabc
// expect: 4 x 2 7
// expect: 5 null
type Mixed = i32 | i64 | f64 | string | null;

function whole(x: i32 | i64 | null): i64 | null {
  return x as i64 | null;
}

function byte(x: u8 | i64 | string): u8 | string {
  return x as u8 | string;
}

function chosen(x: Mixed): i64 | string | null {
  return x as i64 | string | null;
}

const FIVE: i64 | null = comptime whole(5 as i32);
const NONE: i64 | null = comptime whole(null);

function main(): void {
  console.log(whole(3), whole(null), whole(4 as i32), whole(-1 as i32));
  const s = "abc".repeat(2);
  console.log(byte(300), byte(s), chosen(s));
  console.log(chosen(4 as i32), chosen("x"), chosen(2.9), chosen(7));
  console.log(FIVE, NONE);
}

// case: as_union_into_union_still_stops
// expect: 4
// panic: 'as i64 | null' failed: union held another member
function whole(x: i32 | i64 | string | null): i64 | null {
  return x as i64 | null;
}

function main(): void {
  console.log(whole(4 as i32));
  console.log(whole("4"));
}

// case: as_union_into_two_number_types
// error: 'i32 | i64 | string | u8' may hold a 'i64', which 'as' can't make one of 'i32 | u8'; cast to one number type
function pick(c: boolean, u: u8 | i32 | string): u8 | i32 {
  return (c ? 4 : u) as u8 | i32;
}

function main(): void {
  console.log(pick(true, "x"));
}

// case: as_union_bigint_into_brand
// error: may hold a 'bigint', which 'as' can't make one of
type UserId = Brand<i64, "UserId">;

function id(x: bigint | UserId): UserId {
  return x as UserId;
}

function main(): void {
  console.log(id(4n) as i64);
}

// case: as_union_into_literals_and_a_number
// A number converts to the target's number type beside an enum's members or number literals too.
// expect: 7 2.5 3 7
// expect: 1 9 44
// expect: 3
enum A {
  X = 1,
  Y = 7,
}

@noPanic
function real(x: A | i32 | f64): A | f64 {
  return x as A | f64;
}

function byte(x: 1 | 2 | i32 | u8): 1 | 2 | u8 {
  return x as 1 | 2 | u8;
}

function shown(x: A | f64): string {
  return `${x as f64}`;
}

const THREE: string = comptime shown(real(3 as i32));

function main(): void {
  console.log(real(A.Y), real(2.5), real(3 as i32), real(7 as i32));
  console.log(byte(1), byte(9 as u8), byte(300 as i32));
  console.log(THREE);
}

// case: as_union_into_literals_and_a_number_stops
// expect: 3
// panic: failed: union held another member
enum A {
  X = 1,
  Y = 7,
}

function real(x: A | i32 | f64 | null): A | f64 {
  return x as A | f64;
}

function main(): void {
  console.log(real(3 as i32));
  console.log(real(null));
}

// case: as_temporary_never_copied
// A fresh value cast to some of its union's members hands over the one it holds, dropped once.
// expect: 5
// expect: drop one
// expect: one
// expect: true
// expect: drop two
// expect: 1
// expect: drop three
// expect: true false
// expect: drop four
enum Level {
  Low = 1,
  High = 7,
}

type Kind = Level | i32 | f64 | Res;

class Res {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log(`drop ${this.name}`);
  }
}

class Holder {
  constructor(public held: Level | f64 | Res) {}
}

function made(name: string): Kind {
  return name === "" ? (5 as i32) : new Res(name);
}

function shown(x: Level | f64 | Res): string {
  return x instanceof Res ? x.name : `${x as f64}`;
}

function lent(x: Ref<Level | f64 | Res>): boolean {
  return x instanceof Res;
}

function stored(name: string): void {
  const xs = [made(name) as Level | f64 | Res];
  console.log(xs.length);
}

function chosen(name: string, c: boolean): void {
  const a = (c ? made(name) : 1.5) as Level | f64 | Res;
  const h = new Holder(made("") as Level | f64 | Res);
  console.log(a instanceof Res, h.held instanceof Res);
}

function main(): void {
  console.log(shown(made("") as Level | f64 | Res));
  console.log(shown(made("one") as Level | f64 | Res));
  console.log(lent(made("two") as Level | f64 | Res));
  stored("three");
  chosen("four", true);
}

// case: as_temporary_never_copied_beside_text
// Text read as an enum's member is released, and the value beside it is moved.
// expect: a
// expect: true
// expect: drop one
enum Letter {
  A = "a",
  B = "b",
}

type Name = Brand<string, "Name">;

class Res {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log(`drop ${this.name}`);
  }
}

function made(name: string): Letter | Name | Res | f64 {
  return name === "" ? ("a".repeat(1) as Name) : new Res(name);
}

function main(): void {
  const a = made("") as Letter | Res | f64;
  if (!(a instanceof Res)) console.log(a);
  const b = made("one") as Letter | Res | f64;
  console.log(b instanceof Res);
}

// case: as_temporary_never_copied_stops
// A cast that panics drops what the casts before it took, once.
// expect: drop one
// panic: failed: union held another member
enum Level {
  Low = 1,
  High = 7,
}

class Res {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log(`drop ${this.name}`);
  }
}

function made(name: string): Level | i32 | f64 | Res | null {
  return name === "" ? null : new Res(name);
}

function both(a: Level | f64 | Res, b: Level | f64 | Res): boolean {
  return a instanceof Res && b instanceof Res;
}

function main(): void {
  console.log(
    both(made("one") as Level | f64 | Res, made("") as Level | f64 | Res),
  );
}

// case: as_temporary_never_copied_read_as_less
// An instance with a disposer read as fewer fields is dropped whole, and one moved beside it isn't.
// expect: a
// expect: drop box one
// expect: one
// expect: res
// expect: drop two
enum Letter {
  A = "a",
  B = "b",
}

type Name = Brand<string, "Name">;
type Named = { name: string };

class Res {
  id: string;
  constructor(id: string) {
    this.id = id;
  }
  [Symbol.dispose](): void {
    console.log(`drop ${this.id}`);
  }
}

class Box {
  name: string;
  size: i64 = 1;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log(`drop box ${this.name}`);
  }
}

function made(i: i64): Letter | Name | Named | Res | Box {
  return i === 0 ? Letter.A : i === 1 ? new Box("one") : new Res("two");
}

function show(i: i64): void {
  const k = made(i) as Letter | Named | Res;
  console.log(k instanceof Res ? "res" : typeof k === "object" ? k.name : k);
}

function main(): void {
  for (let i = 0; i < 3; i++) show(i);
}

// case: as_temporary_part_of_disposer
// What a disposer runs on can't give up a field that is never copied.
// error: which keeps only some fields of a value that is never copied
enum Letter {
  A = "a",
  B = "b",
}

type Name = Brand<string, "Name">;

class Res {
  id: string = "r";
  [Symbol.dispose](): void {
    console.log(`drop ${this.id}`);
  }
}

class Box {
  held: Res = new Res();
  size: i64 = 1;
  [Symbol.dispose](): void {
    console.log("drop box");
  }
}

type Holder = { held: Res };

function made(i: i64): Letter | Name | Box | Holder {
  return i === 0 ? Letter.A : i === 1 ? new Box() : { held: new Res() };
}

function main(): void {
  const k = made(1) as Letter | Holder;
  console.log(typeof k === "object");
}

// case: as_moved_out_drops_the_rest
// A cast that moves its operand out of a variable, a parameter, a field, a temporary's field or an
// awaited value drops the fields its type leaves out, once.
// expect: drop local.b
// expect: local true
// expect: drop local.a
// expect: drop param.b
// expect: param true
// expect: drop param.a
// expect: drop field.b
// expect: field true
// expect: drop field.a
// expect: drop temp.b
// expect: temp true
// expect: drop temp.a
// expect: drop chain.b
// expect: chain midchain
// expect: drop chain.a
// expect: drop loop0.a
// expect: drop loop0.b
// expect: drop loop1.b
// expect: loop object
// expect: drop loop1.a
// expect: drop awaited.b
// expect: awaited true
// expect: drop awaited.a
class Res {
  id: string;
  constructor(id: string) {
    this.id = id;
  }
  [Symbol.dispose](): void {
    console.log(`drop ${this.id}`);
  }
}

class Mid {
  a: Res;
  b: Res;
  name: string;
  constructor(n: string) {
    this.a = new Res(`${n}.a`);
    this.b = new Res(`${n}.b`);
    this.name = `mid${n}`;
  }
}

enum A {
  X = 1,
  Y = 7,
}

type HasA = { a: Res; name: string };
type Kept = A | f64 | HasA;
type All = Kept | Mid | null;

function mk(n: string): All {
  return n === "" ? 4.5 : new Mid(n);
}

class Holder {
  v: All;
  w: i64 = 1;
  constructor(n: string) {
    this.v = new Mid(n);
  }
}

function local(): void {
  const z = mk("local");
  const w = z as Kept;
  console.log("local", typeof w === "object");
}

function param(z: All): void {
  const w = z as Kept;
  console.log("param", typeof w === "object");
}

function field(): void {
  const h = new Holder("field");
  const w = h.v as Kept;
  console.log("field", typeof w === "object");
}

function temp(): void {
  const w = new Holder("temp").v as Kept;
  console.log("temp", typeof w === "object");
}

function chain(): void {
  const z = mk("chain");
  const w = (z as Kept) as HasA;
  console.log("chain", w.name);
}

function loop(): void {
  for (let i = 0; i < 2; i++) {
    const z = mk(`loop${i}`);
    if (i === 0) continue;
    const w = z as Kept;
    console.log("loop", typeof w);
  }
}

async function later(n: string): Promise<All> {
  await sleep(1);
  return mk(n);
}

async function awaited(): Promise<void> {
  const w = (await later("awaited")) as Kept;
  await sleep(1);
  console.log("awaited", typeof w === "object");
}

async function main(): Promise<void> {
  local();
  param(mk("param"));
  field();
  temp();
  chain();
  loop();
  await awaited();
}

// case: as_moved_out_stops
// A cast of a variable that fails leaves it whole, to be dropped once.
// expect: drop a
// expect: drop b
// panic: 'as i64 | { a: Res }' failed: union held another member
class Res {
  id: string;
  constructor(id: string) {
    this.id = id;
  }
  [Symbol.dispose](): void {
    console.log(`drop ${this.id}`);
  }
}

class Mid {
  a: Res = new Res("p");
  b: Res = new Res("q");
}

type HasA = { a: Res };

function mk(i: i64): HasA | i64 | Mid | [Res, Res] {
  return i === 0 ? new Mid() : [new Res("a"), new Res("b")];
}

function main(): void {
  const z = mk(1);
  const w = z as HasA | i64;
  console.log(typeof w === "object");
}

// case: as_moved_out_disposer
// A bound instance read as fewer fields can't give up one that is never copied.
// error: which keeps only some fields of a value that is never copied
enum Letter {
  A = "a",
  B = "b",
}

type Name = Brand<string, "Name">;

class Res {
  id: string = "r";
  [Symbol.dispose](): void {
    console.log(`drop ${this.id}`);
  }
}

class Box {
  held: Res = new Res();
  size: i64 = 1;
  [Symbol.dispose](): void {
    console.log("drop box");
  }
}

type Holder = { held: Res };

function made(i: i64): Letter | Name | Box | Holder {
  return i === 0 ? Letter.A : i === 1 ? new Box() : { held: new Res() };
}

function main(): void {
  const z = made(1);
  const k = z as Letter | Holder;
  console.log(typeof k === "object");
}

// case: as_member_that_fits
// A cast takes a member that fits its type, not only one named in it: made, bound, lent or read.
// expect: made 0 plain
// expect: bound plain
// expect: one plain plain plain plain
// expect: drop res
// expect: made 1 res
// expect: bound res
// expect: drop res
// expect: one res res res res
// expect: drop res
// expect: made 2 bare
// expect: bound bare
// expect: one bare bare bare bare
// expect: made 3 4
class Plain {
  n: string;
  k: i64 = 3;
  constructor(n: string) {
    this.n = n;
  }
}

class Res {
  n: string = "res";
  k: i64 = 3;
  [Symbol.dispose](): void {
    console.log(`drop ${this.n}`);
  }
}

type Named = { n: string };

function mk(i: i64): Named | i64 | Plain | Res | null {
  return i === 0
    ? new Plain("plain")
    : i === 1
      ? new Res()
      : i === 2
        ? { n: "bare" }
        : i;
}

function look(x: Ref<Named>): string {
  return x.n;
}

function text(x: Named | i64): string {
  return typeof x === "object" ? x.n : `${x + 1}`;
}

function main(): void {
  for (let i = 0; i < 4; i++) {
    const made = text(mk(i) as Named | i64);
    console.log("made", i, made);
    if (i === 3) continue;
    const z = mk(i);
    const r: Ref<Named> = z as Named;
    const seen = [(z as Named).n, look(z as Named), r.n].join(" ");
    const b = z as Named | i64;
    console.log("bound", text(b));
    console.log("one", seen, (mk(i) as Named).n);
  }
}

// case: as_member_that_fits_at_comptime
// expect: [ 'bare', 'plain', '4' ]
// expect: [ 'bare', 'plain', '4' ]
class Plain {
  n: string = "plain";
  k: i64 = 3;
}

type Named = { n: string };

function mk(i: i64): Named | i64 | Plain | null {
  return i === 0 ? { n: "bare" } : i === 1 ? new Plain() : 4;
}

function text(i: i64): string {
  const x = mk(i) as Named | i64;
  return typeof x === "object" ? x.n : `${x}`;
}

function all(): string[] {
  return [text(0), text(1), text(2)];
}

const ALL = comptime all();

function main(): void {
  console.log(ALL);
  console.log(all());
}

// case: as_member_that_fits_narrowed_out
// A check that leaves one member still changes it where it lives, whatever else would fit it.
// expect: changed
class Plain {
  n: string = "plain";
  k: i64 = 3;
}

type Named = { n: string };

function main(): void {
  let z: Named | Plain | null = { n: "bare" };
  if (z !== null && !(z instanceof Plain)) z.n = "changed";
  if (z !== null) console.log(z.n);
}

// case: as_member_that_fits_several
// A member that fits two of the cast's members and is neither could be read as either.
// error: type 'Row' fits more than one member of '{ error: string } | { name: string }'
class Row {
  name: string = "ann";
  error: string = "";
}

type Ok = { name: string };
type Err = { error: string };

function load(): Row | Ok | Err | null {
  return new Row();
}

function main(): void {
  const r = load() as Ok | Err;
  console.log("name" in r);
}

// case: as_member_named_and_fitting_another
// One of the cast's own members stays itself, though it fits another.
// expect: row ann
class Row {
  name: string = "ann";
  error: string = "";
}

type Ok = { name: string };

function load(): Row | Ok | null {
  return new Row();
}

function main(): void {
  const r = load() as Row | Ok;
  console.log(r instanceof Row ? "row" : "ok", r.name);
}

// case: as_bound_union_through_bang
// expect: drop bang.b
// expect: bang true
// expect: drop bang.a
class Res {
  id: string;
  constructor(id: string) {
    this.id = id + "-a name long enough for the heap";
  }
  [Symbol.dispose](): void {
    console.log("drop " + this.id.split("-")[0]);
  }
}
class Mid {
  a: Res;
  b: Res;
  name: string;
  constructor(n: string) {
    this.a = new Res(n + ".a");
    this.b = new Res(n + ".b");
    this.name = "mid" + n;
  }
}
enum A {
  X = 1,
  Y = 7,
}
type HasA = { a: Res; name: string };
type T = A | f64 | HasA;
type F = T | i32 | Mid | null;
function mk(n: string): F {
  return n === "" ? 4.5 : new Mid(n);
}
function bang(): void {
  const z = mk("bang");
  const w = z! as T;
  console.log("bang", typeof w === "object");
}
function main(): void {
  bang();
}
