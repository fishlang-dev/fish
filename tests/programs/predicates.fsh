// case: predicates_classes
class Fish {
  fins: i64;
  constructor(fins: i64) { this.fins = fins; }
}
class Bird {
  wings: i64;
  constructor(wings: i64) { this.wings = wings; }
}
function isFish(pet: Ref<Fish | Bird>): pet is Fish {
  return pet instanceof Fish;
}
function describe(pet: Fish | Bird): string {
  if (isFish(pet)) return `fish with ${pet.fins} fins`;
  return `bird with ${pet.wings} wings`;
}
function main(): void {
  console.log(describe(new Fish(4)), describe(new Bird(2)));
  const pet: Fish | Bird = new Bird(3);
  if (!isFish(pet)) console.log(pet.wings);
  console.log(isFish(pet) ? pet.fins : pet.wings);
}
// expect: fish with 4 fins bird with 2 wings
// expect: 3
// expect: 3

// case: predicates_primitives
function isText(x: string | i64 | null): x is string {
  return typeof x === "string";
}
function main(): void {
  const values: (string | i64 | null)[] = ["fin", 7, null];
  for (const v of values) {
    if (isText(v) && v.length > 2) console.log(v.toUpperCase());
    else console.log("not text");
  }
}
// expect: FIN
// expect: not text
// expect: not text

// case: predicates_method
class Shelf {
  isBook(item: string | i64): item is string {
    return typeof item === "string";
  }
}
function main(): void {
  const shelf = new Shelf();
  const item: string | i64 = "dune";
  if (shelf.isBook(item)) console.log(item.length);
}
// expect: 4

// case: predicates_not_a_parameter
function bad(x: string | i64): y is string {
  return true;
}
function main(): void {}
// error: a type predicate names one of the function's parameters, and 'y' isn't one

// case: predicates_unassignable
function bad(x: string | i64): x is boolean {
  return true;
}
function main(): void {}
// error: a type predicate's type must be assignable to its parameter's type, and 'boolean' isn't a 'i64 | string'

// case: predicates_asserts_is
function assertText(x: string | i64): asserts x is string {
  if (typeof x !== "string") panic("not text");
}
function main(): void {
  const x: string | i64 = "dune";
  assertText(x);
  console.log(x.toUpperCase());
}
// expect: DUNE

// case: predicates_asserts_condition
function check(cond: boolean, message: string): asserts cond {
  if (!cond) panic(message);
}
function main(): void {
  const v: string | i64 = 7;
  check(typeof v === "number", "not a number");
  console.log(v + 1);
}
// expect: 8

// case: predicates_asserts_method
class Guard {
  present(x: string | null): asserts x is string {
    if (x === null) panic("missing");
  }
}
function main(): void {
  const g = new Guard();
  const name: string | null = "fin";
  g.present(name);
  console.log(name.length);
}
// expect: 3

// case: predicates_asserts_failing
function check(cond: boolean, message: string): asserts cond {
  if (!cond) panic(message);
}
function main(): void {
  const v: string | i64 = "seven";
  check(typeof v === "number", "not a number");
  console.log(v + 1);
}
// panic: not a number

// case: predicates_asserts_lying_is
function assertText(x: string | i64): asserts x is string {}
function main(): void {
  const x: string | i64 = 3;
  assertText(x);
  console.log(x.length);
}
// panic: the type predicate 'assertText' said 'x' is 'string', but it holds a 'i64'

// case: predicates_asserts_lying_condition
function holds(c: boolean): asserts c {}
function main(): void {
  const x: string | i64 = 3;
  holds(typeof x === "string");
  console.log(x.length);
}
// panic: the assertion function 'holds' returned, but 'c' is false

// case: predicates_asserts_not_boolean
function present(x: string | null): asserts x {}
function main(): void {}
// error: 'asserts x' needs 'x' to be a 'boolean', as a condition is; write 'asserts x is T' to say what type it holds

// case: predicates_asserts_async
async function ready(x: boolean): asserts x {}
function main(): void {}
// error: an assertion function can't be async or a generator

// case: predicates_lying_true
class Fish {
  fins: i64;
  constructor(fins: i64) { this.fins = fins; }
}
function isFish(p: Ref<Fish | string>): p is Fish {
  return true;
}
function main(): void {
  const p: Fish | string = "hello there";
  if (isFish(p)) console.log(p.fins);
}
// panic: the type predicate 'isFish' said 'p' is 'Fish', but it holds a 'string'

// case: predicates_lying_false
function isText(x: string | i64): x is string {
  return false;
}
function main(): void {
  const x: string | i64 = "dune";
  if (!isText(x)) console.log(x + 1);
}
// panic: the type predicate 'isText' said 'x' is not 'string', but it holds a 'string'

// case: predicates_lying_about_a_long_type
type Wide = { alpha: i64; bravo: i64; charlie: i64; delta: i64; echo: i64; foxtrot: i64; golf: i64; hotel: i64; india: i64; juliet: i64; kilo: i64; lima: i64; mike: i64; november: i64; oscar: i64; papa: i64; quebec: i64; romeo: i64; sierra: i64; tango: i64; uniform: i64; victor: i64; whiskey: i64; xray: i64; yankee: i64; zulu: i64 };
function isText(_x: Ref<string | Wide>): _x is string {
  return true;
}
function main(): void {
  const x: string | Wide = { alpha: 1, bravo: 2, charlie: 3, delta: 4, echo: 5, foxtrot: 6, golf: 7, hotel: 8, india: 9, juliet: 10, kilo: 11, lima: 12, mike: 13, november: 14, oscar: 15, papa: 16, quebec: 17, romeo: 18, sierra: 19, tango: 20, uniform: 21, victor: 22, whiskey: 23, xray: 24, yankee: 25, zulu: 26 };
  if (isText(x)) console.log(x.length);
}
// panic: but it holds a '{ alpha: i64; bravo: i64; charlie: i64;
// panic: xray: i64; yankee: i64; zulu: i64...'

// case: predicates_lying_null_release
// mode: release
class Item {
  id: i64;
  constructor(id: i64) { this.id = id; }
}
function present(x: Ref<Item> | null): x is Ref<Item> {
  return true;
}
function main(): void {
  const r: Ref<Item> | null = null;
  if (present(r)) console.log(r.id);
}
// panic: the type predicate 'present' said 'r' is 'Ref<Item>', but it holds a 'null'

// case: predicates_lying_number
function isNum(x: i128 | bigint | u128): x is i128 {
  return typeof x === "number";
}
function main(): void {
  const big: u128 = 340282366920938463463374607431768211455;
  const vs: (i128 | bigint | u128)[] = [1n, 5 as i128, big];
  for (const v of vs) {
    if (isNum(v)) console.log("num", v + 1);
  }
}
// expect: num 6
// panic: the type predicate 'isNum' said 'v' is 'i128', but the number it holds has no exact 'i128', as it is a 'u128'

// case: predicates_honest_both_ways
function isText(x: string | i64 | boolean): x is string {
  return typeof x === "string";
}
function show(x: string | i64 | boolean): void {
  if (!isText(x)) {
    console.log("other", x);
    return;
  }
  console.log("text", x.length);
}
function main(): void {
  show("dune");
  show(3);
  show(true);
  const y: string | i64 | boolean = 7;
  console.log(isText(y) && y.length > 2, isText(y) ? y : "no");
}
// expect: text 4
// expect: other 3
// expect: other true
// expect: false no

// case: predicates_on_fields_and_literals
function isText(x: string | i64): x is string {
  return typeof x === "string";
}
class Holder {
  value: string | i64;
  constructor(value: string | i64) { this.value = value; }
  check(): boolean { return isText(this.value); }
}
function main(): void {
  const h = new Holder("fin");
  if (isText(h.value)) console.log("field");
  if (isText("lit")) console.log("literal");
  console.log(h.check());
}
// expect: field
// expect: literal
// expect: true

// case: predicates_field_of_literals_and_a_brand
// expect: 0 1
type Id = Brand<usize, "Id">;
type T = "bigint" | "boolean" | Id;
function isId(t: T): t is Id { return typeof t !== "string"; }
function rec(t: Id): usize { return t + 1; }
function f(t: T): usize {
  const l = { type: t, name: "x" };
  return isId(l.type) && rec(l.type) > 1 ? 1 : 0;
}
function main() {
  console.log(f("bigint"), f(4 as Id));
}

// case: predicates_no_about_a_brand_sharing_its_base
// expect: a other other
type A = Brand<usize, "A">;
type B = Brand<usize, "B">;
type T = "none" | A | B;
function isA(t: T): t is A {
  return t !== "none" && (t as usize) < 10;
}
function f(t: T): string {
  if (isA(t)) return "a";
  return "other";
}
function main() {
  console.log(f(5 as A), f(50 as B), f("none"));
}

// case: predicate_narrower_than_field
type F = { kind: "function"; macro: boolean; body: i64[] | undefined }
type G = F & { body: i64[] }
type C = { kind: "class"; name: string }
type S = { kind: "declare"; body: F | C } | { kind: "export"; body: F | C } | { kind: "let" }

function has(f: Ref<F>): f is G { return f.body !== undefined; }

function go(s: S): i64 {
  if (s.kind === "export" && s.body.kind === "function" && has(s.body)) {
    if (s.body.macro) return 2;
    return 3;
  }
  return 0;
}

function main() {
  console.log(go({ kind: "export", body: { kind: "function", macro: true, body: [1] } }))
}
// expect: 2

// case: predicates_filter_arrow
function main(): void {
  const names: (string | null)[] = ["ada", null, "grace", null];
  const present = names.filter((x): x is string => x !== null);
  const upper: string[] = present.map((x) => x.toUpperCase());
  console.log(upper.join(","));
  console.log(present.length);
}
// expect: ADA,GRACE
// expect: 2

// case: predicates_filter_named
function isCount(x: i64 | string | null): x is i64 {
  return typeof x === "number";
}
function main(): void {
  const mixed: (i64 | string | null)[] = [3, "four", null, 5];
  const counts: i64[] = mixed.filter(isCount);
  let total = 0;
  for (const n of counts) total += n;
  console.log(total);
}
// expect: 8

// case: predicates_filter_keeps_a_union
function main(): void {
  const mixed: (i64 | string | boolean)[] = [1, "two", true, 3];
  const kept: (i64 | string)[] = mixed.filter((x): x is i64 | string => typeof x !== "boolean");
  console.log(kept.length);
}
// expect: 3

// case: predicates_find_arrow
function main(): void {
  const values: (string | i64)[] = [4, "fin", 9];
  const found = values.find((x): x is string => typeof x === "string");
  if (found !== null) console.log(found.length);
  const last = values.findLast((x): x is i64 => typeof x === "number");
  if (last !== null) console.log(last + 1);
}
// expect: 3
// expect: 10

// case: predicates_every_and_some_take_predicates
function main(): void {
  const values: (string | null)[] = ["a", "b"];
  console.log(values.every((x): x is string => x !== null));
  console.log(values.some((x): x is null => x === null));
}
// expect: true
// expect: false

// case: predicates_callback_unassignable
function main(): void {
  const values: (string | null)[] = ["a"];
  const bad = values.filter((x): x is i64 => true);
  console.log(bad.length);
}
// error: a type predicate's type must be assignable to its parameter's type, and 'i64' isn't a 'null | string'

// case: predicates_callback_not_a_parameter
function main(): void {
  const values: (string | null)[] = ["a"];
  const bad = values.filter((x): y is string => true);
  console.log(bad.length);
}
// error: a type predicate names one of the function's parameters, and 'y' isn't one

// case: predicates_filter_lying
function main(): void {
  const values: (string | null)[] = ["a", null];
  const kept = values.filter((x): x is string => true);
  console.log(kept.length);
}
// panic: the type predicate given to 'filter' said an element is a 'string', but it is a 'null'

// case: predicates_find_lying
function main(): void {
  const values: (string | i64)[] = [7];
  const found = values.find((x): x is string => true);
  console.log(found === null);
}
// panic: the type predicate given to 'find' said an element is a 'string', but it is a 'i64'

// case: predicates_stored_arrow_narrows
function main(): void {
  const isText = (x: string | i64): x is string => typeof x === "string";
  const v: string | i64 = "dune";
  if (isText(v)) console.log(v.length);
}
// expect: 4

// case: predicates_this_on_a_union
class Fish {
  fins: i64;
  constructor(fins: i64) { this.fins = fins; }
  isFish(): this is Fish { return true; }
}
class Bird {
  wings: i64;
  constructor(wings: i64) { this.wings = wings; }
  isFish(): this is Fish { return false; }
}
function describe(pet: Fish | Bird): string {
  if (pet.isFish()) return `fish with ${pet.fins} fins`;
  return `bird with ${pet.wings} wings`;
}
function main(): void {
  console.log(describe(new Fish(4)), describe(new Bird(2)));
  const pet: Fish | Bird = new Bird(3);
  if (!pet.isFish()) console.log(pet.wings);
  console.log(pet.isFish() ? pet.fins : pet.wings);
  if (pet.isFish() && pet.fins > 1) console.log("many fins");
  else console.log("no fins");
}
// expect: fish with 4 fins bird with 2 wings
// expect: 3
// expect: 3
// expect: no fins

// case: predicates_this_on_a_field
class Fish {
  fins: i64;
  constructor(fins: i64) { this.fins = fins; }
  isFish(): this is Fish { return true; }
}
class Bird {
  wings: i64;
  constructor(wings: i64) { this.wings = wings; }
  isFish(): this is Fish { return false; }
}
class Tank {
  pet: Fish | Bird;
  constructor(pet: Fish | Bird) { this.pet = pet; }
}
function main(): void {
  const tank = new Tank(new Fish(6));
  if (tank.pet.isFish()) console.log(tank.pet.fins);
}
// expect: 6

// case: predicates_this_lying_true
class Fish {
  fins: i64;
  constructor(fins: i64) { this.fins = fins; }
  isFish(): this is Fish { return true; }
}
class Bird {
  wings: i64;
  constructor(wings: i64) { this.wings = wings; }
  isFish(): this is Fish { return true; }
}
function main(): void {
  const pet: Fish | Bird = new Bird(3);
  if (pet.isFish()) console.log(pet.fins);
}
// panic: the type predicate 'Bird.isFish' said 'pet' is 'Fish', but it holds a 'Bird'

// case: predicates_this_lying_false
class Fish {
  fins: i64;
  constructor(fins: i64) { this.fins = fins; }
  isFish(): this is Fish { return false; }
}
class Bird {
  wings: i64;
  constructor(wings: i64) { this.wings = wings; }
  isFish(): this is Fish { return false; }
}
function main(): void {
  const pet: Fish | Bird = new Fish(3);
  if (!pet.isFish()) console.log(pet.wings);
}
// panic: the type predicate 'Fish.isFish' said 'pet' is not 'Fish', but it holds a 'Fish'

// case: predicates_this_disagreeing
// Members that don't all say `this is T` give a plain boolean.
class Fish {
  isFish(): this is Fish { return true; }
}
class Bird {
  isFish(): boolean { return false; }
}
function main(): void {
  const pet: Fish | Bird = new Bird();
  console.log(pet.isFish());
}
// expect: false

// case: predicates_this_on_a_function
function bad(x: i64): this is string {
  return x > 0;
}
function main(): void {
  console.log(bad(1));
}
// error: a 'this' type predicate is written on a method, which has a 'this'

// case: predicates_asserts_this
class Fish {
  check(): asserts this is Fish {}
}
function main(): void {
  new Fish().check();
}
// error: 'asserts this' type predicates are not supported yet

// case: predicates_filter_returned_wider
function isText(x: string | i64 | null): x is string {
  return typeof x === "string";
}
function texts(values: (string | i64 | null)[]): (string | i64 | null)[] {
  return values.filter((x) => isText(x));
}
function main(): void {
  const kept = texts(["a", 1, null, "b"]);
  console.log(kept.length);
  const all: (string | i64)[] = ["c", 2];
  const wide: (string | i64)[] = all.filter((x): x is string => typeof x === "string");
  console.log(wide.length);
}
// expect: 2
// expect: 1

// case: predicates_of_another_brand
// What a type predicate answers is known only as it runs, whatever type it is called with.
type Email = string & { readonly __brand: "Email" };
type Short = string & { readonly __short: "Short" };
function isShort(s: string): s is Short {
  return s.length < 5;
}
function ran(s: string): boolean {
  console.log("ran", s);
  return true;
}
function mustBeShort(s: string): asserts s is Short {
  if (s.length > 4) panic("long");
}
function holds(c: boolean): asserts c {
  if (!c) panic("no");
}
function branches(e: Email): string {
  let out = "";
  if (isShort(e)) out += `if ${e}`;
  else out += `else ${e}`;
  out += isShort(e) ? " yes" : " no";
  if (!isShort(e) || out === "") return `${out} long ${e}`;
  return `${out} short ${e.length}`;
}
function looped(e: Email): i64 {
  let n = 0;
  while (isShort(e) && n < 3) n++;
  for (let i = 0; isShort(e) && i < 2; i++) n += 10;
  do {
    n += 100;
  } while (isShort(e) && n < 300);
  return n;
}
function switched(e: Email): string {
  switch (true) {
    case isShort(e):
      return `s${e}`;
    default:
      return `l${e}`;
  }
}
function captured(e: Email, xs: string[]): boolean {
  return isShort(e) && xs.some((x) => x === e);
}
function checked<T>(v: T | null): string {
  return typeof v === "string" && isShort(v) && ran(v) ? "s" : "l";
}
function main(): void {
  const short = "a@b" as Email;
  const long = "a@bcdef" as Email;
  // expect: ran a@b
  // expect: true false
  console.log(isShort(short) && ran(short), isShort(long) && ran(long));
  // expect: ran a@b
  // expect: true true
  console.log(!isShort(short) || ran(short), !isShort(long) || ran(long));
  // expect: if a@b yes short 3
  console.log(branches(short));
  // expect: else a@bcdef no long a@bcdef
  console.log(branches(long));
  // expect: 323 100
  console.log(looped(short), looped(long));
  // expect: sa@b la@bcdef
  console.log(switched(short), switched(long));
  // expect: true false
  console.log(captured(short, ["a@b"]), captured(long, ["a@bcdef"]));
  // expect: ran a@b
  // expect: s l l
  console.log(checked<Email>(short), checked<Email>(long), checked<i64>(3));
  mustBeShort(short);
  holds(isShort(short));
  // expect: ran a@b
  ran(short);
}

// case: predicates_of_another_number_brand
type Positive = i64 & { readonly __p: "Positive" };
type Even = i64 & { readonly __e: "Even" };
function isEven(n: i64): n is Even {
  return n % 2 === 0;
}
function named(n: Positive): string {
  if (isEven(n)) return `even ${n}`;
  return `odd ${n}`;
}
function main(): void {
  // expect: even 4 odd 5
  console.log(named(4 as Positive), named(5 as Positive));
}

// case: predicates_of_a_wider_type
// A predicate may say no of a value whose type is one of its own.
type Email = string & { readonly __brand: "Email" };
function isSmall(s: string): s is string {
  return s.length < 5;
}
function size(e: Email): string {
  if (isSmall(e)) return "small";
  return `large ${e}`;
}
function letter(k: "a" | "b"): string {
  return isSmall(k) ? `small ${k}` : "large";
}
function isLetter(s: string): s is "x" {
  return s === "a";
}
function main(): void {
  // expect: small large a@bcdef
  console.log(size("a@b" as Email), size("a@bcdef" as Email));
  // expect: small a
  console.log(letter("a"));
  const k: "a" | "b" = ["a"].length > 0 ? "a" : "b";
  // expect: said yes
  console.log(isLetter(k) ? "said yes" : "said no");
}

// case: predicates_over_a_bounded_parameter
// A side that a type argument leaves nothing for checks as the definition did, and never runs.
class A {
  x: i64 = 1;
  items: string[] = ["p"];
}
class B {
  tags: string[] = ["t"];
}
type Left = { k: "a"; x: i64 };
type Right = { k: "b"; y: string };
function isA(v: Ref<A | B>): v is A {
  return v instanceof A;
}
function isLeft(v: Ref<Left | Right>): v is Left {
  return v.k === "a";
}
function isNumber(v: string | i64): v is i64 {
  return typeof v === "number";
}
function isB(v: "a" | "b"): v is "b" {
  return v === "b";
}
function onlyB(v: "b"): string {
  return `only ${v}`;
}
function owned<T extends A | B>(v: T): i64 {
  if (isA(v)) return v.x;
  return 0;
}
function each<T extends A | B>(v: Ref<T>): string {
  if (!isA(v)) return v.tags.join();
  return v.items.map((s) => s + "!").join();
}
function tagged<T extends Left | Right>(v: Ref<T>): string {
  return isLeft(v) ? `${v.x}` : v.y;
}
function doubled<T extends string | i64>(v: T): i64 {
  return isNumber(v) ? v * 2 + Math.abs(v) : 0;
}
function early<T extends string | i64>(v: T): string {
  if (!isNumber(v)) return v.toUpperCase();
  const w = v + 1;
  return `${w}`;
}
function twice<T extends string | i64>(v: T): string {
  if (isNumber(v) && !isNumber(v)) return "both";
  return isNumber(v) ? `${v * 2}` : v.trim();
}
function captured<T extends string | i64>(v: T, xs: i64[]): boolean {
  return isNumber(v) && xs.some((n) => n * v === 6);
}
function field<T extends string | i64>(o: { v: T }): i64 {
  if (isNumber(o.v)) return o.v * 2;
  return 0;
}
function literal<T extends "a" | "b">(v: T): string {
  return isB(v) ? onlyB(v) : "o";
}
function main(): void {
  // expect: 1 0
  console.log(owned<A>(new A()), owned<B>(new B()));
  // expect: p! t t
  console.log(each<A>(new A()), each<B>(new B()), each<A | B>(new B()));
  const left: Left = { k: "a", x: 4 };
  const right: Right = { k: "b", y: "q" };
  // expect: 4 q q
  console.log(
    tagged<Left>(left),
    tagged<Right>(right),
    tagged<Left | Right>(right),
  );
  // expect: 0 9 12
  console.log(doubled<string>("a"), doubled<i64>(3), doubled<string | i64>(4));
  // expect: A 4 Q
  console.log(early<string>("a"), early<i64>(3), early<string | i64>("q"));
  // expect: a 6
  console.log(twice<string>(" a"), twice<i64>(3));
  // expect: false true
  console.log(captured<string>("a", [2]), captured<i64>(3, [2]));
  // expect: 0 6
  console.log(field<string>({ v: "a" }), field<i64>({ v: 3 }));
  // expect: o only b
  console.log(literal<"a">("a"), literal<"b">("b"));
}

