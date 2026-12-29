// case: nullish_keeps_a_wider_fallback
// expect: {"v":"q","w":"kept"} {"v":"q","w":"kept"} {"v":"p"}
// expect: {"v":"q","w":"kept"} {"v":"q","w":"kept"} {"v":"q","w":"kept"}
// expect: {"v":"q","w":"kept"} {"v":"q","w":"kept"} [{"v":"q","w":"kept"}]
// expect: {"v":"l","w":"m"} {"v":"l","w":"m"} {"v":"l","w":"m"}
// expect: q q q
type P = { v: string };
type Q = { v: string; w: string };
type U = P | Q;
class Bx<A> {
  x: A;
  constructor(x: A) {
    this.x = x;
  }
  set(this: Mut<this>, x: A): void {
    this.x = x;
  }
}
class Mt {
  on<A>(a: A): A {
    return a;
  }
}
function p(k: i64): P | null {
  return k > 0 ? { v: "p" } : null;
}
function q(): Q {
  return { v: "q", w: "kept" };
}
function id<A>(a: A): A {
  return a;
}
function s(u: U): string {
  return JSON.stringify(u);
}
function plain(k: i64): P {
  return p(k) ?? q();
}
function main(): void {
  const k: i64 = 0;
  const x = p(k) ?? q();
  console.log(s(x), s(p(k) ?? p(k) ?? q()), s(p(1) ?? q()));
  const b: U = (p(k) ?? p(k) ?? (k > 0 ? null : q()))!;
  console.log(s((p(k) ?? q()) as U), s(id<U>(p(k) ?? q())), s(b));
  let set = new Bx<U>({ v: "p" });
  set.set(p(k) ?? q());
  const xs = [p(k) ?? q()];
  console.log(s(new Bx<U>(p(k) ?? q()).x), s(set.x), JSON.stringify(xs));
  console.log(
    s((p(k) ?? { v: "l", w: "m" }) as U),
    s(id<U>(p(k) ?? { v: "l", w: "m" })),
    s(new Mt().on<U>(p(k) ?? { v: "l", w: "m" })),
  );
  const y: P = p(k) ?? q();
  console.log(y.v, plain(k).v, (p(k) ?? q()).v);
}

// case: nullish_keeps_fields_further_in
// expect: {"a":{"v":"q","w":"kept"}} [{"v":"q","w":"kept"}]
// expect: {"a":{"v":"q","w":"kept"}} 2
type P = { v: string };
type Q = { v: string; w: string };
class De {
  n: i64 = 1;
  m: i64 = 2;
}
function q(): Q {
  return { v: "q", w: "kept" };
}
function main(): void {
  const k: i64 = 0;
  const a: { a: P } | null = k > 0 ? { a: { v: "p" } } : null;
  const ps: P[] | null = k > 0 ? [{ v: "p" }] : null;
  console.log(JSON.stringify(a ?? { a: q() }), JSON.stringify(ps ?? [q()]));
  const c = k > 0 ? { a: { v: "p" } } : { a: q() };
  const n: { n: i64 } | null = k > 0 ? { n: 5 } : null;
  const d = n ?? new De();
  console.log(JSON.stringify(c), d instanceof De ? d.m : 0);
}

// case: inferred_return_keeps_fields
// error: this returns a '{ v: string; w: string }', and an earlier 'return' made the return type '{ v: string }', which would drop some of it; write the function's return type
type P = { v: string };
type Q = { v: string; w: string };
function p(): P {
  return { v: "p" };
}
function q(): Q {
  return { v: "q", w: "w" };
}
function f(k: i64) {
  if (k > 0) return p();
  return q();
}
function main(): void {
  console.log(f(0).v);
}

// case: nullish_beside_a_conditional_of_a_union
// expect: {"v":"w","w":"ww","z":"wz"} {"v":"q","w":"kept"}
// expect: a s 1
type Q = { v: string; w: string };
type W = { v: string; w: string; z: string };
function q(k: i64): Q | null {
  return k > 1 ? { v: "q", w: "kept" } : null;
}
function w(k: i64): W | null {
  return k > 2 ? { v: "w", w: "", z: "" } : null;
}
function made(k: i64): Q | W {
  return (
    w(k) ??
    (k > 0 ? { v: "q", w: "kept" } : (q(k) ?? { v: "w", w: "ww", z: "wz" }))
  );
}
function n(k: i64): i64 | null {
  return k > 1 ? 1 : null;
}
function text(k: i64): string {
  const x = n(k) ?? (k > 0 ? "s" : (n(k) ?? "a"));
  return typeof x === "string" ? x : `${x}`;
}
function main(): void {
  console.log(JSON.stringify(made(0)), JSON.stringify(made(1)));
  console.log(text(0), text(1), text(2));
}

