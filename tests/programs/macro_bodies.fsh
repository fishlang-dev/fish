// What a macro writes is judged as the same code written by hand: in the order it runs, though a
// quote is one place, and what is spliced into it others.

// case: macro_quoted_reference_read_after_a_pause
// error: a reference to the copy this converts to the type borrowed is used after the 'await' below

class Row {
  xs: string[] = ["bb", "bbb"];
  first(this: Ref<this>): Ref<string> { return this.xs[0]; }
  find(this: Ref<this>, i: usize): Ref<string> | null { return i < this.xs.length ? this.xs[i] : null; }
}
macro function giving(input: AstStmt): Ast[] {
  return [
    input,
    quote`async function ${ident("made")}(r: Ref<Row>): Promise<string> {
      const x: Ref<string | null> = r.first();
      await sleep(1);
      return x ?? "nil";
    }`,
  ];
}
@giving
function seed(): void {}
async function main(): Promise<void> {
  const r = new Row();
  console.log(await made(r));
}


// case: macro_quoted_lent_choice_across_an_await
// expect: bb bbb

class Row {
  xs: string[] = ["bb", "bbb"];
  first(this: Ref<this>): Ref<string> { return this.xs[0]; }
  find(this: Ref<this>, i: usize): Ref<string> | null { return i < this.xs.length ? this.xs[i] : null; }
}
async function show(s: Ref<string | null>): Promise<string> { await sleep(1); return s ?? "nil"; }
macro function giving(input: AstStmt): Ast[] {
  return [
    input,
    quote`async function ${ident("made")}(r: Ref<Row>, y: boolean): Promise<string> {
      const b = await show(y ? r.first() : r.find(1)!);
      return b;
    }`,
  ];
}
@giving
function seed(): void {}
async function main(): Promise<void> {
  const r = new Row();
  console.log(await made(r, true), await made(r, false));
}


// case: macro_quoted_lent_choice_across_a_yield
// expect: bb
// expect: bb

class Row {
  xs: string[] = ["bb", "bbb"];
  first(this: Ref<this>): Ref<string> { return this.xs[0]; }
  find(this: Ref<this>, i: usize): Ref<string> | null { return i < this.xs.length ? this.xs[i] : null; }
}
function* two(s: Ref<string | null>): Generator<string> { yield s ?? "nil"; yield s ?? "nil"; }
macro function giving(input: AstStmt): Ast[] {
  return [
    input,
    quote`function* ${ident("made")}(r: Ref<Row>, y: boolean): Generator<string> {
      yield* two(y ? r.first() : r.find(1)!);
    }`,
  ];
}
@giving
function seed(): void {}
function main(): void {
  const r = new Row();
  for (const s of made(r, true)) console.log(s);
}


// case: macro_quoted_use_after_a_change
// error: cannot mutably lend 'pool' while 'a' borrows 'pool.rows[...]' and is used later

class Pool {
  rows: string[] = ["row one, long enough for the heap"];
  wipe(this: Mut<this>): i64 { this.rows = ["other, long enough for the heap"]; return 1; }
}
macro function giving(input: AstStmt): Ast[] {
  return [
    input,
    quote`function ${ident("made")}(): void {
      let pool = new Pool();
      let other = new Pool();
      const a: Ref<string> = pool.rows[0];
      const b: Ref<string> = other.rows[0];
      pool.wipe();
      console.log(a, b);
    }`,
  ];
}
@giving
function seed(): void {}
function main(): void {
  made();
}


// case: macro_quoted_change_beside_a_lent_argument
// error: cannot mutably lend 'pool' while 'pool.rows[...]' is lent to 'show' for this call

class Pool {
  rows: string[] = ["row one, long enough for the heap"];
  wipe(this: Mut<this>): i64 { this.rows = ["other, long enough for the heap"]; return 1; }
}
function show(a: Ref<string>, b: Ref<string>, n: i64): void { console.log(a, b, n); }
macro function giving(input: AstStmt): Ast[] {
  return [
    input,
    quote`function ${ident("made")}(): void {
      let pool = new Pool();
      let other = new Pool();
      show(pool.rows[0], other.rows[0], pool.wipe());
    }`,
  ];
}
@giving
function seed(): void {}
function main(): void {
  made();
}


// case: macro_quoted_part_of_a_dropped_chain
// error: 'pool' can't stay borrowed by 'x', since a value dropped before that borrow ends may change it

class Pool {
  rows: string[] = ["row one, long enough for the heap"];
  acquire(this: Mut<this>): Lease { return new Lease(this); }
}
class Lease {
  constructor(public p: Mut<Pool>) {}
  next(this: Mut<this>): Reader { return new Reader(this.p); }
  [Symbol.dispose](this: Mut<this>): void { this.p.rows = ["gone, long enough for the heap"]; }
}
class Reader {
  constructor(public p: Mut<Pool>) {}
  pair(): { first: Ref<string>, n: usize } { return { first: this.p.rows[0], n: 1 }; }
  [Symbol.dispose](this: Mut<this>): void { this.p.rows.push("pushed, long enough for the heap"); }
}
macro function giving(input: AstStmt): Ast[] {
  return [
    input,
    quote`function ${ident("made")}(): void {
      let pool = new Pool();
      using l = pool.acquire();
      const x = l.next().pair().first;
      console.log(x);
    }`,
  ];
}
@giving
function seed(): void {}
function main(): void {
  made();
}


// case: macro_quoted_narrowed_field
// expect: 11,2