// case: predicates_over_a_parameter_bounded_by_brands
type Email = string & { readonly __brand: "Email" };
type Short = string & { readonly __short: "Short" };
function isShort(s: string): s is Short {
  return s.length < 5;
}
function label(s: Short): string {
  return `short ${s}`;
}
function named<T extends Email | Short>(v: T): string {
  return isShort(v) ? label(v) : `long ${v}`;
}
function main(): void {
  // expect: short a@b long a@bcdef short c
  console.log(
    named<Email>("a@b" as Email),
    named<Email>("a@bcdef" as Email),
    named<Short>("c" as Short),
  );
}

// case: predicates_lying_yes_of_a_type_argument
class A {
  x: i64 = 1;
}
class B {
  y: i64 = 2;
}
function isA(_v: Ref<A | B>): _v is A {
  return true;
}
function read<T extends A | B>(v: Ref<T>): i64 {
  return isA(v) ? v.x : 0;
}
function main(): void {
  // expect: 1
  console.log(read<A>(new A()));
  // panic: the type predicate 'isA' said 'v' is 'A', but it holds a 'B'
  console.log(read<B>(new B()));
}

// case: predicates_lying_no_of_a_type_argument
function isNumber(_v: string | i64): _v is i64 {
  return false;
}
function read<T extends string | i64>(v: T): string {
  if (!isNumber(v)) return v.toUpperCase();
  return "n";
}
function main(): void {
  // expect: A
  console.log(read<string>("a"));
  // panic: the type predicate 'isNumber' said 'v' is not 'i64', but it holds a 'i64'
  console.log(read<i64>(3));
}

// case: predicates_asserting_a_type_argument_wrongly
function mustBeNumber(_v: string | i64): asserts _v is i64 {}
function next<T extends string | i64>(v: T): i64 {
  mustBeNumber(v);
  return v + 1;
}
function main(): void {
  // expect: 4
  console.log(next<i64>(3));
  // panic: the type predicate 'mustBeNumber' said 'v' is 'i64', but it holds a 'string'
  console.log(next<string>("a"));
}

// case: predicates_after_two_null_checks
class A {
  x: i64 = 1;
}
class B {
  y: i64 = 2;
}
function isA(v: Ref<A | B>): v is A {
  return v instanceof A;
}
function isNumber(v: string | i64): v is i64 {
  return typeof v === "number";
}
function early<T extends A | B>(v: T | null): string {
  if (v === null || v === undefined) return "none";
  if (isA(v)) return `A ${v.x}`;
  return "other";
}
function nested<T extends A | B>(v: T | null): string {
  if (v !== null && v !== undefined) {
    if (isA(v)) return `A ${v.x}`;
  }
  return "other";
}
function chained<T extends string | i64>(v: T | null): i64 {
  if (v !== null && v !== undefined && isNumber(v)) return v + 1;
  return 0;
}
function looped<T extends string | i64>(vs: Ref<(T | null)[]>): i64 {
  let total: i64 = 0;
  for (const v of vs) {
    if (v === null || typeof v === "undefined") continue;
    if (isNumber(v)) total += v;
  }
  return total;
}
function apart<T extends string | i64 | boolean>(v: T): string {
  if (typeof v === "boolean") return "boolean";
  if (isNumber(v)) return `${v + 1}`;
  return v.toUpperCase();
}
function main(): void {
  // expect: A 1 other none
  console.log(early<A>(new A()), early<B>(new B()), early<A>(null));
  // expect: A 1 other other
  console.log(nested<A>(new A()), nested<B>(new B()), nested<A>(null));
  // expect: 0 4 0 6
  console.log(
    chained<string>("a"),
    chained<i64>(3),
    chained<i64>(null),
    chained<string | i64>(5),
  );
  // expect: 7 0
  console.log(looped<i64>([3, null, 4]), looped<string>(["a", null]));
  // expect: A 4 boolean 5
  console.log(
    apart<string>("a"),
    apart<i64>(3),
    apart<boolean>(true),
    apart<string | i64>(4),
  );
}

// case: predicates_before_a_null_check
function isText(v: string | i64 | null): v is string {
  return typeof v === "string";
}
function read<T extends string | i64>(v: T | null): string {
  if (isText(v)) {
    const w: string = v;
    return w.toUpperCase();
  }
  return "other";
}
function choose<T extends string | i64>(v: T | null): string {
  return isText(v) ? "text " + v : "other";
}
function same<T extends string | i64>(v: T | null, d: T): T {
  if (isText(v)) return v;
  return d;
}
function main(): void {
  // expect: AB other other
  console.log(read<string>("ab"), read<string>(null), read<i64>(3));
  // expect: AB other other
  console.log(
    read<string | i64>("ab"),
    read<string | i64>(3),
    read<string | i64>(null),
  );
  // expect: text ab other other
  console.log(
    choose<string>("ab"),
    choose<string>(null),
    choose<string | i64>(3),
  );
  // expect: ab c 4 5
  console.log(
    same<string>("ab", "c"),
    same<string>(null, "c"),
    same<i64>(3, 4),
    same<string | i64>(4, 5),
  );
}

// case: predicates_partly_true_of_a_type_argument
class A {
  x: i64 = 1;
}
class B {
  y: i64 = 2;
}
function isBig(v: Ref<A | B>): v is A {
  return v instanceof A && v.x > 1;
}
function isPositive(n: string | i64): n is i64 {
  return typeof n === "number" && n > 0;
}
function sum<T extends string | i64>(xs: Ref<T[]>): i64 {
  let total: i64 = 0;
  for (const x of xs) if (isPositive(x)) total += 1;
  return total;
}
function skipped<T extends string | i64>(xs: Ref<T[]>): i64 {
  let total: i64 = 0;
  for (const x of xs) {
    if (!isPositive(x)) continue;
    total += x;
  }
  return total;
}
function early<T extends i64 | string>(x: T): i64 {
  if (isPositive(x)) return x;
  return -1;
}
function shown<T extends string | i64>(v: T): string {
  if (isPositive(v)) return `positive ${v}`;
  const later = () => `other ${v}`;
  return later();
}
function size<T extends A | B>(v: Ref<T>): string {
  return isBig(v) ? "big" : "small";
}
function main(): void {
  // expect: 2 0
  console.log(sum<i64>([3, -2, 4]), sum<string>(["a"]));
  // expect: 7
  console.log(skipped<i64>([3, -2, 4]));
  // expect: 3 -1 -1
  console.log(early<i64>(3), early<i64>(-3), early<string>("a"));
  // expect: positive 3 other -3 other a
  console.log(shown<i64>(3), shown<i64>(-3), shown<string>("a"));
  let big = new A();
  big.x = 5;
  // expect: big small small
  console.log(size<A>(big), size<A>(new A()), size<B>(new B()));
}

// case: predicates_partly_true_read_as_another_type
function isShort(s: string | i64): s is string {
  return typeof s === "string" && s.length < 5;
}
function size<T extends string | i64>(v: T): string {
  return isShort(v) ? "short" : "other";
}
function next<T extends string | i64>(v: T): i64 {
  if (isShort(v)) return 0;
  return v + 1;
}
function main(): void {
  // expect: short other other
  console.log(size("ab"), size("abcdef"), size(3));
  // expect: 0 4
  console.log(next("ab"), next(3));
  // panic: the type predicate 'isShort' said 'v' is not 'string', but it holds a 'string'
  console.log(next("abcdef"));
}

// case: predicates_beside_a_check
// A predicate asked what a check has already answered takes nothing away from it, in either order.
class A {
  x: i64 = 1;
}
class B {
  y: string = "bee";
}
function isA(v: Ref<A | B>): v is A {
  return v instanceof A;
}
function isNum(v: string | i64): v is i64 {
  return typeof v === "number";
}
function isText(v: string | i64 | boolean): v is string {
  return typeof v === "string";
}
function checkFirst(v: Ref<A | B>): string {
  if (v instanceof A || isA(v)) return `${v.x}`;
  return v.y;
}
function checkLast(v: Ref<A | B>): string {
  if (isA(v) || v instanceof A) return `${v.x}`;
  return v.y;
}
function neither(v: string | i64): string {
  if (typeof v !== "number" && !isNum(v)) return v + "!";
  return `${v + 1}`;
}
function twice(v: string | i64): string {
  if (!isNum(v) || !isNum(v)) return v + "!";
  return `${v + 1}`;
}
function thrice(v: string | i64): string {
  if (isNum(v) || (typeof v === "number" || isNum(v))) return `${v + 1}`;
  return v + "!";
}
enum E {
  X = "x",
  Y = "y",
  Z = "z",
}
function isLate(v: E): v is E.Y | E.Z {
  return v !== E.X;
}
function isEnd(v: E): v is E.X | E.Z {
  return v !== E.Y;
}
function letter(v: E): string {
  if (isLate(v) || (isEnd(v) || v === E.Z)) return `${v}`;
  return "none";
}
function either<T extends string | i64 | boolean>(v: T): string {
  if (typeof v !== "string" || !isText(v)) return "other";
  return v + "!";
}
function main(): void {
  // expect: 1 bee 1 bee
  console.log(
    checkFirst(new A()),
    checkFirst(new B()),
    checkLast(new A()),
    checkLast(new B()),
  );
  // expect: a! 5 a! 5
  console.log(neither("a"), neither(4), twice("a"), twice(4));
  // expect: a! 5
  console.log(thrice("a"), thrice(4));
  // expect: x y z
  console.log(letter(E.X), letter(E.Y), letter(E.Z));
  // expect: a! other other
  console.log(
    either<string>("a"),
    either<i64>(4),
    either<string | boolean>(true),
  );
}

// case: predicates_after_a_check_answering_wrongly
class A {
  x: i64 = 1;
}
class B {
  y: string = "bee";
}
function isA(v: Ref<A | B>): v is A {
  return v instanceof B;
}
function f(v: Ref<A | B>): string {
  if (v instanceof A || isA(v)) return `${v.x}`;
  return v.y;
}
function main(): void {
  // expect: 1
  console.log(f(new A()));
  // panic: the type predicate 'isA' said 'v' is 'A', but it holds a 'B'
  console.log(f(new B()));
}

// case: predicates_true_of_a_member_of_a_type_argument
// A type argument that is a union may hold what the predicate says, beside `null`.
function isStr(v: Ref<unknown>): v is string {
  return typeof v === "string";
}
function f<T>(v: T | null): string {
  if (isStr(v)) return "s" + v;
  return "o";
}
function held<T>(v: T | null, d: T): T {
  if (isStr(v)) {
    let o = v;
    return o;
  }
  return d;
}
function main(): void {
  // expect: sa scd o o
  console.log(
    f<string>("a"),
    f<string | i64>("cd"),
    f<string | i64>(4),
    f<string | i64>(null),
  );
  // expect: sa o o
  console.log(f<"a" | i64>("a"), f<"a" | i64>(4), f<i64>(null));
  // expect: sa o
  console.log(f(held<"a" | i64>("a", 9)), f(held<"a" | i64>(4, 9)));
}

// case: predicates_wrong_between_brands_read_as_another_base
// A false answer about brands is checked by the member the value holds, as one without brands is.
type P = string & { readonly __p: "P" };
type Q = i64 & { readonly __q: "Q" };
type S = boolean & { readonly __s: "S" };
function isQS(v: P | Q | S): v is Q | S {
  return !(typeof v === "number" || typeof v === "boolean");
}
function text(v: P | Q | S): string {
  if (!isQS(v)) return `${v.length}`;
  return "no text";
}
function main(): void {
  console.log(text(true as S));
}
// panic: the type predicate 'isQS' said 'v' is not 'boolean & { __s: "S" } | i64 & { __q: "Q" }', but it holds a 'boolean'

// case: predicates_wrong_twice_between_brands
type P = string & { readonly __p: "P" };
type Q = i64 & { readonly __q: "Q" };
type S = boolean & { readonly __s: "S" };
function isQS(v: P | Q | S): v is Q | S {
  return !(typeof v === "number" || typeof v === "boolean");
}
function either(v: P | Q | S): string {
  return isQS(v) || !isQS(v) ? "yes" : "no";
}
function main(): void {
  console.log(either(true as S));
}
// panic: the type predicate 'isQS' said 'v' is not 'boolean & { __s: "S" } | i64 & { __q: "Q" }', but it holds a 'boolean'

// case: predicates_wrong_about_a_brand_beside_null
type Id = string & { readonly __id: "Id" };
function isId(v: Id | i64 | null): v is Id {
  return typeof v === "number";
}
function f(v: Id | i64 | null): string {
  return isId(v) ? "id" : v === null ? "null" : `${v + 1}`;
}
function main(): void {
  // expect: null
  console.log(f(null));
  console.log(f("abc" as Id));
}
// panic: the type predicate 'isId' said 'v' is not 'string & { __id: "Id" }', but it holds a 'string'

// case: predicates_between_brands_of_one_base
// Two brands of a string are one value as the program runs, so only the predicate tells them apart.
type Id = string & { readonly __id: "Id" };
type Email = string & { readonly __email: "Email" };
type Age = i64 & { readonly __age: "Age" };
function isEmail(v: Id | Email | Age): v is Email {
  return typeof v === "string" && v.includes("@");
}
function isId(v: Id | Age): v is Id {
  return typeof v === "string";
}
function kind(v: Id | Email | Age): string {
  if (isEmail(v)) return "email " + v;
  if (!isId(v)) return `age ${v + 1}`;
  return "id " + v;
}
function main(): void {
  // expect: email a@b id x7 age 31
  console.log(kind("a@b" as Email), kind("x7" as Id), kind(30 as Age));
}

// case: predicates_between_patterns
// Two patterns are one string as the program runs.
type Get = `GET ${string}`;
type Post = `POST ${string}`;
function isGet(v: Get | Post | i64): v is Get {
  return typeof v === "string" && v.startsWith("GET ");
}
function f(v: Get | Post | i64): string {
  if (isGet(v)) return "get";
  return typeof v === "string" ? v : `${v + 1}`;
}
function main(): void {
  // expect: get POST /a 4
  console.log(f("GET /a"), f("POST /a"), f(3));
}

// case: predicates_through_an_optional_reference
class A {
  x: i64 = 1;
}
class B {
  y: string = "bee";
}
function isA(v: Ref<A | B>): v is A {
  return v instanceof A;
}
function isOnlyA(v: Ref<A>): v is A {
  return v.x > 0;
}
function f(v: Ref<A | B> | null): string {
  if (v === null) return "null";
  if (isA(v)) return `${v.x}`;
  return v.y;
}
function g(v: Ref<A> | null): string {
  return v !== null && isOnlyA(v) ? `${v.x}` : "none";
}
function main(): void {
  // expect: null bee 1 none 1
  console.log(f(null), f(new B()), f(new A()), g(null), g(new A()));
}

// case: predicates_wrong_through_an_optional_reference
class A {
  x: i64 = 1;
}
class B {
  y: string = "bee";
}
function isA(v: Ref<A | B>): v is A {
  return v instanceof B;
}
function f(v: Ref<A | B> | null): string {
  if (v === null || isA(v)) return "a";
  return v.y;
}
function main(): void {
  console.log(f(new A()));
}
// panic: the type predicate 'isA' said 'v' is not 'A', but it holds a

// case: predicates_wrong_about_a_field_of_a_brand
type Id = string & { readonly __id: "Id" };
type Age = i64 & { readonly __age: "Age" };
type Named = { key: Id };
type Aged = { key: Age };
function isNamed(v: Ref<Named | Aged>): v is Named {
  return typeof v.key === "number";
}
function f(v: Named | Aged): string {
  if (!isNamed(v)) return `${v.key + 1}`;
  return "named";
}
function main(): void {
  console.log(f({ key: "abc" as Id }));
}
// panic: the type predicate 'isNamed' said 'v' is not '{ key: string & { __id: "Id" } }', but it holds a '{ key: string }'

// case: predicates_joined_to_a_typeof_check
class A {
  x: i64 = 1;
}
function isA(v: Ref<unknown>): v is A {
  return v instanceof A;
}
function isText(v: Ref<unknown>): v is string {
  return typeof v === "string";
}
function f<T>(v: T | null): string {
  if (isA(v) || typeof v === "number") {
    if (typeof v === "number") return `${v + 1}`;
    return `a${v.x}`;
  }
  return "other";
}
function g<T>(v: T | null): string {
  if (isText(v) || typeof v === "number") {
    if (typeof v !== "string") return `${v + 1}`;
    return v;
  }
  return "other";
}
function h<T>(v: T | null): string {
  return isA(v) ? `a${v.x}` : "other";
}
function main(): void {
  // expect: a1 5 6 a1 other
  console.log(
    f<A>(new A()),
    f<i64>(4),
    f<A | i64>(5),
    f<A | i64>(new A()),
    f<boolean>(true),
  );
  // expect: ab 5 6 other
  console.log(
    g<string>("ab"),
    g<i64>(4),
    g<string | i64>(5),
    g<boolean>(true),
  );
  // expect: a1 other
  console.log(h<A | i64>(new A()), h<A | i64>(4));
}

// case: predicates_then_a_check_for_null
class A {
  x: i64 = 1;
}
function isA(v: Ref<unknown>): v is A {
  return v instanceof A;
}
function isText(v: Ref<unknown>): v is string {
  return typeof v === "string";
}
function f<T extends string | A>(v: T | null): string {
  if (isA(v) && v !== null) return `a${v.x}`;
  if (isText(v)) {
    if (v !== null) return `${v.length}`;
  }
  return "other";
}
function g(v: string | A | null): string {
  return v instanceof A && v !== null ? `a${v.x}` : "other";
}
function h<T extends string | i64 | A>(v: T | null): string {
  if (typeof v === "number" || v !== null) {
    if (isA(v) || v !== null) return typeof v === "number" ? "number" : "other";
  }
  return "null";
}
function main(): void {
  // expect: 1 other a1 a1
  console.log(f<string>("s"), f<string>(null), f<A>(new A()), f<A | string>(new A()));
  // expect: a1 other
  console.log(g(new A()), g("s"));
  // expect: other number null
  console.log(h<string | i64 | A>("s"), h<string | i64 | A>(4), h<i64>(null));
}

// case: predicates_joined_to_an_instanceof_check
class A {
  x: i64 = 1;
}
class B {
  y: string = "bee";
}
function isB(v: Ref<unknown>): v is B {
  return v instanceof B;
}
function f<T extends A | B>(v: T | null): string {
  if (v instanceof A || isB(v)) {
    if (isB(v)) return v.y;
    return `a${v.x}`;
  }
  return "null";
}
function g<T extends string | i64>(v: T | null, or: T): T {
  if (typeof v === "string") return v.length > 1 ? v : or;
  if (typeof v === "number") return v;
  return or;
}
function main(): void {
  // expect: a1 null bee a1 bee
  console.log(
    f<A>(new A()),
    f<A>(null),
    f<B>(new B()),
    f<A | B>(new A()),
    f<A | B>(new B()),
  );
  // expect: ab c 4 5
  console.log(
    g<string>("ab", "c"),
    g<string>("a", "c"),
    g<i64>(4, 5),
    g<i64>(null, 5),
  );
}

// case: brand_beside_enum_unknown
// A number brand's guard that says no about an enum's member, which an unknown holds as a number
// where the program also asks it for the literal 1.
enum Code {
  Ok = 1,
  Bad = 2,
}
type Port = number & { readonly __b: "Port" };

function use(c: Code): string {
  return c === Code.Bad ? "bad" : `ok ${c}`;
}

function isPort(v: Ref<unknown>): v is Port {
  return typeof v === "number" && v > 1000;
}

function isOne(v: Ref<unknown>): v is 1 {
  return v === 1;
}

function isEither(v: Ref<unknown>): v is Port | Code {
  return typeof v === "number";
}

function byPort(v: Ref<Port | Code>): string {
  if (isPort(v)) return `port ${v}`;
  return use(v);
}

function inField(o: Ref<{ f: unknown }>): string {
  if (!isEither(o.f)) return "neither";
  if (isPort(o.f)) return `port ${o.f}`;
  return use(o.f);
}

function generic<T extends Port | Code>(v: Ref<T>): string {
  return isPort(v) ? "port" : "code";
}