// case: nullish_beside_a_conditional_inferred
// expect: {"v":"w","w":"ww","z":"wz"} {"v":"q","w":"kept"}
type Q = { v: string; w: string };
type W = { v: string; w: string; z: string };
function q(): Q {
  return { v: "q", w: "kept" };
}
function w(): W {
  return { v: "w", w: "ww", z: "wz" };
}
function made(k: i64): string {
  const a: W | null = k > 2 ? w() : null;
  const b: Q | null = k > 2 ? q() : null;
  const x = a ?? (k > 0 ? q() : (b ?? w()));
  return JSON.stringify(x);
}
function main(): void {
  console.log(made(0), made(1));
}

// case: nullish_between_references_beside_a_conditional
// expect: 8 seven 7
type Text = string | i64;
function f(a: Ref<Text>, b: Ref<i64 | undefined>, c: boolean): string {
  const r = b ?? (c ? a : a);
  return typeof r === "string" ? r : `${r}`;
}
function main(): void {
  const x: Text = "seven";
  const y: Text = 7;
  const z: i64 | undefined = 8;
  console.log(f(x, z, true), f(x, undefined, true), f(y, undefined, false));
}

// case: nullish_beside_a_conditional_only_one_side_fits
// The side that fits the first type isn't left made one when the other doesn't.
// expect: 1 a 2
// expect: {"v":"f","xs":[{"v":"x","w":"w"}]} {"v":"a"}
type A = { v: string };
type E = { v: string; xs: { v: string }[] };
type F = { v: string; xs: { v: string; w: string }[] };
function none(k: i64): Set<i64> | null {
  return k > 9 ? new Set<i64>() : null;
}
function size(k: i64): string {
  const x =
    none(k) ?? (k < 1 ? new Set<i64>([1]) : k < 2 ? "a" : new Set<i64>([1, 2]));
  return typeof x === "string" ? x : `${x.size}`;
}
function e(k: i64): E | null {
  return k > 9 ? { v: "e", xs: [] } : null;
}
function f(): F {
  return { v: "f", xs: [{ v: "x", w: "w" }] };
}
function a(): A {
  return { v: "a" };
}
function deep(k: i64, base: F): string {
  const x = (k < 9 ? null : (e(k) ?? base)) ?? (k < 1 ? f() : a());
  return JSON.stringify(x);
}
function main(): void {
  console.log(size(0), size(1), size(2));
  console.log(deep(0, f()), deep(1, f()));
}

// case: choice_of_references_of_different_widths
// A parameter written as the narrower type is lent it, and an inferred name holds either.
// expect: q q q
// expect: {"v":"q"} {"v":"q","w":"w"} {"v":"p"}
type P = { v: string };
type Q = { v: string; w: string };
class Reader {
  read(x: Ref<P>): string {
    return x.v;
  }
}
function read(x: Ref<P>): string {
  return x.v;
}
function text(x: Ref<P>): string {
  return JSON.stringify(x);
}
function f(k: i64, a: Ref<P>, b: Ref<Q>): string {
  const r = new Reader();
  return `${read(k > 0 ? a : b)} ${r.read(k > 0 ? a : b)} ${(k > 0 ? a : b).v}`;
}
function lent(k: i64, a: Ref<P>, b: Ref<Q>): string {
  return text(k > 0 ? a : b);
}
function held(k: i64, a: Ref<P>, b: Ref<Q>): string {
  const x = k > 0 ? a : b;
  return JSON.stringify(x);
}
function main(): void {
  const p: P = { v: "p" };
  const q: Q = { v: "q", w: "w" };
  console.log(f(0, p, q));
  console.log(lent(0, p, q), held(0, p, q), held(1, p, q));
}

// case: nullish_literal_takes_its_declared_member
// A literal's numbers, arrays, strings and objects take the types of the member it names.
// expect: {"v":"x","n":3} {"v":"x","n":3} {"v":"x","n":3} {"v":"x","n":3}
// expect: {"v":"x","o":"r"} {"v":"x","a":[1]} {"v":"x","a":[]} {"v":"x","d":{"n":1}}
// expect: [{"v":"x","n":3}] {"i":{"v":"x","n":3}} {"v":"x","n":3} {"v":"x","n":3}
// expect: {"v":"x","n":3} {"v":"a"} {"v":"p"} {"v":"x","n":3}
type P = { v: string };
type N = { v: string; n: number };
type S =
  | P
  | N
  | { v: string; o: "r" | "g" }
  | { v: string; a: number[] }
  | { v: string; d: { n: number } };
