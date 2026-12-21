// case: arm_awaits_inside_statements
// expect: 5 25 43 4
// expect: 5
// expect: 6
// An await inside a statement of an arm runs as a statement of its own before it, as it does
// under an `if`.
class N { v: i64; constructor(v: i64) { this.v = v; } }
type V = { r: Ref<N>; k: i64 };
function view(r: Ref<N>, k: i64): V { return { r, k }; }
async function show(r: Ref<N>): Promise<i64> { await sleep(1); return r.v; }
async function slow(v: i64): Promise<i64> { await sleep(1); return v; }
async function f(k: i64): Promise<i64> {
  let s = 1;
  match (k) {
    case 1 => { s += await slow(4); },
    case 2 => { s = (await slow(24)) + s; },
    case 3 => { const [a, b] = await Promise.all([slow(4), slow(2)]); s += a * 10 + b; },
    case n if n > 3 => { if ((await slow(n)) > 3) { s += (await slow(1)) + (await slow(2)); } },
    case _ => {},
  };
  return s;
}
async function main() {
  console.log(await f(1), await f(2), await f(3), await f(4));
  const x = new N(5);
  match (view(x, 1)) { case w => { console.log(await show(w.r)); } };
  const got = match (x.v) { case 5 => { return 1 + (await slow(5)); }, case _ => { return 0; }, };
  console.log(got);
}
// case: arm_awaits_keep_order_and_drops
// expect: a
// expect: bb
// expect: 1 2
// expect: 6
// expect: disposed r3
// The awaits of one statement run in the order written, and what an arm's names borrow or own
// is dropped once.
class R {
  v: i64;
  constructor(v: i64) { this.v = v; }
  [Symbol.dispose](): void { console.log(`disposed r${this.v}`); }
}
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
async function rv(r: Ref<R>): Promise<i64> { await sleep(1); return r.v; }
async function note(t: string): Promise<i64> { console.log(t); await sleep(1); return t.length as i64; }
async function main() {
  match (mk(3)) {
    case { d, k } if k > 0 => {
      let s = 0;
      console.log(await note("a"), await note("bb"));
      s += await rv(d);
      s += await rv(d);
      console.log(s);
    },
    case _ => {},
  };
}
// case: arm_yields_inside_statements
// expect: 1
// expect: 15
// expect: 115
// expect: 3
// expect: 6
// expect: 9
// A yield inside a statement of an arm is one of its own too, and so is an async generator's
// await, a reference to a local lent to it.
class N { v: i64; constructor(v: i64) { this.v = v; } }
type V = { r: Ref<N>; k: i64 };
function view(r: Ref<N>, k: i64): V { return { r, k }; }
async function rv(r: Ref<N>): Promise<i64> { await sleep(1); return r.v; }
function* sent(k: i64): Generator<i64, void, i64> {
  let s = 1;
  match (k) { case _ => { const g = (yield s) + 10; s = g + (yield g); }, };
  yield s;
}
async function* go(): AsyncGenerator<i64> {
  const x = { d: new N(3) };
  let s = 0;
  match (view(x.d, 1)) {
    case w => { yield await rv(x.d); s += await rv(w.r); s += await rv(x.d); yield s; },
  };
  yield s + 3;
}
async function main() {
  let g = sent(1);
  const a = g.next();
  const b = g.next(5);
  const c = g.next(100);
  if (a.done === false) console.log(a.value);
  if (b.done === false) console.log(b.value);
  if (c.done === false) console.log(c.value);
  for await (const x of go()) console.log(x);
}
// case: arm_declares_several_names
// expect: 12 12 56
// expect: 2,1 b,a
// expect: 23
// expect: disposed r2
// expect: disposed r1
// expect: 6
// A declaration of several names, a destructuring and a function hoisted to the top of an arm
// give what they give in any other block.
class R {
  v: i64;
  constructor(v: i64) { this.v = v; }
  [Symbol.dispose](): void { console.log(`disposed r${this.v}`); }
}
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
function f(k: i64): i64 {
  let s = 0;
  match (k) {
    case 1 => { const [a, b] = [1, 2]; s += a * 10 + b; },
    case 2 => { let p = 3, q = p + 1; s = p * q; },
    case _ => { let a = 1; let b = 2; ({ a, b } = { a: 5, b: 6 }); s = a * 10 + b; },
  };
  return s;
}
function pair<T>(x: T, y: T): T[] {
  let out: T[] = [];
  match (1 as i64) { case _ => { const [a, b] = [x, y]; out.push(b); out.push(a); }, };
  return out;
}
function own(k: i64): void {
  match (mk(k)) {
    case { d, k: j } => { const { d: e, k: q } = mk(j + 1); console.log(e.v * 10 + d.v + q); },
  };
}
function main() {
  console.log(f(1), f(2), f(3));
  console.log(pair(1, 2).join(","), pair("a", "b").join(","));
  own(1);
  match (f(1)) { case _ => { console.log(h(2)); function h(x: i64): i64 { return x * 3; } }, };
}
