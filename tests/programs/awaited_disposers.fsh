// case: awaited_call_given_a_part_through_a_disposer
// The disposer runs once the awaited call is done, as it does after a call that is not awaited.
// expect: free 1
// expect: sent row one, long enough for the heap
// expect: change 1, long enough for the heap
class Pool {
  rows: string[] = ["row one, long enough for the heap"];
  frees: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  first(): Ref<string> {
    return this.pool.rows[0]!;
  }
  size(): usize {
    return this.pool.rows.length;
  }
  row(): Row {
    return new Row(this.pool.rows);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.frees++;
    console.log(`free ${this.pool.frees}`);
    this.pool.rows = [`change ${this.pool.frees}, long enough for the heap`];
  }
}
class Row {
  constructor(public rows: Ref<string[]>) {}
  first(): Ref<string> {
    return this.rows[0]!;
  }
  [Symbol.dispose](): void {
    console.log(`row ${this.rows[0]}`);
  }
}
async function send(r: Ref<string>): Promise<string> {
  await sleep(1);
  return `sent ${r}`;
}
async function main(): Promise<void> {
  let p = new Pool();
  console.log(await send(p.acquire().first()));
  console.log(p.rows[0]);
}

// case: awaited_call_given_a_part_through_two_disposers
// The last made is dropped first, before what it borrows changes.
// expect: row row one, long enough for the heap
// expect: free 1
// expect: sent row one, long enough for the heap
class Pool {
  rows: string[] = ["row one, long enough for the heap"];
  frees: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  first(): Ref<string> {
    return this.pool.rows[0]!;
  }
  size(): usize {
    return this.pool.rows.length;
  }
  row(): Row {
    return new Row(this.pool.rows);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.frees++;
    console.log(`free ${this.pool.frees}`);
    this.pool.rows = [`change ${this.pool.frees}, long enough for the heap`];
  }
}
class Row {
  constructor(public rows: Ref<string[]>) {}
  first(): Ref<string> {
    return this.rows[0]!;
  }
  [Symbol.dispose](): void {
    console.log(`row ${this.rows[0]}`);
  }
}
async function send(r: Ref<string>): Promise<string> {
  await sleep(1);
  return `sent ${r}`;
}
async function main(): Promise<void> {
  let p = new Pool();
  const s = await send(p.acquire().row().first());
  console.log(s);
}

// case: awaited_call_beside_a_disposer
// expect: start 1
// expect: end 1
// expect: free 1
class Pool {
  rows: string[] = ["row one, long enough for the heap"];
  frees: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  first(): Ref<string> {
    return this.pool.rows[0]!;
  }
  size(): usize {
    return this.pool.rows.length;
  }
  row(): Row {
    return new Row(this.pool.rows);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.frees++;
    console.log(`free ${this.pool.frees}`);
    this.pool.rows = [`change ${this.pool.frees}, long enough for the heap`];
  }
}
class Row {
  constructor(public rows: Ref<string[]>) {}
  first(): Ref<string> {
    return this.rows[0]!;
  }
  [Symbol.dispose](): void {
    console.log(`row ${this.rows[0]}`);
  }
}
async function send(r: Ref<string>): Promise<string> {
  await sleep(1);
  return `sent ${r}`;
}
async function count(n: usize): Promise<void> {
  console.log(`start ${n}`);
  await sleep(1);
  console.log(`end ${n}`);
}
async function main(): Promise<void> {
  let p = new Pool();
  await count(p.acquire().size());
}