class Holder {
  s: S;
  constructor(s?: S) {
    this.s = s ?? { v: "x", n: 3 };
  }
}
function none(k: i64): S | null {
  return k > 0 ? { v: "s" } : null;
}
function p(k: i64): P | null {
  return k > 0 ? { v: "p" } : null;
}
function id<A>(a: A): A {
  return a;
}
function back(s: S | null): S {
  return s ?? { v: "x", n: 3 };
}
function text(s: S): string {
  return JSON.stringify(s);
}
function main(): void {
  const k: i64 = 0;
  const x: S = none(k) ?? { v: "x", n: 3 };
  let y: S = { v: "y" };
  y = none(k) ?? { v: "x", n: 3 };
  console.log(text(x), text(y), text(back(null)), text(new Holder().s));
  const o: S = none(k) ?? { v: "x", o: "r" };
  const a: S = none(k) ?? { v: "x", a: [1] };
  const e: S = none(k) ?? { v: "x", a: [] };
  const d: S = none(k) ?? { v: "x", d: { n: 1 } };
  console.log(text(o), text(a), text(e), text(d));
  const xs: S[] = [none(k) ?? { v: "x", n: 3 }];
  const h: { i: S } = { i: none(k) ?? { v: "x", n: 3 } };
  const c = (none(k) ?? { v: "x", n: 3 }) as S;
  console.log(
    JSON.stringify(xs),
    JSON.stringify(h),
    text(c),
    text(id<S>((none(k) ?? { v: "x", n: 3 })!)),
  );
  const t: S = p(k) ?? (k < 1 ? { v: "x", n: 3 } : { v: "a" });
  const f: S = none(k) ?? (k < 1 ? { v: "a" } : { v: "x", n: 3 });
  const g: S = p(1) ?? { v: "x", n: 3 };
  console.log(text(t), text(f), text(g), text(p(k) ?? { v: "x", n: 3 }));
}

// case: nullish_beside_literals_of_different_shapes
// A side that would have to become the first type is left alone when the other side can't.
// expect: nf ok {"msg":"nf","code":404}
// expect: [2,3] {"y":"a"} 3 a
// expect: {"v":"l","z":4} {"v":"a"} {"v":"l","z":5}
type Failure = { code: number; msg: string };
type Z = { v: string; z: number };
function failed(k: i64): Failure | undefined {
  return k > 9 ? { code: 1, msg: "m" } : undefined;
}
function zs(k: i64): Z | null {
  return k > 9 ? { v: "z", z: 1 } : null;
}
function list(k: i64): number[] | null {
  return k > 9 ? [1] : null;
}
function count(k: i64): number | null {
  return k > 9 ? 1 : null;
}
function answer(k: i64) {
  return failed(k) ?? (k < 1 ? { msg: "nf", code: 404 } : { msg: "ok" });
}
function shown(k: i64): string {
  return JSON.stringify(list(k) ?? (k < 1 ? [2, 3] : { y: "a" }));
}
function sum(k: i64): string {
  const x = count(k) ?? (k < 1 ? 2 + 1 : "a");
  return typeof x === "string" ? x : `${x}`;
}
function deep(k: i64): string {
  const x =
    zs(k) ??
    (k < 1
      ? { v: "l", z: 3 + 1 }
      : k < 2
        ? { v: "a" }
        : { v: "l", z: k > 5 ? 1 : 5 });
  return JSON.stringify(x);
}
function main(): void {
  const first = answer(0);
  console.log(first.msg, answer(1).msg, JSON.stringify(first));
  console.log(shown(0), shown(1), sum(0), sum(1));
  console.log(deep(0), deep(1), deep(2));
}

