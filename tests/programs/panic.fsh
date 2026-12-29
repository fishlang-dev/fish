// case: panic_abort
// mode: abort
function main() {
  const big: i64 = 9223372036854775807;
  console.log("before");
  console.log(big + 1);
}
// expect: before
// panic: attempt to add with overflow
// case: panic_abort_bounds
// mode: abort
function main() {
  const s: string = "ab";
  const i: usize = 5;
  console.log(s.charCodeAt(i));
}
// panic: index out of bounds: the len is 2 but the index is 5
// case: panic_abort_option
// mode: abort
function main() {
  const o: string | null = null;
  console.log(o!);
}
// panic: called `Option::unwrap()` on a `None` value
// case: panic_abort_using_no_dispose
// mode: abort
// expect: before
// panic: aborting
class Guard {
  [Symbol.dispose](): void {
    console.log("disposed");
  }
}
function main() {
  using _g = new Guard();
  console.log("before");
  panic("aborting");
}
// case: panic_abort_spawn_join
// mode: abort
// panic: task boom
async function boom(): Promise<i64> {
  await yieldNow();
  panic("task boom");
}
async function main() {
  try {
    await spawn(boom()).join();
  } catch (_e) {
    console.log("caught");
  }
}
// case: panic_abort_release
// mode: abort
// mode: release
// expect: before
// panic: release abort
function main() {
  console.log("before");
  panic("release abort");
}
// spec: errors.abort normative
// case: panic_bounds_unwind
function at(s: string, i: usize): string {
  const copy = s + "";
  return copy[i];
}

function main() {
  const s = "ab" + "c";
  const t = { name: s + "!", n: 1 };
  console.log(at(s, 2), t.name);
  console.log(at(s, 3));
}
// expect: c abc!
// panic: index out of bounds: the len is 3 but the index is 3
// case: panic_unwind_constructor
type P = { name: string; n: i64 };

class Box {
  label: string;
  more: string;
  constructor(label: string, fail: boolean) {
    this.label = label + "!";
    const o: string | null = null;
    if (fail) console.log(o!);
    this.more = "m";
  }
}

function deep(n: i64, s: string): string {
  const local = s + n;
  const obj: P = { name: local + "?", n };
  if (n === 0) {
    const nothing: string | null = null;
    return nothing!;
  }
  return deep(n - 1, local);
}

function main() {
  const keep = "k" + 1;
  const f = () => keep + "!";
  for (let i = 0; i < 3; i++) {
    const it = "it" + i;
    try {
      const inner = f() + it;
      if (i === 2) console.log(deep(3, inner));
      if (i === 1) new Box("b" + i, true);
    } finally {
      console.log("finally runs only without a panic", i);
    }
  }
}
// expect: finally runs only without a panic 0
// panic: called `Option::unwrap()` on a `None` value
// case: panic_unwind_drops
type P = { name: string; n: i64 };

class Box {
  label: string;
  more: string;
  constructor(label: string, fail: boolean) {
    this.label = label + "!";
    const o: string | null = null;
    if (fail) console.log(o!);
    this.more = "m";
  }
}

function deep(n: i64, s: string): string {
  const local = s + n;
  const obj: P = { name: local + "?", n };
  if (n === 0) {
    const nothing: string | null = null;
    return nothing!;
  }
  return deep(n - 1, local);
}

function main() {
  const keep = "k" + 1;
  const f = () => keep + "!";
  for (let i = 0; i < 3; i++) {
    const it = "it" + i;
    try {
      const inner = f() + it;
      if (i === 2) console.log(deep(3, inner));
      if (i === 1) new Box("b" + i, false);
    } finally {
      console.log("finally runs only without a panic", i);
    }
  }
}
// expect: finally runs only without a panic 0
// expect: finally runs only without a panic 1
// panic: called `Option::unwrap()` on a `None` value
// spec: errors.panic implementation
// case: panic_unwind_drops_release
type P = { name: string; n: i64 };

class Box {
  label: string;
  more: string;
  constructor(label: string, fail: boolean) {
    this.label = label + "!";
    const o: string | null = null;
    if (fail) console.log(o!);
    this.more = "m";
  }
}

function deep(n: i64, s: string): string {
  const local = s + n;
  const obj: P = { name: local + "?", n };
  if (n === 0) {
    const nothing: string | null = null;
    return nothing!;
  }
  return deep(n - 1, local);
}

