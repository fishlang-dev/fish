// case: union_type_argument_kept_across_await
// error: note: the instance of 'go' with T = i64 | string
// With 'T' a union, 'T | undefined' is one flattened union, so the narrowed variable is a copy.
async function go<T>(x: T | undefined, show: (v: Ref<T>) => string): Promise<string> {
  if (x !== undefined) {
    const r: Ref<T> = x;
    await sleep(1);
    return show(r);
  }
  return "";
}
async function main(): Promise<void> {
  const show = (v: Ref<string | i64>): string => (typeof v === "string" ? v : "number");
  const [a, b] = await Promise.all([go<string | i64>("x", show), go<string | i64>(7, show)]);
  console.log(a, b);
}
// case: union_type_argument_kept_across_async_yield
// error: a reference to the copy this converts to the type borrowed is used after the 'await' below
async function* go<T>(x: T | undefined, show: (v: Ref<T>) => string): AsyncGenerator<string> {
  if (x !== undefined) {
    const r: Ref<T> = x;
    await sleep(1);
    yield show(r);
  }
}
async function main(): Promise<void> {
  for await (const s of go<"a" | "b">("a", (v) => (v === "a" ? "ok" : "bad"))) console.log(s);
}
// case: union_type_argument_kept_in_generic_method
// error: a reference to the copy this converts to the type borrowed is used after the 'await' below
class C<T> {
  k: T;
  constructor(k: T) { this.k = k; }
  async go(x: T | undefined, show: (v: Ref<T>) => string): Promise<string> {
    if (x !== undefined) { const rs: Ref<T>[] = [x]; await sleep(1); return show(rs[0]!); }
    return "";
  }
}
async function main(): Promise<void> {
  const c = new C<"a" | "b">("b");
  console.log(await c.go("a", (v) => (v === "a" ? "ok" : "bad")));
}
// case: union_type_argument_kept_in_closure
// error: a reference to the copy this converts to the type borrowed is used after the 'await' below
async function go<T>(x: T | undefined, show: (v: Ref<T>) => string): Promise<string> {
  const run = async (y: T | undefined): Promise<string> => {
    if (y !== undefined) { const r: Ref<T> = y; await sleep(1); return show(r); }
    return "";
  };
  return await run(x);
}
async function main(): Promise<void> {
  console.log(await go<"a" | "b">("a", (v) => (v === "a" ? "ok" : "bad")));
}
// case: union_type_argument_bound_by_pattern
// error: a reference to the copy this converts to the type borrowed is used after the 'await' below
type P<T> = { v: T | undefined; k: i64 };
type Box<T> = { v: Ref<T>; k: i64 };
async function go<T>(p: P<T>, show: (v: Ref<T>) => string): Promise<string> {
  const { v, k } = p;
  if (v !== undefined) { const b: Box<T> = { v: v, k }; await sleep(1); return show(b.v); }
  return "";
}
async function main(): Promise<void> {
  console.log(await go<"a" | "b">({ v: "a", k: 1 }, (v) => (v === "a" ? "ok" : "bad")));
}
// case: narrowed_union_lent_through_bang_across_await
// error: a reference to the copy this converts to the type borrowed is used after the 'await' below
async function go(x: string | i64 | undefined): Promise<string> {
  if (x !== undefined) { const r: Ref<string | i64> = x!; await sleep(1); return typeof r === "string" ? r : "n"; }
  return "";
}
async function main(): Promise<void> { console.log(await go("x")); }
// case: union_type_argument_field_across_await
// error: a reference to the copy this reads out of an Option or a union is used after the 'await' below
type A = { v: string; a: i64 };
type B = { b: string; v: string | i64 };
async function go<T extends { v: string | i64 }>(x: T): Promise<string> {
  const r: Ref<string | i64> = x.v;
  await sleep(1);
  return typeof r === "string" ? r : "n";
}
async function main(): Promise<void> {
  const b: B = { b: "b", v: `v${1}` };
  console.log(await go<A | B>(b));
}
// case: union_type_argument_lent_to_awaited_calls
// expect: ok ok
// expect: x7
// A copy lent to a call that is awaited at once is kept until the call is done.
type Box<T> = { x: Ref<T>; k: i64 };
async function use<T>(r: Ref<T>, show: (v: Ref<T>) => string): Promise<string> { await sleep(1); return show(r); }
async function open<T>(b: Box<T>, show: (v: Ref<T>) => string): Promise<string> { await sleep(1); return show(b.x); }
async function go<T>(x: T | undefined, show: (v: Ref<T>) => string): Promise<string> {
  if (x !== undefined) return await use<T>(x, show);
  return "";
}
async function boxed<T>(x: T | undefined, show: (v: Ref<T>) => string): Promise<string> {
  if (x !== undefined) return await open<T>({ x: x, k: 1 }, show);
  return "";
}
async function main(): Promise<void> {
  const letter = (v: Ref<"a" | "b">): string => (v === "a" ? "ok" : "bad");
  console.log(await go<"a" | "b">("a", letter), await boxed<"a" | "b">("a", letter));
  const show = (v: Ref<string | i64>): string => (typeof v === "string" ? v : `${v}`);
  const [a, b] = await Promise.all([go<string | i64>("x", show), go<string | i64>(7, show)]);
  console.log(`${a}${b}`);
}
// case: type_argument_holding_undefined_field_across_await
// expect: x1 y2
// 'T | undefined' is the very type 'T' is, so the field is lent where it lives.
type P<T> = { v: T | undefined; k: i64 };
async function go<T>(p: Ref<P<T>>, show: (v: Ref<T>) => string): Promise<string> {
  if (p.v !== undefined) { const r: Ref<T> = p.v; await sleep(1); return show(r); }
  return "";
}
async function main(): Promise<void> {
  const show = (v: Ref<string | undefined>): string => (v !== undefined ? v : "none");
  const p: P<string | undefined> = { v: `x${1}`, k: 1 };
  const q: P<string | undefined> = { v: `y${2}`, k: 2 };
  const [a, b] = await Promise.all([go<string | undefined>(p, show), go<string | undefined>(q, show)]);
  console.log(a, b);
}
// case: narrowed_union_kept_past_loop
// expect: xxx
// Each pass copies the same value, since the variable can't change while a reference to it is kept.
function go(x: string | i64 | undefined): string {
  let rs: Ref<string | i64>[] = [];
  if (x !== undefined) for (let i = 0; i < 3; i++) rs.push(x);
  let s = "";
  for (const r of rs) s += typeof r === "string" ? r : "n";
  return s;
}
function main(): void { console.log(go("x")); }
// case: union_type_argument_field_of_each_element_kept_past_loop
// error: 'rs' would keep a reference to the copy this reads out of an Option or a union
// Each turn copies another element's field into the one slot, so every reference would read the
// last one.
type A = { v: string; a: i64 };
type B = { b: string; v: string | i64 };
function go<T extends { v: string | i64 }>(xs: T[]): void {
  let rs: Ref<string | i64>[] = [];
  for (const x of xs) rs.push(x.v);
  for (const r of rs) console.log(typeof r === "string" ? r : `n${r}`);
}
function main(): void {
  go<A | B>([{ v: "a", a: 1 }, { b: "b", v: 2 }]);
}
// case: narrowed_union_field_kept_past_loop
// expect: a
// expect: a
type U = { v: string | i64 | undefined; k: i64 };
function main(): void {
  const x: U = { v: "a", k: 1 };
  let rs: Ref<string | i64>[] = [];
  for (let i = 0; i < 2; i++) if (x.v !== undefined) rs.push(x.v);
  for (const r of rs) console.log(typeof r === "string" ? r : `n${r}`);
}
// case: narrowed_union_holding_cell_kept_past_loop
// error: 'rs' would keep a reference to the copy this converts to the type borrowed
// The value changes through each reference, so one turn's copy would drop what another replaced.
type U = { c: Cell<string[]> } | i64;
function main(): void {
  const x: U | undefined = { c: new Cell(["a"]) };
  let rs: Ref<U>[] = [];
  for (let i = 0; i < 2; i++) if (x !== undefined) rs.push(x);
  for (const r of rs) if (typeof r !== "number") r.c.set(["b"]);
}
// case: narrowed_union_holding_lock_kept_past_loop
// error: 'rs' would keep a reference to the copy this converts to the type borrowed
type U = { c: Lock<string[]> } | i64;
function main(): void {
  const x: U | undefined = { c: new Lock(["a"]) };
  let rs: Ref<U>[] = [];
  for (let i = 0; i < 2; i++) if (x !== undefined) rs.push(x);
  for (const r of rs) if (typeof r !== "number") r.c.update((v) => { v = ["b"]; });
}
// case: narrowed_union_field_holding_cell_kept_past_loop
// error: 'rs' would keep a reference to the copy this reads out of an Option or a union
type U = { c: Cell<string[]> } | i64;
function main(): void {
  const h: { x: U | undefined } = { x: { c: new Cell(["a"]) } };
  let rs: Ref<U>[] = [];
  for (let i = 0; i < 2; i++) if (h.x !== undefined) rs.push(h.x);
  for (const r of rs) if (typeof r !== "number") r.c.set(["b"]);
}
// case: union_type_argument_holding_cell_kept_past_loop
// error: 'rs' would keep a reference to the copy this converts to the type borrowed
type U = { c: Cell<string[]> } | i64;
function go<T>(x: T | undefined, change: (r: Ref<T>) => void): void {
  let rs: Ref<T>[] = [];
  for (let i = 0; i < 2; i++) if (x !== undefined) rs.push(x);
  for (const r of rs) change(r);
}
function main(): void {
  go<U>({ c: new Cell(["a"]) }, (r) => { if (typeof r !== "number") r.c.set(["b"]); });
}
