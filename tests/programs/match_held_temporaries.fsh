// case: match_subject_temporaries_across_an_await
class Guard {
  constructor(public name: string) {}
  held(): boolean {
    return true;
  }
  next(s: string): Guard {
    return new Guard(this.name + s);
  }
  size(more: i64): i64 {
    return (this.name.length as i64) + more;
  }
  [Symbol.dispose](): void {
    console.log("released", this.name);
  }
}
function size(a: Ref<Guard>, b: Ref<Guard>): i64 {
  return a.size(b.size(0));
}
async function chain(): Promise<void> {
  match (new Guard("a").next("b").held()) {
    case true => {
      await sleep(1);
      console.log("chain");
    },
    case _ => {},
  };
  console.log("after");
}
async function args(): Promise<i64> {
  const n = match (size(new Guard("c"), new Guard("d"))) {
    case 2 => {
      await sleep(1);
      return 5;
    },
    case _ => 0,
  };
  return n;
}
async function owned(): Promise<void> {
  match (new Guard("e").next("f")) {
    case { name } => {
      await sleep(1);
      console.log("owned", name);
    },
  };
}
async function main(): Promise<void> {
  await chain();
  console.log(await args());
  await owned();
}
// expect: chain
// expect: released ab
// expect: released a
// expect: after
// expect: released d
// expect: released c
// expect: 5
// expect: owned ef
// expect: released ef
// expect: released e

// case: match_subject_temporaries_on_every_way_out
class Guard {
  constructor(public name: string) {}
  held(): boolean {
    return true;
  }
  next(s: string): Guard {
    return new Guard(this.name + s);
  }
  size(more: i64): i64 {
    return (this.name.length as i64) + more;
  }
  [Symbol.dispose](): void {
    console.log("released", this.name);
  }
}
async function out(how: string): Promise<i64> throws Error {
  match (new Guard(how).size(0)) {
    case _ => {
      using inner = new Guard("inner");
      await sleep(1);
      if (how === "throw") throw new Error(inner.name);
      match (new Guard("nested").held()) {
        case _ => {
          await sleep(1);
        },
      };
    },
  };
  return 1;
}
async function slow(name: string): Promise<i64> {
  match (new Guard(name).held()) {
    case _ => {
      await sleep(60000);
    },
  };
  return 1;
}
async function quick(): Promise<i64> {
  await sleep(2);
  return 2;
}
async function main(): Promise<void> throws Error {
  console.log(await out("end"));
  try {
    await out("throw");
  } catch (e) {
    console.log("caught", e.message);
  }
  console.log(await Promise.race([slow("raced"), quick()]));
  const task = spawn(slow("aborted"));
  await sleep(5);
  task.abort();
  await sleep(5);
  console.log("done");
}
// expect: released nested
// expect: released inner
// expect: released end
// expect: 1
// expect: released inner
// expect: released throw
// expect: caught inner
// expect: released raced
// expect: 2
// expect: released aborted
// expect: done

// case: match_subject_temporaries_across_a_yield
class Guard {
  constructor(public name: string) {}
  held(): boolean {
    return true;
  }
  next(s: string): Guard {
    return new Guard(this.name + s);
  }
  size(more: i64): i64 {
    return (this.name.length as i64) + more;
  }
  [Symbol.dispose](): void {
    console.log("released", this.name);
  }
}
function* steps(): Generator<i64> {
  match (new Guard("a").next("b").held()) {
    case _ => {
      yield 1;
      yield 2;
    },
  };
  console.log("after");
}
async function* waits(): AsyncGenerator<i64> {
  match (new Guard("c").size(1)) {
    case _ => {
      yield 3;
      await sleep(1);
      yield 4;
    },
  };
}
async function main(): Promise<void> {
  for (const n of steps()) console.log(n);
  for (const n of steps()) {
    console.log(n);
    break;
  }
  for await (const n of waits()) console.log(n);
  for await (const n of waits()) {
    console.log(n);
    break;
  }
  let g = steps();
  g.next();
  g.return();
  console.log("done");
}
// expect: 1
// expect: 2
// expect: released ab
// expect: released a
// expect: after
// expect: 1
// expect: released ab
// expect: released a
// expect: 3
// expect: 4
// expect: released c
// expect: 3
// expect: released c
// expect: released ab
// expect: released a
// expect: done