function main() {
  const keep = "k" + 1;
  const f = () => keep + "!";
  for (let i = 0; i < 3; i++) {
    const it = "it" + i;
    try {
      const inner = f() + it;
      if (i === 2) console.log(deep(3, inner));
      if (i === 1) new Box("b" + i, false);
    } finally {
      console.log("finally runs only without a panic", i);
    }
  }
}
// mode: release
// expect: finally runs only without a panic 0
// expect: finally runs only without a panic 1
// panic: called `Option::unwrap()` on a `None` value
// case: panic_unwind_exit
function main() {
  const big: i64 = 9223372036854775807;
  console.log("before");
  console.log(big + 1);
}
// expect: before
// panic: attempt to add with overflow
// case: panic_unwind_finally_error
function boom(n: i64): i64 { const big: i64 = 9223372036854775807; return big + n }
function nil(): string { const o: string | null = null; return o! }
function g(): i64 throws string { const a = "a" + 1; try { throw a + "e" } finally { const t = "t" + 2; print(t); boom(1) } }
function main() throws string { const k = "k" + 1; print(g()) }
// expect: t2
// panic: attempt to add with overflow
// case: panic_unwind_finally_return
function boom(n: i64): i64 { const big: i64 = 9223372036854775807; return big + n }
function nil(): string { const o: string | null = null; return o! }
function f(): string { const a = "a" + 1; try { return a + "r" } finally { const t = "t" + 2; print(t); boom(1) } }
function main() { const k = "k" + 1; print(f()) }
// expect: t2
// panic: attempt to add with overflow
// case: panic_unwind_object_argument
function boom(n: i64): i64 { const big: i64 = 9223372036854775807; return big + n }
type P = { a: string; b: string }
function take(p: P, n: i64): i64 { return n }
function main() { take({ a: "a" + 1, b: "b" + 2 }, boom(1)) }
// panic: attempt to add with overflow
// case: panic_unwind_optional_chain
function boom(n: i64): i64 { const big: i64 = 9223372036854775807; return big + n }
class C { s: string; constructor(s: string) { this.s = s } m(n: i64): string { return this.s + boom(n) } }
function get(): C | null { return new C("q" + 1) }
function main() {
  print(get()?.m(1))
}
// panic: attempt to add with overflow
// case: panic_unwind_owning_derived
function nil(): string { const o: string | null = null; return o! }
class B {
  s: string
  constructor(s: string) { this.s = s }
  eat(this: Own<this>, f: boolean): string { const t = this.s + "!"; if (f) nil(); return t }
  get g(): string { return this.s + nil() }
}
class D extends B {
  extra: string
  constructor(s: string, e: string) { super(s); this.extra = e }
}
function main() {
  const d = new D("x" + 1, "y" + 2)
  const e = new D("x" + 3, "y" + 4)
  print(e.eat(false))
  print(d.eat(true))
}
// expect: x3!
// panic: called `Option::unwrap()` on a `None` value
// case: panic_unwind_setter
function boom(n: i64): i64 { const big: i64 = 9223372036854775807; return big + n }
function nil(): string { const o: string | null = null; return o! }
class C {
  s: string
  constructor(s: string) { this.s = s }
  set v(x: string) { this.s = x + boom(1) }
}
function main() { let c = new C("x" + 1); c.v = "v" + 2; print(c.s) }
// panic: attempt to add with overflow
// case: panic_unwind_switch_test
function boom(n: i64): i64 { const big: i64 = 9223372036854775807; return big + n }
function nil(): string { const o: string | null = null; return o! }
function main() {
  const s = "s" + 1
  switch (s + "!") {
    case "x" + 1: print("x"); break
    case "y" + boom(1): print("y"); break
    default: print("d")
  }
}
// panic: attempt to add with overflow
// case: panic_unwind_union_argument
function boom(n: i64): i64 { const big: i64 = 9223372036854775807; return big + n }
function take(p: string | i64, n: i64): i64 { return n }
function main() { const s = "s" + 1; take(s + "u", boom(1)) }
// panic: attempt to add with overflow
// case: panic_explicit
function main() {
  const n = 3;
  console.log("before");
  panic("boom " + n);
}
// expect: before
// stderr: panicked at panic_explicit.fsh:4:3:
// stderr: boom 3
// panic: boom 3
// spec: errors.panic normative
// case: panic_todo
function later(n: i64): i64 {
  if (n > 0) return n;
  todo();
}
function main() {
  console.log(later(2));
  console.log(later(0));
}
// expect: 2
// stderr: panicked at panic_todo.fsh:3:3:
// stderr: not yet implemented
// panic: not yet implemented
// case: panic_todo_message
function main() {
  todo("negative numbers");
}
// stderr: not yet implemented: negative numbers
// panic: not yet implemented: negative numbers
// case: panic_unreachable
type Shape = { kind: "circle"; r: i64 } | { kind: "square"; side: i64 };
function area(s: Shape): i64 {
  if (s.kind === "circle") return s.r * s.r * 3;
  if (s.kind === "square") return s.side * s.side;
  unreachable();
}
function main() {
  console.log(area({ kind: "square", side: 2 }));
  const k: i64 = 7;
  if (k > 5) unreachable("k is " + k);
}
// expect: 4
// stderr: internal error: entered unreachable code: k is 7
// panic: internal error: entered unreachable code: k is 7
// case: panic_unreachable_bare
function main() {
  unreachable();
}
// stderr: panicked at panic_unreachable_bare.fsh:2:3:
// stderr: internal error: entered unreachable code
// panic: internal error: entered unreachable code
// case: panic_as_value
function half(n: i64): i64 {
  const h: i64 = n % 2 === 0 ? n / 2 : panic("odd: " + n);
  return h;
}
function main() {
  console.log(half(8));
  console.log(half(3));
}
// expect: 4
// panic: odd: 3
// case: panic_shadowed
function panic(why: string): void {
  console.log("not really: " + why);
}
function todo(): i64 {
  return 1;
}
function main() {
  panic("fine");
  console.log(todo());
}
// expect: not really: fine
// expect: 1
// case: panic_message_string
function main() {
  panic(5);  // error: a panic's message is a string
}
// case: panic_ends_paths
function pick(n: i64): string {
  if (n === 1) return "one";
  process.exit(0);
}
function main() {
  console.log(pick(1));
  console.log(pick(2));
}
// expect: one
// case: panic_release_crash_report
// A release build's panic also writes a crash report, saying where.
// mode: release
// panic: crash report written to
function main() {
  const xs = [1, 2, 3];
  console.log(xs[process.argv.length + 5]!);
}
// case: panic_release_tasks_together
// Tasks that panic at the same moment, each writing its crash report, all end.
// mode: release
// expect: done
async function boom(): Promise<void> {
  await yieldNow();
  panic("x");
}
async function main() {
  for (let i = 0; i < 400; i++) {
    let handles: JoinHandle<void>[] = [];
    for (let k = 0; k < 6; k++) handles.push(spawn(boom()));
    while (handles.length > 0) {
      try {
        await handles.pop()!.join();
      } catch (_e) {}
    }
  }
  console.log("done");
}
