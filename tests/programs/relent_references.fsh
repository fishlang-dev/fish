// case: relent_reversed_temporary
// error: would keep borrowing this temporary, which is gone once its statement ends
// A call's argument is followed as the checker lowered it, so a reversed literal holds what it was
// made from.
type F = { s: string };
class B {
  fs: F[] = [{ s: `a${1}`.repeat(20) }, { s: `b${2}`.repeat(20) }];
  first(): Ref<F> {
    return this.fs[0]!;
  }
  refs(): Ref<F>[] {
    return [this.fs[0]!, this.fs[1]!];
  }
}
async function many(fs: Ref<F>[]): Promise<string> {
  await sleep(1);
  return fs.map((f) => f.s.slice(0, 2)).join(",");
}
async function main(): Promise<void> {
  const p = many([new B().first()].reverse());
  console.log(await p);
}
// case: relent_sorted_temporary
// error: would keep borrowing this temporary, which is gone once its statement ends
type F = { s: string };
class B {
  fs: F[] = [{ s: `a${1}`.repeat(20) }, { s: `b${2}`.repeat(20) }];
  first(): Ref<F> {
    return this.fs[0]!;
  }
  refs(): Ref<F>[] {
    return [this.fs[0]!, this.fs[1]!];
  }
}
async function many(fs: Ref<F>[]): Promise<string> {
  await sleep(1);
  return fs.map((f) => f.s.slice(0, 2)).join(",");
}
async function main(): Promise<void> {
  const p = many([new B().first()].sort((x, y) => 0));
  console.log(await p);
}
// case: relent_array_from_temporary
// error: would keep borrowing this temporary, which is gone once its statement ends
type F = { s: string };
class B {
  fs: F[] = [{ s: `a${1}`.repeat(20) }, { s: `b${2}`.repeat(20) }];
  first(): Ref<F> {
    return this.fs[0]!;
  }
  refs(): Ref<F>[] {
    return [this.fs[0]!, this.fs[1]!];
  }
}
async function many(fs: Ref<F>[]): Promise<string> {
  await sleep(1);
  return fs.map((f) => f.s.slice(0, 2)).join(",");
}
async function main(): Promise<void> {
  const p = many(Array.from(new B().refs()));
  console.log(await p);
}
// case: relent_array_of_temporary
// error: would keep borrowing this temporary, which is gone once its statement ends
type F = { s: string };
class B {
  fs: F[] = [{ s: `a${1}`.repeat(20) }, { s: `b${2}`.repeat(20) }];
  first(): Ref<F> {
    return this.fs[0]!;
  }
  refs(): Ref<F>[] {
    return [this.fs[0]!, this.fs[1]!];
  }
}
async function many(fs: Ref<F>[]): Promise<string> {
  await sleep(1);
  return fs.map((f) => f.s.slice(0, 2)).join(",");
}
async function main(): Promise<void> {
  const p = many(Array.of(new B().first()));
  console.log(await p);
}
// case: relent_awaited_in_place
// error: the awaited Promise would keep borrowing this temporary
type F = { s: string };
class B {
  fs: F[] = [{ s: `a${1}`.repeat(20) }, { s: `b${2}`.repeat(20) }];
  first(): Ref<F> {
    return this.fs[0]!;
  }
  refs(): Ref<F>[] {
    return [this.fs[0]!, this.fs[1]!];
  }
}
async function many(fs: Ref<F>[]): Promise<string> {
  await sleep(1);
  return fs.map((f) => f.s.slice(0, 2)).join(",");
}
async function main(): Promise<void> {
  console.log(await many(Array.from(new B().refs()).reverse()));
}
// case: relent_chained_helpers
// error: cannot change 'xs' while a 'for...of' loop borrows 'xs' and is used later
function main(): void {
  let xs = ["x".repeat(50), "y".repeat(50), "z".repeat(50)];
  for (const x of xs
    .values()
    .map((x) => x + "a")
    .filter((x) => x !== "")) {
    console.log(x.length);
    xs = ["q"];
  }
}
// case: relent_chained_takes
// error: cannot change 'xs' while a 'for...of' loop borrows 'xs' and is used later
function main(): void {
  let xs = ["x".repeat(50), "y".repeat(50), "z".repeat(50)];
  for (const x of xs.values().take(3).take(3)) {
    console.log(x.length);
    xs.push("q".repeat(50));
  }
}
// case: relent_chained_own_generator
// error: cannot change 'xs' while 'g' borrows 'xs' and is used later
function* each(xs: Ref<string[]>): Generator<string> {
  for (const x of xs) yield x.clone();
}
function main(): void {
  let xs = ["x".repeat(50), "y".repeat(50)];
  let g = each(xs)
    .map((x) => x + "a")
    .take(2);
  xs = ["q"];
  for (const x of g) console.log(x.length);
}
// case: relent_chained_temporary
// error: would keep borrowing this temporary
function mk(): string[] {
  return ["x".repeat(50), "y".repeat(50), "z".repeat(50)];
}
function main(): void {
  for (const x of mk().values().drop(1).take(2)) console.log(x.length);
}
// case: relent_capture_in_literal
// error: cannot use 'xs[0]' while 'c' borrows 'xs' mutably and is used later
type H = { xs: Mut<string[]> };
function clear(h: H): void {
  let x = h.xs;
  while (x.length > 0) x.pop();
}
function f(xs: Mut<string[]>): void {
  const c = () => {
    clear({ xs: xs });
  };
  const first: Ref<string> = xs[0]!;
  c();
  console.log(first);
}
function main(): void {
  let xs = ["a".repeat(50)];
  f(xs);
}
// case: relent_capture_in_shorthand
// error: cannot use 'xs[0]' while 'c' borrows 'xs' mutably and is used later
type H = { xs: Mut<string[]> };
function clear(h: H): void {
  let x = h.xs;
  while (x.length > 0) x.pop();
}
function f(xs: Mut<string[]>): void {
  const c = () => {
    clear({ xs });
  };
  const first: Ref<string> = xs[0]!;
  c();
  console.log(first);
}
function main(): void {
  let xs = ["a".repeat(50)];
  f(xs);
}
// case: relent_capture_in_let
// error: cannot use 'xs[0]' while 'c' borrows 'xs' mutably and is used later
type H = { xs: Mut<string[]> };
function clear(h: H): void {
  let x = h.xs;
  while (x.length > 0) x.pop();
}
function f(xs: Mut<string[]>): void {
  const c = () => {
    let y = xs;
    y.pop();
  };
  const first: Ref<string> = xs[0]!;
  c();
  console.log(first);
}
function main(): void {
  let xs = ["a".repeat(50)];
  f(xs);
}
// case: relent_capture_in_inner_closure
// error: cannot use 'xs[0]' while 'c' borrows 'xs' mutably and is used later
type H = { xs: Mut<string[]> };
function clear(h: H): void {
  let x = h.xs;
  while (x.length > 0) x.pop();
}
function f(xs: Mut<string[]>): void {
  const c = () => {
    const d = () => {
      let y = xs;
      y.pop();
    };
    d();
  };
  const first: Ref<string> = xs[0]!;
  c();
  console.log(first);
}
function main(): void {
  let xs = ["a".repeat(50)];
  f(xs);
}
// case: relent_capture_in_async_closure
// error: cannot use 'xs[0]' while 'c' borrows 'xs' mutably and is used later
type H = { xs: Mut<string[]> };
function clear(h: H): void {
  let x = h.xs;
  while (x.length > 0) x.pop();
}
async function f(xs: Mut<string[]>): Promise<void> {
  const c = async () => {
    await sleep(1);
    clear({ xs });
  };
  const first: Ref<string> = xs[0]!;
  await c();
  console.log(first);
}
async function main(): Promise<void> {
  let xs = ["a".repeat(50)];
  await f(xs);
}
// case: relent_capture_in_nested_function
// error: cannot mutably lend 'xs' while 'first' borrows 'xs[...]' and is used later
function f(xs: Mut<string[]>): void {
  function g(n: i64): void {
    const first: Ref<string> = xs[0]!;
    if (n > 0) g(n - 1);
    console.log(first);
    let y = xs;
    y.shift();
  }
  g(1);
}
function main(): void {
  let xs = ["a".repeat(50), "b".repeat(50)];
  f(xs);
}
// case: relent_capture_forgets_narrowing
// error: property 'length' does not exist on type 'null | string'
type N = { s: string | null };
function f(m: Mut<N>): void {
  if (m.s !== null) {
    const c = () => {
      let y = m;
      y.s = null;
    };
    c();
    console.log(m.s.length);
  }
}
function main(): void {
  let n: N = { s: "a".repeat(50) };
  f(n);
}
// case: relent_reference_added_by_concat
// expect: 3 aaaaaaaaaa
// What a concatenation is given lends what it points at, not the array made to hold it.
type F = { s: string };
class B {
  fs: F[] = [{ s: "a".repeat(10) }, { s: "b".repeat(10) }];
  first(): Ref<F> {
    return this.fs[0]!;
  }
  refs(): Ref<F>[] {
    return [this.fs[0]!, this.fs[1]!];
  }
}
function main(): void {
  const b = new B();
  const p = b.refs().concat(b.first());
  console.log(p.length, p[2]!.s);
}
// case: relent_shared_fields_of_a_mutable_reference
// expect: 2 2 2 2
// expect: aa
// A mutable reference in a field declared shared is only read through it, in a closure or out.
type R = { r: Ref<string[]> };
type S = { xs: Ref<string[]> };
type Q = { q: R; k: i64 };
function size(o: R): usize {
  return o.r.length;
}
function f(xs: Mut<string[]>): void {
  const literal = () => size({ r: xs });
  const shorthand = () => {
    const o: S = { xs };
    return o.xs.length;
  };
  const nested = () => {
    const o: Q = { q: { r: xs }, k: 1 };
    return o.q.r.length;
  };
  const first: Ref<string> = xs[0]!;
  console.log(literal(), shorthand(), nested(), size({ r: xs }));
  console.log(first);
}
function main(): void {
  let xs = ["aa", "b"];
  f(xs);
}
