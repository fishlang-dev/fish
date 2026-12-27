// case: loop_over_a_part_of_object_changed
// error: error[E0203]: cannot change 'pool.rows' while a 'for...of' loop borrows 'pool.rows' and is used later
class Pool {
  rows: string[] = [
    "row one, long enough for the heap",
    "row two, long enough for the heap",
  ];
}

class Holder {
  constructor(public rows: Ref<string[]>) {}
}

type Held = { rows: Ref<string[]>; n: i64 };

function last<T>(_n: i64, value: Ref<T>): Ref<T> {
  return value;
}

function main() {
  let pool = new Pool();
  for (const row of { rows: last(1, pool.rows) }.rows) {
    console.log(row);
    pool.rows = ["changed"];
  }
}
// case: loop_over_a_part_of_array_changed
// error: error[E0203]: cannot change 'pool.rows' while a 'for...of' loop borrows 'pool.rows' and is used later
class Pool {
  rows: string[] = [
    "row one, long enough for the heap",
    "row two, long enough for the heap",
  ];
}

class Holder {
  constructor(public rows: Ref<string[]>) {}
}

type Held = { rows: Ref<string[]>; n: i64 };

function last<T>(_n: i64, value: Ref<T>): Ref<T> {
  return value;
}

function main() {
  let pool = new Pool();
  for (const row of [last(1, pool.rows)][0]!) {
    console.log(row);
    pool.rows = ["changed"];
  }
}
// case: loop_over_a_part_of_nested_literal_changed
// error: error[E0203]: cannot change 'pool.rows' while a 'for...of' loop borrows 'pool.rows' and is used later
class Pool {
  rows: string[] = [
    "row one, long enough for the heap",
    "row two, long enough for the heap",
  ];
}

class Holder {
  constructor(public rows: Ref<string[]>) {}
}

type Held = { rows: Ref<string[]>; n: i64 };

function last<T>(_n: i64, value: Ref<T>): Ref<T> {
  return value;
}

function main() {
  let pool = new Pool();
  for (const row of { a: { rows: last(1, pool.rows) } }.a.rows) {
    console.log(row);
    pool.rows = ["changed"];
  }
}
// case: loop_over_a_part_of_instance_in_a_literal_changed
// error: error[E0203]: cannot change 'pool.rows' while a 'for...of' loop borrows 'pool.rows' and is used later
class Pool {
  rows: string[] = [
    "row one, long enough for the heap",
    "row two, long enough for the heap",
  ];
}

class Holder {
  constructor(public rows: Ref<string[]>) {}
}

type Held = { rows: Ref<string[]>; n: i64 };

function last<T>(_n: i64, value: Ref<T>): Ref<T> {
  return value;
}

function main() {
  let pool = new Pool();
  for (const row of [new Holder(last(1, pool.rows))][0]!.rows) {
    console.log(row);
    pool.rows = ["changed"];
  }
}
// case: loop_over_a_part_of_chosen_literal_changed
// error: error[E0203]: cannot change 'pool.rows' while a 'for...of' loop borrows 'pool.rows' and is used later
class Pool {
  rows: string[] = [
    "row one, long enough for the heap",
    "row two, long enough for the heap",
  ];
}

class Holder {
  constructor(public rows: Ref<string[]>) {}
}

type Held = { rows: Ref<string[]>; n: i64 };

function last<T>(_n: i64, value: Ref<T>): Ref<T> {
  return value;
}

function main() {
  let pool = new Pool();
  for (const row of (pool.rows.length > 1
    ? { rows: last(1, pool.rows) }
    : { rows: last(2, pool.rows) }
  ).rows) {
    console.log(row);
    pool.rows = ["changed"];
  }
}
// case: loop_over_a_part_of_optional_chain_changed
// error: error[E0203]: cannot change 'pool.rows' while a 'for...of' loop borrows 'pool.rows' and is used later
class Pool {
  rows: string[] = [
    "row one, long enough for the heap",
    "row two, long enough for the heap",
  ];
}

class Holder {
  constructor(public rows: Ref<string[]>) {}
}

type Held = { rows: Ref<string[]>; n: i64 };

function last<T>(_n: i64, value: Ref<T>): Ref<T> {
  return value;
}

function main() {
  let pool = new Pool();
  for (const row of ({ rows: last(1, pool.rows), n: 1 } as Held | null)
    ?.rows!) {
    console.log(row);
    pool.rows = ["changed"];
  }
}
// case: loop_over_a_part_of_fallback_changed
// error: error[E0203]: cannot change 'pool.rows' while a 'for...of' loop borrows 'pool.rows' and is used later
class Pool {
  rows: string[] = [
    "row one, long enough for the heap",
    "row two, long enough for the heap",
  ];
}

class Holder {
  constructor(public rows: Ref<string[]>) {}
}

type Held = { rows: Ref<string[]>; n: i64 };

function last<T>(_n: i64, value: Ref<T>): Ref<T> {
  return value;
}