// case: awaited_call_given_a_disposed_part_throws
// expect: free 1
// expect: caught row one, long enough for the heap
// expect: free 2
// expect: last change 1, long enough for the heap
// expect: change 2, long enough for the heap
class Pool {
  rows: string[] = ["row one, long enough for the heap"];
  frees: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  first(): Ref<string> {
    return this.pool.rows[0]!;
  }
  size(): usize {
    return this.pool.rows.length;
  }
  row(): Row {
    return new Row(this.pool.rows);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.frees++;
    console.log(`free ${this.pool.frees}`);
    this.pool.rows = [`change ${this.pool.frees}, long enough for the heap`];
  }
}
class Row {
  constructor(public rows: Ref<string[]>) {}
  first(): Ref<string> {
    return this.rows[0]!;
  }
  [Symbol.dispose](): void {
    console.log(`row ${this.rows[0]}`);
  }
}
async function send(r: Ref<string>): Promise<string> {
  await sleep(1);
  return `sent ${r}`;
}
async function fail(r: Ref<string>): Promise<string> throws Error {
  await sleep(1);
  throw new Error(`${r}`);
}
async function tried(p: Mut<Pool>): Promise<string> {
  try {
    return await fail(p.acquire().first());
  } catch (e) {
    return `last ${e.message}`;
  }
}
async function main(): Promise<void> {
  let p = new Pool();
  try {
    await fail(p.acquire().first());
  } catch (e) {
    console.log(`caught ${e.message}`);
  }
  const r = await tried(p);
  console.log(r);
  console.log(p.rows[0]);
}

// case: awaited_call_given_a_disposed_part_cancelled
// expect: free 1
// expect: over
// expect: change 1, long enough for the heap
// expect: free 2
// expect: cleaned
// expect: change 2, long enough for the heap
// expect: done
class Pool {
  rows: string[] = ["row one, long enough for the heap"];
  frees: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  first(): Ref<string> {
    return this.pool.rows[0]!;
  }
  size(): usize {
    return this.pool.rows.length;
  }
  row(): Row {
    return new Row(this.pool.rows);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.frees++;
    console.log(`free ${this.pool.frees}`);
    this.pool.rows = [`change ${this.pool.frees}, long enough for the heap`];
  }
}
class Row {
  constructor(public rows: Ref<string[]>) {}
  first(): Ref<string> {
    return this.rows[0]!;
  }
  [Symbol.dispose](): void {
    console.log(`row ${this.rows[0]}`);
  }
}
async function send(r: Ref<string>): Promise<string> {
  await sleep(1);
  return `sent ${r}`;
}
async function slow(r: Ref<string>): Promise<void> {
  await sleep(400);
  console.log(r);
}
async function lose(p: Mut<Pool>): Promise<void> {
  await slow(p.acquire().first());
  console.log("never");
}
async function cleans(p: Mut<Pool>): Promise<void> {
  try {
    await slow(p.acquire().first());
  } finally {
    console.log("cleaned");
  }
}
async function main(): Promise<void> {
  let p = new Pool();
  await Promise.race([lose(p), sleep(2)]);
  console.log("over");
  console.log(p.rows[0]);
  await Promise.race([cleans(p), sleep(2)]);
  console.log(p.rows[0]);
  console.log("done");
}

// case: awaited_combinators_given_disposed_parts
// expect: free 1
// expect: free 1
// expect: sent row one, long enough for the heap, sent row one, long enough for the heap
// expect: free 2
// expect: free 2
// expect: sent change 1, long enough for the heap
class Pool {
  rows: string[] = ["row one, long enough for the heap"];
  frees: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  first(): Ref<string> {
    return this.pool.rows[0]!;
  }
  size(): usize {
    return this.pool.rows.length;
  }
  row(): Row {
    return new Row(this.pool.rows);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.frees++;
    console.log(`free ${this.pool.frees}`);
    this.pool.rows = [`change ${this.pool.frees}, long enough for the heap`];
  }
}
class Row {
  constructor(public rows: Ref<string[]>) {}
  first(): Ref<string> {
    return this.rows[0]!;
  }
  [Symbol.dispose](): void {
    console.log(`row ${this.rows[0]}`);
  }
}
async function send(r: Ref<string>): Promise<string> {
  await sleep(1);
  return `sent ${r}`;
}
async function late(r: Ref<string>): Promise<string> {
  await sleep(400);
  return `late ${r}`;
}
async function main(): Promise<void> {
  let p = new Pool();
  let q = new Pool();
  const both = await Promise.all([
    send(p.acquire().first()),
    send(q.acquire().first()),
  ]);
  console.log(`${both[0]}, ${both[1]}`);
  console.log(
    await Promise.race([send(p.acquire().first()), late(q.acquire().first())]),
  );
}