// case: nullish_falls_back_to_a_parameter_with_more_fields
// expect: d d d d a
// expect: {"url":"d","pool":4} {"url":"a"} {"url":"d","pool":4} pool 4
// expect: {"url":"d"} {"url":"d"} {"url":"d","pool":4,"tag":1} d
type Db = { url: string };
type Full = { url: string; pool: number };
type Tagged = { url: string; pool: number; tag: number };
function base(): Full {
  return { url: "d", pool: 4 };
}
function either(db: Db | null, base: Full): string {
  return (db ?? base).url;
}
function named(db: Db | null, base: Full): string {
  const d = db ?? base;
  return d.url;
}
function looked(m: Map<string, Db>, base: Full): string {
  const d = m.get("a") ?? base;
  return d.url;
}
function found(xs: Db[], base: Full): string {
  const d = xs.find((x) => x.url === "z") ?? base;
  return d.url;
}
function shown(db: Db | null, base: Full): string {
  const d = db ?? base;
  return JSON.stringify(d);
}
function made(db: Db | null, base: Full): Db | Full {
  return db ?? base;
}
function narrowed(db: Db | null, base: Full): string {
  const d = db ?? base;
  return "pool" in d ? `pool ${d.pool}` : "none";
}
function declared(db: Db | null, base: Full): Db {
  return db ?? base;
}
function written(db: Db | null, base: Db): string {
  const d = db ?? base;
  return JSON.stringify(d);
}
function kept<T extends Full>(db: Db | null, base: T): string {
  const d = db ?? base;
  return JSON.stringify(d);
}
function taken<T extends Full>(db: Db | null, base: T): string {
  const { url } = db ?? base;
  return url;
}
function main(): void {
  console.log(
    either(null, base()),
    named(null, base()),
    looked(new Map<string, Db>(), base()),
    found([], base()),
    either({ url: "a" }, base()),
  );
  console.log(
    shown(null, base()),
    shown({ url: "a" }, base()),
    JSON.stringify(made(null, base())),
    narrowed(null, base()),
  );
  const tagged: Tagged = { url: "d", pool: 4, tag: 1 };
  console.log(
    JSON.stringify(declared(null, base())),
    written(null, base()),
    kept(null, tagged.clone()),
    taken(null, tagged),
  );
}

// case: spread_of_a_nullish_union
// error: which holds either type; check which member it holds first, or declare a variable for it as '{ url: string }'
type Db = { url: string };
type Full = { url: string; pool: i64 };
function merged(db: Db | null, base: Full): string {
  return JSON.stringify({ ...(db ?? base) });
}
function main(): void {
  console.log(merged(null, { url: "d", pool: 4 }));
}

// case: rest_pattern_over_a_nullish_union
// error: rest patterns over a union of objects are not supported yet; declare a variable for it as '{ v: string }'
type P = { v: string };
type Q = { v: string; w: string };
function p(k: i64): P | null {
  return k > 0 ? { v: "p" } : null;
}
function q(): Q {
  return { v: "q", w: "w" };
}
function main(): void {
  const { v, ...rest } = p(0) ?? q();
  console.log(v, rest);
}

// case: union_lent_to_a_narrower_parameter
// error: a reference lends a value as it is, and this one is a union; check which member it holds first, or declare 'y' as '{ v: string }'
type P = { v: string };
type Q = { v: string; w: string };
function p(k: i64): P | null {
  return k > 0 ? { v: "p" } : null;
}
function q(): Q {
  return { v: "q", w: "w" };
}
function set(x: Mut<P>): void {
  x.v = "z";
}
function main(): void {
  let y = p(0) ?? q();
  set(y);
  console.log(y.v);
}

// case: callback_returns_what_its_type_declares
// expect: {"v":"q"} {"v":"q"} {"v":"q","w":"kept"} [{"v":"p"},{"v":"q"}] {"v":"q"}
type P = { v: string };
type Q = { v: string; w: string };
type Job = { make: (k: i64) => P };
function p(): P {
  return { v: "p" };
}
function q(): Q {
  return { v: "q", w: "kept" };
}
function run(make: (k: i64) => P): P {
  return make(0);
}
function main(): void {
  const one: (k: i64) => P = (k) => {
    if (k > 0) return p();
    return q();
  };
  const job: Job = {
    make: (k) => {
      if (k > 0) return p();
      return q();
    },
  };
  const either: (k: i64) => P | Q = (k) => {
    if (k > 0) return p();
    return q();
  };
  const mapped: P[] = [1, 0].map((k) => {
    if (k > 0) return p();
    return q();
  });
  const passed = run((k) => {
    if (k > 0) return p();
    return q();
  });
  console.log(
    JSON.stringify(one(0)),
    JSON.stringify(job.make(0)),
    JSON.stringify(either(0)),
    JSON.stringify(mapped),
    JSON.stringify(passed),
  );
}

// case: nullish_between_arrays_says_what_to_declare
// error: property 'length' does not exist on type '{ v: string; w: string }[] | { v: string }[]'; declare 'x' as '{ v: string }[]'
type P = { v: string };
type Q = { v: string; w: string };
function all(k: i64): P[] | null {
  return k > 0 ? [{ v: "p" }] : null;
}
function main(): void {
  const q: Q = { v: "q", w: "kept" };
  const x = all(0) ?? [q];
  console.log(x.length);
}

