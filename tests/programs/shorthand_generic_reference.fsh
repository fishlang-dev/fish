// case: shorthand_generic_option_reference
// expect: 5 1
// expect: 7 0
// A shorthand naming a narrowed `T | undefined` is the reference the Option holds where `T` is one.
type P = { s: string; n: i64 };
type G<T> = { x: T; k: i64 };
function some<T>(x: T | undefined, d: T): G<T> {
  const k: i64 = 1;
  if (x !== undefined) return { x, k };
  return { x: d, k: 0 };
}
function main(): void {
  const v: P = { s: "x", n: 5 };
  const w: P = { s: "y", n: 7 };
  const r: Ref<P> = v;
  const q: Ref<P> = w;
  const g = some(r, q);
  console.log(`${g.x.n} ${g.k}`);
  const h = some<Ref<P>>(undefined, w);
  console.log(`${h.x.n} ${h.k}`);
}
// case: shorthand_generic_option_reference_among_instances
// expect: 9 an owned string long enough for the heap b
// expect: 5
// expect: 8 another owned string long enough for the heap a
// Instances for owned types, checked before and after a reference's, keep moving or copying it.
type P = { s: string; n: i64 };
type G<T> = { x: T; k: i64 };
function some<T>(x: T | undefined, d: T): G<T> {
  if (x === undefined) return { x: d, k: 0 };
  const g = { x, k: 1 };
  return g;
}
function main(): void {
  const v: P = { s: "x", n: 5 };
  const i = some<i64>(9, 2);
  const s = some<string>("an owned string long enough for the heap", "");
  const l = some<"a" | "b">("b", "a");
  console.log(`${i.x} ${s.x} ${l.x}`);
  const g = some<Ref<P>>(v, v);
  console.log(`${g.x.n}`);
  const u = some<u8>(8, 2);
  const o = some<P>(
    { s: "another owned string long enough for the heap", n: 1 },
    { s: "", n: 0 },
  );
  const m = some<"a" | "c">("a", "c");
  console.log(`${u.x} ${o.x.s} ${m.x}`);
}
// case: shorthand_generic_option_mutable_reference
// expect: 6
type P = { s: string; n: i64 };
type G<T> = { x: T; k: i64 };
class Maker {
  k: i64 = 1;
  constructor() {}
  wrap<T>(x: T | undefined): G<T> | undefined {
    if (x !== undefined) return { x, k: this.k };
    return undefined;
  }
}
function main(): void {
  const maker = new Maker();
  let v: P = { s: "x", n: 5 };
  {
    const g = maker.wrap<Mut<P>>(v);
    if (g !== undefined) g.x.n += g.k;
  }
  console.log(`${v.n}`);
}
// case: shorthand_generic_option_reference_across_pauses
// expect: 5 1
// expect: 5 1
type P = { s: string; n: i64 };
type G<T> = { x: T; k: i64 };
async function later<T>(
  x: T | undefined,
  show: (t: T) => string,
): Promise<string> {
  if (x === undefined) return "";
  const g: G<T> = { x, k: 1 };
  await sleep(1);
  const k = g.k;
  return `${show(g.x)} ${k}`;
}
function* pairs<T>(x: T | undefined): Generator<G<T>> {
  if (x !== undefined) yield { x, k: 1 };
}
async function main(): Promise<void> {
  const v: P = { s: "x", n: 5 };
  console.log(await later<Ref<P>>(v, (p) => `${p.n}`));
  for (const g of pairs<Ref<P>>(v)) console.log(`${g.x.n} ${g.k}`);
}
// case: shorthand_generic_whole_option_lent
// expect: 1 1
// expect: 1 1
// expect: 1 1
// A field wanting a reference to the whole Option is lent the variable where it lives, whether or
// not a check narrowed it, written as a shorthand or not.
type P = { s: string; n: i64 };
type Lent<T, A extends Lifetime> = { x: Ref<T | undefined, A>; k: i64 };
function count<T>(g: Lent<T>): i64 {
  return g.k;
}
function some<T>(x: T | undefined): string {
  if (x === undefined) return "";
  const short = count<T>({ x, k: 1 });
  const written = count<T>({ x: x, k: 1 });
  return `${short} ${written}`;
}
function main(): void {
  const v: P = { s: "x", n: 5 };
  console.log(some<Ref<P>>(v));
  console.log(some<string>("an owned string long enough for the heap"));
  console.log(some<Ref<P>>(v));
}
// case: shorthand_generic_whole_option_lent_across_pauses
// expect: 1 5
// expect: 1 5
// The same variable goes into a field wanting its Option and into one wanting the reference.
type P = { s: string; n: i64 };
type Lent<T, A extends Lifetime> = { x: Ref<T | undefined, A>; k: i64 };
type G<T> = { x: T; k: i64 };
async function some<T>(
  x: T | undefined,
  show: (t: T) => string,
): Promise<string> {
  if (x === undefined) return "";
  let k = 0;
  {
    const lent: Lent<T> = { x, k: 1 };
    await sleep(1);
    k = lent.k;
  }
  const g: G<T> = { x, k };
  await sleep(1);
  const n = g.k;
  return `${n} ${show(g.x)}`;
}
async function main(): Promise<void> {
  const v: P = { s: "x", n: 5 };
  console.log(await some<Ref<P>>(v, (p) => `${p.n}`));
  let u: P = { s: "y", n: 5 };
  console.log(await some<Mut<P>>(u, (p) => `${p.n}`));
}

// case: shorthand_generic_whole_option_read_across_a_pause
// expect: 5 1
// expect: 0 0
// expect: 5 1
type R<T, A extends Lifetime> = { x: Ref<T | undefined, A>; k: i64 };
async function size(x: string | undefined): Promise<string> {
  if (x !== undefined) {
    const g: R<string> = { x, k: 1 };
    await sleep(1);
    return `${g.x!.length} ${g.k}`;
  }
  return "0 0";
}
async function kept<T>(
  x: T | undefined,
  len: (x: Ref<T>) => usize,
): Promise<string> {
  if (x !== undefined) {
    const g: R<T> = { x, k: 1 };
    await sleep(1);
    return `${len(g.x!)} ${g.k}`;
  }
  return "0 0";
}
async function main(): Promise<void> {
  console.log(await size("abcde"));
  console.log(await size(undefined));
  console.log(await kept<string>("abcde", (x) => x.length));
}