type Held = { w: { ps: { x: i64 }[] } | undefined };
function bump(h: Mut<Held>): void { if (h.w !== undefined) h.w.ps[0].x += 10; }
macro function giving(input: AstStmt): Ast[] {
  return [
    input,
    quote`function ${ident("made")}(): void {
      let o: Held = { w: { ps: [{ x: 1 }, { x: 2 }] } };
      bump(o);
      if (o.w !== undefined) {
        const w = o.w;
        console.log(w.ps.map((p) => p.x).join(","));
      }
    }`,
  ];
}
@giving
function seed(): void {}
function main(): void {
  made();
}


// case: macro_quoted_private_constructor
// expect: 1 2

macro function giving(input: AstStmt): Ast[] {
  return [
    input,
    quote`class ${ident("Made")} {
      private constructor(public ${ident("x")}: i64) {}
      static of(x: i64): Made { return new Made(x); }
      static later(x: i64): () => Made { return () => new Made(x + 1); }
    }`,
  ];
}
@giving
function seed(): void {}
function main(): void {
  console.log(Made.of(1).x, Made.later(1)().x);
}


// case: macro_quoted_match_arm_across_a_yield
// error: a reference into 'x.d' is still in use at this 'yield'

class R { v: i64; constructor(v: i64) { this.v = v; } }
type V = { r: Ref<R>; n: i64 };
function view(r: Ref<R>, n: i64): V { return { r, n }; }
macro function giving(input: AstStmt): Ast[] {
  return [
    input,
    quote`function* ${ident("made")}(k: i64): Generator<i64> {
      const x = { d: new R(k) };
      match (view(x.d, k)) {
        case whole => { const ws = [whole]; yield 0; yield ws[0]!.r.v; },
      }
    }`,
  ];
}
@giving
function seed(): void {}
function main(): void {
  for (const v of made(3)) console.log(v);
}


// case: macro_quoted_loop_past_a_drop
// error: 'pool.rows' can't stay borrowed by a 'for...of' loop, since a value dropped before that borrow ends may change it

class Pool {
  rows: string[] = ["row one, long enough for the heap"];
  acquire(this: Mut<this>): Lease { return new Lease(this); }
}
class Lease {
  constructor(public p: Mut<Pool>) {}
  size(): usize { return 1; }
  next(this: Mut<this>): Reader { return new Reader(this.p); }
  [Symbol.dispose](this: Mut<this>): void { this.p.rows = ["gone, long enough for the heap"]; }
}
class Reader {
  constructor(public p: Mut<Pool>) {}
  pair(): { first: Ref<string>, n: usize } { return { first: this.p.rows[0], n: 1 }; }
  [Symbol.dispose](this: Mut<this>): void { this.p.rows.push("pushed, long enough for the heap"); }
}
function rowsOf(n: usize, p: Ref<string[]>): Ref<string[]> { return p; }
macro function giving(input: AstStmt): Ast[] {
  return [
    input,
    quote`function ${ident("made")}(): void {
      let pool = new Pool();
      for (const row of rowsOf(pool.acquire().size(), pool.rows)) console.log(row);
    }`,
  ];
}
@giving
function seed(): void {}
function main(): void {
  made();
}


// case: macro_spliced_use_written_before_its_quote
// error: cannot mutably lend 'pool' while 'r' borrows 'pool.rows[...]' and is used later

class Pool {
  rows: string[] = ["row one, long enough for the heap"];
  wipe(this: Mut<this>): i64 { this.rows = ["other, long enough for the heap"]; return 1; }
}
@giving
function seed(r: Ref<string>): void {
  console.log(r);
}
macro function giving(input: AstStmt): Ast[] {
  if (input.kind !== "function") panic("a function");
  const f = input as AstFunc;
  return [
    quote`function ${ident("made")}(): void {
      let pool = new Pool();
      const ${ident("r")}: Ref<string> = pool.rows[0];
      pool.wipe();
      ${f.body![0]!.clone()}
    }`,
  ];
}
function main(): void {
  made();
}


// case: macro_statements_put_in_another_order
// error: cannot mutably lend 'pool' while 'a' borrows 'pool.rows[...]' and is used later

class Pool {
  rows: string[] = ["row one, long enough for the heap"];
  wipe(this: Mut<this>): i64 { this.rows = ["other, long enough for the heap"]; return 1; }
}
macro function reversed(input: AstStmt): Ast[] {
  if (input.kind !== "function") panic("a function");
  let f = (input as AstFunc).clone();
  const b = f.body!.clone();
  f.body = [b[3]!.clone(), b[2]!.clone(), b[1]!.clone(), b[0]!.clone()];
  return [f];
}
@reversed
function main(): void {
  console.log(a);
  pool.wipe();
  const a: Ref<string> = pool.rows[0];
  let pool = new Pool();
}


// case: macro_statements_put_in_a_sound_order
// expect: row one, long enough for the heap

class Pool {
  rows: string[] = ["row one, long enough for the heap"];
  wipe(this: Mut<this>): i64 { this.rows = ["other, long enough for the heap"]; return 1; }
}
macro function reversed(input: AstStmt): Ast[] {
  if (input.kind !== "function") panic("a function");
  let f = (input as AstFunc).clone();
  const b = f.body!.clone();
  f.body = [b[3]!.clone(), b[2]!.clone(), b[1]!.clone(), b[0]!.clone()];
  return [f];
}
@reversed
function main(): void {
  pool.wipe();
  console.log(a);
  const a: Ref<string> = pool.rows[0];
  let pool = new Pool();
}
