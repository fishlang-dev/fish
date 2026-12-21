// case: returned_reference_receiver_changed
// What a method gives when called on an element read through a reference another call gave
// points into that call's receiver, so the receiver can't change while it is used.
type F = { s: string };
class In { fs: F[] = [{ s: `a${1}` }]; first(): Ref<F> { return this.fs[0]!; } }
class Out {
  ins: In[] = [new In()];
  all(): Ref<In[]> { return this.ins; }
  clear(this: Mut<this>): void { this.ins = []; }
}
function main(): void {
  let o = new Out();
  const f = o.all()[0]!.first();
  o.clear();
  console.log(f.s);
}
// error: 13:3: error[E0203]: cannot mutably lend 'o' while 'f' borrows 'o'
// case: returned_reference_receiver_temporary
type F = { s: string };
class In { fs: F[] = [{ s: `a${1}` }]; first(): Ref<F> { return this.fs[0]!; } }
class Out { ins: In[] = [new In()]; all(): Ref<In[]> { return this.ins; } }
function main(): void {
  const f = new Out().all()[0]!.first();
  console.log(f.s);
}
// error: 5:13: error[E0204]: 'f' would keep borrowing this temporary
// case: returned_reference_field_receiver_temporary
type F = { s: string };
class In { fs: F[] = [{ s: `a${1}` }]; first(): Ref<F> { return this.fs[0]!; } }
class Out { inner: In = new In(); self(): Ref<Out> { return this; } }
function main(): void {
  const f = new Out().self().inner.first();
  console.log(f.s);
}
// error: 'f' would keep borrowing this temporary
// case: returned_reference_field_receiver_replaced
type F = { s: string };
class In { fs: F[] = [{ s: `a${1}` }]; first(): Ref<F> { return this.fs[0]!; } }
class Out {
  inner: In = new In();
  self(): Ref<Out> { return this; }
  reset(this: Mut<this>): void { this.inner = new In(); }
}
function main(): void {
  let o = new Out();
  const f = o.self().inner.first();
  o.reset();
  console.log(f.s);
}
// error: cannot mutably lend 'o' while 'f' borrows 'o'
// case: returned_reference_receiver_looped
type F = { s: string };
class In { fs: F[] = [{ s: `a${1}` }, { s: `b${2}` }]; items(): Ref<F[]> { return this.fs; } }
class Out {
  ins: In[] = [new In()];
  all(): Ref<In[]> { return this.ins; }
  clear(this: Mut<this>): void { this.ins = []; }
}
function main(): void {
  let o = new Out();
  let t = "";
  for (const x of o.all()[0]!.items()) {
    o.clear();
    t += x.s;
  }
  console.log(t);
}
// error: cannot mutably lend 'o' while 'x' and a 'for...of' loop borrow 'o'
// case: returned_reference_receiver_temporary_looped
type F = { s: string };
class In { fs: F[] = [{ s: `a${1}` }, { s: `b${2}` }]; items(): Ref<F[]> { return this.fs; } }
class Out { ins: In[] = [new In()]; all(): Ref<In[]> { return this.ins; } }
function main(): void {
  let t = "";
  for (const x of new Out().all()[0]!.items()) t += x.s;
  console.log(t);
}
// error: 'for...of' would keep borrowing this temporary
// case: returned_reference_receiver_changed_across_await
type F = { s: string };
class In { fs: F[] = [{ s: `a${1}` }]; first(): Ref<F> { return this.fs[0]!; } }
class Out {
  ins: In[] = [new In()];
  all(): Ref<In[]> { return this.ins; }
  clear(this: Mut<this>): void { this.ins = []; }
}
async function main(): Promise<void> {
  let o = new Out();
  const f = o.all()[0]!.first();
  await sleep(1);
  o.clear();
  console.log(f.s);
}
// error: cannot mutably lend 'o' while 'f' borrows 'o'
// case: returned_reference_receiver_changed_between_yields
type F = { s: string };
class In { fs: F[] = [{ s: `a${1}` }]; first(): Ref<F> { return this.fs[0]!; } }
class Out {
  ins: In[] = [new In()];
  all(): Ref<In[]> { return this.ins; }
  clear(this: Mut<this>): void { this.ins = []; }
}
function* go(): Generator<string> {
  let o = new Out();
  const f = o.all()[0]!.first();
  yield f.s;
  o.clear();
  yield f.s;
}
function main(): void {
  for (const v of go()) console.log(v);
}
// error: a reference into 'o' is still in use at this 'yield'
// case: returned_reference_receiver_field_of_this_changed
type F = { s: string };
class In { fs: F[] = [{ s: `a${1}` }]; first(): Ref<F> { return this.fs[0]!; } }
class Out {
  ins: In[] = [new In()];
  all(): Ref<In[]> { return this.ins; }
  clear(this: Mut<this>): void { this.ins = []; }
}
class Job {
  out: Out = new Out();
  run(this: Mut<this>): string {
    const f = this.out.all()[0]!.first();
    this.out.clear();
    return f.s;
  }
}
function main(): void {
  let j = new Job();
  console.log(j.run());
}
// error: cannot mutably lend 'this.out' while 'f' borrows 'this.out'
// case: returned_reference_receiver_temporary_pushed
type F = { s: string };
class In { fs: F[] = [{ s: `a${1}` }]; first(): Ref<F> { return this.fs[0]!; } }
class Out { ins: In[] = [new In()]; all(): Ref<In[]> { return this.ins; } }
function main(): void {
  let out: Ref<F>[] = [];
  out.push(new Out().all()[0]!.first());
  console.log(out[0]!.s);
}
// error: 'out' would keep borrowing this temporary
// case: awaited_argument_from_temporary
// A future borrows what its arguments do, so a reference a method gave of a temporary is gone
// before the future is done.
type F = { s: string };
class B { fs: F[] = [{ s: `a${1}` }]; first(): Ref<F> { return this.fs[0]!; } }
async function work(f: Ref<F>): Promise<string> { await sleep(1); return f.s; }
async function main(): Promise<void> {
  console.log(await work(new B().first()));
}
// error: 7:26: error[E0204]: the awaited Promise would keep borrowing this temporary
// case: awaited_receiver_from_temporary
type F = { s: string };
class B {
  fs: F[] = [{ s: `a${1}` }];
  self(): Ref<B> { return this; }
  async later(): Promise<string> { await sleep(1); return this.fs[0]!.s; }
}
async function main(): Promise<void> {
  console.log(await new B().self().later());
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_argument_from_temporary_combined
type F = { s: string };
class B { fs: F[] = [{ s: `a${1}` }]; first(): Ref<F> { return this.fs[0]!; } }
async function work(f: Ref<F>): Promise<string> { await sleep(1); return f.s; }
async function main(): Promise<void> {
  const rs = await Promise.all([work(new B().first()), work(new B().first())]);
  console.log(rs[0]!, rs[1]!);
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_view_of_temporary
type F = { s: string };
type V = { f: Ref<F> };
class B { fs: F[] = [{ s: `a${1}` }]; }
function over(b: Ref<B>): V { return { f: b.fs[0]! }; }
async function workV(v: V): Promise<string> { await sleep(1); return v.f.s; }
async function main(): Promise<void> {
  console.log(await workV(over(new B())));
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_list_holding_temporary
type F = { s: string };
class B { fs: F[] = [{ s: `a${1}` }]; first(): Ref<F> { return this.fs[0]!; } }
async function workMany(fs: Ref<F>[]): Promise<string> { await sleep(1); return fs[0]!.s; }
async function main(): Promise<void> {
  console.log(await workMany([new B().first()]));
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_choice_of_temporary
type F = { s: string };
class B { fs: F[] = [{ s: `a${1}` }]; first(): Ref<F> { return this.fs[0]!; } }
async function work(f: Ref<F>): Promise<string> { await sleep(1); return f.s; }
async function main(): Promise<void> {
  const b = new B();
  const c = b.fs.length > 5;
  console.log(await work(c ? b.first() : new B().first()));
}
// error: the awaited Promise would keep borrowing this temporary