// case: awaited_call_given_a_choice_through_a_disposer
// expect: free 1
// expect: sent row one, long enough for the heap
// expect: sent other
class Pool {
  rows: string[] = ["row one, long enough for the heap"];
  frees: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  first(): Ref<string> {
    return this.pool.rows[0]!;
  }
  size(): usize {
    return this.pool.rows.length;
  }
  row(): Row {
    return new Row(this.pool.rows);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.frees++;
    console.log(`free ${this.pool.frees}`);
    this.pool.rows = [`change ${this.pool.frees}, long enough for the heap`];
  }
}
class Row {
  constructor(public rows: Ref<string[]>) {}
  first(): Ref<string> {
    return this.rows[0]!;
  }
  [Symbol.dispose](): void {
    console.log(`row ${this.rows[0]}`);
  }
}
async function send(r: Ref<string>): Promise<string> {
  await sleep(1);
  return `sent ${r}`;
}
async function main(): Promise<void> {
  let p = new Pool();
  const other = ["other"];
  for (const mine of [true, false])
    console.log(await send(mine ? p.acquire().first() : other[0]!));
}

// case: awaited_calls_in_a_loop_given_disposed_parts
// expect: free 1
// expect: sent row one, long enough for the heap
// expect: free 2
// expect: sent change 1, long enough for the heap
// expect: free 3
// expect: sent change 2, long enough for the heap
class Pool {
  rows: string[] = ["row one, long enough for the heap"];
  frees: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  first(): Ref<string> {
    return this.pool.rows[0]!;
  }
  size(): usize {
    return this.pool.rows.length;
  }
  row(): Row {
    return new Row(this.pool.rows);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.frees++;
    console.log(`free ${this.pool.frees}`);
    this.pool.rows = [`change ${this.pool.frees}, long enough for the heap`];
  }
}
class Row {
  constructor(public rows: Ref<string[]>) {}
  first(): Ref<string> {
    return this.rows[0]!;
  }
  [Symbol.dispose](): void {
    console.log(`row ${this.rows[0]}`);
  }
}
async function send(r: Ref<string>): Promise<string> {
  await sleep(1);
  return `sent ${r}`;
}
async function main(): Promise<void> {
  let p = new Pool();
  for (let i = 0; i < 3; i++) console.log(await send(p.acquire().first()));
}

// case: awaited_call_given_a_disposed_part_in_an_async_generator
// expect: free 1
// expect: sent row one, long enough for the heap
// expect: free 2
// expect: sent change 1, long enough for the heap
// expect: stopped
class Pool {
  rows: string[] = ["row one, long enough for the heap"];
  frees: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  first(): Ref<string> {
    return this.pool.rows[0]!;
  }
  size(): usize {
    return this.pool.rows.length;
  }
  row(): Row {
    return new Row(this.pool.rows);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.frees++;
    console.log(`free ${this.pool.frees}`);
    this.pool.rows = [`change ${this.pool.frees}, long enough for the heap`];
  }
}
class Row {
  constructor(public rows: Ref<string[]>) {}
  first(): Ref<string> {
    return this.rows[0]!;
  }
  [Symbol.dispose](): void {
    console.log(`row ${this.rows[0]}`);
  }
}
async function send(r: Ref<string>): Promise<string> {
  await sleep(1);
  return `sent ${r}`;
}
async function* sent(p: Mut<Pool>): AsyncGenerator<string> {
  for (let i = 0; i < 3; i++) yield await send(p.acquire().first());
}
async function main(): Promise<void> {
  let p = new Pool();
  for await (const s of sent(p)) {
    console.log(s);
    if (s.includes("change")) break;
  }
  console.log("stopped");
}