function main(): void {
  const xs: unknown[] = [Code.Ok, Code.Bad, 8080 as Port];
  for (const v of xs)
    if (isEither(v)) {
      console.log(byPort(v), generic(v));
    }
  console.log(inField({ f: Code.Bad }), inField({ f: 8080 as Port }));
  console.log(isOne(xs[0]!));
}
// expect: ok 1 code
// expect: bad code
// expect: port 8080 port
// expect: bad port 8080
// expect: true

// case: brand_beside_literals_unknown
// The same beside number literals, one or several, and beside another brand.
type Port = number & { readonly __b: "Port" };
type Pin = number & { readonly __b: "Pin" };

function isPort(v: Ref<unknown>): v is Port {
  return typeof v === "number" && v > 1000;
}

function one(v: Ref<Port | 7>): string {
  return isPort(v) ? `port ${v}` : `seven ${v}`;
}

function some(v: Ref<Port | 1 | 5>): string {
  if (isPort(v)) return `port ${v}`;
  return v === 5 ? "five" : `one ${v}`;
}

function isFew(v: Ref<unknown>): v is 1 | 5 {
  return v === 1 || v === 5;
}

function few(v: Ref<Port | 1 | 5>): string {
  if (!isFew(v)) return `port ${v}`;
  return v === 5 ? "five" : `one ${v}`;
}

function pin(v: Ref<Port | Pin>): string {
  return isPort(v) ? `port ${v}` : `pin ${v}`;
}

function isOne(v: Ref<unknown>): v is Port | 7 {
  return typeof v === "number";
}

function isSome(v: Ref<unknown>): v is Port | 1 | 5 {
  return typeof v === "number";
}

function main(): void {
  const xs: unknown[] = [7, 8080 as Port];
  for (const v of xs) if (isOne(v)) console.log(one(v));
  const ys: unknown[] = [1, 5, 8080 as Port];
  for (const v of ys) if (isSome(v)) console.log(some(v), few(v));
  console.log(pin(7 as Pin), pin(8080 as Port));
}
// expect: seven 7
// expect: port 8080
// expect: one 1 one 1
// expect: five five
// expect: port 8080 port 8080
// expect: pin 7 port 8080

// case: brand_beside_enum_neither
// A value the answer leaves no member for: not a Port, says the guard, and no Code either.
// panic: the type predicate 'isPort' said 'v' is not 'number & { __b: "Port" }', but it holds a 'number'
enum Code {
  Ok = 1,
  Bad = 2,
}
type Port = number & { readonly __b: "Port" };

function isPort(v: Ref<unknown>): v is Port {
  return typeof v === "number" && v > 1000;
}

function name(v: Ref<Port | Code>): string {
  if (isPort(v)) return "port";
  return `code ${v}`;
}

function main(): void {
  console.log(name(500 as Port));
}

// case: brand_guard_after_typeof_unknown
// An unknown found to be a number or a string is still that when a brand's guard says no, however
// the unknown holds it.
enum Level {
  Lo = "lo",
  Hi = "hi",
}
type Port = number & { readonly __b: "Port" };
type Path = string & { readonly __b: "Path" };

function isPort(v: Ref<unknown>): v is Port {
  return typeof v === "number" && v > 1000;
}

function isPath(v: Ref<unknown>): v is Path {
  return typeof v === "string" && v.startsWith("/");
}

function show(v: Ref<unknown>): string {
  if (typeof v === "number") return isPort(v) ? `port ${v}` : `number ${v}`;
  if (typeof v !== "string") return "other";
  if (isPath(v)) return `path ${v}`;
  return `string ${v}`;
}

function main(): void {
  const xs: unknown[] = [5, 0.5, 3 as i32, 7 as Port, 8080 as Port, 9000];
  for (const v of xs) console.log(show(v));
  const ys: unknown[] = [Level.Hi, "s", "/a" as Path, true];
  for (const v of ys) console.log(show(v));
}
// expect: number 5
// expect: number 0.5
// expect: number 3
// expect: number 7
// expect: port 8080
// expect: port 9000
// expect: string hi
// expect: string s
// expect: path /a
// expect: other

// case: enum_beside_integer_brand
// A brand of i64 beside a number enum is held as an i64, so an enum's member is told by its value.
enum Code {
  Ok = 1,
  Bad = 2,
}
type Port = i64 & { readonly __brand: "Port" };

function isCode(v: Ref<Port | Code>): v is Code {
  return v === Code.Ok || v === Code.Bad;
}

function isPort(v: Ref<unknown>): v is Port {
  return typeof v === "number" && v > 1000;
}

function use(c: Code): string {
  return c === Code.Bad ? "bad" : `ok ${c}`;
}

function lent(c: Ref<Code>): string {
  return c === Code.Bad ? "bad" : "ok";
}

function kept(v: Port | Code): string {
  if (!isCode(v)) return `port ${v}`;
  const c: Code = v;
  const all: Code[] = [v, Code.Ok];
  let named = new Map<string, Code>();
  named.set("a", v);
  const found = named.get("a");
  const held: { code: Code; other: Code | null } = { code: v, other: v };
  const other = held.other === null ? "none" : use(held.other);
  const last = found === undefined ? "none" : use(found);
  return `${use(c)}, ${lent(v)}, ${use(all[0]!)}, ${use(held.code)}, ${other}, ${last}`;
}

function rest(v: Ref<Port | Code>): string {
  if (isPort(v)) return `port ${v}`;
  return use(v);
}

function inField(o: Ref<{ code: Port | Code | null }>): string {
  if (o.code === null) return "null";
  if (isCode(o.code)) return use(o.code);
  return `port ${o.code}`;
}

function compared(v: Port | Code): string {
  if (v === Code.Ok) return "ok 1";
  return v !== Code.Bad ? "other" : "bad";
}

function switched(v: Port | Code): string {
  switch (v) {
    case Code.Ok:
      return "ok 1";
    case Code.Bad:
      return "bad";
    default:
      return "other";
  }
}

function generic<T extends Port | Code>(v: T): string {
  return isCode(v) ? use(v) : "port";
}

function main(): void {
  const all: (Port | Code)[] = [Code.Ok, Code.Bad, 2 as Port, 8080 as Port];
  for (const v of all) {
    console.log(kept(v));
    console.log(rest(v), inField({ code: v }), compared(v), switched(v), generic<Port | Code>(v));
  }
  console.log(inField({ code: null }));
}
// expect: ok 1, ok, ok 1, ok 1, ok 1, ok 1
// expect: ok 1 ok 1 ok 1 ok 1 ok 1
// expect: bad, bad, bad, bad, bad, bad
// expect: bad bad bad bad bad
// expect: bad, bad, bad, bad, bad, bad
// expect: bad bad bad bad bad
// expect: port 8080
// expect: port 8080 port 8080 other other port
// expect: null

// case: enum_beside_string_brand
// A brand of string beside a string enum, or beside string literals, is held as a string.
enum Level {
  Lo = "lo",
  Hi = "hi",
}
type Path = string & { readonly __brand: "Path" };

function isPath(v: Ref<unknown>): v is Path {
  return typeof v === "string" && v.startsWith("/");
}

function isLevel(v: Ref<unknown>): v is Level {
  return v === "lo" || v === "hi";
}

function isSide(v: Ref<unknown>): v is "left" | "right" {
  return v === "left" || v === "right";
}

function use(v: Level): string {
  return v === Level.Hi ? "high" : `low ${v}`;
}

function side(v: "left" | "right"): string {
  return v === "right" ? "R" : "L";
}

function byPath(v: Ref<Path | Level>): string {
  if (isPath(v)) return `path ${v}`;
  return use(v);
}

function byLevel(v: Path | Level | null): string {
  if (v === null) return "null";
  if (isLevel(v)) return use(v);
  return `path ${v}`;
}

function bySide(o: Ref<{ at: Path | "left" | "right" }>): string {
  if (isSide(o.at)) return side(o.at);
  return `path ${o.at}`;
}

function otherwise(v: Path | "left" | "right" | null): string {
  if (isPath(v) || v === null) return "other";
  const all: ("left" | "right")[] = [v];
  return side(all[0]!);
}

function main(): void {
  console.log(byPath(Level.Lo), byPath(Level.Hi), byPath("/x" as Path));
  console.log(byLevel(Level.Lo), byLevel(Level.Hi), byLevel("hi" as Path));
  console.log(byLevel("/x" as Path), byLevel(null));
  console.log(bySide({ at: "left" }), bySide({ at: "right" }), bySide({ at: "/x" as Path }));
  console.log(otherwise("left"), otherwise("right"), otherwise("/x" as Path), otherwise(null));
}
// expect: low lo high path /x
// expect: low lo high high
// expect: path /x null
// expect: L R path /x
// expect: L R other other

// case: enum_beside_brand_lies
// A guard that says yes to a value that is none of the enum's members stops the program.
enum Code {
  Ok = 1,
  Bad = 2,
}
type Port = i64 & { readonly __brand: "Port" };

function isCode(v: Ref<Port | Code>): v is Code {
  return typeof v === "number";
}

function use(c: Code): string {
  return c === Code.Bad ? "bad" : "ok";
}

function main(): void {
  const all: (Port | Code)[] = [Code.Bad, 500 as Port];
  for (const v of all) if (isCode(v)) console.log(use(v));
}
// expect: bad
// panic: the type predicate 'isCode' said 'v' is 'Code', but it holds a 'i64'

// case: string_brand_left_lies
// A guard for a brand that says no to a value of neither type stops the program too.
type Path = string & { readonly __brand: "Path" };

function isPath(v: Ref<unknown>): v is Path {
  return typeof v === "string" && v.startsWith("/");
}

function side(v: "left" | "right"): string {
  return v === "right" ? "R" : "L";
}

function main(): void {
  const all: (Path | "left" | "right")[] = ["right", "up" as Path];
  for (const v of all) if (!isPath(v)) console.log(side(v));
}
// expect: R
// panic: the type predicate 'isPath' said 'v' is not 'string & { __brand: "Path" }', but it holds a 'string'

// case: number_brand_equal_to_member
// A brand of another kind of number equals the enum's member or literal of the same value, in a
// comparison, a switch and a match, while compiling as when running.
enum Code {
  Ok = 1,
  Bad = 2,
}
type Port = number & { readonly __b: "Port" };
type Slot = u8 & { readonly __b: "Slot" };

function code(v: Port | Code): string {
  if (v === Code.Ok) return "ok";
  if (v !== Code.Bad) return "port";
  return "bad";
}

function slot(v: Slot | 1 | 2 | null): string {
  switch (v) {
    case 1:
      return "one";
    case 2:
      return "two";
    case null:
      return "null";
    default:
      return "slot";
  }
}

function matched(v: Port | Code): string {
  return match (v) {
    case Code.Ok => "ok",
    case Code.Bad => "bad",
    case _ => "port",
  };
}

function same(a: Port | Code, b: Port | Code): boolean {
  return a === b;
}

function answers(): string {
  const two: Port | Code = 2 as Port;
  const one: Slot | 1 | 2 | null = 1 as Slot;
  const codes = `${code(two)} ${code(Code.Ok)} ${code(3 as Port)}`;
  const slots = `${slot(one)} ${slot(2)} ${slot(9 as Slot)} ${slot(null)}`;
  const matches = `${matched(two)} ${matched(Code.Ok)} ${matched(2.5 as Port)}`;
  return `${codes}, ${slots}, ${matches}, ${same(two, Code.Bad)} ${same(two, Code.Ok)}`;
}

const made = comptime answers();

function main(): void {
  console.log(answers());
  console.log(made);
}
// expect: bad ok port, one two slot null, bad ok port, true false
// expect: bad ok port, one two slot null, bad ok port, true false

// case: comptime_brand_read_as_member
// A brand's value a guard finds to be an enum's member or a literal is one while compiling too.
enum Code {
  Ok = 1,
  Bad = 2,
}
type Port = number & { readonly __b: "Port" };
type Id = i64 & { readonly __b: "Id" };

function isCode(v: Ref<unknown>): v is Code {
  return v === 1 || v === 2;
}

function isBit(v: Ref<unknown>): v is 1 | 2 {
  return v === 1 || v === 2;
}

function pick(v: Port | Code): Code {
  return isCode(v) ? v : Code.Ok;
}

function pickId(v: Id | Code | null): Code | null {
  return isCode(v) ? v : null;
}

function bit(v: Port | 1 | 2): 1 | 2 | null {
  return isBit(v) ? v : null;
}

function show(v: 1 | 2 | null): string {
  return v === 2 ? "two" : v === 1 ? "one" : "null";
}

function isTwo(v: Ref<unknown>): v is 2 {
  return v === 2;
}

function only(v: Port | 2): string {
  if (!isTwo(v)) return "other";
  const two: 2 = v;
  return two === 2 ? "two" : "none";
}

const a = comptime pick(2 as Port);
const b = comptime pickId(2 as Id);
const c = comptime bit(2 as Port);
const d = comptime show(bit(1 as Port));
const e = comptime only(2 as Port);

function main(): void {
  console.log(a === Code.Bad, b === Code.Bad, show(c), d, e);
}
// expect: true true two one two

// case: comptime_brand_guard_lies
// A guard that answers wrongly while compiling is reported at its call.
type Port = number & { readonly __b: "Port" };

function isBit(v: Ref<unknown>): v is 1 | 2 {
  return typeof v === "number";
}

function bit(v: Port | 1 | 2): 1 | 2 | null {
  return isBit(v) ? v : null;
}

const a = comptime bit(500 as Port);

function main(): void {
  console.log(a);
}
// error: this comptime code panicked: the type predicate 'isBit' said 'v' is '1 | 2', but it holds a 'number'

// case: filter_brand_beside_enum
// A callback's guard finds an enum's member where a brand's value equals one, tagged or not.
enum Code {
  Ok = 1,
  Bad = 2,
}
enum Level {
  Lo = "lo",
  Hi = "hi",
}
type Port = i64 & { readonly __b: "Port" };
type Ratio = f64 & { readonly __b: "Ratio" };
type Path = string & { readonly __b: "Path" };

function isCode(v: Ref<unknown>): v is Code {
  return v === 1 || v === 2;
}

function isLevel(v: Ref<unknown>): v is Level {
  return v === "lo" || v === "hi";
}

const code = (c: Code | null): string => (c === null ? "none" : c === Code.Ok ? "ok" : "bad");
const level = (l: Level | null): string => (l === null ? "none" : l === Level.Lo ? "lo" : "hi");

function main(): void {
  const ports: (Port | Code)[] = [1 as Port, 7 as Port, Code.Bad];
  console.log(ports.filter((p) => isCode(p)).map((c) => code(c)).join());
  const ratios: (Ratio | Code | null)[] = [7.5 as Ratio, 2.0 as Ratio, Code.Ok, null];
  console.log(ratios.filter((r) => isCode(r)).map((c) => code(c)).join());
  console.log(code(ratios.find((r) => isCode(r))), code(ratios.findLast((r) => isCode(r))));
  const low = "l" + "o";
  const paths: (Path | Level)[] = [low as Path, "zz" as Path, Level.Hi];
  console.log(paths.filter((p) => isLevel(p)).map((l) => level(l)).join());
  const some: (Path | Level | null)[] = [null, "zz" as Path, low as Path, Level.Hi];
  console.log(some.filter((p) => isLevel(p)).map((l) => level(l)).join());
  console.log(level(some.find((p) => isLevel(p))));
}
// expect: ok,bad
// expect: bad,ok
// expect: bad ok
// expect: lo,hi
// expect: lo,hi
// expect: lo

// case: filter_brand_beside_enum_lies
enum Code {
  Ok = 1,
  Bad = 2,
}
type Port = i64 & { readonly __b: "Port" };

function isCode(v: Ref<unknown>): v is Code {
  return typeof v === "number";
}

function main(): void {
  const ports: (Port | Code)[] = [1 as Port, 7 as Port, Code.Bad];
  console.log(ports.filter((p) => isCode(p)));
}
// panic: the type predicate given to 'filter' said an element is a 'Code', but it is a 'i64'

// case: find_string_brand_lies
type Path = string & { readonly __b: "Path" };

function isSide(v: Ref<unknown>): v is "left" | "right" {
  return typeof v === "string";
}

function main(): void {
  const paths: (Path | "left" | "right" | null)[] = [null, "up" as Path, "left"];
  console.log(paths.find((p) => isSide(p)) === null);
}
// panic: the type predicate given to 'find' said an element is a '"left" | "right"', but it is a 'string'

// case: cast_brand_to_enum
// `as` reads a brand's value as the enum's member or literal it equals.
enum Code {
  Ok = 1,
  Bad = 2,
}
enum Level {
  Lo = "lo",
  Hi = "hi",
}
type Port = i64 & { readonly __b: "Port" };
type Slot = u8 & { readonly __b: "Slot" };
type Path = string & { readonly __b: "Path" };

const code = (c: Code): string => (c === Code.Ok ? "ok" : "bad");
const level = (l: Level): string => (l === Level.Lo ? "lo" : "hi");

function port(v: Port | Code): string {
  return `${code(v as Code)} ${(v as Code) === Code.Bad}`;
}

function slot(v: Slot | Code | null): string {
  return code(v as Code);
}

function path(ends: string): Path | Level {
  return ("l" + ends) as Path;
}

function maybe(ends: string): Path | Level | null {
  return ends === "" ? Level.Hi : (("l" + ends) as Path);
}

function answers(): string {
  return `${port(1 as Port)}, ${port(Code.Bad)}, ${slot(2 as Slot)}, ${slot(Code.Ok)}`;
}

const made = comptime answers();

function main(): void {
  console.log(answers());
  console.log(made);
  const held = path("o");
  console.log(level(held as Level), level(path("o") as Level), held);
  console.log(level(maybe("o") as Level), level(maybe("") as Level));
}
// expect: ok false, bad true, bad, ok
// expect: ok false, bad true, bad, ok
// expect: lo lo lo
// expect: lo hi

// case: cast_brand_to_enum_neither
enum Code {
  Ok = 1,
  Bad = 2,
}
type Port = i64 & { readonly __b: "Port" };

function code(v: Port | Code): Code {
  return v as Code;
}

function main(): void {
  console.log(code(7 as Port) === Code.Ok);
}
// panic: 'as Code' failed: union held another member

// case: guard_after_brand_assigned
// A guard still finds the member a brand's value equals where only the brand is left.
enum Code {
  Ok = 1,
  Bad = 2,
}
enum Level {
  Lo = "lo",
  Hi = "hi",
}
type Port = i64 & { readonly __b: "Port" };
type Ratio = f64 & { readonly __b: "Ratio" };
type Path = string & { readonly __b: "Path" };

function isCode(v: Ref<unknown>): v is Code {
  return v === 1 || v === 2;
}

function isLevel(v: Ref<unknown>): v is Level {
  return v === "lo" || v === "hi";
}

const code = (c: Code): string => (c === Code.Ok ? "ok" : "bad");

function port(v: Port | Code): string {
  let x = v;
  if (isCode(x)) x = 2 as Port;
  return isCode(x) ? code(x) : "port";
}

function ratio(v: Ratio | Code | null): string {
  let x = v;
  if (x === null) x = 1.0 as Ratio;
  return isCode(x) ? code(x) : "ratio";
}

function path(v: Path | Level): string {
  let x = v;
  if (isLevel(x)) x = "hi" as Path;
  return isLevel(x) ? (x === Level.Hi ? "hi" : "lo") : "path";
}

function only<T extends Ratio | Code>(v: T): string {
  if (isCode(v)) {
    const c: Code = v;
    return code(c);
  }
  return "ratio";
}

function main(): void {
  console.log(port(Code.Ok), port(9 as Port), ratio(null), ratio(2.5 as Ratio));
  console.log(path(Level.Lo), path("/a" as Path));
  console.log(only(1.0 as Ratio), only(2.5 as Ratio), only(Code.Bad));
}
// expect: bad port ok ratio
// expect: hi path
// expect: ok ratio bad

// case: brand_after_enum_guard
// A brand a guard finds equal to an enum's member is still the brand, and the member where one is
// wanted.
enum Code {
  Ok = 1,
  Bad = 2,
}
enum Level {
  Lo = "lo",
  Hi = "hi",
}
type Port = i64 & { readonly __b: "Port" };
type Path = string & { readonly __b: "Path" };

class Holder {
  constructor(public port: Port) {}
}

function isCode(v: Ref<unknown>): v is Code {
  return v === 1 || v === 2;
}

function isLevel(v: Ref<unknown>): v is Level {
  return v === "lo" || v === "hi";
}

const code = (c: Code): string => (c === Code.Ok ? "ok" : "bad");
const open = (p: Port): string => `port ${p}`;
const read = (p: Ref<Path>): string => `path ${p}`;

function same(v: Port): Port {
  if (isCode(v)) return v;
  return v;
}

function both(v: Port): string {
  if (!isCode(v)) return open(v);
  const list: Port[] = [v];
  const maybe: Port | null = v;
  const known = maybe !== null;
  const later = () => open(v);
  return `${code(v)} ${open(v)} ${list.length} ${known} ${later()} ${v + 1}`;
}

function path(v: Path): string {
  return isLevel(v)
    ? `${read(v)} ${v.toUpperCase()} ${v === Level.Lo}`
    : "other";
}

function held(h: Ref<Holder>): string {
  return isCode(h.port) ? open(h.port) : "other";
}

function maybe(v: Port | null): string {
  return isCode(v) ? open(v) : "other";
}

