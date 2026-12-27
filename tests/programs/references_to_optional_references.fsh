// case: optional_reference_read_through_a_reference
// A parameter borrowing a `Ref<T> | null` reads whether it is empty, and what it refers to, from the
// variable, field or element lent to it.
class Row {
  name: string;
  n: i64;
  constructor(name: string, n: i64) {
    this.name = name;
    this.n = n;
  }
}
type Held = { row: Ref<Row> | null };
function text(v: Ref<Ref<string> | null>): void {
  console.log(v === null);
}
function show(v: Ref<Ref<Row> | null>): string {
  return v === null ? "none" : "some";
}
function count(v: Ref<Ref<Row> | null>): i64 {
  return v!.n;
}
function either(v: Ref<Ref<Row> | null>, other: Ref<Row>): string {
  const row = v ?? other;
  return row.name;
}
function onward(v: Ref<Ref<Row> | null>): string {
  const again: Ref<Ref<Row> | null> = v;
  const kind = (): string => show(again);
  return v !== null ? show(v) + kind() : "empty";
}
function unwrapped(v: Ref<Ref<Row> | null>): Ref<Row> {
  return v!;
}
function missing(v: Ref<Ref<Row> | undefined>): boolean {
  return v === undefined;
}
function empty<T>(v: Ref<Ref<T> | null>): boolean {
  return v === null;
}
function bump(v: Mut<Mut<Row> | null>): void {
  const row = v!;
  row.n += 1;
}
function narrowed(o: Ref<Row> | null): void {
  if (o === null) {
    console.log(show(o));
    return;
  }
  console.log(show(o), count(o), o.n);
}
function main(): void {
  const s = "a" + "b";
  const r: Ref<string> | null = s;
  text(r);
  const a: Row = new Row("first", 1);
  const b: Row = new Row("second", 2);
  let q: Ref<Row> | null = a;
  console.log(show(q), count(q), either(q, b), onward(q), unwrapped(q).name);
  q = null;
  console.log(show(q), either(q, b), onward(q), empty(q), show(null));
  narrowed(a);
  narrowed(null);
  let held: Held = { row: b };
  const rows: (Ref<Row> | null)[] = [a, null];
  console.log(show(held.row), count(held.row), show(rows[0]), show(rows[1]));
  held.row = null;
  console.log(show(held.row), rows.map((x) => show(x)).join());
  const u: Ref<Row> | undefined = a;
  console.log(missing(u), missing(undefined));
  let c: Row = new Row("third", 3);
  let m: Mut<Row> | null = c;
  bump(m);
  bump(m);
  console.log(c.n);
}
// expect: false
// expect: some 1 first somesome first
// expect: none second empty true none
// expect: some 1 1
// expect: none
// expect: some 2 some none
// expect: none some,none
// expect: false true
// expect: 5
// case: optional_reference_read_through_a_reference_async
type Row = { name: string; n: i64 };
function show(v: Ref<Ref<Row> | null>): string {
  return v === null ? "none" : "some";
}
async function later(v: Ref<Ref<Row> | null>): Promise<void> {
  await sleep(0);
  console.log(v === null);
  if (show(v) === "none") return;
  const row = v!;
  await sleep(0);
  console.log(row.name);
}
async function go(o: Ref<Row> | null): Promise<void> {
  if (o === null) {
    console.log("nothing");
    return;
  }
  console.log(show(o));
  await sleep(0);
  console.log(show(o), o.n);
}
async function main(): Promise<void> {
  const a: Row = { name: "first" + "!", n: 1 };
  let q: Ref<Row> | null = a;
  await later(q);
  q = null;
  await later(q);
  await go(a);
  await go(null);
}
// expect: false
// expect: first!
// expect: true
// expect: some
// expect: some 1
// expect: nothing
// case: optional_reference_narrowed_through_a_reference
// Once a check finds the reference, the variable is what it refers to, for every later test.
class Cat {
  lives: i64 = 9;
}
class Dog {
  name: string = "Rex";
}
function size(v: Ref<Ref<string> | null>): usize {
  return v === null ? 0 : v.length;
}
function text(v: Ref<Ref<string> | null>): void {
  if (v === null) return;
  console.log(v.length, v === "ab", `${v}!`, size(v));
  switch (v) {
    case "ab":
      console.log("two");
      break;
    default:
      console.log("other");
  }
}
function kind(v: Ref<Ref<string | i64> | null>): void {
  if (v !== null) {
    if (typeof v === "string") console.log(typeof v, v.length);
    else console.log(typeof v, v + 1);
  } else console.log("null");
}
function unchecked(v: Ref<Ref<string | i64> | null>): void {
  if (typeof v === "string") console.log("string", v.length);
  else console.log("other", v === null);
}
function pet(v: Ref<Ref<Cat | Dog> | null>): void {
  if (v instanceof Cat) console.log("cat", v.lives);
  else if (v !== null) console.log("dog", v.name);
}
function list(v: Ref<Mut<i64[]> | null>): void {
  if (v !== null) console.log(Array.isArray(v), v.length, v[0]);
}
async function later(v: Ref<Ref<string> | null>): Promise<void> {
  if (v === null) return;
  await sleep(0);
  console.log(v.length, size(v));
}
async function main(): Promise<void> {
  const t = "a" + "b";
  const a: Ref<string> | null = t;
  text(a);
  const s: string | i64 = t.repeat(3);
  const n: string | i64 = 4;
  const b: Ref<string | i64> | null = s;
  const c: Ref<string | i64> | null = n;
  const none: Ref<string | i64> | null = null;
  kind(b);
  kind(c);
  kind(none);
  unchecked(b);
  unchecked(c);
  unchecked(none);
  const dog: Cat | Dog = new Dog();
  const cat: Cat | Dog = new Cat();
  const d: Ref<Cat | Dog> | null = dog;
  const e: Ref<Cat | Dog> | null = cat;
  pet(d);
  pet(e);
  let xs = [5, 6];
  const l: Mut<i64[]> | null = xs;
  list(l);
  await later(a);
}
// expect: 2 true ab! 2
// expect: two
// expect: string 6
// expect: number 5
// expect: null
// expect: string 6
// expect: other false
// expect: other true
// expect: dog Rex
// expect: cat 9
// expect: true 2 5
// expect: 2 2
// case: optional_reference_changed_while_borrowed
// error: cannot change 'q' while 'z' borrows 'q' and is used later
type Row = { n: i64 };
function main(): void {
  const a: Row = { n: 1 };
  let q: Ref<Row> | null = a;
  const z: Ref<Ref<Row> | null> = q;
  q = null;
  console.log(z === null);
}
// case: optional_reference_field_changed_while_borrowed
// error: cannot change 'held.row' while 'z' borrows 'held.row' and is used later
type Row = { n: i64 };
function main(): void {
  const a: Row = { n: 1 };
  let held: { row: Ref<Row> | null } = { row: a };
  const z: Ref<Ref<Row> | null> = held.row;
  held.row = null;
  console.log(z === null);
}
// case: optional_reference_outlived_by_its_borrow
// error: 'q' doesn't live long enough: 'xs' still borrows it after its block ends
type Row = { n: i64 };
function main(): void {
  const a: Row = { n: 1 };
  let xs: Ref<Ref<Row> | null>[] = [];
  {
    const q: Ref<Row> | null = a;
    xs.push(q);
  }
  for (const x of xs) console.log(x === null);
}
// case: optional_reference_param_returned_by_reference
// error: can't return a reference to 'd', which belongs to this function
type Row = { n: i64 };
function f(d: Ref<Row> | null): Ref<Ref<Row> | null> {
  return d;
}
function main(): void {
  const a: Row = { n: 1 };
  console.log(f(a) === null);
}
// case: optional_reference_returned_through_its_borrow
// error: can't return a reference to 'q', which belongs to this function
class Row {
  n: i64 = 1;
}
function f(d: Mut<Row>): Mut<Mut<Row> | null> {
  let q: Mut<Row> | null = d;
  const z: Mut<Mut<Row> | null> = q;
  return z;
}
function main(): void {
  let a = new Row();
  console.log(f(a) === null);
}
// case: shorthand_borrow_keeps_what_the_variable_holds
// error: cannot change 'a.name' while 'h' borrows 'a' and is used later
type Row = { name: string };
type Held = { row: Ref<Row> };
function main(): void {
  let a: Row = { name: "a string long enough to live on the heap" };
  const held: Held = { row: a };
  const h: { held: Ref<Held> } = { held };
  a.name = "b".repeat(40);
  console.log(h.held.row.name);
}