// case: awaited_call_given_a_disposed_part_made_by_a_macro
// expect: free 1
// expect: sent row one, long enough for the heap
class Pool {
  rows: string[] = ["row one, long enough for the heap"];
  frees: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  first(): Ref<string> {
    return this.pool.rows[0]!;
  }
  size(): usize {
    return this.pool.rows.length;
  }
  row(): Row {
    return new Row(this.pool.rows);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.frees++;
    console.log(`free ${this.pool.frees}`);
    this.pool.rows = [`change ${this.pool.frees}, long enough for the heap`];
  }
}
class Row {
  constructor(public rows: Ref<string[]>) {}
  first(): Ref<string> {
    return this.rows[0]!;
  }
  [Symbol.dispose](): void {
    console.log(`row ${this.rows[0]}`);
  }
}
async function send(r: Ref<string>): Promise<string> {
  await sleep(1);
  return `sent ${r}`;
}
macro function made(input: AstStmt): Ast[] {
  return [
    input,
    quote`
async function ${ident("quoted")}(p: Mut<Pool>): Promise<string> {
  return await send(p.acquire().first());
}`,
  ];
}
@made
function marked(): void {}
async function main(): Promise<void> {
  let p = new Pool();
  console.log(await quoted(p));
}

// case: awaited_call_given_a_disposed_part_disposer_panics
// expect: got row one, long enough for the heap
// panic: gone
class Pool {
  rows: string[] = ["row one, long enough for the heap"];
  frees: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  first(): Ref<string> {
    return this.pool.rows[0]!;
  }
  size(): usize {
    return this.pool.rows.length;
  }
  row(): Row {
    return new Row(this.pool.rows);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.frees++;
    console.log(`free ${this.pool.frees}`);
    this.pool.rows = [`change ${this.pool.frees}, long enough for the heap`];
  }
}
class Row {
  constructor(public rows: Ref<string[]>) {}
  first(): Ref<string> {
    return this.rows[0]!;
  }
  [Symbol.dispose](): void {
    console.log(`row ${this.rows[0]}`);
  }
}
async function send(r: Ref<string>): Promise<string> {
  await sleep(1);
  return `sent ${r}`;
}
class Bad {
  constructor(public rows: Ref<string[]>) {}
  first(): Ref<string> {
    return this.rows[0]!;
  }
  [Symbol.dispose](): void {
    panic("gone");
  }
}
async function got(r: Ref<string>): Promise<string> {
  await sleep(1);
  console.log(`got ${r}`);
  return `got ${r}`;
}
async function main(): Promise<void> {
  const rows = ["row one, long enough for the heap"];
  const s = await got(new Bad(rows).first());
  console.log(s);
}

// case: awaited_call_given_a_disposed_part_kept_after
// A future kept in a variable outlives the statement, and so the lease.
// error: error[E0203]
class Pool {
  rows: string[] = ["row one, long enough for the heap"];
  frees: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  first(): Ref<string> {
    return this.pool.rows[0]!;
  }
  size(): usize {
    return this.pool.rows.length;
  }
  row(): Row {
    return new Row(this.pool.rows);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.frees++;
    console.log(`free ${this.pool.frees}`);
    this.pool.rows = [`change ${this.pool.frees}, long enough for the heap`];
  }
}
class Row {
  constructor(public rows: Ref<string[]>) {}
  first(): Ref<string> {
    return this.rows[0]!;
  }
  [Symbol.dispose](): void {
    console.log(`row ${this.rows[0]}`);
  }
}
async function send(r: Ref<string>): Promise<string> {
  await sleep(1);
  return `sent ${r}`;
}
async function main(): Promise<void> {
  let p = new Pool();
  const h = send(p.acquire().first());
  console.log(await h);
}

// case: permit_in_disposerless_object_kept_across_await
// expect: held
// expect: free
class Slot {
  constructor(private _permit: Permit) {}
  n(): i64 {
    return 7;
  }
}
const g = shared({ sem: new Semaphore(1) });
async function alook(_n: i64): Promise<string> {
  await sleep(5);
  return g.sem.tryAcquire() === null ? "held" : "free";
}
async function main(): Promise<void> {
  console.log(await alook(new Slot(g.sem.tryAcquire()!).n()));
  console.log(g.sem.tryAcquire() === null ? "held" : "free");
}
