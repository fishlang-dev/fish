// case: pattern_checks
// expect: 12px is a size
// expect: 1.5px is a size
// expect: px is not
// expect: 12 is not
// expect: 12pxx is not
// A plain string tested with 'matches' is the template literal type inside the 'if'.
type Px = `${number}px`;
function width(p: Px): string { return p; }
function describe(s: string): string {
  if (s matches `${number}px`) return `${width(s)} is a size`;
  return `${s} is not`;
}
function main() {
  for (const s of ["12px", "1.5px", "px", "12", "12pxx"]) console.log(describe(s));
}
// case: pattern_checks_alias
// expect: id-7 true
// expect: id-07 false
// expect: id--3 true
// expect: id-1.5 false
// expect: id-300 false
// An integer hole takes what an integer of its type prints as, in its range.
type Id = `id-${i8}`;
function main() {
  for (const s of ["id-7", "id-07", "id--3", "id-1.5", "id-300"]) console.log(s, s matches Id);
}
// case: pattern_checks_else
// expect: auto
// expect: 3px
// The false branch keeps the string as it was, and a union of a pattern and literals is tested as
// either.
type Length = `${number}px` | "auto";
function show(l: Length): string { return l; }
function main() {
  for (const s of ["auto", "3px"]) {
    if (!(s matches Length)) console.log("not a length");
    else console.log(show(s));
  }
}
// case: pattern_checks_holes
// expect: true true false false
// Several holes split as TypeScript splits them: each takes text up to the next piece.
function main() {
  const v = (s: string): boolean => s matches `${i64}x${i64}`;
  console.log(v("1920x1080"), v("0x0"), v("1920x"), v("x1080"));
}
// case: pattern_checks_and
// expect: 10px
// A 'matches' on the left of '&&' narrows the right side.
type Px = `${number}px`;
function px(p: Px): string { return p; }
function main() {
  const s: string = "10px";
  if (s matches Px && px(s).length > 2) console.log(px(s));
}
// case: pattern_checks_parse
// expect: 4px
// expect: none
// parsePattern gives the string as the type when it matches, and null when it doesn't.
type Px = `${number}px`;
function width(p: Px): string { return p; }
function main() {
  const a = parsePattern<Px>("4px");
  console.log(a !== null ? width(a) : "none");
  const b = parsePattern<Px>("wide");
  console.log(b !== null ? width(b) : "none");
}
// case: pattern_checks_name
// expect: 3
// 'matches' on its own is still a name, and only binds as an operator on its operand's line.
function matches(x: i64): i64 { return x + 1; }
function main() {
  const n = matches(1)
  matches(n)
  console.log(n + 1);
}
// case: pattern_checks_not_pattern
// error: 'matches' and 'parsePattern' test a string against a template literal type like `${number}px` or string literals, not 'i64'
function main() {
  const s = "1";
  console.log(s matches i64);
}
// case: pattern_checks_not_string
// error: argument of type 'i64' is not assignable to parameter of type 'string'
function main() {
  const n: i64 = 1;
  console.log(n matches `${number}px`);
}
// case: pattern_checks_parse_args
// error: 'parsePattern' takes the type to parse as and the string
function main() {
  console.log(parsePattern("1px"));
}
// case: pattern_as_drops_another_pattern
type Tag = `a-${string}`
type Mark = `b-${string}`

function made(n: i64): Tag | Mark | i64 {
  return n > 1 ? "b-1" : "a-1"
}

function main() {
  console.log(made(2) as Tag | i64)
}
// error: 'as' can't narrow
// case: pattern_as_drops_another_pattern_for_one
type Tag = `a-${string}`
type Mark = `b-${string}`

function made(n: i64): Tag | Mark | i64 {
  return n > 1 ? "b-1" : "a-1"
}

function main() {
  console.log(made(2) as Tag)
}
// error: 'as' can't narrow

// case: pattern_generic_calls_generic
// expect: 2 2 2
// expect: [ 'id-1', 'id-2' ] id-3
// expect: 4 1
// expect: 2 1
// expect: [ 'id-1', null ] [ [ 'id-1' ] ] [ { id: 'id-1' } ]
// expect: [ 'id-1' ]
type Id = `id-${string}`;

function count<X>(xs: Iterable<X>): i64 {
  let n: i64 = 0;
  for (const _x of xs) n += 1;
  return n;
}

function size<X>(xs: Ref<X[]>): usize {
  return xs.length;
}

function same<X>(xs: X[]): X[] {
  return xs;
}

function one<X>(x: X): X {
  return x;
}

function* yielded<X>(x: X): Generator<X> {
  yield x;
}

async function later<X>(xs: X[]): Promise<X[]> {
  return xs;
}

function counted<X>(xs: X[]): i64 {
  return count(xs);
}

function recounted<X>(xs: Iterable<X>): i64 {
  return count(xs);
}

function sized<X>(xs: Ref<X[]>): usize {
  return size(xs);
}

function through<X>(xs: X[]): X[] {
  return same(xs);
}

function oneThrough<X>(x: X): X {
  return one<X>(x);
}

function down<X>(xs: X[], n: i64): i64 {
  return n === 0 ? count(xs) * 2 : down(xs, n - 1);
}

function yieldedCount<X>(x: X): i64 {
  return count(yielded(x));
}