function any<T extends Port | Code>(v: T): T {
  if (isCode(v)) return v;
  return v;
}

function main(): void {
  console.log(same(2 as Port), same(7 as Port), any(2 as Port), any(Code.Ok));
  console.log(both(2 as Port), both(7 as Port));
  console.log(path(("l" + "o") as Path), path("/a" as Path));
  console.log(held(new Holder(1 as Port)), held(new Holder(9 as Port)));
  console.log(maybe(1 as Port), maybe(9 as Port), maybe(null));
}
// expect: 2 7 2 1
// expect: bad port 2 1 true port 2 3 port 7
// expect: path lo LO true other
// expect: port 1 other
// expect: port 1 other other

// case: guard_takes_more_than_its_type
// A guard may say yes to a member that isn't of its type: any number is a `number`, and a string or a
// number may equal an enum's member. Each is read as itself, or as the member it equals.
enum Level {
  Low = "low",
  High = "high",
}
enum Code {
  Ok = 1,
  Lost = 2,
}
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function isTextOrNum(v: Ref<unknown>): v is string | number {
  return typeof v === "string" || typeof v === "number";
}
function isLevelOrFlag(v: Ref<unknown>): v is Level | boolean {
  return typeof v === "boolean" || v === "low" || v === "high";
}
function isCodeOrFlag(v: Ref<unknown>): v is Code | boolean {
  return typeof v === "boolean" || v === 1 || v === 2;
}
function next(v: i64 | string): string {
  if (isNum(v)) return `num ${v + 1}`;
  return typeof v === "string" ? `text ${v}` : "none";
}
function same(v: i64): i64 {
  return isNum(v) ? v : 0;
}
function some(v: i64 | string | null): string {
  return isTextOrNum(v) ? "some" : "none";
}
function flag(v: Level | boolean): string {
  if (typeof v === "boolean") return `flag ${v}`;
  return v === Level.Low ? "Low" : "High";
}
function level(v: boolean | string): string {
  return isLevelOrFlag(v) ? flag(v) : "other";
}
function code(v: Code | boolean): string {
  if (typeof v === "boolean") return `flag ${v}`;
  return v === Code.Ok ? "Ok" : "Lost";
}
function coded(v: i64 | boolean): string {
  return isCodeOrFlag(v) ? code(v) : "other";
}
function text(v: i64 | string) {
  if (isTextOrNum(v)) return v;
  return "";
}
function all(): string {
  let out = `${next(1234567890123456788)}, ${next("a")}`;
  out += `, ${same(1234567890123456789)}`;
  out += `, ${some(3)}, ${some("b")}, ${some(null)}`;
  out += `, ${level("low")}, ${level("high")}, ${level(true)}, ${level("mid")}`;
  out += `, ${coded(2)}, ${coded(3)}, ${coded(false)}`;
  return `${out}, ${text("abc")}`;
}
function main(): void {
  console.log(all());
}
// expect: num 1234567890123456789, text a, 1234567890123456789, some, some, none, Low, High, flag true, other, Lost, other, flag false, abc

// case: guard_takes_more_than_its_type_release
// mode: release
enum Level {
  Low = "low",
  High = "high",
}
enum Code {
  Ok = 1,
  Lost = 2,
}
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function isTextOrNum(v: Ref<unknown>): v is string | number {
  return typeof v === "string" || typeof v === "number";
}
function isLevelOrFlag(v: Ref<unknown>): v is Level | boolean {
  return typeof v === "boolean" || v === "low" || v === "high";
}
function isCodeOrFlag(v: Ref<unknown>): v is Code | boolean {
  return typeof v === "boolean" || v === 1 || v === 2;
}
function next(v: i64 | string): string {
  if (isNum(v)) return `num ${v + 1}`;
  return typeof v === "string" ? `text ${v}` : "none";
}
function same(v: i64): i64 {
  return isNum(v) ? v : 0;
}
function some(v: i64 | string | null): string {
  return isTextOrNum(v) ? "some" : "none";
}
function flag(v: Level | boolean): string {
  if (typeof v === "boolean") return `flag ${v}`;
  return v === Level.Low ? "Low" : "High";
}
function level(v: boolean | string): string {
  return isLevelOrFlag(v) ? flag(v) : "other";
}
function code(v: Code | boolean): string {
  if (typeof v === "boolean") return `flag ${v}`;
  return v === Code.Ok ? "Ok" : "Lost";
}
function coded(v: i64 | boolean): string {
  return isCodeOrFlag(v) ? code(v) : "other";
}
function text(v: i64 | string) {
  if (isTextOrNum(v)) return v;
  return "";
}
function all(): string {
  let out = `${next(1234567890123456788)}, ${next("a")}`;
  out += `, ${same(1234567890123456789)}`;
  out += `, ${some(3)}, ${some("b")}, ${some(null)}`;
  out += `, ${level("low")}, ${level("high")}, ${level(true)}, ${level("mid")}`;
  out += `, ${coded(2)}, ${coded(3)}, ${coded(false)}`;
  return `${out}, ${text("abc")}`;
}
function main(): void {
  console.log(all());
}
// expect: num 1234567890123456789, text a, 1234567890123456789, some, some, none, Low, High, flag true, other, Lost, other, flag false, abc

// case: guard_takes_more_than_its_type_comptime
enum Level {
  Low = "low",
  High = "high",
}
enum Code {
  Ok = 1,
  Lost = 2,
}
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function isTextOrNum(v: Ref<unknown>): v is string | number {
  return typeof v === "string" || typeof v === "number";
}
function isLevelOrFlag(v: Ref<unknown>): v is Level | boolean {
  return typeof v === "boolean" || v === "low" || v === "high";
}
function isCodeOrFlag(v: Ref<unknown>): v is Code | boolean {
  return typeof v === "boolean" || v === 1 || v === 2;
}
function next(v: i64 | string): string {
  if (isNum(v)) return `num ${v + 1}`;
  return typeof v === "string" ? `text ${v}` : "none";
}
function same(v: i64): i64 {
  return isNum(v) ? v : 0;
}
function some(v: i64 | string | null): string {
  return isTextOrNum(v) ? "some" : "none";
}
function flag(v: Level | boolean): string {
  if (typeof v === "boolean") return `flag ${v}`;
  return v === Level.Low ? "Low" : "High";
}
function level(v: boolean | string): string {
  return isLevelOrFlag(v) ? flag(v) : "other";
}
function code(v: Code | boolean): string {
  if (typeof v === "boolean") return `flag ${v}`;
  return v === Code.Ok ? "Ok" : "Lost";
}
function coded(v: i64 | boolean): string {
  return isCodeOrFlag(v) ? code(v) : "other";
}
function text(v: i64 | string) {
  if (isTextOrNum(v)) return v;
  return "";
}
function all(): string {
  let out = `${next(1234567890123456788)}, ${next("a")}`;
  out += `, ${same(1234567890123456789)}`;
  out += `, ${some(3)}, ${some("b")}, ${some(null)}`;
  out += `, ${level("low")}, ${level("high")}, ${level(true)}, ${level("mid")}`;
  out += `, ${coded(2)}, ${coded(3)}, ${coded(false)}`;
  return `${out}, ${text("abc")}`;
}
const folded = comptime all();
function main(): void {
  console.log(folded);
}
// expect: num 1234567890123456789, text a, 1234567890123456789, some, some, none, Low, High, flag true, other, Lost, other, flag false, abc

// case: guard_number_beside_enum
// A number no member equals is never read as one of the members.
enum Code {
  Ok = 1,
  Lost = 2,
}
type Port = i64 & { readonly __b: "Port" };
function isAnyNum(v: Ref<unknown>): v is number | Code {
  return typeof v === "number";
}
function show(v: Ref<number | Code>): string {
  return JSON.stringify(v);
}
function take(v: Port | string): string {
  return isAnyNum(v) ? show(v) : "no";
}
function main(): void {
  const n: i64 = process.argv.length > 90 ? 1 : 9;
  console.log(take(n as Port));
}
// expect: 9

// case: guard_number_beside_enum_release
// mode: release
enum Code {
  Ok = 1,
  Lost = 2,
}
type Port = i64 & { readonly __b: "Port" };
function isAnyNum(v: Ref<unknown>): v is number | Code {
  return typeof v === "number";
}
function show(v: Ref<number | Code>): string {
  return JSON.stringify(v);
}
function take(v: Port | string): string {
  return isAnyNum(v) ? show(v) : "no";
}
function main(): void {
  const n: i64 = process.argv.length > 90 ? 1 : 9;
  console.log(take(n as Port));
}
// expect: 9

// case: guard_lies_folded_release
// mode: release
// A call run while compiling has its guards checked as running code does.
function isText(v: Ref<unknown>): v is string {
  return true;
}
function f(v: i64 | string): string {
  if (isText(v)) return v;
  return "n";
}
function main(): void {
  console.log(f(3));
}
// panic: the type predicate 'isText' said 'v' is 'string', but it holds a 'i64'

// case: guard_lies_comptime
function isText(v: Ref<unknown>): v is string {
  return true;
}
function f(v: i64 | string): string {
  if (isText(v)) return v;
  return "n";
}
const a = comptime f(3);
function main(): void {
  console.log(a);
}
// error: this comptime code panicked: the type predicate 'isText' said 'v' is 'string', but it holds a 'i64'

// case: assertion_lies_comptime
function check(c: boolean): asserts c {}
function f(v: i64 | null): i64 {
  check(v !== null);
  return v;
}
const a = comptime f(null);
function main(): void {
  console.log(a);
}
// error: this comptime code panicked: the assertion function 'check' returned, but 'c' is false

// case: predicate_lies_no_folded_release
// mode: release
function isShort(s: string | i64): s is string {
  return typeof s === "string" && s.length < 5;
}
function size<T extends string | i64>(v: T): string {
  return isShort(v) ? "short" : "other";
}
function next<T extends string | i64>(v: T): i64 {
  if (isShort(v)) return 0;
  return v + 1;
}
function main(): void {
  // expect: short other other
  console.log(size("ab"), size("abcdef"), size(3));
  // expect: 0 4
  console.log(next("ab"), next(3));
  // panic: the type predicate 'isShort' said 'v' is not 'string', but it holds a 'string'
  console.log(next("abcdef"));
}

// case: assertion_lies_folded_release
// mode: release
function mustBeNumber(_v: string | i64): asserts _v is i64 {}
function next<T extends string | i64>(v: T): i64 {
  mustBeNumber(v);
  return v + 1;
}
function main(): void {
  // expect: 4
  console.log(next<i64>(3));
  // panic: the type predicate 'mustBeNumber' said 'v' is 'i64', but it holds a 'string'
  console.log(next<string>("a"));
}

// case: predicate_number_converts
type W = i64 | string;
type B = i64 | number | string;
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function isInt(v: Ref<unknown>): v is i64 {
  return typeof v === "number";
}
function isShown(v: Ref<unknown>): v is number | string {
  return typeof v === "number" || typeof v === "string";
}
function half(n: number): number {
  return n / 2;
}
function twice(n: i64): i64 {
  return n * 2;
}
function lent(n: Ref<number>): number {
  return n / 4;
}
function argument(v: W): number {
  return isNum(v) ? half(v) : -1;
}
function either(v: B): number {
  return isNum(v) ? half(v) : -1;
}
function returned(v: W): number {
  if (isNum(v)) return v;
  return 0.5;
}
function assigned(v: W): number {
  let n: number = 0.25;
  if (isNum(v)) n += v;
  return n;
}
function field(v: W): number {
  if (!isNum(v)) return -1;
  const o: { n: number } = { n: v };
  return o.n + 0.5;
}
function element(v: W): number {
  if (!isNum(v)) return -1;
  const o: number[] = [v, 0.5];
  return o[0]! + o[1]!;
}
function template(v: i64 | string | null): string {
  return isShown(v) ? `<${v}> ` + v + String(v) : "null";
}
function reference(v: W): number {
  return isNum(v) ? lent(v) : -1;
}
function throughField(o: Ref<{ v: B }>): number {
  return isNum(o.v) ? lent(o.v) : -1;
}
function changed(v0: B): number {
  let v = v0;
  if (isNum(v)) v = v + 0.5;
  return typeof v === "string" ? -1 : isNum(v) ? half(v) : -2;
}
function captured(v: W): number {
  if (!isNum(v)) return -1;
  const f = (): number => half(v);
  return f();
}
function whole(v: number | string): i64 {
  return isInt(v) ? twice(v) : -1;
}
function all(): string {
  const a = `${argument(5)} ${argument("a")} ${either(5 as i64)} ${either(2.5)} ${either("a")} ${returned(5)} ${returned("a")}`;
  const b = `${assigned(7)} ${assigned("a")} ${field(3)} ${element(4)} ${reference(6)} ${throughField({ v: 6 as i64 })} ${throughField({ v: 3.0 })}`;
  const c = `${template(9007199254740993)} ${template("a")} ${template(null)} ${changed(1.5)} ${captured(11)} ${whole(4.0)} ${whole("a")}`;
  return `${a} | ${b} | ${c}`;
}
function main(): void {
  // expect: 2.5 -1 2.5 1.25 -1 5 0.5 | 7.25 0.25 3.5 4.5 1.5 1.5 0.75 | <9007199254740993> 90071992547409939007199254740993 <a> aa null 1 5.5 8 -1
  console.log(all());
}

// case: predicate_number_converts_release
// mode: release
type W = i64 | string;
type B = i64 | number | string;
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function isInt(v: Ref<unknown>): v is i64 {
  return typeof v === "number";
}
function isShown(v: Ref<unknown>): v is number | string {
  return typeof v === "number" || typeof v === "string";
}
function half(n: number): number {
  return n / 2;
}
function twice(n: i64): i64 {
  return n * 2;
}
function lent(n: Ref<number>): number {
  return n / 4;
}
function argument(v: W): number {
  return isNum(v) ? half(v) : -1;
}
function either(v: B): number {
  return isNum(v) ? half(v) : -1;
}
function returned(v: W): number {
  if (isNum(v)) return v;
  return 0.5;
}
function assigned(v: W): number {
  let n: number = 0.25;
  if (isNum(v)) n += v;
  return n;
}
function field(v: W): number {
  if (!isNum(v)) return -1;
  const o: { n: number } = { n: v };
  return o.n + 0.5;
}
function element(v: W): number {
  if (!isNum(v)) return -1;
  const o: number[] = [v, 0.5];
  return o[0]! + o[1]!;
}
function template(v: i64 | string | null): string {
  return isShown(v) ? `<${v}> ` + v + String(v) : "null";
}
function reference(v: W): number {
  return isNum(v) ? lent(v) : -1;
}
function throughField(o: Ref<{ v: B }>): number {
  return isNum(o.v) ? lent(o.v) : -1;
}
function changed(v0: B): number {
  let v = v0;
  if (isNum(v)) v = v + 0.5;
  return typeof v === "string" ? -1 : isNum(v) ? half(v) : -2;
}
function captured(v: W): number {
  if (!isNum(v)) return -1;
  const f = (): number => half(v);
  return f();
}
function whole(v: number | string): i64 {
  return isInt(v) ? twice(v) : -1;
}
function all(): string {
  const a = `${argument(5)} ${argument("a")} ${either(5 as i64)} ${either(2.5)} ${either("a")} ${returned(5)} ${returned("a")}`;
  const b = `${assigned(7)} ${assigned("a")} ${field(3)} ${element(4)} ${reference(6)} ${throughField({ v: 6 as i64 })} ${throughField({ v: 3.0 })}`;
  const c = `${template(9007199254740993)} ${template("a")} ${template(null)} ${changed(1.5)} ${captured(11)} ${whole(4.0)} ${whole("a")}`;
  return `${a} | ${b} | ${c}`;
}
function main(): void {
  // expect: 2.5 -1 2.5 1.25 -1 5 0.5 | 7.25 0.25 3.5 4.5 1.5 1.5 0.75 | <9007199254740993> 90071992547409939007199254740993 <a> aa null 1 5.5 8 -1
  console.log(all());
}

// case: predicate_number_converts_comptime
type W = i64 | string;
type B = i64 | number | string;
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function isInt(v: Ref<unknown>): v is i64 {
  return typeof v === "number";
}
function isShown(v: Ref<unknown>): v is number | string {
  return typeof v === "number" || typeof v === "string";
}
function half(n: number): number {
  return n / 2;
}
function twice(n: i64): i64 {
  return n * 2;
}
function lent(n: Ref<number>): number {
  return n / 4;
}
function argument(v: W): number {
  return isNum(v) ? half(v) : -1;
}
function either(v: B): number {
  return isNum(v) ? half(v) : -1;
}
function returned(v: W): number {
  if (isNum(v)) return v;
  return 0.5;
}
function assigned(v: W): number {
  let n: number = 0.25;
  if (isNum(v)) n += v;
  return n;
}
function field(v: W): number {
  if (!isNum(v)) return -1;
  const o: { n: number } = { n: v };
  return o.n + 0.5;
}
function element(v: W): number {
  if (!isNum(v)) return -1;
  const o: number[] = [v, 0.5];
  return o[0]! + o[1]!;
}
function template(v: i64 | string | null): string {
  return isShown(v) ? `<${v}> ` + v + String(v) : "null";
}
function reference(v: W): number {
  return isNum(v) ? lent(v) : -1;
}
function throughField(o: Ref<{ v: B }>): number {
  return isNum(o.v) ? lent(o.v) : -1;
}
function changed(v0: B): number {
  let v = v0;
  if (isNum(v)) v = v + 0.5;
  return typeof v === "string" ? -1 : isNum(v) ? half(v) : -2;
}
function whole(v: number | string): i64 {
  return isInt(v) ? twice(v) : -1;
}
function all(): string {
  const a = `${argument(5)} ${argument("a")} ${either(5 as i64)} ${either(2.5)} ${either("a")} ${returned(5)} ${returned("a")}`;
  const b = `${assigned(7)} ${assigned("a")} ${field(3)} ${element(4)} ${reference(6)} ${throughField({ v: 6 as i64 })} ${throughField({ v: 3.0 })}`;
  const c = `${template(9007199254740993)} ${template("a")} ${template(null)} ${changed(1.5)} ${whole(4.0)} ${whole("a")}`;
  return `${a} | ${b} | ${c}`;
}
const ALL = comptime all();
function main(): void {
  // expect: 2.5 -1 2.5 1.25 -1 5 0.5 | 7.25 0.25 3.5 4.5 1.5 1.5 0.75 | <9007199254740993> 90071992547409939007199254740993 <a> aa null 1 8 -1
  console.log(ALL);
}

// case: predicate_number_inexact
type W = i64 | string;
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function half(n: number): number {
  return n / 2;
}
function f(v: W): number {
  return isNum(v) ? half(v) : -1;
}
function main(): void {
  // expect: 4503599627370496
  console.log(f(9007199254740992));
  // panic: the type predicate 'isNum' said 'v' is 'number', but the number it holds has no exact 'number', as it is a 'i64'
  console.log(f(9007199254740993));
}

// case: predicate_number_inexact_release
// mode: release
type W = i64 | string;
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function half(n: number): number {
  return n / 2;
}
function f(v: W): number {
  return isNum(v) ? half(v) : -1;
}
function main(): void {
  // expect: 4503599627370496
  console.log(f(9007199254740992));
  // panic: the type predicate 'isNum' said 'v' is 'number', but the number it holds has no exact 'number', as it is a 'i64'
  console.log(f(9007199254740993));
}

// case: predicate_number_inexact_comptime
type W = i64 | string;
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function half(n: number): number {
  return n / 2;
}
function f(v: W): number {
  return isNum(v) ? half(v) : -1;
}
const A = comptime f(9007199254740993);
function main(): void {
  console.log(A);
}
// error: this comptime code panicked: the type predicate 'isNum' said 'v' is 'number', but the number it holds has no exact 'number', as it is a 'i64'

// case: predicate_integer_fraction
function isInt(v: Ref<unknown>): v is i64 {
  return typeof v === "number";
}
function twice(n: i64): i64 {
  return n * 2;
}
function f(v: number | string): i64 {
  return isInt(v) ? twice(v) : -1;
}
function main(): void {
  // expect: 8
  console.log(f(4.0));
  // panic: the type predicate 'isInt' said 'v' is 'i64', but the number it holds has no exact 'i64', as it is a 'number'
  console.log(f(4.5));
}

// case: predicate_enum_of_number
enum Level {
  Lo = 1,
  Hi = 2,
}
function isNum(v: unknown): v is number {
  return typeof v === "number";
}
function isLevel(v: unknown): v is Level {
  return v === 1 || v === 2;
}
function name(v: Level): string {
  return v === Level.Lo ? "lo" : "hi";
}
function level(v: number): string {
  return isLevel(v) ? name(v) : "no";
}
function nested(v: i64 | string): string {
  return isNum(v) && isLevel(v) ? name(v) : "no";
}
function main(): void {
  // expect: lo no lo hi no no
  console.log(
    level(1.0),
    level(2.5),
    nested(1),
    nested(2),
    nested(7),
    nested("a"),
  );
}

// case: predicate_enum_of_number_release
// mode: release
enum Level {
  Lo = 1,
  Hi = 2,
}
function isNum(v: unknown): v is number {
  return typeof v === "number";
}
function isLevel(v: unknown): v is Level {
  return v === 1 || v === 2;
}
function name(v: Level): string {
  return v === Level.Lo ? "lo" : "hi";
}
function level(v: number): string {
  return isLevel(v) ? name(v) : "no";
}
function nested(v: i64 | string): string {
  return isNum(v) && isLevel(v) ? name(v) : "no";
}
function main(): void {
  // expect: lo no lo hi no no
  console.log(
    level(1.0),
    level(2.5),
    nested(1),
    nested(2),
    nested(7),
    nested("a"),
  );
}

