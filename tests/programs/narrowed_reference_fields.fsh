// case: awaited_call_borrows_a_local_holders_narrowed_reference_field_as_declared
// expect: 5
// The field's own reference is handed on. Narrowed and widened back to the declared union, it
// pointed at a copy in a frame that is gone once the awaited call pauses.
type P = { s: string };
type H<A extends Lifetime> = { r: Ref<P | undefined, A> };
async function show<A extends Lifetime>(p: Ref<P | undefined, A>): Promise<i64> {
  await sleep(1);
  if (p !== undefined) return p.s.length as i64;
  return 0;
}
async function main(): Promise<void> {
  const v: P | undefined = { s: "hello" };
  const b: H = { r: v };
  if (b.r !== undefined) console.log(`${await show(b.r)}`);
}
// case: awaited_list_borrows_narrowed_reference_fields_as_declared
// expect: 5 40
type P = { s: string };
type H<A extends Lifetime> = { r: Ref<P | undefined, A> };
type T<A extends Lifetime> = { r: Ref<string | i64 | undefined, A> };
async function show<A extends Lifetime>(p: Ref<string | i64 | undefined, A>): Promise<i64> {
  await sleep(1);
  if (p === undefined) return 0;
  if (typeof p === "string") return p.length as i64;
  return p;
}
async function f<A extends Lifetime>(b: Ref<T<A>>): Promise<i64> {
  if (b.r !== undefined) return await show(b.r);
  return -1;
}
async function main(): Promise<void> {
  const v: string | i64 | undefined = "hello";
  const w: string | i64 | undefined = 40;
  const b: T = { r: v };
  const c: T = { r: w };
  const [x, y] = await Promise.all([f(b), f(c)]);
  console.log(`${x} ${y}`);
}
// case: awaited_call_in_a_release_build_borrows_a_narrowed_reference_field_as_declared
// expect: 5
type P = { s: string };
type H<A extends Lifetime> = { r: Ref<P | undefined, A> };
// mode: release
async function show<A extends Lifetime>(p: Ref<P | undefined, A>): Promise<i64> {
  await sleep(1);
  if (p !== undefined) return p.s.length as i64;
  return 0;
}
async function f<A extends Lifetime>(b: Ref<H<A>>): Promise<i64> {
  if (b.r !== undefined) return await show(b.r);
  return -1;
}
async function main(): Promise<void> {
  const v: P | undefined = { s: "hello" };
  const b: H = { r: v };
  console.log(`${await f(b)}`);
}
// case: generator_loop_borrows_a_narrowed_reference_field_as_declared
// expect: 1 5
type P = { s: string };
type H<A extends Lifetime> = { r: Ref<P | undefined, A> };
function* g<A extends Lifetime>(p: Ref<P | undefined, A>): Generator<i64> {
  yield 1;
  if (p !== undefined) yield p.s.length as i64;
}
function* outer<A extends Lifetime>(b: Ref<H<A>>): Generator<i64> {
  if (b.r !== undefined) for (const n of g(b.r)) yield n;
}
function main(): void {
  const v: P | undefined = { s: "hello" };
  const b: H = { r: v };
  let seen: string[] = [];
  for (const n of outer(b)) seen.push(`${n}`);
  console.log(seen.join(" "));
}
// case: generator_loops_run_again_borrow_a_narrowed_reference_field_as_declared
// expect: 1 5 2 6
type P = { s: string };
type H<A extends Lifetime> = { r: Ref<P | undefined, A> };
function* g<A extends Lifetime>(p: Ref<P | undefined, A>): Generator<i64> {
  yield 1;
  if (p !== undefined) yield p.s.length as i64;
}
function* outer<A extends Lifetime>(b: Ref<H<A>>): Generator<i64> {
  for (let i = 0; i < 2; i++)
    if (b.r !== undefined) for (const n of g(b.r)) yield n + i;
}
function main(): void {
  const v: P | undefined = { s: "hello" };
  const b: H = { r: v };
  let seen: string[] = [];
  for (const n of outer(b)) seen.push(`${n}`);
  console.log(seen.join(" "));
}
// case: delegated_generator_borrows_a_narrowed_reference_field_as_declared
// expect: 1 5
type P = { s: string };
type H<A extends Lifetime> = { r: Ref<P | undefined, A> };
function* g<A extends Lifetime>(p: Ref<P | undefined, A>): Generator<i64> {
  yield 1;
  if (p !== undefined) yield p.s.length as i64;
}
function* outer<A extends Lifetime>(b: Ref<H<A>>): Generator<i64> {
  if (b.r !== undefined) yield* g(b.r);
}
function main(): void {
  const v: P | undefined = { s: "hello" };
  const b: H = { r: v };
  let seen: string[] = [];
  for (const n of outer(b)) seen.push(`${n}`);
  console.log(seen.join(" "));
}
// case: generators_kept_in_a_growing_array_borrow_a_narrowed_reference_field_as_declared
// expect: 1 5 1
type P = { s: string };
type H<A extends Lifetime> = { r: Ref<P | undefined, A> };
function* g<A extends Lifetime>(p: Ref<P | undefined, A>): Generator<i64> {
  yield 1;
  if (p !== undefined) yield p.s.length as i64;
}
function* outer<A extends Lifetime>(b: Ref<H<A>>): Generator<i64> {
  if (b.r !== undefined) for (const n of g(b.r)) yield n;
}
function main(): void {
  const v: P | undefined = { s: "hello" };
  const b: H = { r: v };
  let gens = [outer(b)];
  let seen: string[] = [];
  const first = gens[0]!.next();
  if (first.done === false) seen.push(`${first.value}`);
  for (let i = 0; i < 40; i++) gens.push(outer(b));
  const second = gens[0]!.next();
  if (second.done === false) seen.push(`${second.value}`);
  const other = gens[30]!.next();
  if (other.done === false) seen.push(`${other.value}`);
  console.log(seen.join(" "));
}
// case: generator_moved_between_runs_borrows_a_narrowed_reference_field_as_declared
// expect: 1 5
type P = { s: string };
type H<A extends Lifetime> = { r: Ref<P | undefined, A> };
function* g<A extends Lifetime>(p: Ref<P | undefined, A>): Generator<i64> {
  yield 1;
  if (p !== undefined) yield p.s.length as i64;
}
function* outer<A extends Lifetime>(b: Ref<H<A>>): Generator<i64> {
  if (b.r !== undefined) for (const n of g(b.r)) yield n;
}
type Box<G> = { it: G; pad: i64[] };
function main(): void {
  const v: P | undefined = { s: "hello" };
  const b: H = { r: v };
  let it = outer(b);
  let seen: string[] = [];
  const first = it.next();
  if (first.done === false) seen.push(`${first.value}`);
  let box = { it, pad: [1, 2, 3] };
  let boxes = [box];
  for (let i = 0; i < 40; i++) boxes.push({ it: outer(b), pad: [i] });
  const second = boxes[0]!.it.next();
  if (second.done === false) seen.push(`${second.value}`);
  console.log(seen.join(" "));
}
// case: generator_loop_borrows_an_optional_narrowed_reference_field_as_its_reference
// expect: 1 5
// Narrowed past both the Option and the union, the field is read as the reference the Option holds.
type P = { s: string };
type H<A extends Lifetime> = { r: Ref<P | undefined, A> };
function* g<A extends Lifetime>(p: Ref<P | undefined, A>): Generator<i64> {
  yield 1;
  if (p !== undefined) yield p.s.length as i64;
}
type D<A extends Lifetime> = { r: Ref<P | undefined, A> | undefined };
function* outer<A extends Lifetime>(b: Ref<D<A>>): Generator<i64> {
  if (b.r !== undefined && b.r !== undefined) for (const n of g(b.r)) yield n;
}
function main(): void {
  const v: P | undefined = { s: "hello" };
  const b: D = { r: v };
  let seen: string[] = [];
  for (const n of outer(b)) seen.push(`${n}`);
  console.log(seen.join(" "));
}
// case: narrowed_reference_field_returned_as_declared
// expect: 5
type P = { s: string };
type H<A extends Lifetime> = { r: Ref<P | undefined, A> };
function get<A extends Lifetime>(b: Ref<H<A>>): Ref<P | undefined, A> {
  if (b.r !== undefined) return b.r;
  return b.r;
}
function main(): void {
  const v: P | undefined = { s: "hello" };
  const b: H = { r: v };
  const got = get(b);
  if (got !== undefined) console.log(`${got.s.length}`);
}
// case: narrowed_reference_field_yielded_as_declared
// expect: 5
type P = { s: string };
type H<A extends Lifetime> = { r: Ref<P | undefined, A> };
function ss<A extends Lifetime>(p: Ref<P | undefined, A>): i64 {
  if (p !== undefined) return p.s.length as i64;
  return 0;
}
function* outer<A extends Lifetime>(b: Ref<H<A>>): Generator<Ref<P | undefined, A>> {
  if (b.r !== undefined) yield b.r;
}
function main(): void {
  const v: P | undefined = { s: "hello" };
  const b: H = { r: v };
  for (const p of outer(b)) console.log(`${ss(p)}`);
}
// case: narrowed_reference_field_kept_as_declared_across_a_pause
// expect: 5
type P = { s: string };
type H<A extends Lifetime> = { r: Ref<P | undefined, A> };
function ss<A extends Lifetime>(p: Ref<P | undefined, A>): i64 {
  if (p !== undefined) return p.s.length as i64;
  return 0;
}
async function f<A extends Lifetime>(b: Ref<H<A>>): Promise<i64> {
  if (b.r !== undefined) {
    const q: Ref<P | undefined, A> = b.r;
    await sleep(1);
    return ss(q);
  }
  return -1;
}
async function main(): Promise<void> {
  const v: P | undefined = { s: "hello" };
  const b: H = { r: v };
  console.log(`${await f(b)}`);
}
// case: narrowed_reference_fields_kept_as_declared_in_an_array
// expect: 5 5
type P = { s: string };
type H<A extends Lifetime> = { r: Ref<P | undefined, A> };
function ss<A extends Lifetime>(p: Ref<P | undefined, A>): i64 {
  if (p !== undefined) return p.s.length as i64;
  return 0;
}
async function f<A extends Lifetime>(b: Ref<H<A>>): Promise<string> {
  let kept: Ref<P | undefined, A>[] = [];
  if (b.r !== undefined) {
    kept.push(b.r);
    await sleep(1);
    kept.push(b.r);
  }
  await sleep(1);
  return kept.map((p) => `${ss(p)}`).join(" ");
}
async function main(): Promise<void> {
  const v: P | undefined = { s: "hello" };
  const b: H = { r: v };
  console.log(`${await f(b)}`);
}
// case: narrowed_reference_field_stored_as_declared_in_a_literal
// expect: 5
type P = { s: string };
type H<A extends Lifetime> = { r: Ref<P | undefined, A> };
async function show<A extends Lifetime>(p: Ref<P | undefined, A>): Promise<i64> {
  await sleep(1);
  if (p !== undefined) return p.s.length as i64;
  return 0;
}
async function f<A extends Lifetime>(b: Ref<H<A>>): Promise<i64> {
  if (b.r !== undefined) {
    const k: H<A> = { r: b.r };
    await sleep(1);
    return await show(k.r);
  }
  return -1;
}
async function main(): Promise<void> {
  const v: P | undefined = { s: "hello" };
  const b: H = { r: v };
  console.log(`${await f(b)}`);
}
// case: held_futures_borrow_a_narrowed_reference_field_as_declared
// expect: 5
type P = { s: string };
type H<A extends Lifetime> = { r: Ref<P | undefined, A> };
async function show<A extends Lifetime>(p: Ref<P | undefined, A>): Promise<i64> {
  await sleep(1);
  if (p !== undefined) return p.s.length as i64;
  return 0;
}
async function f<A extends Lifetime>(b: Ref<H<A>>): Promise<i64> {
  let t: i64 = 0;
  if (b.r !== undefined) {
    const one = show(b.r);
    const two = show(b.r);
    t += await one;
    t += await two;
  }
  return t - 5;
}
async function main(): Promise<void> {
  const v: P | undefined = { s: "hello" };
  const b: H = { r: v };
  console.log(`${await f(b)}`);
}
// case: optional_narrowed_reference_field_lent_as_an_option_of_its_reference
// expect: 5
type P = { s: string };
type H<A extends Lifetime> = { r: Ref<P | undefined, A> };
type D<A extends Lifetime> = { r: Ref<P | undefined, A> | undefined };
async function show<A extends Lifetime>(p: Ref<P | undefined, A> | undefined): Promise<i64> {
  await sleep(1);
  if (p !== undefined && p !== undefined) return p.s.length as i64;
  return 0;
}
async function f<A extends Lifetime>(b: Ref<D<A>>): Promise<i64> {
  if (b.r !== undefined && b.r !== undefined) return await show(b.r);
  return -1;
}
async function main(): Promise<void> {
  const v: P | undefined = { s: "hello" };
  const b: D = { r: v };
  console.log(`${await f(b)}`);
}
// case: shorthand_names_a_narrowed_option_of_a_reference
// expect: 105 140
// A shorthand naming a narrowed variable is read as the property written out is: lowered from
// what the variable is declared as, it pointed the field at the Option's slot.
type Arg<A extends Lifetime> = { x: Ref<string | i64, A>; k: i64 };
function use<A extends Lifetime>(a: Arg<A>): i64 {
  const y = a.x;
  if (typeof y === "string") return (y.length as i64) + a.k;
  return y + a.k;
}
async function len<A extends Lifetime>(a: Arg<A>): Promise<i64> {
  await sleep(1);
  const y = a.x;
  if (typeof y === "string") return (y.length as i64) + a.k;
  return y + a.k;
}
function* g<A extends Lifetime>(a: Arg<A>): Generator<i64> {
  yield a.k;
  const y = a.x;
  if (typeof y === "string") yield y.length as i64;
  else yield y;
}
function some<A extends Lifetime>(x: Ref<string | i64, A> | undefined): i64 {
  const k: i64 = 100;
  if (x !== undefined) return use({ x, k });
  return 0;
}
function main(): void {
  const v: string | i64 = "hello";
  const w: string | i64 = 40;
  console.log(`${some(v)} ${some(w)}`);
}
// case: shorthand_names_a_narrowed_option_of_a_mutable_reference
// expect: 42
type P = { n: i64 };
type MArg<A extends Lifetime> = { p: Mut<P, A>; k: i64 };
function bump<A extends Lifetime>(a: MArg<A>): void {
  a.p.n += a.k;
}
async function bumpLater<A extends Lifetime>(a: MArg<A>): Promise<void> {
  await sleep(1);
  a.p.n += a.k;
}
function some<A extends Lifetime>(p: Mut<P, A> | undefined): void {
  const k: i64 = 41;
  if (p !== undefined) bump({ p, k });
}
function main(): void {
  let v: P = { n: 1 };
  some(v);
  console.log(`${v.n}`);
}
// case: awaited_call_takes_a_shorthand_naming_a_narrowed_option_of_a_mutable_reference
// expect: 42
type P = { n: i64 };
type MArg<A extends Lifetime> = { p: Mut<P, A>; k: i64 };
function bump<A extends Lifetime>(a: MArg<A>): void {
  a.p.n += a.k;
}
async function bumpLater<A extends Lifetime>(a: MArg<A>): Promise<void> {
  await sleep(1);
  a.p.n += a.k;
}
async function some<A extends Lifetime>(p: Mut<P, A> | undefined): Promise<void> {
  const k: i64 = 41;
  if (p !== undefined) await bumpLater({ p, k });
}
async function main(): Promise<void> {
  let v: P = { n: 1 };
  await some(v);
  console.log(`${v.n}`);
}
// case: awaited_call_takes_a_shorthand_naming_a_narrowed_option_of_a_reference
// expect: 105 140
type Arg<A extends Lifetime> = { x: Ref<string | i64, A>; k: i64 };
function use<A extends Lifetime>(a: Arg<A>): i64 {
  const y = a.x;
  if (typeof y === "string") return (y.length as i64) + a.k;
  return y + a.k;
}
async function len<A extends Lifetime>(a: Arg<A>): Promise<i64> {
  await sleep(1);
  const y = a.x;
  if (typeof y === "string") return (y.length as i64) + a.k;
  return y + a.k;
}
function* g<A extends Lifetime>(a: Arg<A>): Generator<i64> {
  yield a.k;
  const y = a.x;
  if (typeof y === "string") yield y.length as i64;
  else yield y;
}
async function some<A extends Lifetime>(x: Ref<string | i64, A> | undefined): Promise<i64> {
  const k: i64 = 100;
  if (x !== undefined) return await len({ x, k });
  return 0;
}
async function main(): Promise<void> {
  const v: string | i64 = "hello";
  const w: string | i64 = 40;
  const [a, b] = await Promise.all([some(v), some(w)]);
  console.log(`${a} ${b}`);
}
// case: awaited_list_takes_shorthands_naming_a_narrowed_option_of_a_reference
// expect: 210 280
type Arg<A extends Lifetime> = { x: Ref<string | i64, A>; k: i64 };
function use<A extends Lifetime>(a: Arg<A>): i64 {
  const y = a.x;
  if (typeof y === "string") return (y.length as i64) + a.k;
  return y + a.k;
}
async function len<A extends Lifetime>(a: Arg<A>): Promise<i64> {
  await sleep(1);
  const y = a.x;
  if (typeof y === "string") return (y.length as i64) + a.k;
  return y + a.k;
}
function* g<A extends Lifetime>(a: Arg<A>): Generator<i64> {
  yield a.k;
  const y = a.x;
  if (typeof y === "string") yield y.length as i64;
  else yield y;
}
async function some<A extends Lifetime>(x: Ref<string | i64, A> | undefined): Promise<i64> {
  const k: i64 = 100;
  if (x !== undefined) {
    const [p, q] = await Promise.all([len({ x, k }), len({ x, k })]);
    return p + q;
  }
  return 0;
}
async function main(): Promise<void> {
  const v: string | i64 = "hello";
  const w: string | i64 = 40;
  const [a, b] = await Promise.all([some(v), some(w)]);
  console.log(`${a} ${b}`);
}
// case: awaited_call_in_a_release_build_takes_a_shorthand_naming_a_narrowed_option
// mode: release
// expect: 105 140
type Arg<A extends Lifetime> = { x: Ref<string | i64, A>; k: i64 };
function use<A extends Lifetime>(a: Arg<A>): i64 {
  const y = a.x;
  if (typeof y === "string") return (y.length as i64) + a.k;
  return y + a.k;
}
async function len<A extends Lifetime>(a: Arg<A>): Promise<i64> {
  await sleep(1);
  const y = a.x;
  if (typeof y === "string") return (y.length as i64) + a.k;
  return y + a.k;
}
function* g<A extends Lifetime>(a: Arg<A>): Generator<i64> {
  yield a.k;
  const y = a.x;
  if (typeof y === "string") yield y.length as i64;
  else yield y;
}
async function some<A extends Lifetime>(x: Ref<string | i64, A> | undefined): Promise<i64> {
  const k: i64 = 100;
  if (x !== undefined) return await len({ x, k });
  return 0;
}
async function main(): Promise<void> {
  const v: string | i64 = "hello";
  const w: string | i64 = 40;
  const [a, b] = await Promise.all([some(v), some(w)]);
  console.log(`${a} ${b}`);
}
// case: generator_loop_takes_a_shorthand_naming_a_narrowed_option_of_a_reference
// expect: 100 5
type Arg<A extends Lifetime> = { x: Ref<string | i64, A>; k: i64 };
function use<A extends Lifetime>(a: Arg<A>): i64 {
  const y = a.x;
  if (typeof y === "string") return (y.length as i64) + a.k;
  return y + a.k;
}
async function len<A extends Lifetime>(a: Arg<A>): Promise<i64> {
  await sleep(1);
  const y = a.x;
  if (typeof y === "string") return (y.length as i64) + a.k;
  return y + a.k;
}
function* g<A extends Lifetime>(a: Arg<A>): Generator<i64> {
  yield a.k;
  const y = a.x;
  if (typeof y === "string") yield y.length as i64;
  else yield y;
}
function* outer<A extends Lifetime>(x: Ref<string | i64, A> | undefined): Generator<i64> {
  const k: i64 = 100;
  if (x !== undefined) for (const n of g({ x, k })) yield n;
}
function main(): void {
  const v: string | i64 = "hello";
  let seen: string[] = [];
  for (const n of outer(v)) seen.push(`${n}`);
  console.log(seen.join(" "));
}
// case: delegated_generator_takes_a_shorthand_naming_a_narrowed_option_of_a_reference
// expect: 100 5
type Arg<A extends Lifetime> = { x: Ref<string | i64, A>; k: i64 };
function use<A extends Lifetime>(a: Arg<A>): i64 {
  const y = a.x;
  if (typeof y === "string") return (y.length as i64) + a.k;
  return y + a.k;
}
async function len<A extends Lifetime>(a: Arg<A>): Promise<i64> {
  await sleep(1);
  const y = a.x;
  if (typeof y === "string") return (y.length as i64) + a.k;
  return y + a.k;
}
function* g<A extends Lifetime>(a: Arg<A>): Generator<i64> {
  yield a.k;
  const y = a.x;
  if (typeof y === "string") yield y.length as i64;
  else yield y;
}
function* outer<A extends Lifetime>(x: Ref<string | i64, A> | undefined): Generator<i64> {
  const k: i64 = 100;
  if (x !== undefined) yield* g({ x, k });
}
function main(): void {
  const v: string | i64 = "hello";
  let seen: string[] = [];
  for (const n of outer(v)) seen.push(`${n}`);
  console.log(seen.join(" "));
}
// case: literal_kept_across_a_pause_holds_a_shorthand_naming_a_narrowed_option
// expect: 105 140
type Arg<A extends Lifetime> = { x: Ref<string | i64, A>; k: i64 };
function use<A extends Lifetime>(a: Arg<A>): i64 {
  const y = a.x;
  if (typeof y === "string") return (y.length as i64) + a.k;
  return y + a.k;
}
async function len<A extends Lifetime>(a: Arg<A>): Promise<i64> {
  await sleep(1);
  const y = a.x;
  if (typeof y === "string") return (y.length as i64) + a.k;
  return y + a.k;
}
function* g<A extends Lifetime>(a: Arg<A>): Generator<i64> {
  yield a.k;
  const y = a.x;
  if (typeof y === "string") yield y.length as i64;
  else yield y;
}
async function some<A extends Lifetime>(x: Ref<string | i64, A> | undefined): Promise<i64> {
  const k: i64 = 100;
  if (x !== undefined) {
    const a: Arg<A> = { x, k };
    await sleep(1);
    return use(a);
  }
  return 0;
}
async function main(): Promise<void> {
  const v: string | i64 = "hello";
  const w: string | i64 = 40;
  const [a, b] = await Promise.all([some(v), some(w)]);
  console.log(`${a} ${b}`);
}
// case: nested_literal_holds_a_shorthand_naming_a_narrowed_option_of_a_reference
// expect: 1105 1140
type Arg<A extends Lifetime> = { x: Ref<string | i64, A>; k: i64 };
function use<A extends Lifetime>(a: Arg<A>): i64 {
  const y = a.x;
  if (typeof y === "string") return (y.length as i64) + a.k;
  return y + a.k;
}
async function len<A extends Lifetime>(a: Arg<A>): Promise<i64> {
  await sleep(1);
  const y = a.x;
  if (typeof y === "string") return (y.length as i64) + a.k;
  return y + a.k;
}
function* g<A extends Lifetime>(a: Arg<A>): Generator<i64> {
  yield a.k;
  const y = a.x;
  if (typeof y === "string") yield y.length as i64;
  else yield y;
}
type Outer<A extends Lifetime> = { inner: Arg<A>; z: i64 };
async function deep<A extends Lifetime>(o: Outer<A>): Promise<i64> {
  await sleep(1);
  return use(o.inner) + o.z;
}
async function some<A extends Lifetime>(x: Ref<string | i64, A> | undefined): Promise<i64> {
  const k: i64 = 100;
  if (x !== undefined) return await deep({ inner: { x, k }, z: 1000 });
  return 0;
}
async function main(): Promise<void> {
  const v: string | i64 = "hello";
  const w: string | i64 = 40;
  const [a, b] = await Promise.all([some(v), some(w)]);
  console.log(`${a} ${b}`);
}
// case: closure_builds_a_literal_with_a_shorthand_naming_a_narrowed_option
// expect: 105 140
type Arg<A extends Lifetime> = { x: Ref<string | i64, A>; k: i64 };
function use<A extends Lifetime>(a: Arg<A>): i64 {
  const y = a.x;
  if (typeof y === "string") return (y.length as i64) + a.k;
  return y + a.k;
}
async function len<A extends Lifetime>(a: Arg<A>): Promise<i64> {
  await sleep(1);
  const y = a.x;
  if (typeof y === "string") return (y.length as i64) + a.k;
  return y + a.k;
}
function* g<A extends Lifetime>(a: Arg<A>): Generator<i64> {
  yield a.k;
  const y = a.x;
  if (typeof y === "string") yield y.length as i64;
  else yield y;
}
function some<A extends Lifetime>(x: Ref<string | i64, A> | undefined): i64 {
  const k: i64 = 100;
  if (x !== undefined) {
    const fn = (): i64 => use({ x, k });
    return fn();
  }
  return 0;
}
function main(): void {
  const v: string | i64 = "hello";
  const w: string | i64 = 40;
  console.log(`${some(v)} ${some(w)}`);
}
// case: shorthand_naming_a_narrowed_option_of_a_reference_returned
// expect: hello
type Kept<A extends Lifetime> = { x: Ref<string, A> };
function keep<A extends Lifetime>(x: Ref<string, A> | undefined): Kept<A> | undefined {
  if (x !== undefined) return { x };
  return undefined;
}
function main(): void {
  const v = "hello";
  const a = keep(v);
  if (a !== undefined) console.log(a.x);
}
// case: shorthand_naming_a_narrowed_option_of_a_reference_meets_an_option_field
// expect: 5
type Maybe<A extends Lifetime> = { x: Ref<string, A> | undefined; k: i64 };
function use<A extends Lifetime>(a: Maybe<A>): i64 {
  if (a.x !== undefined) return a.x.length as i64;
  return a.k;
}
function some<A extends Lifetime>(x: Ref<string, A> | undefined): i64 {
  const k: i64 = 100;
  if (x !== undefined) return use({ x, k });
  return 0;
}
function main(): void {
  const v = "hello";
  console.log(`${some(v)}`);
}
// case: shorthand_naming_a_narrowed_option_beside_a_spread
// expect: 105 140
type Arg<A extends Lifetime> = { x: Ref<string | i64, A>; k: i64 };
function use<A extends Lifetime>(a: Arg<A>): i64 {
  const y = a.x;
  if (typeof y === "string") return (y.length as i64) + a.k;
  return y + a.k;
}
async function len<A extends Lifetime>(a: Arg<A>): Promise<i64> {
  await sleep(1);
  const y = a.x;
  if (typeof y === "string") return (y.length as i64) + a.k;
  return y + a.k;
}
function* g<A extends Lifetime>(a: Arg<A>): Generator<i64> {
  yield a.k;
  const y = a.x;
  if (typeof y === "string") yield y.length as i64;
  else yield y;
}
function some<A extends Lifetime>(x: Ref<string | i64, A> | undefined): i64 {
  const rest = { k: 100 };
  if (x !== undefined) return use({ ...rest, x });
  return 0;
}
function main(): void {
  const v: string | i64 = "hello";
  const w: string | i64 = 40;
  console.log(`${some(v)} ${some(w)}`);
}
// case: shorthand_naming_a_narrowed_option_beside_a_computed_key
// expect: 105 140
type Arg<A extends Lifetime> = { x: Ref<string | i64, A>; k: i64 };
function use<A extends Lifetime>(a: Arg<A>): i64 {
  const y = a.x;
  if (typeof y === "string") return (y.length as i64) + a.k;
  return y + a.k;
}
async function len<A extends Lifetime>(a: Arg<A>): Promise<i64> {
  await sleep(1);
  const y = a.x;
  if (typeof y === "string") return (y.length as i64) + a.k;
  return y + a.k;
}
function* g<A extends Lifetime>(a: Arg<A>): Generator<i64> {
  yield a.k;
  const y = a.x;
  if (typeof y === "string") yield y.length as i64;
  else yield y;
}
const KEY = "k";
function some<A extends Lifetime>(x: Ref<string | i64, A> | undefined): i64 {
  if (x !== undefined) return use({ x, [KEY]: 100 });
  return 0;
}
function main(): void {
  const v: string | i64 = "hello";
  const w: string | i64 = 40;
  console.log(`${some(v)} ${some(w)}`);
}
// case: shorthand_naming_a_narrowed_option_builds_a_class
// expect: 105 140
class Arg<A extends Lifetime> {
  x: Ref<string | i64, A>;
  k: i64;
  constructor(x: Ref<string | i64, A>, k: i64) {
    this.x = x;
    this.k = k;
  }
}
function use<A extends Lifetime>(a: Ref<Arg<A>>): i64 {
  const y = a.x;
  if (typeof y === "string") return (y.length as i64) + a.k;
  return y + a.k;
}
function some<A extends Lifetime>(x: Ref<string | i64, A> | undefined): i64 {
  const k: i64 = 100;
  if (x !== undefined) {
    const a: Arg<A> = { x, k };
    return use(a);
  }
  return 0;
}
function main(): void {
  const v: string | i64 = "hello";
  const w: string | i64 = 40;
  console.log(`${some(v)} ${some(w)}`);
}
// case: shorthand_naming_a_narrowed_local_read_from_a_field
// expect: 105
type Arg<A extends Lifetime> = { x: Ref<string | i64, A>; k: i64 };
function use<A extends Lifetime>(a: Arg<A>): i64 {
  const y = a.x;
  if (typeof y === "string") return (y.length as i64) + a.k;
  return y + a.k;
}
async function len<A extends Lifetime>(a: Arg<A>): Promise<i64> {
  await sleep(1);
  const y = a.x;
  if (typeof y === "string") return (y.length as i64) + a.k;
  return y + a.k;
}
function* g<A extends Lifetime>(a: Arg<A>): Generator<i64> {
  yield a.k;
  const y = a.x;
  if (typeof y === "string") yield y.length as i64;
  else yield y;
}
type Hold<A extends Lifetime> = { x: Ref<string | i64, A> | undefined };
async function some<A extends Lifetime>(h: Ref<Hold<A>>): Promise<i64> {
  const k: i64 = 100;
  const x = h.x;
  if (x !== undefined) return await len({ x, k });
  return 0;
}
async function main(): Promise<void> {
  const v: string | i64 = "hello";
  const h: Hold = { x: v };
  console.log(`${await some(h)}`);
}
// case: shorthand_naming_a_narrowed_literal_builds_a_union_member
// expect: a1 bx
// A narrowed literal keeps its literal type in a shorthand, so it picks the union's member.
type Ev = { kind: "a"; n: i64 } | { kind: "b"; s: string };
function mk(kind: "a" | "b"): Ev {
  if (kind === "a") return { kind, n: 1 };
  return { kind, s: "x" };
}
function main(): void {
  const a = mk("a");
  const b = mk("b");
  console.log(`${a.kind === "a" ? `a${a.n}` : ""} ${b.kind === "b" ? `b${b.s}` : ""}`);
}
// case: awaited_call_takes_a_shorthand_lending_a_narrowed_owned_option
// expect: 5
// An owned Option lent to a reference to the same Option is lent in place, narrowed or not.
type P = { s: string };
type Arg<A extends Lifetime> = { p: Ref<P | undefined, A> };
async function show<A extends Lifetime>(a: Arg<A>): Promise<i64> {
  await sleep(1);
  const p = a.p;
  return p !== undefined ? (p.s.length as i64) : 0;
}
async function f(p: P | undefined): Promise<i64> {
  if (p !== undefined) return await show({ p });
  return 0;
}
async function main(): Promise<void> {
  console.log(`${await f({ s: "hello" })}`);
}
