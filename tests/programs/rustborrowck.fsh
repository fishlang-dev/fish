// Rust's own borrow-checker tests, translated into Fish: each case states what rustc does with the
// original, `// rust: <path>[#<function>] accepts|rejects`, and the case expects the same from Fish
// unless it names an entry of the ledger in docs/spec/memory.md with `// divergence: <id>`.
// tests/unit/rustborrowck.fsh holds the two to each other and keeps the ledger small.
//
// Translated from https://github.com/rust-lang/rust at commit
// e25a27c333ec51e8c440bb867f8f2995dcca69c3, under tests/ui/borrowck and tests/ui/nll. Rust is
// Copyright the Rust Project Developers, dual-licensed under the Apache License 2.0 and the MIT
// license.
//
// A translation keeps the original's shape and changes only what has no Fish spelling: `&x` is a
// `Ref<T>` binding and `&mut x` a `Mut<T>` one, `Box<T>` and `Vec<T>` are arrays, which move as
// they do, an immutable `let` is a `const`, `loop` is `while (true)`, and a function taking a
// non-Copy value by value is exported, since Fish infers a borrow for a file-private function's
// parameter that is only read.
// case: borrowck-while-cond
// rust: tests/ui/borrowck/borrowck-while-cond.rs rejects
// error: 'x' is used before being assigned
// spec: memory.initialized normative
function main() {
  let x: boolean;
  while (x) {}
}
// case: borrowck-if-no-else
// rust: tests/ui/borrowck/borrowck-if-no-else.rs rejects
// error: 'x' is used before being assigned
// spec: memory.initialized normative
function foo(x: i64) { console.log(x) }
function main() {
  let x: i64;
  if (1 > 2) { x = 10 }
  foo(x);
}
// case: borrowck-if-with-else
// rust: tests/ui/borrowck/borrowck-if-with-else.rs rejects
// error: 'x' is used before being assigned
// spec: memory.initialized normative
function foo(x: i64) { console.log(x) }
function main() {
  let x: i64;
  if (1 > 2) {
    console.log("whoops");
  } else {
    x = 10;
  }
  foo(x);
}
// case: borrowck-while
// rust: tests/ui/borrowck/borrowck-while.rs rejects
// error: 'x' is used before being assigned
// spec: memory.initialized normative
function f(): i64 {
  let x: i64;
  while (1 === 1) { x = 10 }
  return x;
}
function main() { f() }
// case: borrowck-while-break
// rust: tests/ui/borrowck/borrowck-while-break.rs rejects
// error: 'v' is used before being assigned
// spec: memory.initialized normative
function test(cond: boolean) {
  let v: i64;
  while (cond) {
    v = 3;
    break;
  }
  console.log(v);
}
function main() { test(true) }
// case: borrowck-break-uninit
// rust: tests/ui/borrowck/borrowck-break-uninit.rs rejects
// error: 'x' is used before being assigned
// spec: memory.initialized normative
function foo(): i64 {
  let x: i64;
  while (true) {
    break;
    x = 0;
  }
  console.log(x);
  return 17;
}
function main() { console.log(foo()) }
// case: borrowck-uninit
// rust: tests/ui/borrowck/borrowck-uninit.rs rejects
// error: 'x' is used before being assigned
// spec: memory.initialized normative
function foo(x: i64) { console.log(x) }
function main() {
  let x: i64;
  foo(x);
}
// case: borrowck-init-plus-equal
// rust: tests/ui/borrowck/borrowck-init-plus-equal.rs rejects
// error: 'v' is used before being assigned
// spec: memory.initialized normative
function main() {
  let v: i64;
  v = v + 1;
  console.log(v);
}
// case: borrowck-init-op-equal
// rust: tests/ui/borrowck/borrowck-init-op-equal.rs rejects
// error: 'v' is used before being assigned
// spec: memory.initialized normative
function main() {
  let v: i64;
  v += 1;
  console.log(v);
}
// case: borrowck-match-uninitialized
// rust: tests/ui/borrowck/borrowck-match-uninitialized.rs rejects
// error: 'x' is used before being assigned
// spec: memory.initialized normative
function main() {
  let x: i64;
  if (true) x = 42;
  else console.log(x);
}
// case: borrowck-reinit
// rust: tests/ui/borrowck/borrowck-reinit.rs rejects
// error: 'x.length' can't be used here because 'x' was moved
// spec: memory.ownership normative
export function drop(v: i64[]) {}
function main() {
  let x = [0];
  const u = x;
  x = [1];
  drop(x);
  console.log(u.length, x.length);
}
// case: borrowck-loan-blocks-move
// rust: tests/ui/borrowck/borrowck-loan-blocks-move.rs rejects
// error: cannot move 'v' while 'w' borrows 'v'
// spec: memory.borrow normative
export function take(v: i64[]) {}
function main() {
  let v = [3];
  const w: Ref<i64[]> = v;
  take(v);
  console.log(w.length);
}
// case: borrowck-unary-move
// rust: tests/ui/borrowck/borrowck-unary-move.rs rejects
// error: cannot move 'x' while 'y' borrows 'x'
// spec: memory.borrow normative
export function free(x: i64[]) {}
export function foo(x: i64[]): i64 {
  const y: Ref<i64[]> = x;
  free(x);
  return y[0]!;
}
function main() { console.log(foo([1])) }
// case: borrowck-move-subcomponent
// rust: tests/ui/borrowck/borrowck-move-subcomponent.rs rejects
// error: cannot move 'a.x' while 'pb' borrows 'a'
// spec: memory.borrow normative
type S = { x: i64[] }
function main() {
  const a: S = { x: [1] };
  const pb: Ref<S> = a;
  const { x: ax } = a;
  console.log(pb.x.length, ax.length);
}
// case: borrowck-move-from-subpath-of-borrowed-path
// rust: tests/ui/borrowck/borrowck-move-from-subpath-of-borrowed-path.rs rejects
// error: cannot move 'a.inner' while 'b' borrows 'a'
// spec: memory.borrow normative
type Outer = { inner: i64[] }
function main() {
  const a: Outer = { inner: [2] };
  const b: Ref<Outer> = a;
  const z = a.inner;
  console.log(b.inner.length, z.length);
}
// case: borrowck-move-moved-value-into-closure
// rust: tests/ui/borrowck/borrowck-move-moved-value-into-closure.rs rejects
// error: 't' was moved, so it can't be used here
// spec: memory.move-closures normative
function callF(f: () => i64): i64 { return f() }
function main() {
  let t = [3];
  callF(move () => t[0]! + 1);
  callF(move () => t[0]! + 1);
}
// case: closures-in-loops
// rust: tests/ui/nll/closures-in-loops.rs#repreated_move rejects
// error: 'x' was moved, so it can't be used here (in an earlier pass through this loop)
// spec: memory.move-closures normative
export function repeated(x: string[]) {
  for (let i = 0; i < 10; i++) {
    const f = move () => x.length;
    console.log(f());
  }
}
function main() { repeated(["a"]) }
// case: borrowck-move-by-capture-ok
// rust: tests/ui/borrowck/borrowck-move-by-capture-ok.rs accepts
// expect: 3
// spec: memory.captures normative
function main() {
  const bar = [3];
  const h = (): i64 => bar[0]!;
  console.log(h());
}
// case: borrowck-closures-two-imm
// rust: tests/ui/borrowck/borrowck-closures-two-imm.rs accepts
// expect: 1280 1024
// spec: memory.captures normative
function get(x: Ref<i64>): i64 { return x * 4 }
function a(): i64 {
  let x = 3;
  x += 1;
  const c1 = () => x * 4;
  const c2 = () => x * 5;
  return c1() * c2() * x;
}
function b(): i64 {
  let x = 3;
  x += 1;
  const c1 = () => get(x);
  const c2 = () => get(x);
  return c1() * c2() * x;
}
function main() { console.log(a(), b()) }
// case: borrowck-closures-mut-of-mut
// rust: tests/ui/borrowck/borrowck-closures-mut-of-mut.rs rejects
// error: cannot mutably lend 'x' while 'c1' borrows 'x' mutably
// spec: memory.captures normative
function set(x: Mut<i64[]>) { x[0] = 4 }
export function a(x: Mut<i64[]>) {
  const c1 = () => set(x);
  const c2 = () => set(x);
  c2();
  c1();
}
function main() {
  let v = [1];
  a(v);
  console.log(v[0]!);
}
// case: borrowck-closures-mut-of-imm
// rust: tests/ui/borrowck/borrowck-closures-mut-of-imm.rs rejects
// error: a shared reference can't lend itself as mutable
// spec: memory.borrow normative
function set(x: Mut<i64[]>) { x[0] = 4 }
export function a(x: Ref<i64[]>) {
  const c1 = () => set(x);
  c1();
}
function main() {
  let v = [1];
  a(v);
  console.log(v[0]!);
}
// case: borrowck-field-sensitivity-rpass
// rust: tests/ui/borrowck/borrowck-field-sensitivity-rpass.rs accepts
// expect: 1
// expect: 1 1
// expect: 1
// spec: memory.borrow normative
type A = { a: i64; b: i64[] }
export function drop(v: i64[]) {}
function moveAfterBorrow() {
  const x: A = { a: 1, b: [2] };
  const p: Ref<i64> = x.a;
  drop(x.b);
  console.log(p);
}
function mutBorrowAfterMutBorrow() {
  let x: A = { a: 1, b: [2] };
  const p: Mut<i64> = x.a;
  const q: Mut<i64[]> = x.b;
  console.log(p, q.length);
}
function moveAfterFieldAssignAfterMove() {
  let x: A = { a: 1, b: [2] };
  drop(x.b);
  x.b = [3];
  drop(x.b);
}
function copyAfterMove() {
  const x: A = { a: 1, b: [2] };
  drop(x.b);
  console.log(x.a);
}
function main() {
  moveAfterBorrow();
  mutBorrowAfterMutBorrow();
  moveAfterFieldAssignAfterMove();
  copyAfterMove();
}
// case: two-phase-baseline
// rust: tests/ui/borrowck/two-phase-baseline.rs accepts
// expect: 0,1,2,3
// spec: memory.borrow normative
function main() {
  let v = [0, 1, 2];
  v.push(v.length as i64);
  console.log(v.join(","));
}
// case: two-phase-multi-mut
// rust: tests/ui/borrowck/two-phase-multi-mut.rs rejects
// error: cannot mutably lend 'foo' while 'foo' is lent
// spec: memory.borrow normative
class Foo {
  n = 0;
  method(this: Mut<this>, foo: Mut<Foo>) { foo.n += 1 }
}
function main() {
  let foo = new Foo();
  foo.method(foo);
}
// case: two-phase-cannot-nest-mut-self-calls
// rust: tests/ui/borrowck/two-phase-cannot-nest-mut-self-calls.rs rejects
// error: cannot mutably lend 'vec' while 'vec' is lent
// spec: memory.borrow normative
function pushed(v: Mut<i64[]>): i64 {
  v.push(2);
  return 0;
}
function main() {
  let vec = [0, 1];
  console.log(vec.at(pushed(vec)));
}
// case: immutable-borrow-prevents-mut-method
// rust: tests/ui/borrowck/immutable-borrow-prevents-mut-method.rs rejects
// error: cannot change 'collection' while 'a' borrows 'collection'
// spec: memory.borrow normative
export function doSomething(collection: Mut<i64[]>) {
  const a: Ref<i64[]> = collection;
  collection.reverse();
  console.log(a.length);
}
function main() {
  let v = [1, 2, 3];
  doSomething(v);
}
// case: borrowck-for-loop-head-linkage
// rust: tests/ui/borrowck/borrowck-for-loop-head-linkage.rs rejects
// error: cannot change 'vector' while a 'for...of' loop is reading 'vector'
// spec: memory.borrow normative
function main() {
  let vector = [1, 2];
  for (const x of vector) {
    vector.push(x);
    vector[1] = 5;
  }
}
// case: borrowck-mut-borrow-linear-errors
// rust: tests/ui/borrowck/borrowck-mut-borrow-linear-errors.rs rejects
// error: cannot use 'x' while 'addr' borrows 'x' mutably
// spec: memory.borrow normative
function main() {
  let x = [1];
  let addr: Mut<i64[]>[] = [];
  for (let i = 0; i < 3; i++) {
    addr.push(x);
  }
}
// case: loan_ends_mid_block_vec-fail
// rust: tests/ui/nll/loan_ends_mid_block_vec.rs#nll_fail rejects
// error: cannot use 'data' while 'slice' borrows 'data' mutably
// spec: memory.borrow normative
function capitalize(s: Mut<string[]>) { s[0] = "A" }
function main() {
  let data = ["a", "b", "c"];
  const slice: Mut<string[]> = data;
  capitalize(slice);
  data.push("d");
  capitalize(slice);
}
// case: loan_ends_mid_block_vec-ok
// rust: tests/ui/nll/loan_ends_mid_block_vec.rs#nll_ok accepts
// expect: Abcd
// spec: memory.borrow normative
function capitalize(s: Mut<string[]>) { s[0] = "A" }
function main() {
  let data = ["a", "b", "c"];
  const slice: Mut<string[]> = data;
  capitalize(slice);
  data.push("d");
  console.log(data.join(""));
}
// case: region-ends-after-if-condition-ok
// rust: tests/ui/nll/region-ends-after-if-condition.rs#foo1 accepts
// expect: 1
// spec: memory.borrow normative
class MyStruct { field: string[] = ["Hello"] }
function main() {
  let s = new MyStruct();
  const value: Ref<string[]> = s.field;
  if (value.length === 0) {
    s.field.push("Hello, world!");
  }
  console.log(s.field.length);
}
// case: region-ends-after-if-condition-fail
// rust: tests/ui/nll/region-ends-after-if-condition.rs#foo2 rejects
// error: cannot change 's.field' while 'value' borrows 's.field'
// spec: memory.borrow normative
class MyStruct { field: string[] = ["Hello"] }
function main() {
  let s = new MyStruct();
  const value: Ref<string[]> = s.field;
  if (value.length === 0) {
    s.field.push("Hello, world!");
  }
  console.log(value.length);
}
// case: return_from_loop-fail
// rust: tests/ui/nll/return_from_loop.rs#nll_fail rejects
// error: cannot use 's.field' while 'value' borrows 's.field' mutably
// spec: memory.borrow normative
class MyStruct { field: string[] = ["Hello"] }
function main() {
  let s = new MyStruct();
  const value: Mut<string[]> = s.field;
  while (true) {
    s.field.push("Hello, world!");
    console.log(value.length);
    return;
  }
}
// case: return_from_loop-ok
// rust: tests/ui/nll/return_from_loop.rs#nll_ok accepts
// expect: 2
// spec: memory.borrow normative
class MyStruct { field: string[] = ["Hello"] }
function main() {
  let s = new MyStruct();
  const value: Mut<string[]> = s.field;
  while (true) {
    s.field.push("Hello, world!");
    console.log(s.field.length);
    return;
  }
}
// case: reference-carried-through-struct-field
// rust: tests/ui/nll/reference-carried-through-struct-field.rs rejects
// error: cannot use 'x' while 'wrapper' borrows 'x' mutably
// spec: memory.borrow normative
function main() {
  let x = [22];
  const m: Mut<i64[]> = x;
  let wrapper = { w: m };
  x.push(1);
  wrapper.w.push(2);
}
// case: borrowck-auto-mut-ref-to-immut-var
// rust: tests/ui/borrowck/borrowck-auto-mut-ref-to-immut-var.rs rejects
// error: cannot call 'printme' on 'x' because it is a constant
// spec: memory.const normative
class Foo {
  x = 3;
  printme(this: Mut<this>) { console.log(this.x) }
}
function main() {
  const x = new Foo();
  x.printme();
}
// case: immutable-arg
// rust: tests/ui/borrowck/immutable-arg.rs rejects
// divergence: mutable-bindings
// expect: 4
// spec: memory.const normative
function foo(x: i64) {
  x = 4;
  console.log(x);
}
function main() { foo(1) }
// case: assign-imm-local-twice
// rust: tests/ui/borrowck/assign-imm-local-twice.rs rejects
// divergence: mutable-bindings
// expect: v=1
// expect: v=2
// spec: memory.const normative
function main() {
  let v: i64;
  v = 1;
  console.log(`v=${v}`);
  v = 2;
  console.log(`v=${v}`);
}
// case: borrowck-local-borrow-outlives-fn
// rust: tests/ui/borrowck/borrowck-local-borrow-outlives-fn.rs rejects
// error: this function returns a reference but borrows nothing it could point into
// spec: memory.lifetimes normative
function cplusplus(x: i64[]): Ref<i64[]> {
  return x;
}
function main() { console.log(cplusplus([1]).length) }
// case: return-ref-to-temporary
// rust: tests/ui/borrowck/return-ref-to-temporary.rs rejects
// error: this function returns a reference but borrows nothing it could point into
// spec: memory.lifetimes normative
function bar(): Mut<i64[]> {
  return [4];
}
function main() { console.log(bar().length) }
// case: borrowed-local-error
// rust: tests/ui/nll/borrowed-local-error.rs rejects
// error: 'x' can only be pointed at a variable, or a field of one, declared in its own scope or an enclosing one
// spec: memory.lifetimes normative
function gimme<A extends Lifetime>(x: Ref<i64[], A>): Ref<i64, A> { return x[0]! }
function main() {
  let x: Ref<i64>;
  {
    const v = [22];
    x = gimme(v);
  }
  console.log(x);
}
// case: borrowck-escaping-closure-error-1
// rust: tests/ui/borrowck/borrowck-escaping-closure-error-1.rs rejects
// error: 'spawn' runs this Promise on another thread, so it must own everything it uses
// spec: memory.threads normative
async function push(b: Mut<i64[]>): Promise<void> { b.push(4) }
async function main() {
  let books = [1, 2, 3];
  const h = spawn(push(books));
  await h;
}