async function laterThrough<X>(xs: X[]): Promise<X[]> {
  return await later(xs);
}

class Held<X> {
  xs: X[] = [];

  add(this: Mut<this>, x: X): void {
    this.xs.push(x);
  }

  size(): usize {
    return size(this.xs);
  }
}

async function main(): Promise<void> {
  const ids: Id[] = ["id-1", "id-2"];
  console.log(counted(ids.slice()), recounted(ids.slice()), sized(ids));
  const third: Id = "id-3";
  const again: Id = oneThrough(third);
  console.log(through(ids.slice()), again);
  const fourth: Id = "id-4";
  console.log(down(ids.slice(), 3), yieldedCount(fourth));
  let held = new Held<Id>();
  held.add("id-5");
  console.log(ids.length, held.size());
  const maybe: (Id | null)[] = ["id-1", null];
  const nested: Id[][] = [["id-1"]];
  const objects: { id: Id }[] = [{ id: "id-1" }];
  console.log(through(maybe), through(nested), through(objects));
  const last: Id[] = ["id-1"];
  console.log(await laterThrough(last));
}

// case: pattern_generic_callback
// expect: [ 7, 7 ]
type Id = `id-${string}`;

function each<X, Y>(xs: Ref<X[]>, f: (x: Ref<X>) => Y): Y[] {
  return xs.map((x) => f(x));
}

function sevens<X>(xs: Ref<X[]>): i64[] {
  return each(xs, (_x) => 7);
}

function main() {
  const ids: Id[] = ["id-1", "id-2"];
  console.log(sevens(ids));
}

// case: pattern_generic_callback_keeps_it
// error: error[E0104]: the type argument for 'X' can't be both '`id-${string}`' and
type Id = `id-${string}`;

function each<X>(xs: Ref<X[]>, f: (x: Ref<X>) => X): X[] {
  return xs.map((x) => f(x));
}

function main() {
  const ids: Id[] = ["id-1"];
  console.log(each(ids, (_x) => "zz"));
}

// case: pattern_field_checked_empty
// error: is not assignable to type 'null | `id-${string}`'
// error: is not assignable to type 'null | `id-${string}`'
type Id = `id-${string}`;

function main(): void {
  const s: string = process.argv.length > 90 ? "id-1" : "x";
  let h: { v: Id | null; w: Id | null } = { v: null, w: null };
  if (h.v === null) h.v = s;
  h.w ??= "abc";
  console.log(h);
}

// case: pattern_sent_to_generator
// error: is not assignable
type Id = `id-${string}`;

function* asked(): Generator<i64, void, Id> {
  const id: Id = yield 1;
  console.log(id);
}

function main(): void {
  const s: string = process.argv.length > 90 ? "id-1" : "x";
  let g = asked();
  g.next("id-1");
  g.next(s);
}

// case: pattern_sent_to_generator_fits
// expect: id-7
type Id = `id-${string}`;

function* asked(): Generator<i64, void, Id> {
  const id: Id = yield 1;
  console.log(id);
}

function main(): void {
  let g = asked();
  g.next("id-1");
  g.next(`id-7`);
}

// case: pattern_union_carried
// expect: C { v: 'abc' }
// expect: Held { a: { k: 'abc' }, b: { r: 'abc' } }
// expect: abc
// expect: abc abc
// expect: [ 'abc', 'abc' ]
type Key = `a${string}` | `b${string}`
interface Keyed {
  v: Key
  same(v: Key): Key
}
class C implements Keyed {
  v: Key
  constructor(v: Key) { this.v = v }
  same(v: Key): Key { return v }
}
class Held {
  a: { k: Key; o?: i64 }
  b: { r: string & MinLength<2>; o?: i64 }
  constructor() {
    this.a = { k: "abc" }
    this.b = { r: "abc" as string & MinLength<2> }
  }
}
async function get(ms: i64): Promise<Key> {
  await sleep(ms)
  return "abc"
}
async function main() {
  console.log(new C("abc"))
  console.log(new Held())
  const calls: ((v: Key) => Key)[] = [(v) => v]
  for (const call of calls) console.log(call("abc"))
  const keyed: Dyn<Keyed>[] = [new C("abc")]
  for (const k of keyed) console.log(k.v, k.same("abc"))
  console.log(await Promise.all([get(1), get(2)]))
}


// case: pattern_fn_field_and_promise
// expect: /a /x
type SlashPath = `/${string}`;
class Holder {
  f: (a: SlashPath) => SlashPath;
  constructor(f: (a: SlashPath) => SlashPath) {
    this.f = f;
  }
}
async function main(): Promise<void> {
  const h = new Holder((a) => a);
  const p = new Promise<SlashPath>((ok) => ok("/x"));
  const v = await p;
  console.log(h.f("/a"), v);
}

// case: generic_bool_discriminated_union_with_pattern
// expect: /ok /p
type Res<X> = { ok: true; v: X } | { ok: false; e: string };
type ApiPath = `/${string}`;
function okRes<X>(v: X): Res<X> {
  return { ok: true, v };
}
async function main(): Promise<void> {
  const r = okRes<ApiPath>("/ok");
  const p = new Promise<ApiPath>((ok) => ok("/p"));
  const pv = await p;
  if (r.ok === true) console.log(r.v, pv);
}