// case: predicate_enum_of_number_comptime
enum Level {
  Lo = 1,
  Hi = 2,
}
function isNum(v: unknown): v is number {
  return typeof v === "number";
}
function isLevel(v: unknown): v is Level {
  return v === 1 || v === 2;
}
function name(v: Level): string {
  return v === Level.Lo ? "lo" : "hi";
}
function level(v: number): string {
  return isLevel(v) ? name(v) : "no";
}
function nested(v: i64 | string): string {
  return isNum(v) && isLevel(v) ? name(v) : "no";
}
function main(): void {
  // expect: lo no lo hi no no
  console.log(
    comptime level(1.0),
    comptime level(2.5),
    comptime nested(1),
    comptime nested(2),
    comptime nested(7),
    comptime nested("a"),
  );
}

// case: predicate_lies_union_in_template
function isNum(v: Ref<unknown>): v is number {
  return true;
}
function f(v: i64 | string): string {
  return isNum(v) ? `n${v}` : "no";
}
function g(v: i64 | string): string {
  return `n${v}`;
}
function main(): void {
  // expect: n3 n3 na
  console.log(f(3), g(3), g("a"));
  // panic: the type predicate 'isNum' said 'v' is 'number', but it holds a 'string'
  console.log(f("a"));
}

// case: predicate_number_beside_brand
type Metres = number & { readonly __brand: "Metres" };
class G {
  static is(v: Ref<unknown>): v is number {
    return typeof v === "number";
  }
}
function twice(o: { v: Metres | u64 }): string {
  return G.is(o.v) ? `${o.v + o.v}` : "no";
}
function main(): void {
  // expect: 14 5
  console.log(twice({ v: 7 as u64 }), twice({ v: 2.5 as Metres }));
  // panic: the type predicate 'G.static is' said 'o.v' is 'number', but the number it holds has no exact 'number', as it is a 'u64'
  console.log(twice({ v: 9007199254740993 as u64 }));
}

// case: predicate_string_is_no_number
type Slug = string & { readonly __brand: "Slug" };
function isPart(v: Ref<unknown>): v is i64 | Slug {
  return (
    typeof v === "string" || (typeof v === "number" && Number.isInteger(v))
  );
}
function part(v: number | "lo" | "x"): i64 | Slug {
  if (isPart(v)) {
    const c: i64 | Slug = v;
    return c;
  }
  return 0;
}
function main(): void {
  // panic: the type predicate 'isPart' said 'v' is 'i64 | string & { __brand: "Slug" }', but it holds a '"x"'
  const p = part("x");
  console.log(typeof p === "number");
}

// case: predicate_two_values
// Each value is read as its own guard said, whichever of them is used first.
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function half(n: number): number {
  return n / 2;
}
function both(a: i64 | string, b: i64 | string): string {
  return isNum(a) && isNum(b) ? `${half(a)} ${half(b)}` : "no";
}
function sum(a: i64 | string, b: u8 | null): string {
  return isNum(a) && isNum(b) ? `${a + b} ${a < b}` : "no";
}
function early(a: i64 | string, b: i64 | string): number {
  if (!isNum(a)) return -1;
  if (!isNum(b)) return -2;
  return half(a) + half(b);
}
function nested(a: i64 | string, b: i32 | null, c: Ref<u8 | string>): number {
  if (isNum(a)) {
    const first = half(a);
    if (isNum(b)) {
      if (isNum(c)) return first + half(b) + half(c);
      return first + half(b);
    }
    return first;
  }
  return 0;
}
function twice(v: i64 | string): number {
  const n = isNum(v) ? half(v) : 0;
  const m = isNum(v) ? half(v) : 0;
  return isNum(v) ? half(v) + n + m : 0;
}
function again(v: i64 | string): number {
  if (!isNum(v)) return 0;
  const n = half(v);
  return isNum(v) && isNum(v) ? n + half(v) : -1;
}
function all(): string {
  let out = `${both(5, 7)}, ${both(5, "b")}, ${sum(5, 7 as u8)}, ${early(5, 6)}`;
  out += `, ${early("a", 6)}, ${early(5, "b")}`;
  out += `, ${nested(5, 3 as i32, 1 as u8)}, ${nested(5, 3 as i32, "c")}`;
  return `${out}, ${nested(5, null, "c")}, ${twice(5)}, ${twice("v")}, ${again(5)}`;
}
function main(): void {
  console.log(all());
}
// expect: 2.5 3.5, no, 12 true, 5.5, -1, -2, 4.5, 4, 2.5, 7.5, 0, 5

// case: predicate_two_values_release
// mode: release
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function half(n: number): number {
  return n / 2;
}
function both(a: i64 | string, b: i64 | string): string {
  return isNum(a) && isNum(b) ? `${half(a)} ${half(b)}` : "no";
}
function sum(a: i64 | string, b: u8 | null): string {
  return isNum(a) && isNum(b) ? `${a + b} ${a < b}` : "no";
}
function early(a: i64 | string, b: i64 | string): number {
  if (!isNum(a)) return -1;
  if (!isNum(b)) return -2;
  return half(a) + half(b);
}
function nested(a: i64 | string, b: i32 | null, c: Ref<u8 | string>): number {
  if (isNum(a)) {
    const first = half(a);
    if (isNum(b)) {
      if (isNum(c)) return first + half(b) + half(c);
      return first + half(b);
    }
    return first;
  }
  return 0;
}
function twice(v: i64 | string): number {
  const n = isNum(v) ? half(v) : 0;
  const m = isNum(v) ? half(v) : 0;
  return isNum(v) ? half(v) + n + m : 0;
}
function again(v: i64 | string): number {
  if (!isNum(v)) return 0;
  const n = half(v);
  return isNum(v) && isNum(v) ? n + half(v) : -1;
}
function all(): string {
  let out = `${both(5, 7)}, ${both(5, "b")}, ${sum(5, 7 as u8)}, ${early(5, 6)}`;
  out += `, ${early("a", 6)}, ${early(5, "b")}`;
  out += `, ${nested(5, 3 as i32, 1 as u8)}, ${nested(5, 3 as i32, "c")}`;
  return `${out}, ${nested(5, null, "c")}, ${twice(5)}, ${twice("v")}, ${again(5)}`;
}
function main(): void {
  console.log(all());
}
// expect: 2.5 3.5, no, 12 true, 5.5, -1, -2, 4.5, 4, 2.5, 7.5, 0, 5

// case: predicate_two_values_comptime
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function half(n: number): number {
  return n / 2;
}
function both(a: i64 | string, b: i64 | string): string {
  return isNum(a) && isNum(b) ? `${half(a)} ${half(b)}` : "no";
}
function sum(a: i64 | string, b: u8 | null): string {
  return isNum(a) && isNum(b) ? `${a + b} ${a < b}` : "no";
}
function early(a: i64 | string, b: i64 | string): number {
  if (!isNum(a)) return -1;
  if (!isNum(b)) return -2;
  return half(a) + half(b);
}
function nested(a: i64 | string, b: i32 | null, c: Ref<u8 | string>): number {
  if (isNum(a)) {
    const first = half(a);
    if (isNum(b)) {
      if (isNum(c)) return first + half(b) + half(c);
      return first + half(b);
    }
    return first;
  }
  return 0;
}
function twice(v: i64 | string): number {
  const n = isNum(v) ? half(v) : 0;
  const m = isNum(v) ? half(v) : 0;
  return isNum(v) ? half(v) + n + m : 0;
}
function again(v: i64 | string): number {
  if (!isNum(v)) return 0;
  const n = half(v);
  return isNum(v) && isNum(v) ? n + half(v) : -1;
}
function all(): string {
  let out = `${both(5, 7)}, ${both(5, "b")}, ${sum(5, 7 as u8)}, ${early(5, 6)}`;
  out += `, ${early("a", 6)}, ${early(5, "b")}`;
  out += `, ${nested(5, 3 as i32, 1 as u8)}, ${nested(5, 3 as i32, "c")}`;
  return `${out}, ${nested(5, null, "c")}, ${twice(5)}, ${twice("v")}, ${again(5)}`;
}
const made = comptime all();
function main(): void {
  console.log(made);
}
// expect: 2.5 3.5, no, 12 true, 5.5, -1, -2, 4.5, 4, 2.5, 7.5, 0, 5

// case: predicate_number_beside_literal
// A number beside a literal of its own kind stays itself.
type Id = i64 & { readonly __brand: "Id" };
function isZero(v: Ref<unknown>): v is 0 | number {
  return typeof v === "number";
}
function isSeven(v: Ref<unknown>): v is 7 | number {
  return typeof v === "number";
}
function isMinus(v: Ref<unknown>): v is -3 | number {
  return typeof v === "number";
}
function zero(v: 0 | number): string {
  return `${v}`;
}
function lent(v: Ref<0 | number>): string {
  return `${v}`;
}
function seven(v: 7 | number): string {
  return `${v}`;
}
function minus(v: -3 | number): string {
  return `${v}`;
}
function byZero(v: Id | 0): string {
  return isZero(v) ? `${zero(v)} ${lent(v)}` : "no";
}
function bySeven(v: Id | 7 | string): string {
  return isSeven(v) ? seven(v) : "no";
}
function byMinus(v: Id | -3): string {
  return isMinus(v) ? minus(v) : "no";
}
function alone(v: Id): string {
  return isSeven(v) ? seven(v) : "no";
}
function either(v: Id | string): string {
  return isZero(v) ? zero(v) : "no";
}
function all(): string {
  let out = `${byZero(9 as Id)}, ${byZero(0)}, ${bySeven(9 as Id)}`;
  out += `, ${bySeven(7)}, ${bySeven("s")}`;
  return `${out}, ${byMinus(9 as Id)}, ${byMinus(-3)}, ${alone(9 as Id)}, ${either(8 as Id)}`;
}
function main(): void {
  console.log(all());
}
// expect: 9 9, 0 0, 9, 7, no, 9, -3, 9, 8

// case: predicate_number_beside_literal_release
// mode: release
type Id = i64 & { readonly __brand: "Id" };
function isZero(v: Ref<unknown>): v is 0 | number {
  return typeof v === "number";
}
function isSeven(v: Ref<unknown>): v is 7 | number {
  return typeof v === "number";
}
function isMinus(v: Ref<unknown>): v is -3 | number {
  return typeof v === "number";
}
function zero(v: 0 | number): string {
  return `${v}`;
}
function lent(v: Ref<0 | number>): string {
  return `${v}`;
}
function seven(v: 7 | number): string {
  return `${v}`;
}
function minus(v: -3 | number): string {
  return `${v}`;
}
function byZero(v: Id | 0): string {
  return isZero(v) ? `${zero(v)} ${lent(v)}` : "no";
}
function bySeven(v: Id | 7 | string): string {
  return isSeven(v) ? seven(v) : "no";
}
function byMinus(v: Id | -3): string {
  return isMinus(v) ? minus(v) : "no";
}
function alone(v: Id): string {
  return isSeven(v) ? seven(v) : "no";
}
function either(v: Id | string): string {
  return isZero(v) ? zero(v) : "no";
}
function all(): string {
  let out = `${byZero(9 as Id)}, ${byZero(0)}, ${bySeven(9 as Id)}`;
  out += `, ${bySeven(7)}, ${bySeven("s")}`;
  return `${out}, ${byMinus(9 as Id)}, ${byMinus(-3)}, ${alone(9 as Id)}, ${either(8 as Id)}`;
}
function main(): void {
  console.log(all());
}
// expect: 9 9, 0 0, 9, 7, no, 9, -3, 9, 8

// case: predicate_number_beside_literal_comptime
type Id = i64 & { readonly __brand: "Id" };
function isZero(v: Ref<unknown>): v is 0 | number {
  return typeof v === "number";
}
function isSeven(v: Ref<unknown>): v is 7 | number {
  return typeof v === "number";
}
function isMinus(v: Ref<unknown>): v is -3 | number {
  return typeof v === "number";
}
function zero(v: 0 | number): string {
  return `${v}`;
}
function lent(v: Ref<0 | number>): string {
  return `${v}`;
}
function seven(v: 7 | number): string {
  return `${v}`;
}
function minus(v: -3 | number): string {
  return `${v}`;
}
function byZero(v: Id | 0): string {
  return isZero(v) ? `${zero(v)} ${lent(v)}` : "no";
}
function bySeven(v: Id | 7 | string): string {
  return isSeven(v) ? seven(v) : "no";
}
function byMinus(v: Id | -3): string {
  return isMinus(v) ? minus(v) : "no";
}
function alone(v: Id): string {
  return isSeven(v) ? seven(v) : "no";
}
function either(v: Id | string): string {
  return isZero(v) ? zero(v) : "no";
}
function all(): string {
  let out = `${byZero(9 as Id)}, ${byZero(0)}, ${bySeven(9 as Id)}`;
  out += `, ${bySeven(7)}, ${bySeven("s")}`;
  return `${out}, ${byMinus(9 as Id)}, ${byMinus(-3)}, ${alone(9 as Id)}, ${either(8 as Id)}`;
}
const made = comptime all();
function main(): void {
  console.log(made);
}
// expect: 9 9, 0 0, 9, 7, no, 9, -3, 9, 8

// case: predicate_number_no_room_to_write
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function half(n: number): number {
  return n / 2;
}
function f(given: i64 | string): number {
  let v = given;
  if (!isNum(v)) return -1;
  const h = half(v);
  // error: type 'number' is not assignable to type 'i64 | string'
  v += 1;
  return h;
}
function main(): void {
  console.log(f(5));
}

// case: predicate_number_no_room_in_field
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function half(n: number): number {
  return n / 2;
}
function f(o: Mut<{ v: i64 | string }>): number {
  if (!isNum(o.v)) return -1;
  const h = half(o.v);
  // error: type 'number' is not assignable to type 'i64 | string'
  o.v += 1;
  return h;
}
function main(): void {
  let o: { v: i64 | string } = { v: 5 };
  console.log(f(o));
}

// case: predicate_twice_reads_the_last
// An enum's member stays one under a second yes, though the first said no more than `number`.
enum Num {
  One = 1,
  Two = 2,
}
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function total(v: boolean | Num): i64 {
  let sum: i64 = 0;
  if (isNum(v)) {
    if (isNum(v)) sum += v;
  }
  return sum;
}
function main(): void {
  console.log(total(Num.Two), total(true));
}
// expect: 2 0

// case: predicate_brand_equals_enum
enum Code {
  Ok = 1,
  Lost = 2,
}
type Small = u8 & { readonly __b: "Small" };
function isAnyNum(v: Ref<unknown>): v is number | Code {
  return typeof v === "number";
}
function isOk(v: Small | null): string {
  return isAnyNum(v) ? `${v === Code.Ok}` : "no";
}
function main(): void {
  console.log(isOk(1 as u8 as Small), isOk(2 as u8 as Small), isOk(null));
}
// expect: true false no

// case: predicate_brand_equals_enum_release
// mode: release
enum Code {
  Ok = 1,
  Lost = 2,
}
type Small = u8 & { readonly __b: "Small" };
function isAnyNum(v: Ref<unknown>): v is number | Code {
  return typeof v === "number";
}
function isOk(v: Small | null): string {
  return isAnyNum(v) ? `${v === Code.Ok}` : "no";
}
function main(): void {
  console.log(isOk(1 as u8 as Small), isOk(2 as u8 as Small), isOk(null));
}
// expect: true false no

// case: predicate_largest_u128_as_single
function isSingle(v: Ref<unknown>): v is f32 {
  return typeof v === "number";
}
function text(v: u128 | string): string {
  return isSingle(v) ? `${v}` : "text";
}
function main(): void {
  console.log(text(340282366920938463463374607431768211455));
}
// panic: the type predicate 'isSingle' said 'v' is 'f32', but the number it holds has no exact 'f32', as it is a 'u128'

// case: predicate_largest_u128_as_single_release
// mode: release
function isSingle(v: Ref<unknown>): v is f32 {
  return typeof v === "number";
}
function text(v: u128 | string): string {
  return isSingle(v) ? `${v}` : "text";
}
function main(): void {
  console.log(text(340282366920938463463374607431768211455));
}
// panic: the type predicate 'isSingle' said 'v' is 'f32', but the number it holds has no exact 'f32', as it is a 'u128'

// case: predicate_largest_u128_as_single_comptime
function isSingle(v: Ref<unknown>): v is f32 {
  return typeof v === "number";
}
function text(v: u128 | string): string {
  return isSingle(v) ? `${v}` : "text";
}
const shown = comptime text(340282366920938463463374607431768211455);
function main(): void {
  console.log(shown);
}
// error: this comptime code panicked: the type predicate 'isSingle' said 'v' is 'f32', but

// case: predicate_small_integer_negated
// A `u8` has no `-v`, but the number it was told to be has.
function isWhole(v: Ref<unknown>): v is u8 {
  return typeof v === "number" && v % 1 === 0;
}
function flipped(v: number | null): string {
  if (!isWhole(v)) return "none";
  return `${-v}`;
}
function main(): void {
  console.log(flipped(2.0), flipped(0.5), flipped(null));
}
// expect: -2 none none

// case: predicate_small_integer_negated_release
// mode: release
function isWhole(v: Ref<unknown>): v is u8 {
  return typeof v === "number" && v % 1 === 0;
}
function flipped(v: number | null): string {
  if (!isWhole(v)) return "none";
  return `${-v}`;
}
function main(): void {
  console.log(flipped(2.0), flipped(0.5), flipped(null));
}
// expect: -2 none none

// case: predicate_small_integer_beside_enum
enum Level {
  Low = "low",
  High = "high",
}
function isNum(v: Ref<unknown>): v is u8 | Level {
  return typeof v === "number";
}
function flipped(v: i32 | null): string {
  return isNum(v) ? `${-v}` : "none";
}
function kind(v: u64 | u8): string {
  return isNum(v) ? `${v === 2} ${v}` : "none";
}
function main(): void {
  console.log(flipped(7), flipped(null), kind(2 as u64), kind(3 as u8));
}
// expect: -7 none true 2 false 3

// case: predicate_small_integer_beside_enum_release
// mode: release
enum Level {
  Low = "low",
  High = "high",
}
function isNum(v: Ref<unknown>): v is u8 | Level {
  return typeof v === "number";
}
function flipped(v: i32 | null): string {
  return isNum(v) ? `${-v}` : "none";
}
function kind(v: u64 | u8): string {
  return isNum(v) ? `${v === 2} ${v}` : "none";
}
function main(): void {
  console.log(flipped(7), flipped(null), kind(2 as u64), kind(3 as u8));
}
// expect: -7 none true 2 false 3

// case: predicate_number_as_brand
type Count = Brand<i64, "Count">;
type Small = Brand<u8, "Small">;
function isCount(v: Ref<unknown>): v is Count {
  return typeof v === "number";
}
function isSmall(v: Ref<unknown>): v is Small {
  return typeof v === "number";
}
function next(v: Count): i64 {
  return v + 1;
}
function count(v: i32 | i64 | number | null): string {
  return isCount(v) ? `${next(v)} ${-v}` : "none";
}
function small(v: u8 | u64): string {
  return isSmall(v) ? `${v} ${v === 2}` : "none";
}
function main(): void {
  console.log(count(7 as i32), count(8), count(9.0), count(null));
  console.log(small(2 as u64), small(3 as u8));
}
// expect: 8 -7 9 -8 10 -9 none
// expect: 2 true 3 false

// case: predicate_number_as_brand_release
// mode: release
type Count = Brand<i64, "Count">;
type Small = Brand<u8, "Small">;
function isCount(v: Ref<unknown>): v is Count {
  return typeof v === "number";
}
function isSmall(v: Ref<unknown>): v is Small {
  return typeof v === "number";
}
function next(v: Count): i64 {
  return v + 1;
}
function count(v: i32 | i64 | number | null): string {
  return isCount(v) ? `${next(v)} ${-v}` : "none";
}
function small(v: u8 | u64): string {
  return isSmall(v) ? `${v} ${v === 2}` : "none";
}
function main(): void {
  console.log(count(7 as i32), count(8), count(9.0), count(null));
  console.log(small(2 as u64), small(3 as u8));
}
// expect: 8 -7 9 -8 10 -9 none
// expect: 2 true 3 false

// case: predicate_number_past_brand
type Count = Brand<i64, "Count">;
type Small = Brand<u8, "Small">;
function isCount(v: Ref<unknown>): v is Count {
  return typeof v === "number";
}
function isSmall(v: Ref<unknown>): v is Small {
  return typeof v === "number";
}
function next(v: Count): i64 {
  return v + 1;
}
function count(v: i32 | i64 | number | null): string {
  return isCount(v) ? `${next(v)} ${-v}` : "none";
}
function small(v: u8 | u64): string {
  return isSmall(v) ? `${v} ${v === 2}` : "none";
}
function main(): void {
  console.log(count(1), small(300 as u64));
}
// panic: the type predicate 'isSmall' said 'v' is