function main() {
  let pool = new Pool();
  for (const row of (
    ({ rows: last(1, pool.rows), n: 1 } as Held | null) ?? {
      rows: last(2, pool.rows),
      n: 2,
    }
  ).rows) {
    console.log(row);
    pool.rows = ["changed"];
  }
}
// case: loop_over_a_part_of_a_variable_chosen_changed
// error: error[E0203]: cannot change 'pool.rows' while a 'for...of' loop borrows 'pool.rows' and is used later
class Pool {
  rows: string[] = [
    "row one, long enough for the heap",
    "row two, long enough for the heap",
  ];
}

class Holder {
  constructor(public rows: Ref<string[]>) {}
}

type Held = { rows: Ref<string[]>; n: i64 };

function last<T>(_n: i64, value: Ref<T>): Ref<T> {
  return value;
}

function main() {
  let pool = new Pool();
  const a: Held = { rows: pool.rows, n: 1 };
  const b: Held = { rows: pool.rows, n: 2 };
  for (const row of (a.n > b.n ? a : b).rows) {
    console.log(row);
    pool.rows = ["changed"];
  }
}
// case: loop_over_a_part_of_a_literal_changed_in_a_generator
// error: error[E0203]: cannot change 'pool.rows' while a 'for...of' loop borrows 'pool.rows' and is used later
class Pool {
  rows: string[] = [
    "row one, long enough for the heap",
    "row two, long enough for the heap",
  ];
}

class Holder {
  constructor(public rows: Ref<string[]>) {}
}

type Held = { rows: Ref<string[]>; n: i64 };

function last<T>(_n: i64, value: Ref<T>): Ref<T> {
  return value;
}

function* each(pool: Mut<Pool>): Generator<i64> {
  for (const row of { rows: last(1, pool.rows) }.rows) {
    yield 1;
    pool.rows = ["changed"];
    console.log(row);
  }
}

function main() {
  let pool = new Pool();
  for (const n of each(pool)) console.log(n);
}
// case: loop_over_a_part_of_a_literal_changed_past_an_await
// error: error[E0203]: cannot change 'pool.rows' while a 'for...of' loop borrows 'pool.rows' and is used later
class Pool {
  rows: string[] = [
    "row one, long enough for the heap",
    "row two, long enough for the heap",
  ];
}

class Holder {
  constructor(public rows: Ref<string[]>) {}
}

type Held = { rows: Ref<string[]>; n: i64 };

function last<T>(_n: i64, value: Ref<T>): Ref<T> {
  return value;
}

async function main(): Promise<void> {
  let pool = new Pool();
  for (const row of { rows: last(1, pool.rows) }.rows) {
    await sleep(1);
    console.log(row);
    pool.rows = ["changed"];
  }
}
// case: loop_over_a_part_of_a_literal_beside_a_disposer
// error: error[E0203]: 'pool.rows' can't stay borrowed by a 'for...of' loop, since a value dropped before that borrow ends may change it
// error: keep it to the end of the block with 'using', as in 'using t = ...;'
class Pool {
  rows: string[] = [
    "row one, long enough for the heap",
    "row two, long enough for the heap",
  ];
  lease(this: Mut<this>): Lease {
    return new Lease(this);
  }
}

class Lease {
  constructor(public pool: Mut<Pool>) {}
  count(): i64 {
    return 1;
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.pool.rows = ["changed"];
  }
}

function last<T>(_n: i64, value: Ref<T>): Ref<T> {
  return value;
}

function main() {
  let pool = new Pool();
  for (const row of { rows: last(pool.lease().count(), pool.rows) }.rows)
    console.log(row);
}
// case: argument_part_of_a_literal_changed_by_a_later_one
// error: error[E0203]: cannot mutably lend 'pool' while 'pool.rows' is lent to 'show' for this call
class Pool {
  rows: string[] = [
    "row one, long enough for the heap",
    "row two, long enough for the heap",
  ];
}

class Holder {
  constructor(public rows: Ref<string[]>) {}
}

type Held = { rows: Ref<string[]>; n: i64 };

function last<T>(_n: i64, value: Ref<T>): Ref<T> {
  return value;
}

function change(pool: Mut<Pool>): i64 {
  pool.rows = ["changed"];
  return 1;
}

function show(row: Ref<string>, n: i64): string {
  return `${row} ${n}`;
}

function main() {
  let pool = new Pool();
  console.log(show({ rows: last(1, pool.rows) }.rows[0]!, change(pool)));
}
// case: parts_of_literals_holding_references
// expect: row one, long enough for the heap
// expect: row two, long enough for the heap
// expect: 7 1
// expect: changed
class Pool {
  rows: string[] = [
    "row one, long enough for the heap",
    "row two, long enough for the heap",
  ];
}

class Holder {
  constructor(public rows: Ref<string[]>) {}
}

type Held = { rows: Ref<string[]>; n: i64 };

function last<T>(_n: i64, value: Ref<T>): Ref<T> {
  return value;
}

function change(pool: Mut<Pool>): i64 {
  pool.rows = ["changed"];
  return 1;
}

function show(a: i64, b: i64): string {
  return `${a} ${b}`;
}

function main() {
  let pool = new Pool();
  for (const row of { rows: last(1, pool.rows) }.rows) console.log(row);
  console.log(show({ rows: last(1, pool.rows), n: 7 }.n, change(pool)));
  console.log(pool.rows[0]);
}