// case: nullish_between_arrays_declared
// expect: 1 q
// expect: 1 p
type P = { v: string };
type Q = { v: string; w: string };
function all(k: i64): P[] | null {
  return k > 0 ? [{ v: "p" }] : null;
}
function q(): Q {
  return { v: "q", w: "kept" };
}
function main(): void {
  for (const k of [0, 1]) {
    const x: P[] = all(k) ?? [q()];
    for (const y of x) console.log(x.length, y.v);
  }
}

// case: shared_fields_of_a_union_change_in_place
// expect: {"v":"z!","n":6,"xs":[5,9,100],"w":"kept"} 3 z!
// expect: {"v":"z!","n":3,"xs":[5,9,100]} 3 z!
// expect: 8 5
type P = { v: string; n: i64; xs: i64[] };
type Q = { v: string; n: i64; xs: i64[]; w: string };
type A = { f: (x: i64) => i64 };
type B = { f: (x: i64) => i64; m: i64 };
function p(k: i64): P | null {
  return k > 0 ? { v: "p", n: 1, xs: [1] } : null;
}
function q(): Q {
  return { v: "q", n: 2, xs: [2], w: "kept" };
}
function grow(xs: Mut<i64[]>): void {
  xs.push(100);
}
function read(v: Ref<string>, xs: Ref<i64[]>): string {
  return `${xs.length} ${v}`;
}
function a(k: i64): A | null {
  return k > 0 ? { f: (x: i64) => x + 1 } : null;
}
function b(): B {
  return { f: (x: i64) => x * 2, m: 1 };
}
function main(): void {
  for (const k of [0, 1]) {
    let x = p(k) ?? q();
    x.v = "z";
    x.v += "!";
    x.n++;
    x.n += k > 0 ? 1 : 3;
    x.xs.push(9);
    x.xs[0] = 5;
    grow(x.xs);
    console.log(JSON.stringify(x), read(x.v, x.xs));
  }
  const y = a(0) ?? b();
  console.log(y.f(4), (a(1) ?? b()).f(4));
}

// case: field_changed_through_a_checked_union
// expect: {"v":"z","w":"kept"}
type P = { v: string };
type Q = { v: string; w: string };
function q(): Q {
  return { v: "q", w: "kept" };
}
function main(): void {
  let x: P | Q | null = q();
  if (x === null) return;
  x.v = "z";
  console.log(JSON.stringify(x));
}

// case: union_given_for_an_interface
// error: it holds one of several types, and 'HasV' takes one; declare a variable for it as '{ v: string }'
interface HasV {
  v: string;
}
type P = { v: string };
type Q = { v: string; w: string };
function p(k: i64): P | null {
  return k > 0 ? { v: "p" } : null;
}
function q(): Q {
  return { v: "q", w: "kept" };
}
function show(x: HasV): void {
  console.log(x.v);
}
function main(): void {
  const x = p(0) ?? q();
  show(x);
}

// case: later_yield_with_more_fields
// error: this yields a '{ v: string; w: string }', and an earlier 'yield' made what the generator gives '{ v: string }', which would drop some of it
type P = { v: string };
type Q = { v: string; w: string };
function* both(p: P, q: Q) {
  yield p;
  yield q;
}
function main(): void {
  for (const x of both({ v: "p" }, { v: "q", w: "kept" })) console.log(x.v);
}

// case: later_yield_declared
// expect: {"v":"p"}
// expect: {"v":"q","w":"kept"}
type P = { v: string };
type Q = { v: string; w: string };
function* both(p: P, q: Q): Generator<P | Q> {
  yield p;
  yield q;
}
function main(): void {
  for (const x of both({ v: "p" }, { v: "q", w: "kept" }))
    console.log(JSON.stringify(x));
}

// case: concat_of_an_array_with_more_fields
// error: 'concat' would make this '{ v: string; w: string }' a '{ v: string }', which would drop some of it; declare the result as '{ v: string }[]'
type P = { v: string };
type Q = { v: string; w: string };
function main(): void {
  const p: P = { v: "p" };
  const q: Q = { v: "q", w: "kept" };
  const all = [p].concat([q]);
  console.log(JSON.stringify(all));
}