// case: match_subject_temporaries_read_a_moved_generator
class Note {
  constructor(
    public text: Ref<string>,
    public name: string,
  ) {}
  ok(): boolean {
    return true;
  }
  [Symbol.dispose](): void {
    console.log("closed", this.name, this.text);
  }
}
function* made(name: string): Generator<i64> {
  const text = name.repeat(3);
  match (new Note(text, "temporary").ok()) {
    case _ => {
      yield 1;
      yield 2;
    },
  };
}
function* kept(name: string): Generator<i64> {
  const text = name.repeat(3);
  match ([new Note(text, "subject")]) {
    case _ => {
      yield 1;
      yield 2;
    },
  };
}
function started(g: Generator<i64>): Generator<i64> {
  let moved = g;
  moved.next();
  return moved;
}
function main() {
  for (const n of started(made("a"))) console.log(n);
  {
    const _g = started(made("b"));
    console.log("dropping");
  }
  {
    const _g = started(kept("c"));
    console.log("dropping");
  }
  console.log("done");
}
// expect: 2
// expect: closed temporary aaa
// expect: dropping
// expect: closed temporary bbb
// expect: dropping
// expect: closed subject ccc
// expect: done

// case: pipe_into_a_match_that_waits
class Guard {
  constructor(public name: string) {}
  held(): boolean {
    return true;
  }
  next(s: string): Guard {
    return new Guard(this.name + s);
  }
  size(more: i64): i64 {
    return (this.name.length as i64) + more;
  }
  [Symbol.dispose](): void {
    console.log("released", this.name);
  }
}
async function main(): Promise<void> {
  new Guard("a")
  |> match (%.held()) {
    case true => {
      await sleep(1);
      console.log("in");
    },
    case _ => {},
  };
  console.log("after");
}
// expect: in
// expect: released a
// expect: after

// case: match_subject_that_throws_into_a_finally
// The error a `finally` is run for is kept outside the block a paused match's temporaries are in.
class G {
  constructor(public n: string) {}
  [Symbol.dispose](): void {
    console.log("drop", this.n);
  }
}
function size(g: Ref<G>, bad: boolean): i64 throws Error {
  if (bad) throw new Error("bad size");
  return g.n.length as i64;
}
async function go(bad: boolean): Promise<i64> throws Error {
  try {
    match (size(new G("a".repeat(3)), bad)) {
      case n => {
        await sleep(1);
        console.log("arm", n);
      },
    };
  } finally {
    console.log("finally");
  }
  return 1;
}
async function kept(bad: boolean): Promise<i64> throws Error {
  try {
    try {
      return match (size(new G("b".repeat(4)), bad)) {
        case n => {
          await sleep(1);
          return n;
        },
      };
    } finally {
      console.log("inner");
    }
  } finally {
    console.log("outer");
  }
}
async function main(): Promise<void> throws Error {
  for (const bad of [false, true]) {
    try {
      console.log(await go(bad));
    } catch (e) {
      console.log(e.message);
    }
    try {
      console.log(await kept(bad));
    } catch (e) {
      console.log(e.message);
    }
  }
}
// expect: arm 3
// expect: drop aaa
// expect: finally
// expect: 1
// expect: drop bbbb
// expect: inner
// expect: outer
// expect: 4
// expect: drop aaa
// expect: finally
// expect: bad size
// expect: drop bbbb
// expect: inner
// expect: outer
// expect: bad size