// case: predicate_number_past_brand_release
// mode: release
type Count = Brand<i64, "Count">;
type Small = Brand<u8, "Small">;
function isCount(v: Ref<unknown>): v is Count {
  return typeof v === "number";
}
function isSmall(v: Ref<unknown>): v is Small {
  return typeof v === "number";
}
function next(v: Count): i64 {
  return v + 1;
}
function count(v: i32 | i64 | number | null): string {
  return isCount(v) ? `${next(v)} ${-v}` : "none";
}
function small(v: u8 | u64): string {
  return isSmall(v) ? `${v} ${v === 2}` : "none";
}
function main(): void {
  console.log(count(1), small(300 as u64));
}
// panic: the type predicate 'isSmall' said 'v' is

// case: predicate_number_beside_strings
type Es = "lo" | "hi";
function isByte(v: Ref<unknown>): v is u8 | Es {
  return v === "lo" || v === "hi" || (typeof v === "number" && v < 256);
}
function isWhole(v: Ref<unknown>): v is i64 | Es {
  return v === "lo" || v === "hi" || (typeof v === "number" && v % 1 === 0);
}
function name(v: u8 | Es): string {
  return typeof v === "string" ? v : `num ${v}`;
}
function byte(v: number | string): string {
  return isByte(v) ? name(v) : "other";
}
function whole(v: number | string): string {
  return isWhole(v) ? `<${v}>` : "other";
}
function all(): string {
  return `${byte(5.0)} ${byte("lo")} ${whole(5.0)}`;
}
const CT = comptime all();
function main(): void {
  console.log(byte(5.0), byte("lo"), byte("x"), whole(5.0), whole("hi"));
  console.log(CT);
}
// expect: num 5 lo other <5> <hi>
// expect: num 5 lo <5>

// case: comptime_union_f32_text
function plus(v: f32 | string): string {
  return "" + v;
}
function grown(v: f32 | string): string {
  let s = "<";
  s += v;
  s += `${v}`;
  return s;
}
function told(v: f32 | string): string {
  return String(v);
}
function first(vs: (f32 | string)[]): string {
  return vs[0]! + "!";
}
function all(): string {
  return `${plus(0.1)} ${grown(0.1)} ${told(0.1)} ${first([0.1 as f32])} ${plus("x")}`;
}
const CT = comptime all();
function main(): void {
  console.log(all());
  console.log(CT);
}
// expect: 0.1 <0.10.1 0.1 0.1! x
// expect: 0.1 <0.10.1 0.1 0.1! x

// case: predicate_number_beside_literal_past
type Size = u8 | 300 | "lo";
function isSize(v: Ref<unknown>): v is Size {
  return v === "lo" || v === 300 || (typeof v === "number" && v < 256);
}
function show(v: Size): string {
  return `<${v}>`;
}
function f(v: number | string): string {
  return isSize(v) ? show(v) : "no";
}
function g(v: i64 | string): string {
  if (isSize(v)) return show(v);
  return "no";
}
function pick(v: number | string): Size {
  return isSize(v) ? v : "lo";
}
type Small = Brand<u8, "Small">;
enum Big {
  A = 300,
  B = 301,
}
function isKnown(v: Ref<unknown>): v is Small | Big {
  return v === 300 || v === 301 || (typeof v === "number" && v < 256);
}
function known(v: number | string): string {
  if (!isKnown(v)) return "no";
  const kept: Small | Big = v;
  return `${kept}`;
}
const CT: Size = comptime pick(300.0);
const KNOWN = comptime known(301.0);
function main(): void {
  console.log(f(5.0), f(300.0), f("lo"), f("hi"), g(5), g(300), g(301));
  console.log(pick(300.0), pick(7.0), CT, show(CT));
  console.log(known(300.0), known(301.0), known(9.0), known(302.0), KNOWN);
}
// expect: <5> <300> <lo> no <5> <300> no
// expect: 300 7 300 <300>
// expect: 300 301 9 no 301

// case: guard_no_right_comptime
enum Es {
  Lo = "lo",
  Hi = "hi",
}
function isSmall(v: Ref<unknown>): v is u8 | 1 | 2 {
  return typeof v === "number";
}
function isPart(v: Ref<unknown>): v is u8 | Es {
  return typeof v === "number";
}
// A bigint equals no number, so a no about one is right.
function big(v: u8 | 1 | 2 | bigint): string {
  return isSmall(v) ? `${v === 2}` : "big";
}
function text(v: u8 | "a" | "lo"): string {
  return isPart(v) ? `${v + 1}` : "text";
}
const a = comptime big(1n);
const b = comptime big(2);
const c = comptime text("lo");
const d = comptime text(3 as u8);
function main(): void {
  // expect: big true text 4
  console.log(a, b, c, d);
  // expect: big true text 4
  console.log(big(1n), big(2), text("lo"), text(3 as u8));
}

// case: guard_leaves_nothing_compared
enum Es {
  Lo = "lo",
  Hi = "hi",
}
function isPart(v: Ref<unknown>): v is u8 | Es {
  return typeof v === "number";
}
function f(v: i32 | i64): string {
  if (isPart(v)) return `${v === 0.5}`;
  return "no";
}
const a = comptime f(2);
function main(): void {
  console.log(a);
}
// error: this comparison appears to be unintentional because the types 'u8' and 'number' have no overlap

// case: guard_leaves_nothing_negated_comptime
enum En {
  One = 1,
  Two = 2,
}
function isEn(v: Ref<unknown>): v is En {
  return typeof v === "number";
}
function f(v: u64 | string): string {
  if (!isEn(v)) return "no";
  return `${-v}`;
}
const a = comptime f(1 as u64);
function main(): void {
  console.log(a);
}
// error: this comptime code panicked: the type predicate 'isEn' said 'v' is 'En', but it holds a 'string | u64'

// case: guard_single_comptime
function isSingle(v: Ref<unknown>): v is f32 {
  return typeof v === "number";
}
function half(x: f32): f32 {
  return x / 2;
}
function f(v: number | string): string {
  return isSingle(v) ? `${half(v)}` : "text";
}
const a = comptime f(0.5);
const b = comptime f("a");
function main(): void {
  // expect: 0.25 text
  console.log(a, b);
}

// case: guard_single_inexact_comptime
function isSingle(v: Ref<unknown>): v is f32 {
  return typeof v === "number";
}
function half(x: f32): f32 {
  return x / 2;
}
function f(v: number | string): string {
  return isSingle(v) ? `${half(v)}` : "text";
}
const a = comptime f(0.1);
function main(): void {
  console.log(a);
}
// error: this comptime code panicked: the type predicate 'isSingle' said 'v' is 'f32', but

// case: guard_no_keeps_other_numbers
function isAge(v: Ref<unknown>): v is number {
  return typeof v === "number" && v >= 0 && v < 150;
}
function isByte(v: Ref<unknown>): v is u8 {
  return typeof v === "number" && v >= 0 && v < 100;
}
function isLow(v: Ref<unknown>): v is i32 {
  return typeof v === "number" && v < 100;
}
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
class Span {
  constructor(
    public lo: number,
    public hi: number,
  ) {}
  has(v: Ref<unknown>): v is number {
    return typeof v === "number" && v >= this.lo && v <= this.hi;
  }
}
function half(v: number): number {
  return v / 2;
}
function byte(v: u8): string {
  return `b${v}`;
}
function low(v: i32): string {
  return `l${v}`;
}
function plain(v: i64 | string): number {
  return isAge(v) ? half(v) : -1;
}
function early(v: i64 | string): string {
  if (!isAge(v)) return typeof v === "string" ? `s${v.length}` : `n${v + 1}`;
  return `${half(v)}`;
}
function small(v: i64 | string): string {
  return isByte(v) ? byte(v) : `no${v}`;
}
function wide(v: u16 | string): string {
  return isLow(v) ? low(v) : `no${v}`;
}
function within(s: Ref<Span>, v: i64 | string): string {
  return s.has(v) ? `${half(v)}` : "out";
}
function ands(v: i64 | string): string {
  if (typeof v !== "string" && isAge(v) && half(v) > 1) return `${half(v)}`;
  if (!isAge(v) || half(v) < 1) return `no${v}`;
  return "one";
}
function twice(v: i64 | string): string {
  if (isNum(v)) return isAge(v) ? `${half(v)}` : `old${half(v)}`;
  return `${v}`;
}
function first(xs: Ref<(i64 | string)[]>): number {
  let i: usize = 0;
  while (i < xs.length) {
    const x = xs[i]!;
    if (isAge(x)) return half(x);
    i++;
  }
  return -1;
}
function all(): string {
  const span = new Span(0, 9);
  const ages = `${plain(40)} ${plain("a")} ${plain(200)}`;
  const exits = `${early(40)} ${early("abc")} ${early(200)}`;
  const bytes = `${small(5)} ${small(200)} ${small("x")}`;
  const kinds = `${wide(5)} ${wide(200)} ${ands(40)} ${ands(1)} ${ands(200)}`;
  const spans = `${within(span, 4)} ${within(span, 30)}`;
  const again = `${twice(40)} ${twice(200)} ${twice("t")}`;
  const found = `${first(["a", 200, 6])} ${first([200, "b"])}`;
  return `${ages} ${exits} ${bytes} ${kinds} ${spans} ${again} ${found}`;
}
function main(): void {
  // expect: 20 -1 -1 20 s3 n201 b5 no200 nox l5 no200 20 no1 no200 2 out 20 old100 t 3 -1
  console.log(all());
}

// case: guard_no_keeps_other_numbers_release
// mode: release
function isAge(v: Ref<unknown>): v is number {
  return typeof v === "number" && v >= 0 && v < 150;
}
function isByte(v: Ref<unknown>): v is u8 {
  return typeof v === "number" && v >= 0 && v < 100;
}
function isLow(v: Ref<unknown>): v is i32 {
  return typeof v === "number" && v < 100;
}
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
class Span {
  constructor(
    public lo: number,
    public hi: number,
  ) {}
  has(v: Ref<unknown>): v is number {
    return typeof v === "number" && v >= this.lo && v <= this.hi;
  }
}
function half(v: number): number {
  return v / 2;
}
function byte(v: u8): string {
  return `b${v}`;
}
function low(v: i32): string {
  return `l${v}`;
}
function plain(v: i64 | string): number {
  return isAge(v) ? half(v) : -1;
}
function early(v: i64 | string): string {
  if (!isAge(v)) return typeof v === "string" ? `s${v.length}` : `n${v + 1}`;
  return `${half(v)}`;
}
function small(v: i64 | string): string {
  return isByte(v) ? byte(v) : `no${v}`;
}
function wide(v: u16 | string): string {
  return isLow(v) ? low(v) : `no${v}`;
}
function within(s: Ref<Span>, v: i64 | string): string {
  return s.has(v) ? `${half(v)}` : "out";
}
function ands(v: i64 | string): string {
  if (typeof v !== "string" && isAge(v) && half(v) > 1) return `${half(v)}`;
  if (!isAge(v) || half(v) < 1) return `no${v}`;
  return "one";
}
function twice(v: i64 | string): string {
  if (isNum(v)) return isAge(v) ? `${half(v)}` : `old${half(v)}`;
  return `${v}`;
}
function first(xs: Ref<(i64 | string)[]>): number {
  let i: usize = 0;
  while (i < xs.length) {
    const x = xs[i]!;
    if (isAge(x)) return half(x);
    i++;
  }
  return -1;
}
function all(): string {
  const span = new Span(0, 9);
  const ages = `${plain(40)} ${plain("a")} ${plain(200)}`;
  const exits = `${early(40)} ${early("abc")} ${early(200)}`;
  const bytes = `${small(5)} ${small(200)} ${small("x")}`;
  const kinds = `${wide(5)} ${wide(200)} ${ands(40)} ${ands(1)} ${ands(200)}`;
  const spans = `${within(span, 4)} ${within(span, 30)}`;
  const again = `${twice(40)} ${twice(200)} ${twice("t")}`;
  const found = `${first(["a", 200, 6])} ${first([200, "b"])}`;
  return `${ages} ${exits} ${bytes} ${kinds} ${spans} ${again} ${found}`;
}
function main(): void {
  // expect: 20 -1 -1 20 s3 n201 b5 no200 nox l5 no200 20 no1 no200 2 out 20 old100 t 3 -1
  console.log(all());
}

// case: guard_no_keeps_other_numbers_comptime
function isAge(v: Ref<unknown>): v is number {
  return typeof v === "number" && v >= 0 && v < 150;
}
function isByte(v: Ref<unknown>): v is u8 {
  return typeof v === "number" && v >= 0 && v < 100;
}
function isLow(v: Ref<unknown>): v is i32 {
  return typeof v === "number" && v < 100;
}
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
class Span {
  constructor(
    public lo: number,
    public hi: number,
  ) {}
  has(v: Ref<unknown>): v is number {
    return typeof v === "number" && v >= this.lo && v <= this.hi;
  }
}
function half(v: number): number {
  return v / 2;
}
function byte(v: u8): string {
  return `b${v}`;
}
function low(v: i32): string {
  return `l${v}`;
}
function plain(v: i64 | string): number {
  return isAge(v) ? half(v) : -1;
}
function early(v: i64 | string): string {
  if (!isAge(v)) return typeof v === "string" ? `s${v.length}` : `n${v + 1}`;
  return `${half(v)}`;
}
function small(v: i64 | string): string {
  return isByte(v) ? byte(v) : `no${v}`;
}
function wide(v: u16 | string): string {
  return isLow(v) ? low(v) : `no${v}`;
}
function within(s: Ref<Span>, v: i64 | string): string {
  return s.has(v) ? `${half(v)}` : "out";
}
function ands(v: i64 | string): string {
  if (typeof v !== "string" && isAge(v) && half(v) > 1) return `${half(v)}`;
  if (!isAge(v) || half(v) < 1) return `no${v}`;
  return "one";
}
function twice(v: i64 | string): string {
  if (isNum(v)) return isAge(v) ? `${half(v)}` : `old${half(v)}`;
  return `${v}`;
}
function first(xs: Ref<(i64 | string)[]>): number {
  let i: usize = 0;
  while (i < xs.length) {
    const x = xs[i]!;
    if (isAge(x)) return half(x);
    i++;
  }
  return -1;
}
function all(): string {
  const span = new Span(0, 9);
  const ages = `${plain(40)} ${plain("a")} ${plain(200)}`;
  const exits = `${early(40)} ${early("abc")} ${early(200)}`;
  const bytes = `${small(5)} ${small(200)} ${small("x")}`;
  const kinds = `${wide(5)} ${wide(200)} ${ands(40)} ${ands(1)} ${ands(200)}`;
  const spans = `${within(span, 4)} ${within(span, 30)}`;
  const again = `${twice(40)} ${twice(200)} ${twice("t")}`;
  const found = `${first(["a", 200, 6])} ${first([200, "b"])}`;
  return `${ages} ${exits} ${bytes} ${kinds} ${spans} ${again} ${found}`;
}
const CT = comptime all();
function main(): void {
  // expect: 20 -1 -1 20 s3 n201 b5 no200 nox l5 no200 20 no1 no200 2 out 20 old100 t 3 -1
  console.log(CT);
}

// case: guard_no_about_the_kind_held
function isAge(v: Ref<unknown>): v is i64 {
  return typeof v === "number" && v < 150;
}
function f(v: i64 | string): string {
  return isAge(v) ? `${v + 1}` : v;
}
function main(): void {
  // expect: 41 a
  console.log(f(40), f("a"));
  console.log(f(200));
}
// panic: the type predicate 'isAge' said 'v' is not 'i64', but it holds a 'i64'

// case: guard_no_after_converted
function isAny(v: Ref<unknown>): v is number | string {
  return true;
}
function isText(v: Ref<unknown>): v is string | u8 {
  return typeof v === "string";
}
function isAge(v: Ref<unknown>): v is number {
  return typeof v === "number" && v < 150;
}
function half(v: number): number {
  return v / 2;
}
function f(v: i64 | string | null): string {
  if (!isAny(v)) return "null";
  if (isText(v)) return "text";
  return `${half(v)}`;
}
function g(v: i64 | string | null): string {
  if (!isAny(v)) return "null";
  if (isAge(v)) return `${half(v)}`;
  return v.toUpperCase();
}
const CT = comptime f(5);
function main(): void {
  // expect: 2.5 100 text 20 A 2.5
  console.log(f(5), f(200), f("a"), g(40), g("a"), CT);
  console.log(g(200));
}
// panic: the type predicate 'isAge' said 'v' is not 'number', but it holds a 'i64'

// case: guard_two_number_kinds
function isWhole(v: Ref<unknown>): v is i32 | f32 {
  return typeof v === "number";
}
function isCount(v: Ref<unknown>): v is u8 | i64 {
  return typeof v === "number";
}
function name(v: i32 | f32): string {
  return `w${v}`;
}
function count(v: u8 | i64): string {
  return `c${v}`;
}
function f(v: i64 | string): string {
  return isWhole(v) ? name(v) : `no${v}`;
}
function g(v: number | string): string {
  return isCount(v) ? count(v) : `no${v}`;
}
function h(v: number): string {
  return isWhole(v) ? `${v + 1}` : "no";
}
const CT = [comptime f(5), comptime g(300), comptime h(2.5)];
function main(): void {
  // expect: w5 noa c300 c5 noa 3.5
  console.log(f(5), f("a"), g(300), g(5), g("a"), h(2.5));
  // expect: w5 c300 3.5
  console.log(CT.join(" "));
}

// case: guard_two_number_kinds_release
// mode: release
function isWhole(v: Ref<unknown>): v is i32 | f32 {
  return typeof v === "number";
}
function isCount(v: Ref<unknown>): v is u8 | i64 {
  return typeof v === "number";
}
function name(v: i32 | f32): string {
  return `w${v}`;
}
function count(v: u8 | i64): string {
  return `c${v}`;
}
function f(v: i64 | string): string {
  return isWhole(v) ? name(v) : `no${v}`;
}
function g(v: number | string): string {
  return isCount(v) ? count(v) : `no${v}`;
}
function h(v: number): string {
  return isWhole(v) ? `${v + 1}` : "no";
}
const CT = [comptime f(5), comptime g(300), comptime h(2.5)];
function main(): void {
  // expect: w5 noa c300 c5 noa 3.5
  console.log(f(5), f("a"), g(300), g(5), g("a"), h(2.5));
  // expect: w5 c300 3.5
  console.log(CT.join(" "));
}

// case: guard_leaves_none_held_release
// mode: release
// The type inferred for `f` is what the predicate leaves `v` as.
function isNS(v: Ref<unknown>): v is number | string {
  return typeof v === "number" || typeof v === "string";
}
function f(v: i64 | string) {
  if (isNS(v)) return v;
  return "no";
}
function main(): void {
  // expect: a
  console.log(f("a"));
  // expect: 5
  console.log(f(5));
}

// case: guard_leaves_none_held_comptime
function isNS(v: Ref<unknown>): v is number | string {
  return typeof v === "number" || typeof v === "string";
}
function f(v: i64 | string) {
  if (isNS(v)) return v;
  return "no";
}
function main(): void {
  // expect: 5
  console.log(comptime f(5));
}

// case: guard_number_enters_union_comptime
// A guarded integer goes into a union as the kind it is read as.
type Pct = i64 & Range<0, 100>;
function isF32(v: Ref<unknown>): v is f32 {
  return typeof v === "number";
}
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function single(v: i64): f32 | string {
  return isF32(v) ? v : "no";
}
function both(v: u128): (number | string)[] {
  return isNum(v) ? [v, "x"] : [];
}
function kept(v: Pct): { a?: number | string } {
  return isNum(v) ? { a: v } : {};
}
const FIXED = both(8 as u128);
function main(): void {
  // expect: 7 [ 7, 'x' ] { a: 50 } [ 8, 'x' ]
  console.log(comptime single(7), comptime both(7), comptime kept(50 as Pct), FIXED);
}

// case: guard_read_as_two_kinds
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function isText(v: Ref<unknown>): v is number | string {
  return typeof v === "number" || typeof v === "string";
}
function half(n: number): number {
  return n / 2;
}
function next(n: i64): i64 {
  return n + 1;
}
function capped(v: i64 | string, max: i64): number {
  if (!isNum(v) || v > max) return -1;
  return half(v);
}
function dots(v: i64 | string): string {
  if (!isNum(v)) return "no";
  let out = `${half(v)}`;
  for (let i = 0; i < v; i++) out += ".";
  return out;
}
function both(v: { n: i64 | string }): string {
  return isNum(v.n) ? `${half(v.n)} ${next(v.n)} ${v.n === 5}` : "no";
}
function kinds(v: i64 | string | null, max: i64): string {
  if (!isText(v)) return "null";
  if (typeof v === "number" && v > max) return `over ${next(v)}`;
  const kept: number | string = v;
  return `${kept}`;
}
function over(v: i64 | string, max: i64): string {
  if (isText(v) && typeof v === "number" && v > max)
    return `${half(v)} ${next(v)}`;
  return "under";
}
const CT = [comptime dots(3), comptime both({ n: 5 }), comptime kinds(5, 4)];
function main(): void {
  // expect: 2.5 -1 -1
  console.log(capped(5, 9), capped(5, 4), capped("a", 9));
  // expect: 1.5... no 2.5 6 true no
  console.log(dots(3), dots("a"), both({ n: 5 }), both({ n: "a" }));
  // expect: over 6 5 a null
  console.log(kinds(5, 4), kinds(5, 9), kinds("a", 1), kinds(null, 1));
  // expect: 2.5 6 under under
  console.log(over(5, 4), over(3, 4), over("a", 4));
  // expect: 1.5... 2.5 6 true over 6
  console.log(CT.join(" "));
}

