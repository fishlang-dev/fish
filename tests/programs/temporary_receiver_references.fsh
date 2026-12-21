// case: temporary_receiver_reference_looped
// A reference a method gives may point into its receiver, so a receiver made for the statement
// can't be looped over through it, whatever references the receiver holds itself.
type N = { v: i64 };
type F = { d: N; k: i64 };
class P { x: i64 = 3; }
class Box {
  fs: F[] = [{ d: { v: 7 }, k: 1 }, { d: { v: 8 }, k: 1 }];
  rs: Ref<P>[] = [];
  all(): Ref<F[]> { return this.fs; }
}
function mkBox(): Box { return new Box(); }
function main(): void {
  let t = "";
  for (const u of mkBox().all()) t += `${u.d.v},`;
  console.log(t);
}
// error: 14:19: error[E0204]: 'for...of' would keep borrowing this temporary
// case: temporary_receiver_reference_looped_async
type N = { v: i64 };
type F = { d: N; k: i64 };
class P { x: i64 = 3; }
class Box {
  fs: F[] = [{ d: { v: 7 }, k: 1 }, { d: { v: 8 }, k: 1 }];
  rs: Ref<P>[] = [];
  all(): Ref<F[]> { return this.fs; }
}
function mkBox(): Box { return new Box(); }
async function main(): Promise<void> {
  let t = "";
  for (const u of mkBox().all()) {
    const d: Ref<N> = u.d;
    await sleep(1);
    t += `${d.v},`;
  }
  console.log(t);
}
// error: 'for...of' would keep borrowing this temporary
// case: temporary_receiver_reference_looped_generator
type N = { v: i64 };
type F = { d: N; k: i64 };
class P { x: i64 = 3; }
class Box {
  fs: F[] = [{ d: { v: 7 }, k: 1 }, { d: { v: 8 }, k: 1 }];
  rs: Ref<P>[] = [];
  all(): Ref<F[]> { return this.fs; }
}
function mkBox(): Box { return new Box(); }
function* go(): Generator<i64> {
  for (const u of mkBox().all()) {
    yield u.k;
    yield u.d.v;
  }
}
function main(): void {
  for (const v of go()) console.log(v);
}
// error: 'for...of' would keep borrowing this temporary
// case: temporary_receiver_reference_looped_async_generator
type N = { v: i64 };
type F = { d: N; k: i64 };
class P { x: i64 = 3; }
class Box {
  fs: F[] = [{ d: { v: 7 }, k: 1 }, { d: { v: 8 }, k: 1 }];
  rs: Ref<P>[] = [];
  get items(): Ref<F[]> { return this.fs; }
}
function mkBox(): Box { return new Box(); }
async function* go(): AsyncGenerator<i64> {
  for (const u of mkBox().items) {
    await sleep(1);
    yield u.d.v;
  }
}
async function main(): Promise<void> {
  for await (const v of go()) console.log(v);
}
// error: 'for...of' would keep borrowing this temporary
// case: temporary_receiver_reference_kept
type N = { v: i64 };
type F = { d: N; k: i64 };
class P { x: i64 = 3; }
class Box {
  fs: F[] = [{ d: { v: 7 }, k: 1 }, { d: { v: 8 }, k: 1 }];
  rs: Ref<P>[] = [];
  first(): Ref<F> { return this.fs[0]!; }
}
function main(): void {
  const f = new Box().first();
  console.log(f.d.v);
}
// error: 10:13: error[E0204]: 'f' would keep borrowing this temporary
// case: temporary_receiver_reference_kept_async
type N = { v: i64 };
type F = { d: N; k: i64 };
class P { x: i64 = 3; }
class Box {
  fs: F[] = [{ d: { v: 7 }, k: 1 }, { d: { v: 8 }, k: 1 }];
  rs: Ref<P>[] = [];
  get head(): Ref<F> { return this.fs[0]!; }
}
function mkBox(): Box { return new Box(); }
async function main(): Promise<void> {
  const f = mkBox().head;
  await sleep(1);
  console.log(f.d.v);
}
// error: 'f' would keep borrowing this temporary
// case: temporary_receiver_references_in_a_value_kept
// A value holding references may point into the receiver as a reference does.
type N = { v: i64 };
type F = { d: N; k: i64 };
class P { x: i64 = 3; }
class Box {
  fs: F[] = [{ d: { v: 7 }, k: 1 }, { d: { v: 8 }, k: 1 }];
  rs: Ref<P>[] = [];
  view(): { r: Ref<F> } { return { r: this.fs[0]! }; }
}
function mkBox(): Box { return new Box(); }
function main(): void {
  const w = mkBox().view();
  console.log(w.r.d.v);
}
// error: 'w' would keep borrowing this temporary
// case: temporary_receiver_reference_pushed
type N = { v: i64 };
type F = { d: N; k: i64 };
class P { x: i64 = 3; }
class Box {
  fs: F[] = [{ d: { v: 7 }, k: 1 }, { d: { v: 8 }, k: 1 }];
  rs: Ref<P>[] = [];
  first(): Ref<F> { return this.fs[0]!; }
}
function mkBox(): Box { return new Box(); }
function main(): void {
  let out: Ref<F>[] = [];
  out.push(mkBox().first());
  console.log(out[0]!.d.v);
}
// error: 'out' would keep borrowing this temporary
// case: temporary_receiver_reference_returned
type N = { v: i64 };
type F = { d: N; k: i64 };
class P { x: i64 = 3; }
class Box {
  fs: F[] = [{ d: { v: 7 }, k: 1 }, { d: { v: 8 }, k: 1 }];
  rs: Ref<P>[] = [];
  first(): Ref<F> { return this.fs[0]!; }
}
function mkBox(): Box { return new Box(); }
function leak(b: Ref<Box>): Ref<F> { return mkBox().first(); }
function main(): void {
  const b = mkBox();
  console.log(leak(b).d.v);
}
// error: can't return a reference to a temporary or a copy
// case: temporary_receiver_generator_looped
// A generator a method makes borrows its receiver.
type N = { v: i64 };
type F = { d: N; k: i64 };
class P { x: i64 = 3; }
class Box {
  fs: F[] = [{ d: { v: 7 }, k: 1 }, { d: { v: 8 }, k: 1 }];
  rs: Ref<P>[] = [];
  *each(): Generator<i64> { for (const f of this.fs) yield f.d.v; }
}
function mkBox(): Box { return new Box(); }
function main(): void {
  for (const v of mkBox().each()) console.log(v);
}
// error: 'for...of' would keep borrowing this temporary
// case: temporary_receiver_promise_awaited
type N = { v: i64 };
type F = { d: N; k: i64 };
class P { x: i64 = 3; }
class Box {
  fs: F[] = [{ d: { v: 7 }, k: 1 }, { d: { v: 8 }, k: 1 }];
  rs: Ref<P>[] = [];
  async later(): Promise<i64> { await sleep(1); return this.fs[1]!.d.v; }
}
function mkBox(): Box { return new Box(); }
async function main(): Promise<void> {
  console.log(await mkBox().later());
}
// error: the awaited Promise would keep borrowing this temporary
// case: temporary_receiver_reference_of_a_generic_class
type N = { v: i64 };
class P { x: i64 = 3; }
class List<T> {
  xs: T[];
  rs: Ref<P>[] = [];
  constructor(xs: T[]) { this.xs = xs; }
  first(): Ref<T> { return this.xs[0]!; }
}
function main(): void {
  const f = new List<N>([{ v: 7 }]).first();
  console.log(f.v);
}
// error: 'f' would keep borrowing this temporary
// case: temporary_receiver_reference_through_an_optional_call
type N = { v: i64 };
type F = { d: N; k: i64 };
class P { x: i64 = 3; }
class Box {
  fs: F[] = [{ d: { v: 7 }, k: 1 }, { d: { v: 8 }, k: 1 }];
  rs: Ref<P>[] = [];
  first(): Ref<F> { return this.fs[0]!; }
}
function maybe(c: boolean): Box | undefined { return c ? new Box() : undefined; }
function main(): void {
  const f = maybe(true)?.first();
  if (f !== undefined) console.log(f.d.v);
}
// error: 'f' would keep borrowing this temporary
// case: temporary_receiver_reference_to_its_own_references
// The array a temporary keeps its references in is as much a part of it as any other field.
type N = { v: i64 };
class W {
  rs: Ref<N>[];
  constructor(rs: Ref<N>[]) { this.rs = rs; }
  held(): Ref<Ref<N>[]> { return this.rs; }
}
function main(): void {
  const a: N = { v: 5 };
  for (const r of new W([a]).held()) console.log(r.v);
}
// error: 'for...of' would keep borrowing this temporary