// case: match_subject_that_throws_in_a_generators_loop
class G {
  constructor(public n: string) {}
  [Symbol.dispose](): void {
    console.log("drop", this.n);
  }
}
function size(g: Ref<G>, bad: boolean): i64 throws Error {
  if (bad) throw new Error("bad size");
  return g.n.length as i64;
}
function* go(bad: boolean): Generator<i64> throws Error {
  for (const i of [1, 2, 3]) {
    try {
      match (size(new G("a".repeat(i as usize)), bad)) {
        case n => {
          yield n;
        },
      };
      if (i === 1) continue;
      break;
    } finally {
      console.log("finally", i);
    }
  }
  yield 9;
}
function main(): void throws Error {
  for (const bad of [false, true]) {
    try {
      for (const n of go(bad)) console.log(n);
    } catch (e) {
      console.log(e.message);
    }
  }
}
// expect: 1
// expect: drop a
// expect: finally 1
// expect: 2
// expect: drop aa
// expect: finally 2
// expect: 9
// expect: drop a
// expect: finally 1
// expect: bad size

// case: paused_match_temporary_empties_what_was_lent
// error: E0203
// error: can't stay borrowed by 'r'
// The clearer lives in the generator until its match ends, so it runs as the generator is dropped.
class Clear {
  constructor(public held: Mut<string[]>) {}
  ok(this: Ref<this>): i64 {
    return 1;
  }
  [Symbol.dispose](this: Mut<this>): void {
    while (this.held.length > 0) this.held.pop();
  }
}
function* clearing(held: Mut<string[]>): Generator<i64> {
  match (new Clear(held).ok()) {
    case _ => {
      yield 1;
    },
  };
  yield 2;
}
function main(): void {
  let xs = ["x".repeat(30)];
  let r: Ref<string>[] = [];
  {
    let g = clearing(xs);
    g.next();
    r.push(xs[0]);
  }
  console.log(r[0]);
}

// case: unwinding_drops_the_match_subject_first
// A throw or a panic drops what a match's subject was made from after the subject, as its end does.
class Guard {
  constructor(public name: string) {}
  note(this: Ref<this>): Note {
    return new Note(this.name);
  }
  [Symbol.dispose](): void {
    console.log("guard", this.name);
  }
}
class Note {
  constructor(public name: Ref<string>) {}
  [Symbol.dispose](): void {
    console.log("note", this.name);
  }
}
function guard(name: string): Guard {
  return new Guard(name.repeat(3));
}
function read(n: Ref<Note>, k: i64): i64 {
  return (n.name.length as i64) + k;
}
function leave(how: string): i64 throws Error {
  if (how === "throw") throw new Error("thrown");
  if (how === "panic") panic("stopped");
  return 1;
}
function block(how: string): void throws Error {
  match (guard("a").note()) {
    case _ => {
      using inner = guard("i");
      read(guard("t").note(), leave(how));
    },
  };
}
function nested(how: string): i64 throws Error {
  return read(
    guard("a").note(),
    match (guard("b").note()) {
      case _ => leave(how),
    },
  );
}
function cases(how: string): void throws Error {
  switch (read(guard("s").note(), 0)) {
    case 4:
      break;
    case leave(how) + 2:
      console.log("matched");
  }
}
function region(how: string): void throws Error {
  match (guard("a").note()) {
    case _ => {
      try {
        match (guard("b").note()) {
          case _ => leave(how),
        };
      } finally {
        console.log("finally");
      }
    },
  };
}
async function run(which: i64, how: string): Promise<void> throws Error {
  if (which === 0) block(how);
  else if (which === 1) nested(how);
  else if (which === 2) cases(how);
  else region(how);
}
async function main(): Promise<void> {
  for (const which of [0, 1, 2, 3]) {
    for (const how of ["return", "throw", "panic"]) {
      console.log(which, how);
      try {
        await spawn(run(which, how)).join();
      } catch (e) {
        console.log("caught");
      }
    }
  }
}
// expect: 0 return
// expect: note ttt
// expect: guard ttt
// expect: guard iii
// expect: note aaa
// expect: guard aaa
// expect: 0 throw
// expect: note ttt
// expect: guard ttt
// expect: guard iii
// expect: note aaa
// expect: guard aaa
// expect: caught
// expect: 0 panic
// expect: note ttt
// expect: guard ttt
// expect: guard iii
// expect: note aaa
// expect: guard aaa
// expect: caught
// expect: 1 return
// expect: note bbb
// expect: guard bbb
// expect: note aaa
// expect: guard aaa
// expect: 1 throw
// expect: note bbb
// expect: guard bbb
// expect: note aaa
// expect: guard aaa
// expect: caught
// expect: 1 panic
// expect: note bbb
// expect: guard bbb
// expect: note aaa
// expect: guard aaa
// expect: caught
// expect: 2 return
// expect: note sss
// expect: guard sss
// expect: matched
// expect: 2 throw
// expect: note sss
// expect: guard sss
// expect: caught
// expect: 2 panic
// expect: note sss
// expect: guard sss
// expect: caught
// expect: 3 return
// expect: note bbb
// expect: guard bbb
// expect: finally
// expect: note aaa
// expect: guard aaa
// expect: 3 throw
// expect: note bbb
// expect: guard bbb
// expect: finally
// expect: note aaa
// expect: guard aaa
// expect: caught
// expect: 3 panic
// expect: note bbb
// expect: guard bbb
// expect: note aaa
// expect: guard aaa
// expect: caught