// case: guard_read_as_two_kinds_release
// mode: release
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function isText(v: Ref<unknown>): v is number | string {
  return typeof v === "number" || typeof v === "string";
}
function half(n: number): number {
  return n / 2;
}
function next(n: i64): i64 {
  return n + 1;
}
function capped(v: i64 | string, max: i64): number {
  if (!isNum(v) || v > max) return -1;
  return half(v);
}
function dots(v: i64 | string): string {
  if (!isNum(v)) return "no";
  let out = `${half(v)}`;
  for (let i = 0; i < v; i++) out += ".";
  return out;
}
function both(v: { n: i64 | string }): string {
  return isNum(v.n) ? `${half(v.n)} ${next(v.n)} ${v.n === 5}` : "no";
}
function kinds(v: i64 | string | null, max: i64): string {
  if (!isText(v)) return "null";
  if (typeof v === "number" && v > max) return `over ${next(v)}`;
  const kept: number | string = v;
  return `${kept}`;
}
function over(v: i64 | string, max: i64): string {
  if (isText(v) && typeof v === "number" && v > max)
    return `${half(v)} ${next(v)}`;
  return "under";
}
const CT = [comptime dots(3), comptime both({ n: 5 }), comptime kinds(5, 4)];
function main(): void {
  // expect: 2.5 -1 -1
  console.log(capped(5, 9), capped(5, 4), capped("a", 9));
  // expect: 1.5... no 2.5 6 true no
  console.log(dots(3), dots("a"), both({ n: 5 }), both({ n: "a" }));
  // expect: over 6 5 a null
  console.log(kinds(5, 4), kinds(5, 9), kinds("a", 1), kinds(null, 1));
  // expect: 2.5 6 under under
  console.log(over(5, 4), over(3, 4), over("a", 4));
  // expect: 1.5... 2.5 6 true over 6
  console.log(CT.join(" "));
}

// case: guard_unknown_as_integer
function isInt(v: Ref<unknown>): v is i64 {
  return typeof v === "number";
}
function isId(v: Ref<unknown>): v is i64 | string {
  return typeof v === "number" || typeof v === "string";
}
function next(n: i64): i64 {
  return n + 1;
}
function f(v: unknown): string {
  return isInt(v) ? `${next(v)}` : "no";
}
function g(v: unknown): string {
  if (!isId(v)) return "no";
  return typeof v === "string" ? v : `${next(v)}`;
}
function grow(v: unknown): i64 {
  let kept = v;
  if (isInt(kept)) {
    kept += 1;
    return kept;
  }
  return 0;
}
const CT = [comptime f(4.0), comptime g(4.0)];
function main(): void {
  // expect: 5 10
  console.log(grow(4.0), grow(9));
  // expect: 5 5 8 no
  console.log(f(4.0), f(4), f(7 as u8), f("a"));
  // expect: 5 5 a no
  console.log(g(4.0), g(4), g("a"), g(true));
  // expect: 5 5
  console.log(CT.join(" "));
}

// case: guard_unknown_as_integer_release
// mode: release
function isInt(v: Ref<unknown>): v is i64 {
  return typeof v === "number";
}
function isId(v: Ref<unknown>): v is i64 | string {
  return typeof v === "number" || typeof v === "string";
}
function next(n: i64): i64 {
  return n + 1;
}
function f(v: unknown): string {
  return isInt(v) ? `${next(v)}` : "no";
}
function g(v: unknown): string {
  if (!isId(v)) return "no";
  return typeof v === "string" ? v : `${next(v)}`;
}
function grow(v: unknown): i64 {
  let kept = v;
  if (isInt(kept)) {
    kept += 1;
    return kept;
  }
  return 0;
}
const CT = [comptime f(4.0), comptime g(4.0)];
function main(): void {
  // expect: 5 10
  console.log(grow(4.0), grow(9));
  // expect: 5 5 8 no
  console.log(f(4.0), f(4), f(7 as u8), f("a"));
  // expect: 5 5 a no
  console.log(g(4.0), g(4), g("a"), g(true));
  // expect: 5 5
  console.log(CT.join(" "));
}

// case: guard_unknown_not_that_integer
function isInt(v: Ref<unknown>): v is i64 {
  return typeof v === "number";
}
function f(v: unknown): i64 {
  return isInt(v) ? v : 0;
}
// panic: the type predicate 'isInt' said 'v' is 'i64', but it holds a 'number'
function main(): void {
  console.log(f(4.5));
}

// case: guard_kept_by_closure
function isText(v: Ref<unknown>): v is number | string {
  return typeof v === "number" || typeof v === "string";
}
function wide(n: number | string): string {
  return typeof n === "string" ? n : `${n / 2}`;
}
function f(v: i64 | string | null): () => string {
  if (!isText(v)) return () => "null";
  return () => wide(v);
}
function g(v: i64 | string | null): () => string {
  if (isText(v)) {
    const w: number | string = v;
    return () => wide(w);
  }
  return () => "null";
}
function main(): void {
  // expect: 2.5 a null
  console.log(f(5)(), f("a")(), f(null)());
  // expect: 2.5 a null
  console.log(g(5)(), g("a")(), g(null)());
}

// case: guard_kept_by_closure_release
// mode: release
function isText(v: Ref<unknown>): v is number | string {
  return typeof v === "number" || typeof v === "string";
}
function wide(n: number | string): string {
  return typeof n === "string" ? n : `${n / 2}`;
}
function f(v: i64 | string | null): () => string {
  if (!isText(v)) return () => "null";
  return () => wide(v);
}
function g(v: i64 | string | null): () => string {
  if (isText(v)) {
    const w: number | string = v;
    return () => wide(w);
  }
  return () => "null";
}
function main(): void {
  // expect: 2.5 a null
  console.log(f(5)(), f("a")(), f(null)());
  // expect: 2.5 a null
  console.log(g(5)(), g("a")(), g(null)());
}

// case: refinement_guard_right
type Low = i64 & Range<0, 100>;
type High = i64 & Range<200, 300>;
type Short = string & MaxLength<3>;
type Long = string & MinLength<5>;
type Pixels = `${number}px`;
type Pair = `${string}-${i64}`;
type Named = `a${string}${string}z`;
function isLow(x: Low | High): x is Low {
  return x <= 100;
}
function isShort(s: Short | Long): s is Short {
  return s.length <= 3;
}
function isPixels(s: Pixels | Pair | Named): s is Pixels {
  return s.endsWith("px");
}
function isPair(s: Pair | Named): s is Pair {
  return s.includes("-");
}
function low(p: Low): string {
  return `low ${p}`;
}
function high(h: High): string {
  return `high ${h}`;
}
function which(x: Low | High): string {
  if (isLow(x)) return low(x);
  return high(x);
}
function size(s: Short | Long): string {
  return isShort(s) ? `short ${s}` : `long ${s}`;
}
function shape(s: Pixels | Pair | Named): string {
  if (isPixels(s)) return `pixels ${s}`;
  return isPair(s) ? `pair ${s}` : `named ${s}`;
}
function made(n: i64): i64 {
  return n;
}
function text(s: string): string {
  return s;
}
function atTop(): string {
  return which(made(100) as Low);
}
const early = comptime atTop();
function main(): void {
  // expect: low 0
  // expect: low 100
  // expect: high 200
  // expect: low 100
  console.log(which(made(0) as Low));
  console.log(which(made(100) as Low));
  console.log(which(made(200) as High));
  console.log(early);
  // expect: short abc
  // expect: short
  // expect: long abcde
  console.log(size(text("abc") as Short));
  console.log(size(text("") as Short).trim());
  console.log(size(text("abcde") as Long));
  // expect: pixels -1.5e3px
  // expect: pair --9223372036854775808
  // expect: pair -0
  // expect: named a😀z
  // expect: named abcz
  console.log(shape("-1.5e3px"));
  console.log(shape("--9223372036854775808"));
  console.log(shape("-0"));
  console.log(shape("a😀z"));
  console.log(shape("abcz"));
  // expect: [ 1, 2 ]
  const both: (Low | High)[] = [
    made(1) as Low,
    made(250) as High,
    made(2) as Low,
  ];
  console.log(both.filter(isLow));
}

// case: refinement_guard_lies
type Low = i64 & Range<0, 100>;
type High = i64 & Range<200, 300>;
function isLow(_x: Low | High): _x is Low {
  return true;
}
function f(x: Low | High): void {
  if (isLow(x)) console.log(x);
}
function made(n: i64): i64 {
  return n;
}
function main(): void {
  // expect: 5
  f(made(5) as Low);
  f(made(250) as High);
}
// panic: the type predicate 'isLow' said 'x' is 'i64 & Range<0, 100>', but it holds a 'i64'

// case: refinement_guard_lies_release
// mode: release
type Low = i64 & Range<0, 100>;
type High = i64 & Range<200, 300>;
function isLow(_x: Low | High): _x is Low {
  return true;
}
function f(x: Low | High): void {
  if (isLow(x)) console.log(x);
}
function made(n: i64): i64 {
  return n;
}
function main(): void {
  f(made(250) as High);
}
// panic: the type predicate 'isLow' said 'x' is 'i64 & Range<0, 100>', but it holds a 'i64'

// case: refinement_guard_no_lies
type Low = i64 & Range<0, 100>;
type High = i64 & Range<200, 300>;
function isLow(_x: Low | High): _x is Low {
  return false;
}
function f(x: Low | High): void {
  if (!isLow(x)) console.log(x);
}
function made(n: i64): i64 {
  return n;
}
function main(): void {
  // expect: 250
  f(made(250) as High);
  f(made(50) as Low);
}
// panic: the type predicate 'isLow' said 'x' is not 'i64 & Range<0, 100>', but it holds a 'i64'

// case: refinement_guard_length_lies
type Short = string & MaxLength<3>;
type Long = string & MinLength<5>;
function isShort(_s: Short | Long): _s is Short {
  return true;
}
function f(s: Short | Long): void {
  if (isShort(s)) console.log(s);
}
function text(s: string): string {
  return s;
}
function main(): void {
  // expect: abc
  f(text("abc") as Short);
  f(text("abcde") as Long);
}
// panic: the type predicate 'isShort' said 's' is 'string & MaxLength<3>', but it holds a 'string'

// case: template_guard_lies
type Pixels = `${i64}px`;
type Ems = `${i64}em`;
function isPixels(_s: Pixels | Ems): _s is Pixels {
  return true;
}
function f(s: Pixels | Ems): void {
  if (isPixels(s)) console.log(s);
}
function main(): void {
  // expect: 12px
  f("12px");
  f("12em");
}
// panic: the type predicate 'isPixels' said 's' is '`${i64}px`', but it holds a 'string'

// case: refinement_guard_of_unknown_lies
type Low = i64 & Range<0, 100>;
function isLow(_x: Ref<unknown>): _x is Low {
  return true;
}
function f(x: Ref<unknown>): void {
  if (isLow(x)) console.log(x);
}
function main(): void {
  // expect: 5
  f(5);
  f(250);
}
// panic: the type predicate 'isLow' said 'x' is 'i64 & Range<0, 100>', but it holds a 'i64'

// case: refinement_asserts_lies
type Low = i64 & Range<0, 100>;
type High = i64 & Range<200, 300>;
function sure(_x: Low | High): asserts _x is Low {}
function f(x: Low | High): Low {
  sure(x);
  return x;
}
function made(n: i64): i64 {
  return n;
}
function main(): void {
  // expect: 5
  console.log(f(made(5) as Low));
  console.log(f(made(250) as High));
}
// panic: the type predicate 'sure' said 'x' is 'i64 & Range<0, 100>', but it holds a 'i64'

// case: refinement_filter_lies
type Low = i64 & Range<0, 100>;
type High = i64 & Range<200, 300>;
function made(n: i64): i64 {
  return n;
}
function main(): void {
  const both: (Low | High)[] = [made(1) as Low, made(250) as High];
  // expect: 1
  console.log(both.find((_x): _x is Low => true) ?? "none");
  console.log(both.filter((_x): _x is Low => true));
}
// panic: the type predicate given to 'filter' said an element is a 'i64 & Range<0, 100>', but it is a 'i64'

// case: refinement_guard_lies_comptime
type Low = i64 & Range<0, 100>;
type High = i64 & Range<200, 300>;
function isLow(_x: Low | High): _x is Low {
  return true;
}
function f(n: i64): i64 {
  const x: Low | High = n as High;
  return isLow(x) ? x : 0;
}
const a = comptime f(250);
function main(): void {
  console.log(a);
}
// error: this comptime code panicked: the type predicate 'isLow' said 'x' is 'i64 & Range<0, 100>', but it holds a 'i64'

// case: predicate_keeps_literals_that_fit
type Low = i64 & Range<0, 10>;
type Mid = i64 & Range<0, 100>;
type High = i64 & Range<200, 300>;
type Wide = i64 & Range<50, 300>;
type Short = string & MaxLength<3>;
type Pixels = `${i64}px`;
type Long = string & MinLength<20>;
enum Level {
  Quiet = 5,
  Loud = 250,
}
function small(x: i64): x is Low | Mid {
  return x >= 0 && x <= 100;
}
function smallOrNull(x: i64 | null): x is Low | Mid | null {
  return x === null || (x >= 0 && x <= 100);
}
function brief(s: string): s is Short | Pixels {
  return s.length <= 3 || s.endsWith("px");
}
function wantSmall(x: i64): asserts x is Low | Mid {
  if (x > 100) panic("too large");
}
function five(n: 5): string {
  return `five ${n}`;
}
function high(n: High): string {
  return `high ${n}`;
}
function a(x: 5 | High): string {
  return small(x) ? five(x) : high(x);
}
function b(x: 5 | 500 | null): string {
  if (!smallOrNull(x)) return `no ${x === 500}`;
  return `yes ${x ?? "none"}`;
}
function c(x: 5 | Wide): string {
  return small(x) ? `yes ${x}` : `no ${x}`;
}
function d(x: Level | High): string {
  return small(x) ? `yes ${x === Level.Quiet}` : `no ${x}`;
}
function e(s: "off" | "auto" | Long): string {
  return brief(s) ? `yes ${s}` : `no ${s}`;
}
function g(x: 5 | High): string {
  wantSmall(x);
  return five(x);
}
function made(n: i64): i64 {
  return n;
}
const early = comptime a(5);
function main(): void {
  // expect: five 5 high 250 five 5
  console.log(a(5), a(made(250) as High), early);
  // expect: yes 5 no true yes none
  console.log(b(5), b(500), b(null));
  // expect: yes 5 yes 75 no 250
  console.log(c(5), c(made(75) as Wide), c(made(250) as Wide));
  // expect: yes true no 250 no 251
  console.log(d(Level.Quiet), d(Level.Loud), d(made(251) as High));
  // expect: yes off no auto
  console.log(e("off"), e("auto"));
  // expect: five 5
  console.log(g(5));
}

// case: predicate_drops_refinement_beside_literal
type Low = i64 & Range<0, 10>;
type Mid = i64 & Range<0, 100>;
type High = i64 & Range<200, 300>;
function small(x: i64): x is Low | Mid {
  return x <= 100;
}
function high(h: High): i64 {
  return h;
}
function f(x: 5 | High): i64 {
  return small(x) ? high(x) : 0;
}
function main(): void {
  console.log(f(5));
}
// error: argument of type '5' is not assignable to parameter of type 'i64 & Range<200, 300>'

// case: refinement_guard_bounds
type Least = i64 & Range<-9223372036854775808, 0>;
type Most = i64 & Range<1, 9223372036854775807>;
type Near = u64 & Range<0, 9223372036854775807>;
type Far = Brand<u64, "Far">;
type Inner = i128 & Range<-9223372036854775808, 9223372036854775807>;
type Outer = Brand<i128, "Outer">;
type Unit = f64 & Range<0, 1>;
type Plain = Brand<f64, "Plain">;
function least(x: Least | Most): x is Least {
  return x <= 0;
}
function near(x: Near | Far): x is Near {
  return x <= 9223372036854775807;
}
function inner(x: Inner | Outer): x is Inner {
  return x >= -9223372036854775808 && x <= 9223372036854775807;
}
function unit(x: Unit | Plain): x is Unit {
  return x >= 0 && x <= 1;
}
function anyUnit(_x: Unit | Plain): _x is Unit {
  return true;
}
function i(x: Least | Most): string {
  return least(x) ? `least ${x}` : `most ${x}`;
}
function u(x: Near | Far): string {
  return near(x) ? `near ${x}` : `far ${x}`;
}
function w(x: Inner | Outer): string {
  return inner(x) ? `inner ${x}` : `outer ${x}`;
}
function v(x: Unit | Plain): string {
  return unit(x) ? `unit ${1 / x}` : `plain ${x}`;
}
async function wrong(x: Unit | Plain): Promise<string> {
  return anyUnit(x) ? `unit ${x}` : "plain";
}
function made(n: i64): i64 {
  return n;
}
function real(n: f64): f64 {
  return n;
}
async function main(): Promise<void> {
  // expect: least -9223372036854775808 least 0 most 1 most 9223372036854775807
  console.log(
    i((made(-9223372036854775807) - 1) as Least),
    i(made(0) as Least),
    i(made(1) as Most),
    i(made(9223372036854775807) as Most),
  );
  const top: u64 = 18446744073709551615;
  // expect: near 0 near 9223372036854775807 far 9223372036854775808 far 18446744073709551615
  console.log(
    u((top - top) as Near),
    u((top / 2) as Near),
    u((top / 2 + 1) as Far),
    u(top as Far),
  );
  const past: i128 = (made(9223372036854775807) as i128) + 1;
  // expect: inner 9223372036854775807 outer 9223372036854775808
  // expect: inner -9223372036854775808 outer -9223372036854775809
  console.log(w((past - 1) as Inner), w(past as Outer));
  console.log(w(-past as Inner), w((-past - 1) as Outer));
  // expect: unit -Infinity unit 1 plain NaN plain -Infinity
  console.log(
    v(real(-0.0) as Unit),
    v(real(1) as Unit),
    v((real(0) / 0) as Plain),
    v((real(-1) / 0) as Plain),
  );
  for (const x of [real(0) / 0, real(-1) / 0, real(1.5), real(-0.0)])
    try {
      console.log(await spawn(wrong(x as Plain)).join());
    } catch (e) {
      console.log(e.message.includes("said 'x'"));
    }
  // expect: true
  // expect: true
  // expect: true
  // expect: unit 0
}

// case: predicate_reads_what_a_container_holds
type Low = i64 & Range<0, 100>;
type High = i64 & Range<50, 300>;
type Pixels = `${i64}px`;
type Ems = `${i64}em`;
type Row<T> = { v?: T; next: [string, ...T[]] };
type Lows = Low[] | High[];
type Rows = Row<Low>[] | Row<High>[];
function lows(x: Ref<i64[]>): x is Low[] {
  return x.every((n) => n <= 100);
}
function rows(x: Ref<Row<i64>[]>): x is Row<Low>[] {
  return x.every((r) => (r.v ?? 0) <= 100);
}
function pixels(x: Ref<string[]>): x is Pixels[] {
  return x.length === 0 || x[0].endsWith("px");
}
function made(n: i64): i64 {
  return n;
}
function a(x: Lows): string {
  if (lows(x)) return `low ${x.length}`;
  return `high ${x.length}`;
}
function r(x: Rows): string {
  return rows(x) ? `low ${x.length}` : `high ${x.length}`;
}
function p(x: Pixels[] | Ems[]): string {
  return pixels(x) ? `px ${x.length}` : `em ${x.length}`;
}
async function run(n: i64): Promise<string> {
  const none: High[] = [];
  const near = made(60) as High;
  const far = made(250) as High;
  const one: Row<High> = { next: ["x", near] };
  const two: Row<High> = { next: ["x", far] };
  switch (n) {
    case 0:
      return a(none);
    case 1:
      return a([near, made(99) as High] as High[]);
    case 2:
      return a([near, far] as High[]);
    case 3:
      return r([one]);
    case 4:
      return r([one, two]);
    case 5:
      return p(["1px", "-2px"]);
    default:
      return p(["1em"]);
  }
}
async function main(): Promise<void> {
  // expect: low 0
  // expect: low 2
  // expect: high 2
  // expect: low 1
  // expect: wrong
  // expect: px 2
  // expect: em 1
  for (let n = 0; n < 7; n++)
    try {
      console.log(await spawn(run(n)).join());
    } catch (e) {
      console.log(
        e.message.includes("the type predicate") ? "wrong" : e.message,
      );
    }
}

// case: array_predicate_lies
type Low = i64 & Range<0, 100>;
type High = i64 & Range<200, 300>;
function lows(_x: Ref<Low[] | High[]>): _x is Low[] {
  return true;
}
function need(p: Low): string {
  return `need ${p}`;
}
function f(x: Ref<Low[] | High[]>): string {
  return lows(x) ? need(x[0]) : "high";
}
function made(n: i64): i64 {
  return n;
}
function main(): void {
  const few: Low[] = [made(5) as Low];
  // expect: need 5
  console.log(f(few));
  const many: High[] = [made(250) as High];
  console.log(f(many));
}
// panic: the type predicate 'lows' said 'x' is 'i64 & Range<0, 100>[]', but it holds a 'i64[]'

