// case: awaited_call_keeps_a_narrowed_argument
// expect: 5 40
// A narrowed argument is lent as a copy laid out as the narrower union. The awaited call reads
// it after a pause, by when another task has run in the same stack, so the frame keeps the copy.
async function len<A extends Lifetime>(y: Ref<string | i64, A>): Promise<i64> {
  await sleep(2);
  if (typeof y === "string") return y.length as i64;
  return y;
}
async function some<A extends Lifetime>(
  x: Ref<string | i64 | undefined, A>,
): Promise<i64> {
  if (x !== undefined) return await len(x);
  return 0;
}
async function main(): Promise<void> {
  const v: string | i64 | undefined = "hello";
  const w: string | i64 | undefined = 40;
  const [a, b] = await Promise.all([some(v), some(w)]);
  console.log(`${a} ${b}`);
}
// case: awaited_call_keeps_a_widened_argument
// expect: 5 40
async function len<A extends Lifetime>(
  y: Ref<string | i64 | boolean, A>,
): Promise<i64> {
  await sleep(2);
  if (typeof y === "string") return y.length as i64;
  if (typeof y === "boolean") return 0;
  return y;
}
async function some<A extends Lifetime>(x: Ref<string | i64, A>): Promise<i64> {
  return await len(x);
}
async function main(): Promise<void> {
  const v: string | i64 = "hello";
  const w: string | i64 = 40;
  const [a, b] = await Promise.all([some(v), some(w)]);
  console.log(`${a} ${b}`);
}
// case: awaited_call_keeps_a_narrowed_argument_widened
// expect: 5 40
// The copy lent is the second one made, the narrowed copy laid out again as the wider union.
type Big = { a: i64; b: i64; c: i64; d: string };
async function len<A extends Lifetime>(
  y: Ref<string | i64 | Big, A>,
): Promise<i64> {
  await sleep(2);
  if (typeof y === "string") return y.length as i64;
  if (typeof y === "number") return y;
  return y.c;
}
async function some<A extends Lifetime>(
  x: Ref<string | i64 | undefined, A>,
): Promise<i64> {
  if (x !== undefined) return await len(x);
  return 0;
}
async function main(): Promise<void> {
  const v: string | i64 | undefined = "hello";
  const w: string | i64 | undefined = 40;
  const [a, b] = await Promise.all([some(v), some(w)]);
  console.log(`${a} ${b}`);
}
// case: awaited_call_keeps_a_narrowed_field
// expect: 5 40
type Box = { v: string | i64 | undefined; k: i64 };
async function len<A extends Lifetime>(y: Ref<string | i64, A>): Promise<i64> {
  await sleep(2);
  if (typeof y === "string") return y.length as i64;
  return y;
}
async function some(b: Ref<Box>): Promise<i64> {
  if (b.v !== undefined) return await len(b.v);
  return 0;
}
async function main(): Promise<void> {
  const p: Box = { v: "hello", k: 1 };
  const q: Box = { v: 40, k: 2 };
  const [a, b] = await Promise.all([some(p), some(q)]);
  console.log(`${a} ${b}`);
}
// case: awaited_call_keeps_a_field_narrowed_through_a_reference_field
// expect: 5 40
type P = { s: string | i64 | undefined; n: i64 };
type B<A extends Lifetime> = { r: Ref<P | undefined, A> };
async function len<A extends Lifetime>(y: Ref<string | i64, A>): Promise<i64> {
  await sleep(2);
  if (typeof y === "string") return y.length as i64;
  return y;
}
async function some<A extends Lifetime>(b: Ref<B<A>, A>): Promise<i64> {
  if (b.r !== undefined && b.r.s !== undefined) return await len(b.r.s);
  return 0;
}
async function main(): Promise<void> {
  const v: P | undefined = { s: "hello", n: 1 };
  const w: P | undefined = { s: 40, n: 2 };
  const p: B = { r: v };
  const q: B = { r: w };
  const [a, b] = await Promise.all([some(p), some(q)]);
  console.log(`${a} ${b}`);
}
// case: awaited_list_keeps_each_narrowed_argument
// expect: 10 80
async function len<A extends Lifetime>(y: Ref<string | i64, A>): Promise<i64> {
  await sleep(2);
  if (typeof y === "string") return y.length as i64;
  return y;
}
async function some<A extends Lifetime>(
  x: Ref<string | i64 | undefined, A>,
): Promise<i64> {
  if (x !== undefined) {
    const [a, b] = await Promise.all([len(x), len(x)]);
    return a + b;
  }
  return 0;
}
async function main(): Promise<void> {
  const v: string | i64 | undefined = "hello";
  const w: string | i64 | undefined = 40;
  const [a, b] = await Promise.all([some(v), some(w)]);
  console.log(`${a} ${b}`);
}
// case: awaited_calls_in_a_loop_keep_the_narrowed_argument
// expect: 15 120
async function len<A extends Lifetime>(y: Ref<string | i64, A>): Promise<i64> {
  await sleep(1);
  if (typeof y === "string") return y.length as i64;
  return y;
}
async function some<A extends Lifetime>(
  x: Ref<string | i64 | undefined, A>,
): Promise<i64> {
  let n: i64 = 0;
  for (let i = 0; i < 3; i++) if (x !== undefined) n += await len(x);
  return n;
}
async function main(): Promise<void> {
  const v: string | i64 | undefined = "hello";
  const w: string | i64 | undefined = 40;
  const [a, b] = await Promise.all([some(v), some(w)]);
  console.log(`${a} ${b}`);
}
// case: held_future_of_a_narrowed_argument_refused
// error: a reference to the copy this converts to the type borrowed is used after the 'await' below
// A future made in one statement and awaited in another borrows a copy no frame keeps.
async function len<A extends Lifetime>(y: Ref<string | i64, A>): Promise<i64> {
  await sleep(2);
  if (typeof y === "string") return y.length as i64;
  return y;
}
async function some<A extends Lifetime>(
  x: Ref<string | i64 | undefined, A>,
): Promise<i64> {
  if (x !== undefined) {
    const p = len(x);
    return await p;
  }
  return 0;
}
async function main(): Promise<void> {
  const v: string | i64 | undefined = "hello";
  console.log(`${await some(v)}`);
}
// case: generator_loop_keeps_a_narrowed_argument
// expect: 1
// expect: 5
// The inner generator reads its argument after the outer one has yielded and come back.
function* g<A extends Lifetime>(y: Ref<string | i64, A>): Generator<i64> {
  yield 1;
  if (typeof y === "string") yield y.length as i64;
}
function* outer<A extends Lifetime>(
  x: Ref<string | i64 | undefined, A>,
): Generator<i64> {
  if (x !== undefined) for (const n of g(x)) yield n;
}
function main(): void {
  const v: string | i64 | undefined = "hello";
  for (const n of outer(v)) console.log(`${n}`);
}
// case: delegated_generator_keeps_a_narrowed_argument
// expect: 1
// expect: 5
function* g<A extends Lifetime>(y: Ref<string | i64, A>): Generator<i64> {
  yield 1;
  if (typeof y === "string") yield y.length as i64;
}
function* outer<A extends Lifetime>(
  x: Ref<string | i64 | undefined, A>,
): Generator<i64> {
  if (x !== undefined) yield* g(x);
}
function main(): void {
  const v: string | i64 | undefined = "hello";
  for (const n of outer(v)) console.log(`${n}`);
}
// case: delegated_generator_keeps_an_option_argument
// expect: 1
// expect: 5
function* g<A extends Lifetime>(
  y: Ref<string | i64, A> | undefined,
): Generator<i64> {
  yield 1;
  if (y !== undefined && typeof y === "string") yield y.length as i64;
}
function* outer<A extends Lifetime>(
  x: Ref<string | i64 | undefined, A>,
): Generator<i64> {
  if (x !== undefined) yield* g(x);
}
function main(): void {
  const v: string | i64 | undefined = "hello";
  for (const n of outer(v)) console.log(`${n}`);
}
// case: generator_loops_run_again_keep_a_narrowed_argument
// expect: 1 5 2 6
function* g<A extends Lifetime>(y: Ref<string | i64, A>): Generator<i64> {
  yield 1;
  if (typeof y === "string") yield y.length as i64;
}
function* outer<A extends Lifetime>(
  x: Ref<string | i64 | undefined, A>,
): Generator<i64> {
  for (let i = 0; i < 2; i++)
    if (x !== undefined) for (const n of g(x)) yield n + i;
}
function main(): void {
  const v: string | i64 | undefined = "hello";
  let seen: string[] = [];
  for (const n of outer(v)) seen.push(`${n}`);
  console.log(seen.join(" "));
}
// case: generator_method_keeps_a_narrowed_field
// expect: 1
// expect: 5
class W {
  v: string | i64 | undefined;
  constructor(v: string | i64 | undefined) {
    this.v = v;
  }
  *each(): Generator<i64> {
    if (this.v !== undefined) for (const n of g(this.v)) yield n;
  }
}
function* g<A extends Lifetime>(y: Ref<string | i64, A>): Generator<i64> {
  yield 1;
  if (typeof y === "string") yield y.length as i64;
}
function main(): void {
  const w = new W("hello");
  for (const n of w.each()) console.log(`${n}`);
}
// case: generator_loop_keeps_what_its_references_point_at
// expect: 1 5 1 5
function* refs<A extends Lifetime>(
  y: Ref<string | i64, A>,
): Generator<Ref<string | i64, A>> {
  yield y;
  yield y;
}
function* outer<A extends Lifetime>(
  x: Ref<string | i64 | undefined, A>,
): Generator<i64> {
  if (x !== undefined)
    for (const r of refs(x)) {
      yield 1;
      if (typeof r === "string") yield r.length as i64;
    }
}
function main(): void {
  const v: string | i64 | undefined = "hello";
  let seen: string[] = [];
  for (const n of outer(v)) seen.push(`${n}`);
  console.log(seen.join(" "));
}
// case: async_loop_over_a_generator_keeps_a_narrowed_argument
// expect: 6 41
function* g<A extends Lifetime>(y: Ref<string | i64, A>): Generator<i64> {
  yield 1;
  if (typeof y === "string") yield y.length as i64;
  else yield y;
}
async function some<A extends Lifetime>(
  x: Ref<string | i64 | undefined, A>,
): Promise<i64> {
  let t: i64 = 0;
  if (x !== undefined)
    for (const n of g(x)) {
      await sleep(1);
      t += n;
    }
  return t;
}
async function main(): Promise<void> {
  const v: string | i64 | undefined = "hello";
  const w: string | i64 | undefined = 40;
  const [a, b] = await Promise.all([some(v), some(w)]);
  console.log(`${a} ${b}`);
}
// case: field_returned_through_a_narrowed_reference_field
// expect: hello world
// The narrowed reference still points at the object, so its field is lent where it lives: a
// second call would otherwise fill the slot the first call's answer pointed at.
type P = { s: string; n: i64 };
type B<A extends Lifetime> = { r: Ref<P | undefined, A> };
function txt<A extends Lifetime>(b: Ref<B<A>>): Ref<string, A> | undefined {
  if (b.r !== undefined) return b.r.s;
  return undefined;
}
function main(): void {
  const v: P | undefined = { s: "hello", n: 1 };
  const w: P | undefined = { s: "world", n: 2 };
  const p: B = { r: v };
  const q: B = { r: w };
  const t = txt(p);
  const u = txt(q);
  if (t !== undefined && u !== undefined) console.log(`${t} ${u}`);
}
// case: field_returned_through_a_narrowed_reference_field_of_this
// expect: hello world
type S = { k: "a"; n: i64 } | { k: "b"; s: string };
class K<A extends Lifetime> {
  r: Ref<S, A>;
  constructor(r: Ref<S, A>) {
    this.r = r;
  }
  txt(): Ref<string, A> | undefined {
    if (this.r.k === "b") return this.r.s;
    return undefined;
  }
}
function main(): void {
  const v: S = { k: "b", s: "hello" };
  const w: S = { k: "b", s: "world" };
  const p = new K(v);
  const q = new K(w);
  const t = p.txt();
  const u = q.txt();
  if (t !== undefined && u !== undefined) console.log(`${t} ${u}`);
}
// case: field_returned_through_a_reference_field_narrowed_by_instanceof
// expect: tom kit
class Cat {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
}
class Dog {
  tag: i64;
  constructor(tag: i64) {
    this.tag = tag;
  }
}
type H<A extends Lifetime> = { r: Ref<Cat | Dog, A> };
function name<A extends Lifetime>(h: Ref<H<A>>): Ref<string, A> | undefined {
  if (h.r instanceof Cat) return h.r.name;
  return undefined;
}
function main(): void {
  const c: Cat | Dog = new Cat("tom");
  const d: Cat | Dog = new Cat("kit");
  const p: H = { r: c };
  const q: H = { r: d };
  const t = name(p);
  const u = name(q);
  if (t !== undefined && u !== undefined) console.log(`${t} ${u}`);
}
// case: field_through_a_narrowed_reference_field_handed_on
// expect: hello world
type P = { s: string; n: i64 };
type B<A extends Lifetime> = { r: Ref<P | undefined, A> };
function id<A extends Lifetime>(x: Ref<string, A>): Ref<string, A> {
  return x;
}
function txt<A extends Lifetime>(b: Ref<B<A>>): Ref<string, A> | undefined {
  if (b.r !== undefined) return id(b.r.s);
  return undefined;
}
function main(): void {
  const v: P | undefined = { s: "hello", n: 1 };
  const w: P | undefined = { s: "world", n: 2 };
  const p: B = { r: v };
  const q: B = { r: w };
  const t = txt(p);
  const u = txt(q);
  if (t !== undefined && u !== undefined) console.log(`${t} ${u}`);
}
// case: fields_through_narrowed_reference_fields_kept_in_an_array
// expect: hello
// expect: ab
type P = { s: string; n: i64 };
type B<A extends Lifetime> = { r: Ref<P | undefined, A> };
function all<A extends Lifetime>(bs: Ref<B<A>[]>): Ref<string, A>[] {
  let out: Ref<string, A>[] = [];
  for (const b of bs) if (b.r !== undefined) out.push(b.r.s);
  return out;
}
function main(): void {
  const v: P | undefined = { s: "hello", n: 1 };
  const w: P | undefined = { s: "ab", n: 1 };
  const bs: B[] = [{ r: v }, { r: w }];
  for (const s of all(bs)) console.log(s);
}
// case: fields_through_narrowed_reference_fields_kept_across_loop_runs
// expect: 7
type P = { s: string; n: i64 };
type B<A extends Lifetime> = { r: Ref<P | undefined, A> };
function count<A extends Lifetime>(bs: Ref<B<A>[]>): i64 {
  let out: Ref<string, A>[] = [];
  for (const b of bs) if (b.r !== undefined) out.push(b.r.s);
  let n: i64 = 0;
  for (const s of out) n += s.length as i64;
  return n;
}
function main(): void {
  const v: P | undefined = { s: "hello", n: 1 };
  const w: P | undefined = { s: "ab", n: 1 };
  const bs: B[] = [{ r: v }, { r: w }];
  console.log(`${count(bs)}`);
}
// case: fields_through_narrowed_reference_fields_kept_by_an_instance
// expect: hello
// expect: ab
type P = { s: string; n: i64 };
type B<A extends Lifetime> = { r: Ref<P | undefined, A> };
class Keep<A extends Lifetime> {
  all: Ref<string, A>[];
  constructor() {
    this.all = [];
  }
  add(this: Mut<this>, b: Ref<B<A>>): void {
    if (b.r !== undefined) this.all.push(b.r.s);
  }
}
function main(): void {
  const v: P | undefined = { s: "hello", n: 1 };
  const w: P | undefined = { s: "ab", n: 1 };
  const p: B = { r: v };
  const q: B = { r: w };
  let k = new Keep();
  k.add(p);
  k.add(q);
  for (const s of k.all) console.log(s);
}
// case: field_narrowed_inside_a_narrowed_union_field_kept_across_runs_refused
// error: 'out' would keep a reference to the copy this reads out of an Option or a union
// A field narrowed to several members is read as a copy even when the field holding it was
// narrowed too, as it is below a narrowed variable.
type P = { s: string | i64 | undefined; n: i64 };
type Box = { u: P | undefined; k: i64 };
function count(bs: Ref<Box[]>): i64 {
  let out: Ref<string | i64>[] = [];
  for (const b of bs)
    if (b.u !== undefined && b.u.s !== undefined) out.push(b.u.s);
  let n: i64 = 0;
  for (const s of out)
    if (typeof s === "string") n += s.length as i64;
    else n += s;
  return n;
}
function main(): void {
  const bs: Box[] = [
    { u: { s: "hello", n: 1 }, k: 1 },
    { u: { s: "ab", n: 1 }, k: 1 },
  ];
  console.log(`${count(bs)}`);
}
// case: field_lent_mutably_through_a_narrowed_reference_field
// expect: 42
// The callee changes the field where it lives, not a copy of it.
type P = { s: string; n: i64 };
type M<A extends Lifetime> = { r: Mut<P | undefined, A> };
function inc(n: Mut<i64>): void {
  n += 41;
}
function bump<A extends Lifetime>(m: Mut<M<A>>): void {
  if (m.r !== undefined) inc(m.r.n);
}
function main(): void {
  let v: P | undefined = { s: "hello", n: 1 };
  {
    let m: M = { r: v };
    bump(m);
  }
  if (v !== undefined) console.log(`${v.n}`);
}
// case: narrowed_copies_lent_release
// mode: release
// expect: hello
// expect: ab
// expect: 5 40
type P = { s: string; n: i64 };
type B<A extends Lifetime> = { r: Ref<P | undefined, A> };
function all<A extends Lifetime>(bs: Ref<B<A>[]>): Ref<string, A>[] {
  let out: Ref<string, A>[] = [];
  for (const b of bs) if (b.r !== undefined) out.push(b.r.s);
  return out;
}
async function len<A extends Lifetime>(y: Ref<string | i64, A>): Promise<i64> {
  await sleep(2);
  if (typeof y === "string") return y.length as i64;
  return y;
}
async function some<A extends Lifetime>(
  x: Ref<string | i64 | undefined, A>,
): Promise<i64> {
  if (x !== undefined) return await len(x);
  return 0;
}
async function main(): Promise<void> {
  const v: P | undefined = { s: "hello", n: 1 };
  const w: P | undefined = { s: "ab", n: 1 };
  const bs: B[] = [{ r: v }, { r: w }];
  for (const s of all(bs)) console.log(s);
  const x: string | i64 | undefined = "hello";
  const y: string | i64 | undefined = 40;
  const [a, b] = await Promise.all([some(x), some(y)]);
  console.log(`${a} ${b}`);
}
// case: field_returned_through_a_generic_holders_narrowed_reference_field
// expect: hello world
// The holder stores its type argument without the lifetime written, and still as the reference
// the check read.
type B<T> = { r: T };
type P = { s: string };
function txt<A extends Lifetime>(
  b: Ref<B<Ref<P | undefined, A>>>,
): Ref<string, A> | undefined {
  if (b.r !== undefined) return b.r.s;
  return undefined;
}
function main(): void {
  const v: P | undefined = { s: "hello" };
  const w: P | undefined = { s: "world" };
  const p: B<Ref<P | undefined>> = { r: v };
  const q: B<Ref<P | undefined>> = { r: w };
  const t = txt(p);
  const u = txt(q);
  if (t !== undefined && u !== undefined) console.log(`${t} ${u}`);
}
// case: awaited_call_reads_a_field_through_a_generic_holders_reference_field
// expect: 5 2
type B<T> = { r: T };
type P = { s: string };
async function slen(s: Ref<string>): Promise<i64> {
  await sleep(2);
  return s.length as i64;
}
async function len<A extends Lifetime>(
  b: Ref<B<Ref<P | undefined, A>>, A>,
): Promise<i64> {
  if (b.r !== undefined) return await slen(b.r.s);
  return 0;
}
async function main(): Promise<void> {
  const v: P | undefined = { s: "hello" };
  const w: P | undefined = { s: "ab" };
  const p: B<Ref<P | undefined>> = { r: v };
  const q: B<Ref<P | undefined>> = { r: w };
  const [a, b] = await Promise.all([len(p), len(q)]);
  console.log(`${a} ${b}`);
}
// case: awaited_call_keeps_a_narrowed_shorthand_property
// expect: 105 140
// A shorthand naming a narrowed reference lends what the property written out does.
type Arg<A extends Lifetime> = { x: Ref<string | i64, A>; k: i64 };
async function len<A extends Lifetime>(a: Arg<A>): Promise<i64> {
  await sleep(2);
  const y = a.x;
  if (typeof y === "string") return (y.length as i64) + a.k;
  return y + a.k;
}
async function some<A extends Lifetime>(
  x: Ref<string | i64 | undefined, A>,
): Promise<i64> {
  const k: i64 = 100;
  if (x !== undefined) return await len({ x, k });
  return 0;
}
async function main(): Promise<void> {
  const v: string | i64 | undefined = "hello";
  const w: string | i64 | undefined = 40;
  const [a, b] = await Promise.all([some(v), some(w)]);
  console.log(`${a} ${b}`);
}
// case: awaited_call_keeps_a_narrowed_shorthand_in_a_nested_literal
// expect: 1105 1140
type Arg<A extends Lifetime> = { x: Ref<string | i64, A>; k: i64 };
type Outer<A extends Lifetime> = { inner: Arg<A>; z: i64 };
async function len<A extends Lifetime>(o: Outer<A>): Promise<i64> {
  await sleep(2);
  const y = o.inner.x;
  if (typeof y === "string") return (y.length as i64) + o.inner.k + o.z;
  return y + o.inner.k + o.z;
}
async function some<A extends Lifetime>(
  x: Ref<string | i64 | undefined, A>,
): Promise<i64> {
  const k: i64 = 100;
  if (x !== undefined) return await len({ inner: { x, k }, z: 1000 });
  return 0;
}
async function main(): Promise<void> {
  const v: string | i64 | undefined = "hello";
  const w: string | i64 | undefined = 40;
  const [a, b] = await Promise.all([some(v), some(w)]);
  console.log(`${a} ${b}`);
}
// case: generator_loop_keeps_a_narrowed_shorthand_property
// expect: 100 5
type Arg<A extends Lifetime> = { x: Ref<string | i64, A>; k: i64 };
function* g<A extends Lifetime>(a: Arg<A>): Generator<i64> {
  yield a.k;
  const y = a.x;
  if (typeof y === "string") yield y.length as i64;
  else yield y;
}
function* outer<A extends Lifetime>(
  x: Ref<string | i64 | undefined, A>,
): Generator<i64> {
  const k: i64 = 100;
  if (x !== undefined) for (const n of g({ x, k })) yield n;
}
function main(): void {
  const v: string | i64 | undefined = "hello";
  let seen: string[] = [];
  for (const n of outer(v)) seen.push(`${n}`);
  console.log(seen.join(" "));
}
// case: narrowed_shorthand_property_returned_refused
// error: can't return a reference to a temporary or a copy
type Arg<A extends Lifetime> = { x: Ref<string | i64, A> };
function keep<A extends Lifetime>(
  x: Ref<string | i64 | undefined, A>,
): Arg<A> | undefined {
  if (x !== undefined) return { x };
  return undefined;
}
function main(): void {
  const v: string | i64 | undefined = "hello";
  const a = keep(v);
  if (a !== undefined) {
    const y = a.x;
    if (typeof y === "string") console.log(y);
  }
}
// case: field_returned_through_an_optional_narrowed_reference_field
// expect: hello world
type P = { s: string; n: i64 };
type B<A extends Lifetime> = { r: Ref<P | undefined, A> | undefined };
function txt<A extends Lifetime>(b: Ref<B<A>>): Ref<string, A> | undefined {
  if (b.r !== undefined && b.r !== undefined) return b.r.s;
  return undefined;
}
function main(): void {
  const v: P | undefined = { s: "hello", n: 1 };
  const w: P | undefined = { s: "world", n: 1 };
  const p: B = { r: v };
  const q: B = { r: w };
  const t = txt(p);
  const u = txt(q);
  if (t !== undefined && u !== undefined) console.log(`${t} ${u}`);
}
// case: field_lent_mutably_through_an_optional_narrowed_reference_field
// expect: 42
type P = { s: string; n: i64 };
type B<A extends Lifetime> = { r: Mut<P | undefined, A> | undefined };
function inc(n: Mut<i64>): void {
  n += 41;
}
function bump<A extends Lifetime>(b: Mut<B<A>>): void {
  if (b.r !== undefined && b.r !== undefined) inc(b.r.n);
}
function main(): void {
  let v: P | undefined = { s: "hello", n: 1 };
  {
    let b: B = { r: v };
    bump(b);
  }
  if (v !== undefined) console.log(`${v.n}`);
}
// case: pattern_name_over_several_shapes_lent_to_an_awaited_call
// expect: 9 11
// A pattern's name over several shapes points at a copy the frame already keeps, so an awaited
// call may borrow it.
type N = { v: i64; name: string };
type U = { kind: "a"; d: N } | { kind: "b"; d: N; k: i64 };
async function lenN(d: Ref<N>): Promise<i64> { await sleep(1); return d.v + (d.name.length as i64); }
async function go(x: Ref<U>): Promise<i64> {
  let t: i64 = 0;
  if (x matches { d }) t = await lenN(d);
  return t;
}
async function main(): Promise<void> {
  const p: U = { kind: "a", d: { v: 7, name: "pp" } };
  const q: U = { kind: "b", d: { v: 8, name: "qqq" }, k: 100 };
  console.log(`${await go(p)} ${await go(q)}`);
}
// case: match_arm_name_over_several_shapes_lent_to_an_awaited_call
// expect: 9
// expect: 11
type N = { v: i64; name: string };
type U = { kind: "a"; d: N } | { kind: "b"; d: N; k: i64 };
async function lenN(d: Ref<N>): Promise<i64> { await sleep(1); return d.v + (d.name.length as i64); }
async function go(x: Ref<U>): Promise<void> {
  match (x) {
    case { d } => {
      const got = await lenN(d);
      console.log(got);
    },
  };
}
async function main(): Promise<void> {
  const p: U = { kind: "a", d: { v: 7, name: "pp" } };
  const q: U = { kind: "b", d: { v: 8, name: "qqq" }, k: 100 };
  await go(p);
  await go(q);
}
// case: pattern_name_over_several_shapes_lent_in_a_loop
// expect: 20
type N = { v: i64; name: string };
type U = { kind: "a"; d: N } | { kind: "b"; d: N; k: i64 };
async function lenN(d: Ref<N>): Promise<i64> { await sleep(1); return d.v + (d.name.length as i64); }
async function sum(us: Ref<U[]>): Promise<i64> {
  let t: i64 = 0;
  for (const u of us) {
    if (u matches { d }) {
      const got = await lenN(d);
      t += got;
    }
  }
  return t;
}
async function main(): Promise<void> {
  const us: U[] = [{ kind: "a", d: { v: 7, name: "pp" } }, { kind: "b", d: { v: 8, name: "qqq" }, k: 100 }];
  console.log(await sum(us));
}
// case: narrowed_mutable_replaced_while_borrowed
// error: cannot change 's' while 'r' borrows 's' and is used later
// Narrowed to several members, `s` is read as a copy whose text is still what `s` points at.
function show(v: Ref<string | i64>): string {
  return typeof v === "string" ? v : `${v}`;
}
function put(s: Mut<string | i64 | undefined>): void {
  if (s === undefined) return;
  const r: Ref<string | i64> = s;
  s = 5;
  console.log(show(r));
}
function main(): void {
  let s: string | i64 | undefined = "k".repeat(40);
  put(s);
}
// case: narrowed_mutable_replaced_while_in_array
// error: cannot change 's' while 'r' borrows 's' and is used later
function put(s: Mut<string | i64 | undefined>): void {
  if (s === undefined) return;
  const r: Ref<string | i64>[] = [s];
  s = undefined;
  for (const v of r) if (typeof v === "string") console.log(v);
}
function main(): void {
  let s: string | i64 | undefined = "k".repeat(40);
  put(s);
}
// case: narrowed_mutable_replaced_while_returned
// error: cannot change 's' while 'r' borrows 's' and is used later
function same(v: Ref<string | i64>): Ref<string | i64> {
  return v;
}
function put(s: Mut<string | i64 | undefined>): void {
  if (s === undefined) return;
  const r = same(s!);
  s = 5;
  if (typeof r === "string") console.log(r);
}
function main(): void {
  let s: string | i64 | undefined = "k".repeat(40);
  put(s);
}
// case: narrowed_mutable_replaced_in_a_later_argument
// error: cannot change 's' while 's' is lent to 'both' for this call
function both(v: Ref<string | i64>, w: string | i64 | undefined): void {
  if (typeof v === "string") console.log(v);
}
function put(s: Mut<string | i64 | undefined>): void {
  if (s === undefined) return;
  both(s, (s = 5));
}
function main(): void {
  let s: string | i64 | undefined = "k".repeat(40);
  put(s);
}
// case: narrowed_mutable_lent_mutably_while_borrowed
// error: cannot mutably lend 's' while 'r' borrows 's' and is used later
function clear(s: Mut<string | i64 | undefined>): void {
  s = undefined;
}
function put(s: Mut<string | i64 | undefined>): void {
  let r: Ref<string | i64>[] = [];
  if (s !== undefined) r.push(s);
  clear(s);
  for (const v of r) if (typeof v === "string") console.log(v);
}
function main(): void {
  let s: string | i64 | undefined = "k".repeat(40);
  put(s);
}
// case: narrowed_capture_replaced_by_a_recursive_call
// error: cannot mutably lend 's' while 'r' borrows 's' and is used later
function text(): string | i64 | undefined {
  return "k".repeat(40);
}
function main(): void {
  let s = text();
  function a<Q>(q: Q, n: i64): void {
    if (n === 0) {
      s = 5;
      return;
    }
    if (s === undefined) return;
    const r: Ref<string | i64> = s;
    a(q, n - 1);
    if (typeof r === "string") console.log(r);
  }
  a(1, 1);
}
// case: narrowed_mutable_field_replaced_while_borrowed
// error: cannot change 'h.m' while 'r' borrows 'h.m' and is used later
function main(): void {
  let s: string | i64 | undefined = "k".repeat(40);
  let h: { m: Mut<string | i64 | undefined> } = { m: s };
  if (h.m === undefined) return;
  const r: Ref<string | i64> = h.m;
  h.m = 5;
  if (typeof r === "string") console.log(r);
}
// case: narrowed_mutable_read_and_replaced_after
// expect: word word word
// expect: 0
// expect: 1
function show(v: Ref<string | i64>): string {
  return typeof v === "string" ? v : `${v}`;
}
function put(s: Mut<string | i64 | undefined>): void {
  for (let i = 0; i < 3; i++) {
    if (s === undefined) return;
    const r: Ref<string | i64> = s;
    const again = [s];
    if (i === 0) console.log(show(r), show(s), show(again[0]!));
    else console.log(show(r));
    s = i;
  }
}
function main(): void {
  let s: string | i64 | undefined = "word";
  put(s);
}
// case: narrowed_mutable_local_replaced_while_borrowed
// error: cannot change 'm' while 'r' borrows 'm' and is used later
function main(): void {
  let s: string | i64 | undefined = "k".repeat(40);
  const m: Mut<string | i64 | undefined> = s;
  if (m === undefined) return;
  const r: Ref<string | i64> = m;
  m = 5;
  if (typeof r === "string") console.log(r);
}
// case: narrowed_mutable_by_kind_replaced_while_borrowed
// error: cannot change 's' while 'r' borrows 's' and is used later
type P = { k: "a"; v: string } | { k: "b"; v: string } | { k: "c" };
function f(s: Mut<P>): void {
  if (s.k === "c") return;
  const r = s;
  s = { k: "c" };
  console.log(r.v);
}
function main(): void {
  let s: P = { k: "a", v: "k".repeat(40) };
  f(s);
}