// case: unwinding_past_a_disposer_that_panics
// A disposer that panics on a throw's way out leaves nothing to be dropped twice.
class Guard {
  constructor(
    public name: string,
    public bad: boolean,
  ) {}
  note(this: Ref<this>): Note {
    return new Note(this.name);
  }
  [Symbol.dispose](): void {
    console.log("guard", this.name);
    if (this.bad) panic("in a disposer");
  }
}
class Note {
  constructor(public name: Ref<string>) {}
  [Symbol.dispose](): void {
    console.log("note", this.name);
  }
}
function guard(name: string, bad: boolean): Guard {
  return new Guard(name.repeat(3), bad);
}
function read(n: Ref<Note>, k: i64): i64 {
  return (n.name.length as i64) + k;
}
class Stop {
  constructor(public code: i64) {}
}
function leave(): i64 throws Stop {
  throw new Stop(1);
}
async function run(): Promise<void> throws Stop {
  using own = guard("o", false);
  match (guard("a", false).note()) {
    case _ => {
      read(guard("b", true).note(), leave());
    },
  };
}
async function main(): Promise<void> {
  try {
    await spawn(run()).join();
  } catch (e) {
    console.log("caught");
  }
}
// expect: note bbb
// expect: guard bbb
// expect: note aaa
// expect: guard aaa
// expect: guard ooo
// expect: caught

// case: match_held_temporary_disposer_panics
// The block keeping the temporary is freed though its disposer panics.
// expect: one
// panic: gone
class Bad {
  constructor(public rows: Ref<string[]>) {}
  size(): usize {
    return this.rows.length;
  }
  [Symbol.dispose](): void {
    panic("gone");
  }
}
async function main(): Promise<void> {
  const rows = ["row one, long enough for the heap"];
  match (new Bad(rows).size()) {
    case 1 => {
      await sleep(1);
      console.log("one");
    },
    case _ => {},
  };
}

// case: discarded_match_under_a_wrapper
// expect: read
// expect: - 3
// expect: field
// expect: - 5
// expect: bare
// expect: end
// expect: - 1
class D {
  constructor(public n: i64) {}
  [Symbol.dispose](): void {
    console.log("-", this.n);
  }
}
function pair(n: i64): { d: D; k: i64 } {
  return { d: new D(n), k: n };
}
function run(k: i64): void {
  let x = new D(1);
  match (k) { case 90 => new D(2), case _ => x }!;
  console.log("read");
  (match (k) { case 90 => x, case _ => new D(3) }) satisfies D;
  console.log("field");
  (match (pair(5)) { case { d } => d })!;
  console.log("bare");
  match (k) { case 90 => new D(6), case _ => x };
  console.log("end");
}
function main(): void {
  run(process.argv.length > 90 ? 90 : 1);
}