// case: concat_declared
// expect: [{"v":"p"},{"v":"q"}]
// expect: [{"v":"p"},{"v":"q","w":"kept"}]
type P = { v: string };
type Q = { v: string; w: string };
function p(): P {
  return { v: "p" };
}
function q(): Q {
  return { v: "q", w: "kept" };
}
function main(): void {
  const one: P[] = [p()].concat([q()]);
  const either: (P | Q)[] = [p()];
  console.log(JSON.stringify(one));
  console.log(JSON.stringify(either.concat([q()])));
}

// case: map_entry_or_a_literal_of_its_type
// expect: 1 a
// expect: 5 b
function main(): void {
  let m = new Map<string, { count: number; last: string }>();
  m.set("b", { count: 4, last: "" });
  for (const k of ["a", "b"]) {
    let e = m.get(k) ?? { count: 0, last: "" };
    e.count += 1;
    e.last = k;
    console.log(e.count, e.last);
  }
}

// case: callback_deciding_a_type_parameter
// error: this returns a '{ v: string; w: string }', and an earlier 'return' made the return type '{ v: string }', which would drop some of it
type P = { v: string };
type Q = { v: string; w: string };
function run<T>(make: (k: i64) => T): T {
  return make(0);
}
function main(): void {
  const x = run((k) => {
    const p: P = { v: "p" };
    if (k > 0) return p;
    const q: Q = { v: "q", w: "kept" };
    return q;
  });
  console.log(x.v);
}

// case: field_method_called_through_a_checked_union
// expect: 5
class C {
  n: i64 = 4;
  bump(this: Mut<this>): void {
    this.n += 1;
  }
}
type P = { c: C };
type Q = { c: C; w: string };
function get(k: i64): P | Q | null {
  return k > 0 ? { c: new C(), w: "kept" } : null;
}
function main(): void {
  let x = get(1);
  if (x === null) return;
  x.c.bump();
  console.log(x.c.n);
}

// case: null_checked_union_changes_in_place
// expect: [ 'c', 'b', 'a', 'd' ] z! 3
// expect: {"v":"z!","xs":["c","b","a","d"],"n":3,"w":"kept"}
// expect: {"u":{"v":"p","xs":["y","z"],"n":2}}
type P = { v: string; xs: string[]; n: i64 };
type Q = { v: string; xs: string[]; n: i64; w: string };
type Held = { u: P | Q | null };
function get(k: i64): P | Q | null {
  return k > 0
    ? { v: "q", xs: ["b", "a", "c"], n: 1, w: "kept" }
    : { v: "p", xs: ["z", "y"], n: 1 };
}
function add(xs: Mut<string[]>): void {
  xs.push("d");
}
function main(): void {
  let x = get(1);
  if (x === null) return;
  x.xs.sort();
  x.xs.reverse();
  add(x.xs);
  x.v = "z";
  x.v += "!";
  x.n += 2;
  console.log(x.xs, x.v, x.n);
  console.log(JSON.stringify(x));
  let h: Held = { u: get(0) };
  if (h.u !== null) {
    h.u.xs.sort();
    h.u.n++;
  }
  console.log(JSON.stringify(h));
}

// case: nullish_of_two_nullables_checked_then_changed
// expect: {"v":"z","w":"kept"}
type P = { v: string };
type Q = { v: string; w: string };
function pick(a: P | undefined, b: Q | undefined): string {
  let x = a ?? b;
  if (x !== undefined) x.v = "z";
  return JSON.stringify(x);
}
function main(): void {
  console.log(pick(undefined, { v: "q", w: "kept" }));
}

// case: null_checked_union_borrowed_while_changed
// error: cannot change 'x' while 'r' borrows 'x.xs' and is used later
type P = { xs: string[] };
type Q = { xs: string[]; w: string };
function get(): P | Q | null {
  return { xs: ["a"], w: "w" };
}
function main(): void {
  let x = get();
  if (x === null) return;
  const r: Ref<string[]> = x.xs;
  x = null;
  console.log(r.length);
}

// case: sort_through_a_union_told_apart_by_tag
// error: can't call 'sort' on 'xs' through
type A = { kind: "a"; xs: i64[] };
type B = { kind: "b"; xs: i64[]; n: i64 };
type C = { kind: "c"; xs: i64[]; s: string };
function get(): A | B | C {
  return { kind: "b", xs: [2, 1], n: 1 };
}
function main(): void {
  let x = get();
  if (x.kind === "c") return;
  x.xs.sort();
  console.log(x.xs);
}

// case: sort_through_a_nullable_union
// error: which may be null; check that it isn't null first
type P = { xs: i64[] };
type Q = { xs: i64[]; w: string };
function get(): P | Q | null {
  return { xs: [2, 1], w: "w" };
}
function main(): void {
  let x = get();
  x?.xs.sort();
  console.log(x);
}

