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
// panic: the type predicate 'isNum' said 'v' is 'i128', but it holds a 'u128'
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
// panic: the type predicate given to 'filter' said an element is a 'string', but it isn't
// case: predicates_find_lying
function main(): void {
  const values: (string | i64)[] = [7];
  const found = values.find((x): x is string => true);
  console.log(found === null);
}
// panic: the type predicate given to 'find' said an element is a 'string', but it isn't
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
