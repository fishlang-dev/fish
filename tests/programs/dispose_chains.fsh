// case: chain_of_disposers_kept
// expect: finalized select 1 row one, long enough for the heap
// expect: released
// expect: 8 1
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  log: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  touch(this: Mut<this>): usize {
    this.rows = [];
    return 0;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  prepare(sql: string): Statement {
    return new Statement(this.pool.rows[0], sql);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
class Statement {
  constructor(
    public row: Ref<string>,
    public sql: string,
  ) {}
  bind(value: string): Statement {
    return new Statement(this.row, `${this.sql} ${value}`);
  }
  text(): Ref<string> {
    return this.row;
  }
  run(): usize {
    return this.sql.length;
  }
  fail(): usize throws Error {
    throw new Error(`no ${this.sql}`);
  }
  [Symbol.dispose](): void {
    console.log("finalized", this.sql, this.row);
  }
}
function main(): void {
  let pool = new Pool();
  const n = pool.acquire().prepare("select 1").run();
  console.log(n, pool.rows.length);
}
// case: chain_of_disposers_used_at_once
// expect: finalized a b c row one, long enough for the heap
// expect: finalized a b row one, long enough for the heap
// expect: finalized a row one, long enough for the heap
// expect: released
// expect: 5
// expect: row one, long enough for the heap
// expect: finalized d row one, long enough for the heap
// expect: released
// expect: 1
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  log: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  touch(this: Mut<this>): usize {
    this.rows = [];
    return 0;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  prepare(sql: string): Statement {
    return new Statement(this.pool.rows[0], sql);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
class Statement {
  constructor(
    public row: Ref<string>,
    public sql: string,
  ) {}
  bind(value: string): Statement {
    return new Statement(this.row, `${this.sql} ${value}`);
  }
  text(): Ref<string> {
    return this.row;
  }
  run(): usize {
    return this.sql.length;
  }
  fail(): usize throws Error {
    throw new Error(`no ${this.sql}`);
  }
  [Symbol.dispose](): void {
    console.log("finalized", this.sql, this.row);
  }
}
function main(): void {
  let pool = new Pool();
  const n = pool.acquire().prepare("a").bind("b").bind("c").run();
  console.log(n);
  pool = new Pool();
  console.log(pool.acquire().prepare("d").text());
  console.log(pool.rows.length);
}
// case: chain_of_disposers_through_a_field_and_a_mut
// expect: finalized a row one, long enough for the heap
// expect: released
// expect: 1
// expect: finalized b row one, long enough for the heap
// expect: released
// expect: 1
// expect: finalized c released
// expect: released
// expect: finalized c released
// expect: released
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  log: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  touch(this: Mut<this>): usize {
    this.rows = [];
    return 0;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  prepare(sql: string): Statement {
    return new Statement(this.pool.rows[0], sql);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
class Statement {
  constructor(
    public row: Ref<string>,
    public sql: string,
  ) {}
  bind(value: string): Statement {
    return new Statement(this.row, `${this.sql} ${value}`);
  }
  text(): Ref<string> {
    return this.row;
  }
  run(): usize {
    return this.sql.length;
  }
  fail(): usize throws Error {
    throw new Error(`no ${this.sql}`);
  }
  [Symbol.dispose](): void {
    console.log("finalized", this.sql, this.row);
  }
}
class Store {
  pool: Pool = new Pool();
  count(this: Mut<this>): usize {
    return this.pool.acquire().prepare("a").run();
  }
}

function count(pool: Mut<Pool>): usize {
  return pool.acquire().prepare("b").run();
}

function main(): void {
  let store = new Store();
  console.log(store.count());
  let pool = new Pool();
  console.log(count(pool));
  for (let i = 0; i < 2; i++) pool.acquire().prepare("c").run();
}
// case: chain_of_disposers_thrown_out_of
// expect: finalized a b row one, long enough for the heap
// expect: finalized a row one, long enough for the heap
// expect: released
// expect: caught no a b
// expect: 1
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  log: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  touch(this: Mut<this>): usize {
    this.rows = [];
    return 0;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  prepare(sql: string): Statement {
    return new Statement(this.pool.rows[0], sql);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
class Statement {
  constructor(
    public row: Ref<string>,
    public sql: string,
  ) {}
  bind(value: string): Statement {
    return new Statement(this.row, `${this.sql} ${value}`);
  }
  text(): Ref<string> {
    return this.row;
  }
  run(): usize {
    return this.sql.length;
  }
  fail(): usize throws Error {
    throw new Error(`no ${this.sql}`);
  }
  [Symbol.dispose](): void {
    console.log("finalized", this.sql, this.row);
  }
}
function main(): void {
  let pool = new Pool();
  try {
    const n = pool.acquire().prepare("a").bind("b").fail();
    console.log(n);
  } catch (e) {
    console.log("caught", e.message);
  }
  console.log(pool.rows.length);
}
// case: chain_of_disposers_beside_a_change
// error: error[E0203]: cannot mutably lend 'pool' while a temporary borrows 'pool' mutably and is used later
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  log: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  touch(this: Mut<this>): usize {
    this.rows = [];
    return 0;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  prepare(sql: string): Statement {
    return new Statement(this.pool.rows[0], sql);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
class Statement {
  constructor(
    public row: Ref<string>,
    public sql: string,
  ) {}
  bind(value: string): Statement {
    return new Statement(this.row, `${this.sql} ${value}`);
  }
  text(): Ref<string> {
    return this.row;
  }
  run(): usize {
    return this.sql.length;
  }
  fail(): usize throws Error {
    throw new Error(`no ${this.sql}`);
  }
  [Symbol.dispose](): void {
    console.log("finalized", this.sql, this.row);
  }
}
function both(a: usize, b: usize): usize {
  return a + b;
}

function main(): void {
  let pool = new Pool();
  console.log(both(pool.acquire().prepare("a").run(), pool.touch()));
}
// case: chain_of_disposers_text_kept
// error: error[E0203]: 'pool' can't stay borrowed by 'held', since a value dropped before that borrow ends may change it
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  log: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  touch(this: Mut<this>): usize {
    this.rows = [];
    return 0;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  head(): { first: Ref<string>; n: usize } {
    return { first: this.pool.rows[0], n: this.pool.rows.length };
  }
  nested(): { a: { b: Ref<string> } } {
    return { a: { b: this.pool.rows[0] } };
  }
  all(): Ref<string>[] {
    return [this.pool.rows[0], this.pool.rows[1]];
  }
  text(): Ref<string> {
    return this.pool.rows[0];
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
class Keep {
  constructor(public r: Ref<string>) {}
}

function main(): void {
  let pool = new Pool();
  const held = new Keep(pool.acquire().text());
  console.log(held.r);
}
// case: destructured_out_of_a_disposer
// error: error[E0203]: 'pool' can't stay borrowed by '{ first, n }', since a value dropped before that borrow ends may change it
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  log: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  touch(this: Mut<this>): usize {
    this.rows = [];
    return 0;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  head(): { first: Ref<string>; n: usize } {
    return { first: this.pool.rows[0], n: this.pool.rows.length };
  }
  nested(): { a: { b: Ref<string> } } {
    return { a: { b: this.pool.rows[0] } };
  }
  all(): Ref<string>[] {
    return [this.pool.rows[0], this.pool.rows[1]];
  }
  text(): Ref<string> {
    return this.pool.rows[0];
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
function main(): void {
  let pool = new Pool();
  const { first, n } = pool.acquire().head();
  console.log(first, n);
}
// case: destructured_out_of_a_disposer_by_let
// error: error[E0203]: 'pool' can't stay borrowed by '{ first }', since a value dropped before that borrow ends may change it
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  log: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  touch(this: Mut<this>): usize {
    this.rows = [];
    return 0;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  head(): { first: Ref<string>; n: usize } {
    return { first: this.pool.rows[0], n: this.pool.rows.length };
  }
  nested(): { a: { b: Ref<string> } } {
    return { a: { b: this.pool.rows[0] } };
  }
  all(): Ref<string>[] {
    return [this.pool.rows[0], this.pool.rows[1]];
  }
  text(): Ref<string> {
    return this.pool.rows[0];
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
function main(): void {
  let pool = new Pool();
  let { first } = pool.acquire().head();
  console.log(first);
}
// case: destructured_out_of_a_disposer_nested
// error: error[E0203]: 'pool' can't stay borrowed by '{ a: { b } }', since a value dropped before that borrow ends may change it
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  log: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  touch(this: Mut<this>): usize {
    this.rows = [];
    return 0;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  head(): { first: Ref<string>; n: usize } {
    return { first: this.pool.rows[0], n: this.pool.rows.length };
  }
  nested(): { a: { b: Ref<string> } } {
    return { a: { b: this.pool.rows[0] } };
  }
  all(): Ref<string>[] {
    return [this.pool.rows[0], this.pool.rows[1]];
  }
  text(): Ref<string> {
    return this.pool.rows[0];
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
function main(): void {
  let pool = new Pool();
  const {
    a: { b },
  } = pool.acquire().nested();
  console.log(b);
}
// case: destructured_out_of_a_disposer_rest
// error: error[E0203]: 'pool' can't stay borrowed by '{ n, ...rest }', since a value dropped before that borrow ends may change it
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  log: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  touch(this: Mut<this>): usize {
    this.rows = [];
    return 0;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  head(): { first: Ref<string>; n: usize } {
    return { first: this.pool.rows[0], n: this.pool.rows.length };
  }
  nested(): { a: { b: Ref<string> } } {
    return { a: { b: this.pool.rows[0] } };
  }
  all(): Ref<string>[] {
    return [this.pool.rows[0], this.pool.rows[1]];
  }
  text(): Ref<string> {
    return this.pool.rows[0];
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
function main(): void {
  let pool = new Pool();
  const { n, ...rest } = pool.acquire().head();
  console.log(n, rest.first);
}
// case: destructured_array_out_of_a_disposer
// error: error[E0203]: 'pool' can't stay borrowed by '[a, ...rest]', since a value dropped before that borrow ends may change it
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  log: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  touch(this: Mut<this>): usize {
    this.rows = [];
    return 0;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  head(): { first: Ref<string>; n: usize } {
    return { first: this.pool.rows[0], n: this.pool.rows.length };
  }
  nested(): { a: { b: Ref<string> } } {
    return { a: { b: this.pool.rows[0] } };
  }
  all(): Ref<string>[] {
    return [this.pool.rows[0], this.pool.rows[1]];
  }
  text(): Ref<string> {
    return this.pool.rows[0];
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
function main(): void {
  let pool = new Pool();
  const [a, ...rest] = pool.acquire().all();
  console.log(a, rest.length);
}
// case: destructured_array_literal_out_of_a_disposer
// error: error[E0203]: 'pool' can't stay borrowed by '[a, b]', since a value dropped before that borrow ends may change it
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  log: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  touch(this: Mut<this>): usize {
    this.rows = [];
    return 0;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  head(): { first: Ref<string>; n: usize } {
    return { first: this.pool.rows[0], n: this.pool.rows.length };
  }
  nested(): { a: { b: Ref<string> } } {
    return { a: { b: this.pool.rows[0] } };
  }
  all(): Ref<string>[] {
    return [this.pool.rows[0], this.pool.rows[1]];
  }
  text(): Ref<string> {
    return this.pool.rows[0];
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
function main(): void {
  let pool = new Pool();
  const [a, b] = [pool.acquire().text(), 1];
  console.log(a, b);
}
// case: destructured_default_out_of_a_disposer
// error: error[E0203]: 'pool' can't stay borrowed by '[a, , b]', since a value dropped before that borrow ends may change it
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  log: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  touch(this: Mut<this>): usize {
    this.rows = [];
    return 0;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  head(): { first: Ref<string>; n: usize } {
    return { first: this.pool.rows[0], n: this.pool.rows.length };
  }
  nested(): { a: { b: Ref<string> } } {
    return { a: { b: this.pool.rows[0] } };
  }
  all(): Ref<string>[] {
    return [this.pool.rows[0], this.pool.rows[1]];
  }
  text(): Ref<string> {
    return this.pool.rows[0];
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
function main(): void {
  let pool = new Pool();
  const [a, , b = "none"] = [pool.acquire().text(), 1, "two"];
  console.log(a, b);
}
// case: destructured_instance_out_of_a_disposer
// error: error[E0203]: 'pool' can't stay borrowed by '{ r }', since a value dropped before that borrow ends may change it
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  log: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  touch(this: Mut<this>): usize {
    this.rows = [];
    return 0;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  head(): { first: Ref<string>; n: usize } {
    return { first: this.pool.rows[0], n: this.pool.rows.length };
  }
  nested(): { a: { b: Ref<string> } } {
    return { a: { b: this.pool.rows[0] } };
  }
  all(): Ref<string>[] {
    return [this.pool.rows[0], this.pool.rows[1]];
  }
  text(): Ref<string> {
    return this.pool.rows[0];
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
class Keep {
  constructor(public r: Ref<string>) {}
}

function main(): void {
  let pool = new Pool();
  const { r } = new Keep(pool.acquire().text());
  console.log(r);
}
// case: destructuring_assignment_out_of_a_disposer
// error: error[E0203]: 'pool' can't stay borrowed by a temporary, since a value dropped before that borrow ends may change it
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  log: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  touch(this: Mut<this>): usize {
    this.rows = [];
    return 0;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  head(): { first: Ref<string>; n: usize } {
    return { first: this.pool.rows[0], n: this.pool.rows.length };
  }
  nested(): { a: { b: Ref<string> } } {
    return { a: { b: this.pool.rows[0] } };
  }
  all(): Ref<string>[] {
    return [this.pool.rows[0], this.pool.rows[1]];
  }
  text(): Ref<string> {
    return this.pool.rows[0];
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
function main(): void {
  let pool = new Pool();
  const none = "none";
  let first: Ref<string> = none;
  ({ first } = pool.acquire().head());
  console.log(first);
}
// case: destructuring_array_assignment_out_of_a_disposer
// error: error[E0203]: 'pool' can't stay borrowed by a temporary, since a value dropped before that borrow ends may change it
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  log: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  touch(this: Mut<this>): usize {
    this.rows = [];
    return 0;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  head(): { first: Ref<string>; n: usize } {
    return { first: this.pool.rows[0], n: this.pool.rows.length };
  }
  nested(): { a: { b: Ref<string> } } {
    return { a: { b: this.pool.rows[0] } };
  }
  all(): Ref<string>[] {
    return [this.pool.rows[0], this.pool.rows[1]];
  }
  text(): Ref<string> {
    return this.pool.rows[0];
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
function main(): void {
  let pool = new Pool();
  const none = "none";
  let a: Ref<string> = none;
  let b: Ref<string> = none;
  [a, b] = [pool.acquire().text(), none];
  console.log(a, b);
}
// case: destructured_number_out_of_a_disposer
// expect: released
// expect: 2
// expect: released
// expect: 1
// expect: released
// expect: row one, long enough for the heap 2
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  log: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  touch(this: Mut<this>): usize {
    this.rows = [];
    return 0;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  head(): { first: Ref<string>; n: usize } {
    return { first: this.pool.rows[0], n: this.pool.rows.length };
  }
  nested(): { a: { b: Ref<string> } } {
    return { a: { b: this.pool.rows[0] } };
  }
  all(): Ref<string>[] {
    return [this.pool.rows[0], this.pool.rows[1]];
  }
  text(): Ref<string> {
    return this.pool.rows[0];
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
function show({ first, n }: { first: Ref<string>; n: usize }): string {
  return `${first} ${n}`;
}

function main(): void {
  let pool = new Pool();
  const { n } = pool.acquire().head();
  console.log(n);
  let m: usize = 0;
  ({ n: m } = pool.acquire().head());
  console.log(m);
  let other = new Pool();
  const shown = show(other.acquire().head());
  console.log(shown);
}
// case: match_on_a_chain_of_disposers_awaits
// expect: arm 3
// expect: noted a 3
// expect: unpinned a 1
// expect: uses 1
// expect: noted b 3
// expect: unpinned b 1
// expect: caught stopped
// expect: noted c 3
// expect: unpinned c 1
// expect: end
class Bag {
  uses: i64 = 0;
  constructor(public name: string) {}
  pin(this: Mut<this>): Pin {
    return new Pin(this);
  }
}

class Pin {
  constructor(public bag: Mut<Bag>) {}
  note(value: i64): Note {
    return new Note(this.bag.name, value);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.bag.uses++;
    console.log("unpinned", this.bag.name, this.bag.uses);
  }
}

class Note {
  constructor(
    public name: Ref<string>,
    public value: i64,
  ) {}
  [Symbol.dispose](): void {
    console.log("noted", this.name, this.value);
  }
}

async function work(name: string, stop: boolean): Promise<void> throws Error {
  let bag = new Bag(name);
  match (bag.pin().note(3)) {
    case { value } => {
      await sleep(name === "c" ? 1000 : 1);
      if (stop) throw new Error("stopped");
      console.log("arm", value);
    },
  };
  console.log("uses", bag.uses);
}

async function main(): Promise<void> {
  for (const name of ["a", "b"]) {
    try {
      await work(name, name === "b");
    } catch (e) {
      console.log("caught", e.message);
    }
  }
  const task = spawn(work("c", false));
  await sleep(5);
  task.abort();
  await sleep(20);
  console.log("end");
}
// case: match_on_a_chain_of_disposers_yields
// expect: got 3
// expect: noted a 3
// expect: unpinned a 1
// expect: uses 1
// expect: got 3
// expect: noted a 3
// expect: unpinned a 1
// expect: end
class Bag {
  uses: i64 = 0;
  constructor(public name: string) {}
  pin(this: Mut<this>): Pin {
    return new Pin(this);
  }
}

class Pin {
  constructor(public bag: Mut<Bag>) {}
  note(value: i64): Note {
    return new Note(this.bag.name, value);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.bag.uses++;
    console.log("unpinned", this.bag.name, this.bag.uses);
  }
}

class Note {
  constructor(
    public name: Ref<string>,
    public value: i64,
  ) {}
  [Symbol.dispose](): void {
    console.log("noted", this.name, this.value);
  }
}

function* work(): Generator<i64> {
  let bag = new Bag("a");
  match (bag.pin().note(3)) {
    case { value } => {
      yield value;
    },
  };
  console.log("uses", bag.uses);
}

function main(): void {
  for (const n of work()) console.log("got", n);
  for (const n of work()) {
    console.log("got", n);
    break;
  }
  console.log("end");
}
// case: quoted_change_beside_a_temporary
// error: cannot mutably lend 'pool' while a temporary borrows 'pool.rows[...]'
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  n: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  wipe(this: Mut<this>): i64 {
    this.rows = [];
    return 1;
  }
  size(): i64 {
    return this.rows.length as i64;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  prepare(n: i64): Statement {
    return new Statement(this.pool.rows[0], n);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
class Statement {
  constructor(
    public row: Ref<string>,
    public n: i64,
  ) {}
  run(): i64 {
    return this.n;
  }
  [Symbol.dispose](): void {
    console.log("finalized", this.row);
  }
}
macro function made(input: AstStmt): Ast[] {
  return [
    input,
    quote`
function ${ident("quoted")}(): i64 {
  let pool = new Pool();
  const n = new Statement(pool.rows[0], 1).run() + pool.wipe();
  return n;
}`,
  ];
}
@made
function marked(): void {}
function main(): void {
  console.log(quoted());
}
// case: quoted_change_beside_a_temporary_in_an_array
// error: cannot mutably lend 'pool' while a temporary borrows 'pool.rows[...]'
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  n: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  wipe(this: Mut<this>): i64 {
    this.rows = [];
    return 1;
  }
  size(): i64 {
    return this.rows.length as i64;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  prepare(n: i64): Statement {
    return new Statement(this.pool.rows[0], n);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
class Statement {
  constructor(
    public row: Ref<string>,
    public n: i64,
  ) {}
  run(): i64 {
    return this.n;
  }
  [Symbol.dispose](): void {
    console.log("finalized", this.row);
  }
}
macro function made(input: AstStmt): Ast[] {
  return [
    input,
    quote`
function ${ident("quoted")}(): i64 {
  let pool = new Pool();
  const xs = [new Statement(pool.rows[0], 1).run(), pool.wipe()];
  return xs[0];
}`,
  ];
}
@made
function marked(): void {}
function main(): void {
  console.log(quoted());
}
// case: quoted_change_beside_a_temporary_in_a_condition
// error: cannot mutably lend 'pool' while a temporary borrows 'pool.rows[...]'
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  n: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  wipe(this: Mut<this>): i64 {
    this.rows = [];
    return 1;
  }
  size(): i64 {
    return this.rows.length as i64;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  prepare(n: i64): Statement {
    return new Statement(this.pool.rows[0], n);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
class Statement {
  constructor(
    public row: Ref<string>,
    public n: i64,
  ) {}
  run(): i64 {
    return this.n;
  }
  [Symbol.dispose](): void {
    console.log("finalized", this.row);
  }
}
macro function made(input: AstStmt): Ast[] {
  return [
    input,
    quote`
function ${ident("quoted")}(): i64 {
  let pool = new Pool();
  if (new Statement(pool.rows[0], 1).run() === pool.wipe()) {
    return 1;
  }
  return 2;
}`,
  ];
}
@made
function marked(): void {}
function main(): void {
  console.log(quoted());
}
// case: quoted_change_beside_a_temporary_in_an_assignment
// error: cannot mutably lend 'pool' while a temporary borrows 'pool.rows[...]'
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  n: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  wipe(this: Mut<this>): i64 {
    this.rows = [];
    return 1;
  }
  size(): i64 {
    return this.rows.length as i64;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  prepare(n: i64): Statement {
    return new Statement(this.pool.rows[0], n);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
class Statement {
  constructor(
    public row: Ref<string>,
    public n: i64,
  ) {}
  run(): i64 {
    return this.n;
  }
  [Symbol.dispose](): void {
    console.log("finalized", this.row);
  }
}
macro function made(input: AstStmt): Ast[] {
  return [
    input,
    quote`
function ${ident("quoted")}(): i64 {
  let pool = new Pool();
  let n: i64 = 0;
  n = new Statement(pool.rows[0], 1).run() + pool.wipe();
  return n;
}`,
  ];
}
@made
function marked(): void {}
function main(): void {
  console.log(quoted());
}
// case: quoted_change_beside_a_chain
// error: cannot mutably lend 'pool' while a temporary borrows 'pool' mutably
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  n: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  wipe(this: Mut<this>): i64 {
    this.rows = [];
    return 1;
  }
  size(): i64 {
    return this.rows.length as i64;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  prepare(n: i64): Statement {
    return new Statement(this.pool.rows[0], n);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
class Statement {
  constructor(
    public row: Ref<string>,
    public n: i64,
  ) {}
  run(): i64 {
    return this.n;
  }
  [Symbol.dispose](): void {
    console.log("finalized", this.row);
  }
}
macro function made(input: AstStmt): Ast[] {
  return [
    input,
    quote`
function ${ident("quoted")}(): i64 {
  let pool = new Pool();
  const n = pool.acquire().prepare(1).run() + pool.wipe();
  return n;
}`,
  ];
}
@made
function marked(): void {}
function main(): void {
  console.log(quoted());
}
// case: quoted_change_beside_a_chain_in_an_array
// error: cannot mutably lend 'pool' while a temporary borrows 'pool' mutably
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  n: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  wipe(this: Mut<this>): i64 {
    this.rows = [];
    return 1;
  }
  size(): i64 {
    return this.rows.length as i64;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  prepare(n: i64): Statement {
    return new Statement(this.pool.rows[0], n);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
class Statement {
  constructor(
    public row: Ref<string>,
    public n: i64,
  ) {}
  run(): i64 {
    return this.n;
  }
  [Symbol.dispose](): void {
    console.log("finalized", this.row);
  }
}
macro function made(input: AstStmt): Ast[] {
  return [
    input,
    quote`
function ${ident("quoted")}(): i64 {
  let pool = new Pool();
  const xs = [pool.acquire().prepare(1).run(), pool.wipe()];
  return xs[0];
}`,
  ];
}
@made
function marked(): void {}
function main(): void {
  console.log(quoted());
}
// case: quoted_change_beside_a_chain_in_a_condition
// error: cannot mutably lend 'pool' while a temporary borrows 'pool' mutably
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  n: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  wipe(this: Mut<this>): i64 {
    this.rows = [];
    return 1;
  }
  size(): i64 {
    return this.rows.length as i64;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  prepare(n: i64): Statement {
    return new Statement(this.pool.rows[0], n);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
class Statement {
  constructor(
    public row: Ref<string>,
    public n: i64,
  ) {}
  run(): i64 {
    return this.n;
  }
  [Symbol.dispose](): void {
    console.log("finalized", this.row);
  }
}
macro function made(input: AstStmt): Ast[] {
  return [
    input,
    quote`
function ${ident("quoted")}(): i64 {
  let pool = new Pool();
  if (pool.acquire().prepare(1).run() === pool.wipe()) {
    return 1;
  }
  return 2;
}`,
  ];
}
@made
function marked(): void {}
function main(): void {
  console.log(quoted());
}
// case: quoted_change_beside_a_chain_in_an_assignment
// error: cannot mutably lend 'pool' while a temporary borrows 'pool' mutably
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  n: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  wipe(this: Mut<this>): i64 {
    this.rows = [];
    return 1;
  }
  size(): i64 {
    return this.rows.length as i64;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  prepare(n: i64): Statement {
    return new Statement(this.pool.rows[0], n);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
class Statement {
  constructor(
    public row: Ref<string>,
    public n: i64,
  ) {}
  run(): i64 {
    return this.n;
  }
  [Symbol.dispose](): void {
    console.log("finalized", this.row);
  }
}
macro function made(input: AstStmt): Ast[] {
  return [
    input,
    quote`
function ${ident("quoted")}(): i64 {
  let pool = new Pool();
  let n: i64 = 0;
  n = pool.acquire().prepare(1).run() + pool.wipe();
  return n;
}`,
  ];
}
@made
function marked(): void {}
function main(): void {
  console.log(quoted());
}
// case: quoted_chain_of_disposers
// expect: finalized row one, long enough for the heap
// expect: released
// expect: 2
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  n: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  wipe(this: Mut<this>): i64 {
    this.rows = [];
    return 1;
  }
  size(): i64 {
    return this.rows.length as i64;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  prepare(n: i64): Statement {
    return new Statement(this.pool.rows[0], n);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
class Statement {
  constructor(
    public row: Ref<string>,
    public n: i64,
  ) {}
  run(): i64 {
    return this.n;
  }
  [Symbol.dispose](): void {
    console.log("finalized", this.row);
  }
}
macro function made(input: AstStmt): Ast[] {
  return [
    input,
    quote`
function ${ident("quoted")}(): i64 {
  let pool = new Pool();
  const n = pool.acquire().prepare(1).run() + 1;
  return n;
}`,
  ];
}
@made
function marked(): void {}
function main(): void {
  console.log(quoted());
}
// case: quoted_return_of_a_temporary
// expect: finalized row one, long enough for the heap
// expect: 1
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  n: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  wipe(this: Mut<this>): i64 {
    this.rows = [];
    return 1;
  }
  size(): i64 {
    return this.rows.length as i64;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  prepare(n: i64): Statement {
    return new Statement(this.pool.rows[0], n);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
class Statement {
  constructor(
    public row: Ref<string>,
    public n: i64,
  ) {}
  run(): i64 {
    return this.n;
  }
  [Symbol.dispose](): void {
    console.log("finalized", this.row);
  }
}
macro function made(input: AstStmt): Ast[] {
  return [
    input,
    quote`
function ${ident("quoted")}(): i64 {
  let pool = new Pool();
  return new Statement(pool.rows[0], 1).run();
}`,
  ];
}
@made
function marked(): void {}
function main(): void {
  console.log(quoted());
}
// case: quoted_return_of_a_chain
// expect: finalized row one, long enough for the heap
// expect: released
// expect: 1
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  n: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  wipe(this: Mut<this>): i64 {
    this.rows = [];
    return 1;
  }
  size(): i64 {
    return this.rows.length as i64;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  prepare(n: i64): Statement {
    return new Statement(this.pool.rows[0], n);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
class Statement {
  constructor(
    public row: Ref<string>,
    public n: i64,
  ) {}
  run(): i64 {
    return this.n;
  }
  [Symbol.dispose](): void {
    console.log("finalized", this.row);
  }
}
macro function made(input: AstStmt): Ast[] {
  return [
    input,
    quote`
function ${ident("quoted")}(): i64 {
  let pool = new Pool();
  return pool.acquire().prepare(1).run();
}`,
  ];
}
@made
function marked(): void {}
function main(): void {
  console.log(quoted());
}
// case: chain_of_disposers_beside_a_read
// expect: finalized row one, long enough for the heap
// expect: released
// expect: 3
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  n: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  wipe(this: Mut<this>): i64 {
    this.rows = [];
    return 1;
  }
  size(): i64 {
    return this.rows.length as i64;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  prepare(n: i64): Statement {
    return new Statement(this.pool.rows[0], n);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
class Statement {
  constructor(
    public row: Ref<string>,
    public n: i64,
  ) {}
  run(): i64 {
    return this.n;
  }
  [Symbol.dispose](): void {
    console.log("finalized", this.row);
  }
}
function main(): void {
  let pool = new Pool();
  const n = pool.acquire().prepare(1).run() + pool.size();
  console.log(n);
}
// case: chain_of_disposers_assigned_to_a_field
// expect: finalized row one, long enough for the heap
// expect: released
// expect: 1 1
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  n: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  wipe(this: Mut<this>): i64 {
    this.rows = [];
    return 1;
  }
  size(): i64 {
    return this.rows.length as i64;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  prepare(n: i64): Statement {
    return new Statement(this.pool.rows[0], n);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
class Statement {
  constructor(
    public row: Ref<string>,
    public n: i64,
  ) {}
  run(): i64 {
    return this.n;
  }
  [Symbol.dispose](): void {
    console.log("finalized", this.row);
  }
}
function main(): void {
  let pool = new Pool();
  pool.n = pool.acquire().prepare(1).run();
  console.log(pool.n, pool.rows.length);
}
// case: chain_of_disposers_assigned_to_what_it_borrows
// error: cannot change 'pool.rows' while a temporary borrows 'pool' mutably
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  n: i64 = 0;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
  wipe(this: Mut<this>): i64 {
    this.rows = [];
    return 1;
  }
  size(): i64 {
    return this.rows.length as i64;
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  prepare(n: i64): Statement {
    return new Statement(this.pool.rows[0], n);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    console.log("released");
  }
}
class Statement {
  constructor(
    public row: Ref<string>,
    public n: i64,
  ) {}
  run(): i64 {
    return this.n;
  }
  [Symbol.dispose](): void {
    console.log("finalized", this.row);
  }
}
function main(): void {
  let pool = new Pool();
  pool.rows = [`${pool.acquire().prepare(1).run()}`];
  console.log(pool.rows.length);
}
// case: loop_over_changed_array
// error: 'pool.rows' can't stay borrowed by a 'for...of' loop, since a value dropped before that borrow ends may change it
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  grid: string[][] = [["cell one, long enough for the heap", "cell two"]];
  names: Map<string, i64> = new Map([["name one, long enough for the heap", 1]]);
  tags: Set<string> = new Set(["tag one, long enough for the heap"]);
  word: string = "ok";
  n: i64 = 2;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  size(): usize {
    return 0;
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    this.pool.grid = [["released"]];
    this.pool.names = new Map();
    this.pool.tags = new Set();
    console.log("released");
  }
}
function pick<T>(n: usize, from: Ref<T>): Ref<T> {
  return from;
}
function find<T>(n: usize, from: Ref<T>): Ref<T> | null {
  return n === 9 ? null : from;
}
function main(): void {
  let pool = new Pool();
  for (const row of pick(pool.acquire().size(), pool.rows)) console.log(row);
}
// case: loop_over_changed_map
// error: 'pool.names' can't stay borrowed by a 'for...of' loop, since a value dropped before that borrow ends may change it
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  grid: string[][] = [["cell one, long enough for the heap", "cell two"]];
  names: Map<string, i64> = new Map([["name one, long enough for the heap", 1]]);
  tags: Set<string> = new Set(["tag one, long enough for the heap"]);
  word: string = "ok";
  n: i64 = 2;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  size(): usize {
    return 0;
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    this.pool.grid = [["released"]];
    this.pool.names = new Map();
    this.pool.tags = new Set();
    console.log("released");
  }
}
function pick<T>(n: usize, from: Ref<T>): Ref<T> {
  return from;
}
function find<T>(n: usize, from: Ref<T>): Ref<T> | null {
  return n === 9 ? null : from;
}
function main(): void {
  let pool = new Pool();
  for (const [name, n] of pick(pool.acquire().size(), pool.names))
    console.log(name, n);
}
// case: loop_over_changed_set
// error: 'pool.tags' can't stay borrowed by a 'for...of' loop, since a value dropped before that borrow ends may change it
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  grid: string[][] = [["cell one, long enough for the heap", "cell two"]];
  names: Map<string, i64> = new Map([["name one, long enough for the heap", 1]]);
  tags: Set<string> = new Set(["tag one, long enough for the heap"]);
  word: string = "ok";
  n: i64 = 2;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  size(): usize {
    return 0;
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    this.pool.grid = [["released"]];
    this.pool.names = new Map();
    this.pool.tags = new Set();
    console.log("released");
  }
}
function pick<T>(n: usize, from: Ref<T>): Ref<T> {
  return from;
}
function find<T>(n: usize, from: Ref<T>): Ref<T> | null {
  return n === 9 ? null : from;
}
function main(): void {
  let pool = new Pool();
  for (const tag of pick(pool.acquire().size(), pool.tags)) console.log(tag);
}
// case: loop_over_changed_field
// error: 'pool' can't stay borrowed by a 'for...of' loop, since a value dropped before that borrow ends may change it
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  grid: string[][] = [["cell one, long enough for the heap", "cell two"]];
  names: Map<string, i64> = new Map([["name one, long enough for the heap", 1]]);
  tags: Set<string> = new Set(["tag one, long enough for the heap"]);
  word: string = "ok";
  n: i64 = 2;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  size(): usize {
    return 0;
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    this.pool.grid = [["released"]];
    this.pool.names = new Map();
    this.pool.tags = new Set();
    console.log("released");
  }
}
function pick<T>(n: usize, from: Ref<T>): Ref<T> {
  return from;
}
function find<T>(n: usize, from: Ref<T>): Ref<T> | null {
  return n === 9 ? null : from;
}
function main(): void {
  let pool = new Pool();
  for (const row of pick(pool.acquire().size(), pool).rows) console.log(row);
}
// case: loop_over_changed_element
// error: 'pool.grid[...]' can't stay borrowed by a 'for...of' loop, since a value dropped before that borrow ends may change it
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  grid: string[][] = [["cell one, long enough for the heap", "cell two"]];
  names: Map<string, i64> = new Map([["name one, long enough for the heap", 1]]);
  tags: Set<string> = new Set(["tag one, long enough for the heap"]);
  word: string = "ok";
  n: i64 = 2;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  size(): usize {
    return 0;
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    this.pool.grid = [["released"]];
    this.pool.names = new Map();
    this.pool.tags = new Set();
    console.log("released");
  }
}
function pick<T>(n: usize, from: Ref<T>): Ref<T> {
  return from;
}
function find<T>(n: usize, from: Ref<T>): Ref<T> | null {
  return n === 9 ? null : from;
}
function main(): void {
  let pool = new Pool();
  for (const cell of pool.grid[pool.acquire().size()]) console.log(cell);
}
// case: loop_over_changed_present_value
// error: 'pool.rows' can't stay borrowed by a 'for...of' loop, since a value dropped before that borrow ends may change it
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  grid: string[][] = [["cell one, long enough for the heap", "cell two"]];
  names: Map<string, i64> = new Map([["name one, long enough for the heap", 1]]);
  tags: Set<string> = new Set(["tag one, long enough for the heap"]);
  word: string = "ok";
  n: i64 = 2;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  size(): usize {
    return 0;
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    this.pool.grid = [["released"]];
    this.pool.names = new Map();
    this.pool.tags = new Set();
    console.log("released");
  }
}
function pick<T>(n: usize, from: Ref<T>): Ref<T> {
  return from;
}
function find<T>(n: usize, from: Ref<T>): Ref<T> | null {
  return n === 9 ? null : from;
}
function main(): void {
  let pool = new Pool();
  for (const row of find(pool.acquire().size(), pool.rows)!) console.log(row);
}
// case: loop_over_changed_fallback
// error: 'pool.rows' can't stay borrowed by a 'for...of' loop, since a value dropped before that borrow ends may change it
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  grid: string[][] = [["cell one, long enough for the heap", "cell two"]];
  names: Map<string, i64> = new Map([["name one, long enough for the heap", 1]]);
  tags: Set<string> = new Set(["tag one, long enough for the heap"]);
  word: string = "ok";
  n: i64 = 2;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  size(): usize {
    return 0;
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    this.pool.grid = [["released"]];
    this.pool.names = new Map();
    this.pool.tags = new Set();
    console.log("released");
  }
}
function pick<T>(n: usize, from: Ref<T>): Ref<T> {
  return from;
}
function find<T>(n: usize, from: Ref<T>): Ref<T> | null {
  return n === 9 ? null : from;
}
function main(): void {
  let pool = new Pool();
  for (const row of find(pool.acquire().size(), pool.rows) ?? pool.rows)
    console.log(row);
}
// case: loop_over_changed_nested
// error: 'pool.rows' can't stay borrowed by a 'for...of' loop, since a value dropped before that borrow ends may change it
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  grid: string[][] = [["cell one, long enough for the heap", "cell two"]];
  names: Map<string, i64> = new Map([["name one, long enough for the heap", 1]]);
  tags: Set<string> = new Set(["tag one, long enough for the heap"]);
  word: string = "ok";
  n: i64 = 2;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  size(): usize {
    return 0;
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    this.pool.grid = [["released"]];
    this.pool.names = new Map();
    this.pool.tags = new Set();
    console.log("released");
  }
}
function pick<T>(n: usize, from: Ref<T>): Ref<T> {
  return from;
}
function find<T>(n: usize, from: Ref<T>): Ref<T> | null {
  return n === 9 ? null : from;
}
function main(): void {
  let pool = new Pool();
  outer: for (const n of [1, 2])
    for (const row of pick(pool.acquire().size(), pool.rows)) {
      console.log(n, row);
      break outer;
    }
}
// case: loop_over_changed_in_generator
// error: 'pool.rows' can't stay borrowed by a 'for...of' loop, since a value dropped before that borrow ends may change it
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  grid: string[][] = [["cell one, long enough for the heap", "cell two"]];
  names: Map<string, i64> = new Map([["name one, long enough for the heap", 1]]);
  tags: Set<string> = new Set(["tag one, long enough for the heap"]);
  word: string = "ok";
  n: i64 = 2;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  size(): usize {
    return 0;
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    this.pool.grid = [["released"]];
    this.pool.names = new Map();
    this.pool.tags = new Set();
    console.log("released");
  }
}
function pick<T>(n: usize, from: Ref<T>): Ref<T> {
  return from;
}
function find<T>(n: usize, from: Ref<T>): Ref<T> | null {
  return n === 9 ? null : from;
}
function* walk(pool: Mut<Pool>): Generator<string> {
  for (const row of pick(pool.acquire().size(), pool.rows)) yield row;
}
function main(): void {
  let pool = new Pool();
  for (const row of walk(pool)) console.log(row);
}
// case: loop_over_changed_delegated
// error: 'pool.rows' can't stay borrowed by a 'for...of' loop, since a value dropped before that borrow ends may change it
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  grid: string[][] = [["cell one, long enough for the heap", "cell two"]];
  names: Map<string, i64> = new Map([["name one, long enough for the heap", 1]]);
  tags: Set<string> = new Set(["tag one, long enough for the heap"]);
  word: string = "ok";
  n: i64 = 2;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  size(): usize {
    return 0;
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    this.pool.grid = [["released"]];
    this.pool.names = new Map();
    this.pool.tags = new Set();
    console.log("released");
  }
}
function pick<T>(n: usize, from: Ref<T>): Ref<T> {
  return from;
}
function find<T>(n: usize, from: Ref<T>): Ref<T> | null {
  return n === 9 ? null : from;
}
function* walk(pool: Mut<Pool>): Generator<string> {
  yield* pick(pool.acquire().size(), pool.rows);
}
function main(): void {
  let pool = new Pool();
  for (const row of walk(pool)) console.log(row);
}
// case: loop_over_changed_by_chain
// error: 'pool.rows' can't stay borrowed by a 'for...of' loop, since a value dropped before that borrow ends may change it
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  grid: string[][] = [["cell one, long enough for the heap", "cell two"]];
  names: Map<string, i64> = new Map([["name one, long enough for the heap", 1]]);
  tags: Set<string> = new Set(["tag one, long enough for the heap"]);
  word: string = "ok";
  n: i64 = 2;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  prepare(): Statement {
    return new Statement(this.pool.rows[0]);
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    this.pool.grid = [["released"]];
    this.pool.names = new Map();
    this.pool.tags = new Set();
    console.log("released");
  }
}
function pick<T>(n: usize, from: Ref<T>): Ref<T> {
  return from;
}
function find<T>(n: usize, from: Ref<T>): Ref<T> | null {
  return n === 9 ? null : from;
}
class Statement {
  constructor(public row: Ref<string>) {}
  size(): usize {
    return 0;
  }
  [Symbol.dispose](): void {
    console.log("finalized", this.row);
  }
}
function main(): void {
  let pool = new Pool();
  for (const row of pick(pool.acquire().prepare().size(), pool.rows))
    console.log(row);
}
// case: loop_beside_disposers_of_other_values
// expect: released
// expect: own one
// expect: released
// expect: 4
// expect: released
// expect: o
// expect: k
// expect: own one 3
// expect: read 2
// expect: row one, long enough for the heap
// expect: row two
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  grid: string[][] = [["cell one, long enough for the heap", "cell two"]];
  names: Map<string, i64> = new Map([["name one, long enough for the heap", 1]]);
  tags: Set<string> = new Set(["tag one, long enough for the heap"]);
  word: string = "ok";
  n: i64 = 2;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  size(): usize {
    return 0;
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    this.pool.grid = [["released"]];
    this.pool.names = new Map();
    this.pool.tags = new Set();
    console.log("released");
  }
}
function pick<T>(n: usize, from: Ref<T>): Ref<T> {
  return from;
}
function find<T>(n: usize, from: Ref<T>): Ref<T> | null {
  return n === 9 ? null : from;
}
class Reader {
  constructor(public pool: Ref<Pool>) {}
  size(): usize {
    return 0;
  }
  [Symbol.dispose](): void {
    console.log("read", this.pool.n);
  }
}
class Counter {
  constructor(public pool: Mut<Pool>) {}
  size(): usize {
    return 0;
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.n += 1;
  }
}
function main(): void {
  let pool = new Pool();
  let other = new Pool();
  const own = ["own one"];
  for (const row of pick(pool.acquire().size(), own)) console.log(row);
  for (const n of own.map((o) => o.length - 3 + pool.acquire().size()))
    console.log(n);
  for (const c of pick(other.acquire().size(), other.word)) console.log(c);
  for (const row of pick(new Counter(other).size(), own)) console.log(row, other.n);
  pool = new Pool();
  for (const row of pick(new Reader(pool).size(), pool.rows)) console.log(row);
}
// case: loop_over_copies_beside_disposers
// expect: released
// expect: row one, long enough for the heap
// expect: row two
// expect: released
// expect: name one, long enough for the heap
// expect: 1
class Pool {
  rows: string[] = ["row one, long enough for the heap", "row two"];
  grid: string[][] = [["cell one, long enough for the heap", "cell two"]];
  names: Map<string, i64> = new Map([["name one, long enough for the heap", 1]]);
  tags: Set<string> = new Set(["tag one, long enough for the heap"]);
  word: string = "ok";
  n: i64 = 2;
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  size(): usize {
    return 0;
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["released"];
    this.pool.grid = [["released"]];
    this.pool.names = new Map();
    this.pool.tags = new Set();
    console.log("released");
  }
}
function pick<T>(n: usize, from: Ref<T>): Ref<T> {
  return from;
}
function find<T>(n: usize, from: Ref<T>): Ref<T> | null {
  return n === 9 ? null : from;
}
class Reader {
  constructor(public pool: Ref<Pool>) {}
  size(): usize {
    return 0;
  }
  [Symbol.dispose](): void {
    console.log("read", this.pool.n);
  }
}
class Counter {
  constructor(public pool: Mut<Pool>) {}
  size(): usize {
    return 0;
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.n += 1;
  }
}
function main(): void {
  let pool = new Pool();
  for (const row of [...pick(pool.acquire().size(), pool.rows)])
    console.log(row);
  pool = new Pool();
  for (const name of [...pick(pool.acquire().size(), pool.names).keys()])
    console.log(name);
  console.log(pool.rows.length);
}
// case: loop_over_fixed_array_beside_disposer
// expect: 2
class Pool {
  pair: FixedArray<string, 2> = ["one, long enough for the heap", "two"];
  acquire(this: Mut<this>): Lease {
    return new Lease(this);
  }
}
class Lease {
  constructor(public pool: Mut<Pool>) {}
  size(): usize {
    return 0;
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.pair = ["three, long enough for the heap", "four"];
  }
}
function pick<T>(_n: usize, from: Ref<T>): Ref<T> {
  return from;
}
function main(): void {
  let pool = new Pool();
  let seen = 0;
  for (const word of pick(pool.acquire().size(), pool.pair))
    if (word.length > 0) seen++;
  console.log(seen);
}
// case: unused_result_of_an_optional_call_dropped
// expect: drop a+
// expect: drop a
// expect: --
// expect: drop own
// expect: --
// expect: drop b++
// expect: drop b+
// expect: drop b
// expect: --
// expect: drop dyn
// expect: --
// expect: drop q+
// expect: drop l+
// expect: drop l
// expect: end
// expect: drop q
class Res {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  next(): Res {
    return new Res(this.name + "+");
  }
  self(this: Own<this>): this {
    return this;
  }
  names(): string[] {
    return [this.name];
  }
  [Symbol.dispose](this: Mut<this>): void {
    console.log("drop " + this.name);
  }
}
interface Maker {
  make(): Res;
}
class Dynamic implements Maker {
  make(): Res {
    return new Res("dyn");
  }
}
function res(k: i64, name: string): Res | null {
  return k > 0 ? new Res(name) : null;
}
function maker(k: i64): Dyn<Maker> | null {
  return k > 0 ? new Dynamic() : null;
}
function main(): void {
  res(1, "a")?.next();
  res(0, "a")?.next();
  console.log("--");
  res(1, "own")?.self();
  console.log("--");
  res(1, "b")?.next().next();
  console.log("--");
  maker(1)?.make();
  console.log("--");
  const q = res(1, "q");
  q?.next();
  q?.names();
  [1].forEach((k) => {
    res(k, "l")?.next();
  });
  console.log("end");
}