// case: nullish_literal_fields_take_the_first_side_s_types
// expect: {"v":"d","kids":["k"],"count":0.5,"w":"w"}
type T = { v: string; kids: string[]; count: number };
function get(k: i64): T | null {
  return k > 0 ? { v: "t", kids: ["o"], count: 1 } : null;
}
function main(): void {
  let x = get(0) ?? { v: "d", kids: [], count: 0, w: "w" };
  x.kids.push("k");
  x.count += 0.5;
  console.log(JSON.stringify(x));
}

// case: nullish_literal_fields_of_other_types
// expect: {"v":3,"kids":[1,2],"w":"w"}
type T = { v: string; kids: string[] };
function get(k: i64): T | null {
  return k > 0 ? { v: "t", kids: ["o"] } : null;
}
function main(): void {
  const x = get(0) ?? { v: 3, kids: [1, 2], w: "w" };
  console.log(JSON.stringify(x));
}

// case: nullish_literal_s_array_elements_keep_their_fields
// expect: {"users":[{"name":"root","role":"admin"}],"total":1}
// expect: {"users":[{"name":"root","role":"admin"},{"name":"copy","role":"admin"}],"total":2}
// expect: {"rows":[[{"name":"root","role":"admin"}]],"kids":["k"]}
type User = { name: string };
type Admin = { name: string; role: string };
type Page = { users: User[]; total: i32 };
type Grid = { rows: User[][]; kids: string[] };
function load(k: i64): Page | null {
  return k > 0 ? { users: [{ name: "u" }], total: 1 } : null;
}
function grid(): Grid | null {
  return null;
}
function admin(name: string): Admin {
  return { name, role: "admin" };
}
function main(): void {
  console.log(JSON.stringify(load(0) ?? { users: [admin("root")], total: 1 }));
  const admins = [admin("root"), admin("copy")];
  console.log(JSON.stringify(load(0) ?? { users: [...admins], total: 2 }));
  let g = grid() ?? {
    rows: [[admin("root")]],
    kids: [],
  };
  g.kids.push("k");
  console.log(JSON.stringify(g));
}

// case: sort_through_a_bang_on_a_union_told_apart_by_tag
// error: can't call 'sort' on 'xs' through '{ k: "a"; xs: i64[] } | { k: "b"; n: i64; xs: i64[] }'; narrow it to one member first
type U = { k: "a"; xs: i64[] } | { k: "b"; xs: i64[]; n: i64 } | { k: "c" };
function get(): U {
  return { k: "b", xs: [2, 1], n: 1 };
}
function main(): void {
  let x = get();
  if (x.k !== "c") x.xs!.sort();
}

// case: sort_through_a_cast_on_a_union_told_apart_by_tag
// error: can't call 'sort' on 'xs' through '{ k: "a"; xs: i64[] } | { k: "b"; n: i64; xs: i64[] }'; narrow it to one member first
type U = { k: "a"; xs: i64[] } | { k: "b"; xs: i64[]; n: i64 } | { k: "c" };
function get(): U {
  return { k: "b", xs: [2, 1], n: 1 };
}
function main(): void {
  let x = get();
  if (x.k !== "c") (x.xs as i64[]).sort();
}

// case: null_checked_mut_union_changed
// error: can't assign to 's' through '{ s: string; w: string } | { s: string }'; narrow it to one member first
type U = { s: string } | { s: string; w: string };
function f(u: Mut<U | null>): void {
  if (u === null) return;
  u.s += "x";
}
function main(): void {
  let u: U | null = { s: "s", w: "w" };
  f(u);
}

// case: literal_in_another_order_leaves_its_type_s_order
// expect: {"id":1,"name":"y"} {"id":2,"name":"t"}
// expect: {"id":1,"name":"y"} {"id":3,"name":"u"}
type A = { id: i32; name: string };
function f(k: i64): A | null {
  return k > 0 ? { id: 1, name: "y" } : null;
}
function main(): void {
  const t: A = { name: "t", id: 2 };
  console.log(JSON.stringify(f(1)), JSON.stringify(t));
  const u = f(0) ?? { name: "u", id: 3 };
  console.log(JSON.stringify(f(1)), JSON.stringify(u));
}