// case: array_predicate_lies_comptime
type Low = i64 & Range<0, 100>;
type High = i64 & Range<200, 300>;
function lows(_x: Ref<Low[] | High[]>): _x is Low[] {
  return true;
}
function f(n: i64): i64 {
  const x: Low[] | High[] = [n as High];
  return lows(x) ? x[0] : 0;
}
const early = comptime f(250);
function main(): void {
  console.log(early);
}
// error: the type predicate 'lows' said 'x' is 'i64 & Range<0, 100>[]', but it holds a 'i64[]'

// case: map_and_set_predicates_lie
// What a Map or a Set holds is checked too, entries taken out left aside.
type Low = i64 & Range<0, 9>;
type High = i64 & Range<100, 200>;
type Lows = Map<string, Low>;
type Highs = Map<string, High>;
function isLows(v: Ref<Lows | Highs>, says: boolean): v is Lows {
  return says;
}
function first(v: Ref<Lows | Highs>, says: boolean): i64 {
  if (isLows(v, says)) return v.get("a") ?? 0;
  return -1;
}
function main(): void {
  let lows: Lows = new Map([
    ["z", 5 as Low],
    ["a", 3 as Low],
  ]);
  lows.delete("z");
  const highs: Highs = new Map([["a", 150 as High]]);
  // expect: 3 -1
  console.log(first(lows, true), first(highs, false));
  // panic: the type predicate 'isLows' said 'v' is
  console.log(first(highs, true));
}

// case: guard_as_index
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function f(v: i64 | string, xs: i64[]): i64 {
  // error: an array's index is a 'usize', not 'number'; convert it with 'as usize'
  return isNum(v) ? xs[v] : 0;
}
function main(): void {
  console.log(f(1, [4, 5]));
}

// case: guard_as_index_release
// mode: release
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function f(v: i64 | string, xs: i64[]): i64 {
  // error: an array's index is a 'usize', not 'number'; convert it with 'as usize'
  return isNum(v) ? xs[v] : 0;
}
function main(): void {
  console.log(f(1, [4, 5]));
}

// case: guard_as_string_index
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function f(v: i64 | null, s: string): string {
  if (!isNum(v)) return "none";
  // error: a string's index is a 'usize', not 'number'; convert it with 'as usize'
  return `${s[v]}`;
}
function main(): void {
  console.log(f(1, "ab"));
}

// case: guard_as_index_written
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function f(v: i64 | string): void {
  let xs = [1, 2];
  // error: an array's index is a 'usize', not 'number'; convert it with 'as usize'
  if (isNum(v)) xs[v] = 3;
}
function main(): void {
  f(1);
}

// case: guard_as_count
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function f(v: i64 | string): string {
  // error: argument of type 'number' is not assignable to parameter of type 'usize'; convert it with 'as usize'
  return isNum(v) ? "x".repeat(v) : "no";
}
function main(): void {
  console.log(f(3));
}

// case: guard_as_count_release
// mode: release
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function f(v: i64 | string): string {
  // error: argument of type 'number' is not assignable to parameter of type 'usize'; convert it with 'as usize'
  return isNum(v) ? "x".repeat(v) : "no";
}
function main(): void {
  console.log(f(3));
}

// case: guard_as_index_converted
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function half(n: number): number {
  return n / 2;
}
function f(v: i64 | string, xs: i64[]): string {
  if (!isNum(v)) return "no";
  return `${xs[v as usize]} ${"x".repeat(v as usize)} ${"abc".slice(v)} ${half(v)}`;
}
function kept(v: i64 | string, xs: i64[]): string {
  if (!isNum(v)) return "no";
  return `${half(v)} ${(1.25).toFixed(v)} ${xs.includes(v)} ${xs.indexOf(v)}`;
}
function held(v: usize | string, xs: i64[]): string {
  return isNum(v) ? `${xs[v]} ${"x".repeat(v)} ${half(v)}` : "no";
}
function main(): void {
  // expect: 5 x bc 0.5 no
  console.log(f(1, [4, 5]), f("a", [4]));
  // expect: 0.5 1.3 true 1
  console.log(kept(1, [4, 1]));
  // expect: 5 x 0.5 no
  console.log(held(1 as usize, [4, 5]), held("a", [4]));
}

// case: guard_as_index_converted_release
// mode: release
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function half(n: number): number {
  return n / 2;
}
function f(v: i64 | string, xs: i64[]): string {
  if (!isNum(v)) return "no";
  return `${xs[v as usize]} ${"x".repeat(v as usize)} ${"abc".slice(v)} ${half(v)}`;
}
function kept(v: i64 | string, xs: i64[]): string {
  if (!isNum(v)) return "no";
  return `${half(v)} ${(1.25).toFixed(v)} ${xs.includes(v)} ${xs.indexOf(v)}`;
}
function held(v: usize | string, xs: i64[]): string {
  return isNum(v) ? `${xs[v]} ${"x".repeat(v)} ${half(v)}` : "no";
}
function main(): void {
  // expect: 5 x bc 0.5 no
  console.log(f(1, [4, 5]), f("a", [4]));
  // expect: 0.5 1.3 true 1
  console.log(kept(1, [4, 1]));
  // expect: 5 x 0.5 no
  console.log(held(1 as usize, [4, 5]), held("a", [4]));
}

// case: guard_mixes_kinds
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function half(n: number): number {
  return n / 2;
}
function f(v: i64 | string, max: i64): string {
  if (!isNum(v)) return "no";
  // error: operator '/' can't mix 'number' and 'i64'; convert one side with 'as', like 'x as number'
  return `${half(v)} ${v / max}`;
}
function main(): void {
  console.log(f(5, 10));
}

// case: guard_mixes_kinds_release
// mode: release
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function half(n: number): number {
  return n / 2;
}
function f(v: i64 | string, max: i64): string {
  if (!isNum(v)) return "no";
  // error: operator '/' can't mix 'number' and 'i64'; convert one side with 'as', like 'x as number'
  return `${half(v)} ${v / max}`;
}
function main(): void {
  console.log(f(5, 10));
}

// case: guard_mixes_kinds_converted
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function half(n: number): number {
  return n / 2;
}
function f(v: i64 | string, max: i64): string {
  if (!isNum(v)) return "no";
  return `${half(v)} ${v / (max as number)} ${v * 1.5}`;
}
function main(): void {
  // expect: 2.5 0.5 7.5 no
  console.log(f(5, 10), f("a", 10));
}

// case: guard_mixes_kinds_converted_release
// mode: release
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function half(n: number): number {
  return n / 2;
}
function f(v: i64 | string, max: i64): string {
  if (!isNum(v)) return "no";
  return `${half(v)} ${v / (max as number)} ${v * 1.5}`;
}
function main(): void {
  // expect: 2.5 0.5 7.5 no
  console.log(f(5, 10), f("a", 10));
}

// case: guard_unknown_inexact
// panic: the type predicate 'isNum' said 'v' is 'number', but the number it holds has no exact 'number', as it is a 'i64'
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function f(v: unknown): number {
  return isNum(v) ? v : -1;
}
function main(): void {
  // expect: 9007199254740992 2.5 3 -1
  console.log(f(9007199254740992 as i64), f(2.5), f(3 as u8), f("a"));
  console.log(f(9007199254740993 as i64));
}

// case: guard_unknown_inexact_release
// mode: release
// panic: the type predicate 'isNum' said 'v' is 'number', but the number it holds has no exact 'number', as it is a 'i64'
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function f(v: unknown): number {
  return isNum(v) ? v : -1;
}
function main(): void {
  // expect: 9007199254740992 2.5 3 -1
  console.log(f(9007199254740992 as i64), f(2.5), f(3 as u8), f("a"));
  console.log(f(9007199254740993 as i64));
}

// case: guard_unknown_inexact_changed
// panic: the type predicate 'isNum' said 'v' is 'number', but the number it holds has no exact 'number', as it is a 'i64'
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function change(v: Mut<unknown>): number {
  return isNum(v) ? v : -1;
}
function f(n: i64): number {
  let v: unknown = n;
  return change(v);
}
function main(): void {
  // expect: 4
  console.log(f(4));
  console.log(f(9007199254740993));
}

// case: guard_unknown_inexact_changed_release
// mode: release
// panic: the type predicate 'isNum' said 'v' is 'number', but the number it holds has no exact 'number', as it is a 'i64'
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function change(v: Mut<unknown>): number {
  return isNum(v) ? v : -1;
}
function f(n: i64): number {
  let v: unknown = n;
  return change(v);
}
function main(): void {
  // expect: 4
  console.log(f(4));
  console.log(f(9007199254740993));
}

// case: guard_unknown_inexact_comptime
// error: has no exact 'number', as it is a 'i64'
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function f(v: unknown): number {
  return isNum(v) ? v : -1;
}
const N = comptime f(9007199254740993 as i64);
function main(): void {
  console.log(N);
}

// case: guard_as_count_in_method
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
class Bar {
  constructor(public width: i64 | string) {}
  text(): string {
    // error: argument of type 'number' is not assignable to parameter of type 'usize'; convert it with 'as usize'
    return isNum(this.width) ? "x".repeat(this.width) : "";
  }
}
function main(): void {
  console.log(new Bar(3).text());
}

// case: guard_as_count_beside_callback
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function f(v: i64 | string, other: () => string): string {
  // error: argument of type 'number' is not assignable to parameter of type 'usize'; convert it with 'as usize'
  return isNum(v) ? "x".repeat(v) : other();
}
function main(): void {
  console.log(f(3, () => "no"));
}

// case: guard_as_index_in_object
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
type Spot = { at: i64 | null };
function f(spot: Spot, xs: i64[]): i64 {
  // error: an array's index is a 'usize', not 'number'; convert it with 'as usize'
  return isNum(spot.at) ? xs[spot.at] : 0;
}
function main(): void {
  console.log(f({ at: 1 }, [4, 5]));
}

// case: guard_as_index_in_generic
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function f<T>(v: i64 | string, xs: Ref<T[]>, none: T): T {
  // error: an array's index is a 'usize', not 'number'; convert it with 'as usize'
  return isNum(v) ? xs[v] : none;
}
function main(): void {
  console.log(f(1, [true, false], false));
}

// case: guard_unknown_inexact_unread
// Asking what an unknown holds reads no number, so one with no exact 'number' is still told of.
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function kind(v: unknown): string {
  return isNum(v) ? "number" : "other";
}
const K = comptime kind(9007199254740993 as i64);
function main(): void {
  // expect: number number other number
  console.log(kind(9007199254740993 as i64), kind(1), kind("a"), K);
}

// case: guard_unknown_inexact_in_closure
// panic: the type predicate 'isNum' said 'v' is 'number', but the number it holds has no exact 'number', as it is a 'i64'
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function f(v: unknown): number {
  if (!isNum(v)) return -1;
  const give = () => v * 2;
  return give();
}
function main(): void {
  // expect: 5
  console.log(f(2.5));
  console.log(f(9007199254740993 as i64));
}

// case: guard_unknown_inexact_other_read
// Only a read of the value the predicate told of, where its answer holds, needs an exact number.
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
type User = { id: unknown };
type Item = { id: number };
function ids(users: User[], items: Item[]): string {
  let n: i64 = 0;
  for (const u of users) if (isNum(u.id)) n++;
  return `${n} ${items.map((i) => i.id).join()}`;
}
function other(u: Ref<User>, i: Ref<Item>): string {
  return isNum(u.id) ? `${i.id}` : "none";
}
function sameName(v: unknown): string {
  const kind = isNum(v) ? "num" : "other";
  return `${kind} ${[1.5].map((v) => v * 2)[0]!}`;
}
function before(v: unknown): string {
  const big = typeof v === "number";
  return isNum(v) ? `${big}` : "other";
}
function asked(v: unknown): string {
  return isNum(v) && isNum(v) ? typeof v : "other";
}
function compared(v: unknown): string {
  return isNum(v) && typeof v === "number" ? "num" : "other";
}
function lent(v: Ref<unknown>): void {
  if (isNum(v)) shown(v);
}
function shown(v: Ref<unknown>): void {
  console.log(v);
}
function main(): void {
  const big: i64 = 9007199254740993;
  console.log(ids([{ id: big }], [{ id: 7 }]), other({ id: big }, { id: 1.5 }));
  console.log(sameName(big), before(big), asked(big), compared(big));
  lent(big);
}
// expect: 1 7 1.5
// expect: num 3 true number num
// expect: 9007199254740993

// case: guard_unknown_inexact_nested
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function f(v: unknown): number {
  if (!isNum(v)) return 0;
  if (typeof v === "number" && v > 0) return v;
  return 1;
}
function main(): void {
  console.log(f(2));
  console.log(f(9007199254740993 as i64));
}
// expect: 2
// panic: has no exact 'number'

// case: guard_unknown_inexact_replaced
// A write replaces the number without reading it.
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function f(given: unknown): string {
  let v: unknown = given;
  if (isNum(v)) v = "x";
  return typeof v;
}
function main(): void {
  // expect: string
  console.log(f(9007199254740993 as i64));
}

// case: guard_unknown_inexact_replaced_in_method
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
class C {
  v: unknown;
  constructor(v: unknown) {
    this.v = v;
  }
  clear(this: Mut<this>): void {
    if (isNum(this.v)) this.v = null;
  }
}
function main(): void {
  let c = new C(9007199254740993 as i64);
  c.clear();
  // expect: true
  console.log(c.v === null);
}

// case: guard_unknown_inexact_read_after_write
// What is read after a write is the new value, which the answer before it said nothing of.
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function f(given: unknown): number {
  let v: unknown = given;
  if (isNum(v)) {
    v = 1.5;
    if (isNum(v)) return v;
  }
  return 0;
}
function main(): void {
  // expect: 1.5
  console.log(f(9007199254740993 as i64));
}

// case: guard_unknown_inexact_updated
// Only the place written goes unread: what is written is made from the number.
// panic: the type predicate 'isNum' said 'v' is 'number', but the number it holds has no exact 'number', as it is a 'i64'
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function f(given: unknown): number {
  let v: unknown = given;
  if (isNum(v)) {
    v = v + 1;
    if (isNum(v)) return v;
  }
  return 0;
}
function main(): void {
  // expect: 3
  console.log(f(2));
  console.log(f(9007199254740993 as i64));
}

// case: guard_unknown_inexact_after_write_that_returns
// A branch that writes the value and leaves changes nothing for what follows it.
// panic: the type predicate 'isNum' said 'v' is 'number', but the number it holds has no exact 'number', as it is a 'i64'
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function f(given: unknown, gone: boolean): number {
  let v: unknown = given;
  if (!isNum(v)) return 0;
  if (gone) {
    v = "x";
    return 1;
  }
  return v;
}
function main(): void {
  // expect: 1 3
  console.log(f(3, true), f(3, false));
  console.log(f(9007199254740993 as i64, false));
}

// case: guard_unknown_inexact_after_write_that_panics
// panic: the type predicate 'isNum' said 'v' is 'number', but the number it holds has no exact 'number', as it is a 'i64'
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function f(given: unknown, gone: boolean): number {
  let v: unknown = given;
  if (!isNum(v)) return 0;
  if (gone) {
    v = "x";
    panic("gone");
  }
  return v;
}
function main(): void {
  // expect: 3
  console.log(f(3, false));
  console.log(f(9007199254740993 as i64, false));
}

// case: guard_unknown_inexact_after_write_that_continues
// panic: the type predicate 'isNum' said 'v' is 'number', but the number it holds has no exact 'number', as it is a 'i64'
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function f(given: unknown, next: i64): number {
  let v: unknown = given;
  let last = 0.5;
  for (let i = 0; i < 3; i++) {
    if (!isNum(v)) {
      v = next;
      continue;
    }
    last = v;
    v = "x";
  }
  return last;
}
function main(): void {
  // expect: 3
  console.log(f("a", 3));
  console.log(f("a", 9007199254740993));
}

// case: guard_unknown_inexact_null_or_text
// Asking which member a guarded value is reads no number out of it.
function isNullable(v: Ref<unknown>): v is number | null {
  return v === null || typeof v === "number";
}
function isText(v: Ref<unknown>): v is number | string {
  return typeof v === "string" || typeof v === "number";
}
function nullable(v: unknown): string {
  if (!isNullable(v)) return "other";
  return v === null ? "null" : "number";
}
function auto(v: unknown): string {
  if (!isText(v)) return "other";
  return v === "auto" ? "auto" : "else";
}
function chosen(v: unknown): string {
  if (!isText(v)) return "other";
  switch (v) {
    case "auto":
      return "auto";
    default:
      return "else";
  }
}
const big = (): unknown => 9007199254740993 as i64;
function main(): void {
  // expect: number null other
  console.log(nullable(big()), nullable(null), nullable("a"));
  // expect: else auto else auto
  console.log(auto(big()), auto("auto"), chosen(big()), chosen("auto"));
}

// case: guard_unknown_inexact_instance
class Dog {
  bark(): string {
    return "woof";
  }
}
function isDog(v: Ref<unknown>): v is number | Dog {
  return v instanceof Dog || typeof v === "number";
}
function f(v: unknown): string {
  if (!isDog(v)) return "other";
  if (v instanceof Dog) return v.bark();
  return "number";
}
function main(): void {
  // expect: number woof
  console.log(f(9007199254740993 as i64), f(new Dog()));
}

// case: guard_given_with_no_return_type
// A function with no return type gives a number as it is held, as one that writes the union does.
function isNS(v: Ref<unknown>): v is number | string {
  return typeof v === "number" || typeof v === "string";
}
type Slot = { v: i64 | string };
function clean(slots: Slot[]) {
  let out: Slot[] = [];
  for (const s of slots) if (isNS(s.v)) out.push({ v: s.v });
  return out;
}
function same(v: i64 | string): i64 | string {
  return v;
}
function passed(v: i64 | string) {
  if (isNS(v)) return same(v);
  return same("no");
}
function chosen(v: i64 | string) {
  const r: i64 | string = isNS(v) ? v : "no";
  return r;
}
function apart(v: i64 | string, w: i64 | string) {
  if (!isNS(v)) return w;
  const r: i64 | string = v;
  console.log(r);
  return w;
}
function main(): void {
  for (const s of clean([{ v: "a" }, { v: 9007199254740993 }])) console.log(s.v);
  console.log(passed("b"), passed(5), chosen("c"), chosen(6));
  console.log(apart(7, "d"));
}
// expect: a
// expect: 9007199254740993
// expect: b 5 c 6
// expect: 7
// expect: d
// case: predicate_given_a_moved_value
class Tags extends Map<string, i64> {}
function isTags(x: Tags | string): x is Tags { return x instanceof Map; }
function which(x: Tags | string): string {
  if (isTags(x)) return "tags";
  return "text";
}
@noPanic
function count(x: Tags | string): i64 {
  if (isTagged(x)) return 1;
  return 0;
}
@noPanic
function isTagged(x: Tags | string): x is Tags { return x instanceof Map; }
function main() {
  console.log(which(new Tags()), which("a"), count(new Tags()), count("a"));
  console.log(comptime which(new Tags()), comptime which("a"));
}
// expect: tags text 1 0
// expect: tags text
// case: predicate_false_on_moved_narrower_union_member
// expect: S
type P = { v: string };
type Q = { v: string; w: string };
type S = { n: i64; p: P };
type B = { n: i64; p: Q };
function mk(): P {
  return { v: "m" + `${3}` };
}
function isB(_x: S | B, y: boolean): _x is B {
  return y;
}
function main(): void {
  const s: S = { n: 1, p: mk() };
  const u: S | B = s;
  if (isB(u, false)) console.log("B");
  else console.log("S");
}
// case: match_or_string_literals_does_not_read_guarded_number
// expect: other ab ab
function isNumOrStr(v: Ref<unknown>): v is number | string {
  return typeof v === "number" || typeof v === "string";
}
function classify(v: unknown): string {
  if (isNumOrStr(v)) {
    return match (v) {
      case "a" | "b" => "ab",
      case _ => "other",
    };
  }
  return "none";
}
function main(): void {
  const big: i64 = 9007199254740993;
  console.log(classify(big), classify("a"), classify("b"));
}

// case: owned_unknown_under_number_guard_passed_as_unknown
// expect: 9007199254740993
// expect: 9007199254740993 9007199254740993
function isNum(v: Ref<unknown>): v is number {
  return typeof v === "number";
}
function isI64(v: Ref<unknown>): v is i64 {
  return typeof v === "number";
}
function logUnk(v: Ref<unknown>): void {
  if (isI64(v)) console.log(v);
}
function main(): void {
  const v1: unknown = 9007199254740993;
  const v2: unknown = 9007199254740993;
  const v3: unknown = 9007199254740993;
  let out: unknown[] = [];
  let m = new Map<string, unknown>();
  if (isNum(v1)) out.push(v1);
  if (isNum(v2)) m.set("a", v2);
  if (isNum(v3)) logUnk(v3);
  const first = out[0]!.clone();
  const second = m.get("a")!.clone();
  if (isI64(first) && isI64(second)) console.log(first, second);
}

// case: predicate_number_or_string_on_union_bounded_param
// expect: yes yes no yes
function isNumOrStr(v: Ref<unknown>): v is number | string {
  return typeof v === "number" || typeof v === "string";
}
function checkParam<T extends i64 | string | null>(v: T): string {
  if (isNumOrStr(v)) return "yes";
  return "no";
}
function main(): void {
  const u: i64 | string | null = 42;
  console.log(
    checkParam<i64>(5),
    checkParam<string>("hi"),
    checkParam<null>(null),
    checkParam<i64 | string | null>(u),
  );
}
