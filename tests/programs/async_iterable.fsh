// case: async_iterable_for_await
class Feed {
  items: string[] = [];
  add(this: Mut<this>, s: string) { this.items.push(s); }
  async *[Symbol.asyncIterator](): AsyncGenerator<string> {
    for (const s of this.items) {
      await sleep(1);
      yield s;
    }
  }
}
async function show(f: Ref<Feed>) {
  for await (const s of f) console.log("ref", s);
}
async function main() {
  let f = new Feed();
  f.add("a");
  f.add("b");
  for await (const s of f) console.log(s);
  await show(f);
  f.add("c");
  let n = 0;
  for await (const s of f) n += s.length;
  console.log(n);
}
// expect: a
// expect: b
// expect: ref a
// expect: ref b
// expect: 3
// case: async_iterable_method_call
class Ticks {
  n: i64 = 2;
  async *[Symbol.asyncIterator](): AsyncIterableIterator<i64> { for (let i = 0; i < this.n; i++) yield i * 10; }
}
async function main() {
  const t = new Ticks();
  let it = t[Symbol.asyncIterator]();
  const a = await it.next();
  if (a.done === false) console.log(a.value);
}
// expect: 0
// case: async_iterable_plain_method
class Pair {
  a: string = "x";
  b: string = "y";
  async *both(): AsyncGenerator<string> { yield this.a; yield this.b; }
  [Symbol.asyncIterator](): AsyncIterator<string> { return this.both(); }
}
async function main() {
  const p = new Pair();
  for await (const s of p) console.log(s);
}
// expect: x
// expect: y
// case: async_iterable_inherited
class Base {
  n: i64 = 2;
  async *[Symbol.asyncIterator](): AsyncGenerator<i64> { for (let i = 0; i < this.n; i++) yield i; }
}
class Derived extends Base {
  label: string = "d";
}
async function main() {
  const d = new Derived();
  for await (const i of d) console.log(d.label, i);
}
// expect: d 0
// expect: d 1
// case: async_iterable_changed_while_looping
class Feed {
  items: i64[] = [1];
  add(this: Mut<this>, n: i64) { this.items.push(n); }
  async *[Symbol.asyncIterator](): AsyncGenerator<i64> { for (const x of this.items) yield x; }
}
async function main() {
  let f = new Feed();
  for await (const x of f) f.add(x);
}
// error: E0203
// case: async_iterable_sync_method
class Bag {
  *[Symbol.asyncIterator](): Generator<i64> { yield 1; }
}
async function main() {
  const b = new Bag();
  for await (const x of b) console.log(x);
}
// error: 'for await' loops over an async generator
// case: async_iterable_missing_method
class Plain { n: i64 = 1; }
async function main() {
  const p = new Plain();
  for await (const x of p) console.log(x);
}
// error: 'for await' loops over an async generator, a class with a '[Symbol.asyncIterator]' method, a Channel or a ReadableStream, not 'Plain'
// case: async_iterable_quoted_name
class Bag {
  async *"[Symbol.asyncIterator]"(): AsyncGenerator<i64> { yield 1; }
}
async function main() {}
// error: E0120
// case: async_iterable_gives_itself
class R {
  [Symbol.asyncIterator](): R { return new R(); }
}
async function main() {
  for await (const x of new R()) console.log(x);
}
// error: error[E0119]: '[Symbol.asyncIterator]' of 'R' has to give an async generator, not 'R'
// case: async_iterable_two_give_each_other
class A {
  [Symbol.asyncIterator](): B { return new B(); }
}
class B {
  [Symbol.asyncIterator](): A { return new A(); }
}
async function main() {
  for await (const x of new A()) console.log(x);
}
// error: error[E0119]: '[Symbol.asyncIterator]' of 'A' has to give an async generator, not 'B'
// case: async_iterable_interface
interface Ticks {
  [Symbol.asyncIterator](): AsyncGenerator<i64>;
}
class Two implements Ticks {
  async *[Symbol.asyncIterator](): AsyncGenerator<i64> { yield 1; yield 2; }
}
async function show(t: Ref<Ticks>) {
  for await (const n of t) console.log(n);
}
async function main() {
  const t = new Two();
  await show(t);
}
// expect: 1
// expect: 2