// case: ref_method_on_narrowed_field_in_generic
// expect: 0 t1 t2
// expect: 0 t1 t2
// expect: 0 t1 t2
// expect: 0 t1 t2
class S {
  b: string[];
  its: string[][];
  constructor(b: string) {
    this.b = [b];
    this.its = [[b + "i"]];
  }
  get(): Ref<string[]> {
    return this.b;
  }
  self(): Ref<S> {
    return this;
  }
  get items(): Ref<string[]> {
    return this.b;
  }
}
type A = { next?: { s: S }; s: S };
function mk(i: i64) {
  return { x: { s: new S("s" + i), next: { s: new S("t" + i), extra: i } } };
}
function jMethod<T extends { x: A }>(t: Ref<T>): Ref<string[]> {
  if (t.x.next !== undefined) return t.x.next.s.get();
  return t.x.s.get();
}
function jSelf<T extends { x: A }>(t: Ref<T>): Ref<string[]> {
  if (t.x.next !== undefined) return t.x.next.s.self().b;
  return t.x.s.self().b;
}
function jGetter<T extends { x: A }>(t: Ref<T>): Ref<string[]> {
  if (t.x.next !== undefined) return t.x.next.s.items;
  return t.x.s.items;
}
function jLocal<T extends { x: A }>(t: Ref<T>): Ref<string[]> {
  if (t.x.next !== undefined) {
    const r = t.x.next.s.get();
    return r;
  }
  return t.x.s.get();
}
function deep(n: i64): i64 {
  let xs = [n, n + 1, n + 2];
  return n === 0 ? 0 : deep(n - 1) + xs[1]! * 0;
}
function main(): void {
  const x = mk(1);
  const y = mk(2);
  const p1 = jMethod(x);
  const q1 = jMethod(y);
  console.log(deep(30), p1.join(), q1.join());
  const p2 = jSelf(x);
  const q2 = jSelf(y);
  console.log(deep(30), p2.join(), q2.join());
  const p3 = jGetter(x);
  const q3 = jGetter(y);
  console.log(deep(30), p3.join(), q3.join());
  const p4 = jLocal(x);
  const q4 = jLocal(y);
  console.log(deep(30), p4.join(), q4.join());
}

// case: ref_method_on_tag_checked_field_in_generic
// expect: 0 a1 a2
// expect: 0 a1 a2
// expect: 0 u1 u2
class S {
  b: string[];
  constructor(b: string) {
    this.b = [b];
  }
  get(): Ref<string[]> {
    return this.b;
  }
  get items(): Ref<string[]> {
    return this.b;
  }
}
type E = { k: "add"; left: { k: "lit"; s: S }; s: S } | { k: "lit"; s: S };
function j<T extends { e: E }>(t: Ref<T>): Ref<string[]> {
  if (t.e.k === "add") return t.e.s.get();
  return t.e.s.get();
}
function jGet<T extends { e: E }>(t: Ref<T>): Ref<string[]> {
  if (t.e.k === "add") return t.e.s.items;
  return t.e.s.items;
}
function deep(n: i64): i64 {
  let xs = [n, n + 1, n + 2];
  return n === 0 ? 0 : deep(n - 1) + xs[1]! * 0;
}
function mkObj(i: i64) {
  return {
    e: {
      k: "add" as const,
      left: { k: "lit" as const, s: new S("l" + i), extra: i },
      extra: i,
      s: new S("a" + i),
    },
  };
}
function mkUnion(i: i64): {
  e:
    | { k: "add"; left: { k: "lit"; s: S }; extra: i64; s: S }
    | { k: "lit"; s: S };
} {
  return i > 0
    ? {
        e: {
          k: "add" as const,
          left: { k: "lit" as const, s: new S("l" + i) },
          extra: i,
          s: new S("u" + i),
        },
      }
    : { e: { k: "lit" as const, s: new S("z" + i) } };
}
function main(): void {
  const x = mkObj(1);
  const y = mkObj(2);
  const p1 = j(x);
  const q1 = j(y);
  console.log(deep(30), p1.join(), q1.join());
  const p2 = jGet(x);
  const q2 = jGet(y);
  console.log(deep(30), p2.join(), q2.join());
  const u1 = mkUnion(1);
  const u2 = mkUnion(2);
  const p3 = j(u1);
  const q3 = j(u2);
  console.log(deep(30), p3.join(), q3.join());
}

// case: class_in_union_passed_to_object_param_keeps_class
// expect: Refused { reason: 'nope' }
// expect: { reason: 'plain' }
class Refused {
  constructor(public reason: string) {}
}
function show(x: { reason: string }): void {
  console.log(x);
}
function main(): void {
  const a: Refused | { reason: string } = new Refused("nope");
  const b: Refused | { reason: string } = { reason: "plain" };
  show(a);
  show(b);
}
