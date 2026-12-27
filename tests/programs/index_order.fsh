// case: index_after_a_choice
// expect: object
// expect: index 1
// expect: 11
// expect: object
// expect: index 2
// expect: 22
class Row {
  xs: i64[];
  constructor(n: i64) {
    this.xs = [n, n + 1, n + 2];
  }
}
function sure<L extends Lifetime>(a: Ref<Row, L>): Ref<Row, L> {
  console.log("object");
  return a;
}
function some<L extends Lifetime>(a: Ref<Row, L>, n: i64): Ref<Row, L> | null {
  console.log("object");
  return n > 5 ? null : a;
}
function at(n: usize): usize {
  console.log("index", n);
  return n;
}
function main(): void {
  const a = new Row(10);
  const b = new Row(20);
  for (const first of [true, false])
    console.log((first ? sure(a) : sure(b)).xs[first ? at(1) : at(2)]);
}

// case: index_after_a_checked_reference
// expect: object
// expect: index 1
// expect: 11
// expect: object
// panic: called `Option::unwrap()` on a `None` value
class Row {
  xs: i64[];
  constructor(n: i64) {
    this.xs = [n, n + 1, n + 2];
  }
}
function sure<L extends Lifetime>(a: Ref<Row, L>): Ref<Row, L> {
  console.log("object");
  return a;
}
function some<L extends Lifetime>(a: Ref<Row, L>, n: i64): Ref<Row, L> | null {
  console.log("object");
  return n > 5 ? null : a;
}
function at(n: usize): usize {
  console.log("index", n);
  return n;
}
function main(): void {
  const a = new Row(10);
  console.log(some(a, 1)!.xs[at(1)]);
  console.log(some(a, 9)!.xs[at(1)]);
}

// case: index_after_a_fallback
// expect: object
// expect: index 1
// expect: 11
// expect: object
// expect: object
// expect: index 1
// expect: 21
class Row {
  xs: i64[];
  constructor(n: i64) {
    this.xs = [n, n + 1, n + 2];
  }
}
function sure<L extends Lifetime>(a: Ref<Row, L>): Ref<Row, L> {
  console.log("object");
  return a;
}
function some<L extends Lifetime>(a: Ref<Row, L>, n: i64): Ref<Row, L> | null {
  console.log("object");
  return n > 5 ? null : a;
}
function at(n: usize): usize {
  console.log("index", n);
  return n;
}
function main(): void {
  const a = new Row(10);
  const b = new Row(20);
  console.log((some(a, 1) ?? sure(b)).xs[at(1)]);
  console.log((some(a, 9) ?? sure(b)).xs[at(1)]);
}

// case: index_after_a_call
// expect: object
// expect: index 1
// expect: 11
class Row {
  xs: i64[];
  constructor(n: i64) {
    this.xs = [n, n + 1, n + 2];
  }
}
function sure<L extends Lifetime>(a: Ref<Row, L>): Ref<Row, L> {
  console.log("object");
  return a;
}
function some<L extends Lifetime>(a: Ref<Row, L>, n: i64): Ref<Row, L> | null {
  console.log("object");
  return n > 5 ? null : a;
}
function at(n: usize): usize {
  console.log("index", n);
  return n;
}
function main(): void {
  const a = new Row(10);
  console.log(sure(a).xs[at(1)]);
}

// case: index_after_an_optional_link
// expect: object
// expect: index 1
// expect: 11
// expect: object
// expect: 0
class Row {
  xs: i64[];
  constructor(n: i64) {
    this.xs = [n, n + 1, n + 2];
  }
}
function sure<L extends Lifetime>(a: Ref<Row, L>): Ref<Row, L> {
  console.log("object");
  return a;
}
function some<L extends Lifetime>(a: Ref<Row, L>, n: i64): Ref<Row, L> | null {
  console.log("object");
  return n > 5 ? null : a;
}
function at(n: usize): usize {
  console.log("index", n);
  return n;
}
function main(): void {
  const a = new Row(10);
  console.log(some(a, 1)?.xs[at(1)] ?? 0);
  console.log(some(a, 9)?.xs[at(1)] ?? 0);
}

// case: indexes_run_outermost_first
// expect: index 1
// expect: index 2
// expect: 42
// expect: object
// expect: index 1
// expect: index 0
// expect: 7
type Held = { fixed: FixedArray<i64, 3>; bytes: Uint8Array; text: string; grid: i64[][] };
function made(n: i64): Held {
  return { fixed: [n, n + 1, n + 2], bytes: new Uint8Array([1, 2, 3]), text: "abc", grid: [[n], [n, 9]] };
}
function held<L extends Lifetime>(f: Ref<Held, L>): Ref<Held, L> {
  console.log("object");
  return f;
}
function at(n: usize): usize {
  console.log("index", n);
  return n;
}
function main(): void {
  const rows = [{ xs: [30, 31, 32] }, { xs: [40, 41, 42] }];
  console.log(rows[at(1)].xs[at(2)]);
  const a = made(7);
  console.log(held(a).grid[at(1)][at(0)]);
}

// case: index_into_each_kind_after_its_object
// expect: object
// expect: index 1
// expect: 8
// expect: object
// expect: index 2
// expect: 3
// expect: object
// expect: index 1
// expect: b
type Held = { fixed: FixedArray<i64, 3>; bytes: Uint8Array; text: string; grid: i64[][] };
function made(n: i64): Held {
  return { fixed: [n, n + 1, n + 2], bytes: new Uint8Array([1, 2, 3]), text: "abc", grid: [[n], [n, 9]] };
}
function held<L extends Lifetime>(f: Ref<Held, L>): Ref<Held, L> {
  console.log("object");
  return f;
}
function at(n: usize): usize {
  console.log("index", n);
  return n;
}
function main(): void {
  const a = made(7);
  const b = made(1);
  const first = a.text.length === 3;
  console.log((first ? held(a) : held(b)).fixed[at(1)]);
  console.log((first ? held(a) : held(b)).bytes[at(2)]);
  console.log((first ? held(a) : held(b)).text[at(1)]);
}

// case: index_after_a_choice_holding_a_cell
// expect: choice
// expect: index 1
// expect: 11
// expect: choice
// expect: index 0
// expect: 20
class Row {
  xs: i64[];
  hits: Cell<i64> = new Cell(0);
  constructor(n: i64) {
    this.xs = [n, n + 1, n + 2];
  }
}
function first(yes: boolean): boolean {
  console.log("choice");
  return yes;
}
function at(n: usize): usize {
  console.log("index", n);
  return n;
}
function main(): void {
  const a = new Row(10);
  const b = new Row(20);
  console.log((first(true) ? a : b).xs[at(1)]);
  console.log((first(false) ? a : b).xs[at(0)]);
}

// case: index_growing_what_its_object_is_in
// error: cannot mutably lend 'rows' while 'rows' is lent to the read of
class Row {
  xs: i64[];
  constructor(n: i64) {
    this.xs = [n, n + 1, n + 2];
  }
}
function grow(rows: Mut<Row[]>): usize {
  for (let i = 0; i < 100; i++) rows.push(new Row(i));
  return 1;
}
function pick<L extends Lifetime>(rows: Ref<Row[], L>): Ref<Row, L> {
  return rows[0];
}
function main(): void {
  let rows = [new Row(10)];
  console.log(pick(rows).xs[grow(rows)]);
}

// case: index_growing_the_array_of_a_plain_path
// expect: 11
class Row {
  xs: i64[];
  constructor(n: i64) {
    this.xs = [n, n + 1, n + 2];
  }
}
function grow(rows: Mut<Row[]>): usize {
  for (let i = 0; i < 100; i++) rows.push(new Row(i));
  return 1;
}
function pick<L extends Lifetime>(rows: Ref<Row[], L>): Ref<Row, L> {
  return rows[0];
}
function main(): void {
  let rows = [new Row(10)];
  console.log(rows[0].xs[grow(rows)]);
}

// case: field_read_through_an_optional_reference
// expect: 2
// expect: 0
// expect: 8
// expect: 2
class Pile {
  xs: i64[] = [7, 8];
  hits: Cell<i64> = new Cell(0);
}
class Row {
  pile: Pile = new Pile();
}
function find<L extends Lifetime>(rows: Ref<Row[], L>, i: usize): Ref<Row, L> | null {
  return i < rows.length ? rows[i] : null;
}
function main(): void {
  const rows = [new Row(), new Row()];
  console.log(find(rows, 1)?.pile.xs.length ?? 0);
  console.log(find(rows, 5)?.pile.xs.length ?? 0);
  console.log(find(rows, 1)?.pile.xs[1] ?? 0);
  const row = find(rows, 0);
  console.log(row?.pile.xs.length ?? 0);
}

// case: index_leaves_what_its_object_owns
// expect: aaaaaaaa0
// expect: aaaaaaaa0
// expect: bbbbbbbb1
// expect: cccccccc1
// expect: bbbbbbbb1
type Row = { xs: string[]; grid: string[][] };
function made(n: i64): Row {
  const xs = ["a".repeat(8) + `${n}`, "b".repeat(8) + `${n}`];
  return { xs, grid: [["d"], ["c".repeat(8) + `${n}`]] };
}
function at(n: usize): usize {
  return n;
}
function main(): void {
  const rows = [made(0), made(1)];
  for (let i = 0; i < 2; i++) console.log((rows.at(9) ?? rows[0]).xs[at(0)]);
  console.log((rows.length > 1 ? rows[1] : made(2)).xs[at(1)]);
  console.log((rows.length > 5 ? rows[1] : made(1)).grid[at(1)][at(0)]);
  console.log(rows[1].xs[1]);
}

// case: index_after_an_optional_link_runs_once
// expect: k1
// expect: 4
// expect: k1
// expect: k0
// expect: 3
// expect: 1
// expect: -1
type Part = { ns: i64[] };
type Whole = { parts: Part[]; rows: i64[][] };
function k(n: i64): usize {
  console.log("k" + n);
  return n as usize;
}
function main(): void {
  const q: { w: Whole | null } = {
    w: { parts: [{ ns: [1, 2] }, { ns: [3, 4] }], rows: [[1, 2], [3, 4]] },
  };
  console.log(q.w?.parts[k(1)].ns[1] ?? -1);
  console.log(q.w?.rows[k(1)][k(0)] ?? -1);
  let left = [1, 0];
  const n = q.w?.parts[(left.pop() ?? 9) as usize].ns[1] ?? -1;
  console.log(left.length);
  const none: { w: Whole | null } = { w: null };
  console.log(none.w?.parts[k(1)].ns[1] ?? -n + 1);
}

// case: index_that_changes_what_a_choice_gave
// error: cannot mutably lend 'rows' while 'rows' is lent to the read of
class Row {
  names: string[] = ["a" + "b", "c" + "d"];
}
function add(rows: Mut<Row[]>): usize {
  for (let i = 0; i < 60; i++) rows.push(new Row());
  return 1;
}
function main(): void {
  let rows = [new Row(), new Row()];
  let other = [new Row()];
  const first = rows.length === 2;
  console.log((first ? rows : other)[0].names[add(rows)]);
}

// case: index_that_changes_what_a_choice_gave_a_fixed_array_of
// error: cannot mutably lend 'rows' while 'rows[...]' is lent to the read of
class Row {
  hits: Cell<i64> = new Cell(0);
  ns: FixedArray<i64, 3> = [1, 2, 3];
}
function add(rows: Mut<Row[]>): usize {
  for (let i = 0; i < 60; i++) rows.push(new Row());
  return 1;
}
function main(): void {
  let rows = [new Row(), new Row()];
  const first = rows.length === 2;
  console.log((first ? rows[0] : rows[1]).ns[add(rows)]);
}

// case: index_that_empties_what_a_default_was_for
// error: cannot mutably lend 'h' while 'h.row' is lent to the read of
class Row {
  ns: i64[] = [1, 2, 3];
}
function clear(h: Mut<{ row: Row | null }>): usize {
  h.row = null;
  return 1;
}
function main(): void {
  let h: { row: Row | null } = { row: new Row() };
  console.log((h.row ?? new Row()).ns[clear(h)]);
}

// case: index_that_changes_what_a_match_gave
// error: cannot mutably lend 'rows' while 'rows[...]' is lent to the read of
class Row {
  ns: i64[] = [1, 2, 3];
}
function add(rows: Mut<Row[]>): usize {
  for (let i = 0; i < 60; i++) rows.push(new Row());
  return 1;
}
function main(): void {
  let rows = [new Row(), new Row()];
  const spare = new Row();
  console.log(match (rows.length) { case 2 => rows[0], case _ => spare }.ns[add(rows)]);
}

// case: index_that_empties_the_option_its_array_is_in
// error: cannot mutably lend 'h' while 'h.row' is lent to the read of 'h.row!.ns[...]'
class Row {
  ns: i64[] = [1, 2, 3];
}
function clear(h: Mut<{ row: Row | null }>): usize {
  h.row = null;
  return 1;
}
function main(): void {
  let h: { row: Row | null } = { row: new Row() };
  console.log(h.row!.ns[clear(h)]);
}

// case: index_that_empties_the_option_a_chain_reads
// error: cannot mutably lend 'h' while 'h.row' is lent to the read of
class Row {
  ns: i64[] = [1, 2, 3];
}
function clear(h: Mut<{ row: Row | null }>): usize {
  h.row = null;
  return 1;
}
function main(): void {
  let h: { row: Row | null } = { row: new Row() };
  console.log(h.row?.ns[clear(h)] ?? 0);
}

// case: index_that_replaces_what_an_optional_call_gave
// error: is lent to the read of
class Row {
  bytes: Uint8Array = new Uint8Array([1, 2, 3]);
}
class Rows {
  all: Row[] = [new Row(), new Row()];
  maybe(k: usize): Ref<Row> | null {
    return k < this.all.length ? this.all[k] : null;
  }
}
function replace(r: Mut<Rows>): usize {
  r.all = [new Row(), new Row()];
  return 1;
}
function main(): void {
  let rows = new Rows();
  console.log(rows.maybe(0)?.bytes[replace(rows)] ?? 0);
}

// case: index_that_changes_nothing_its_array_is_read_through
// expect: 2 1
// expect: 2 2
// expect: 9 3
class Row {
  ns: i64[] = [1, 2, 3];
}
function count(n: Mut<i64[]>): usize {
  n.push(1);
  return 1;
}
function main(): void {
  let h: { row: Row | null } = { row: new Row() };
  let rows = [new Row(), new Row()];
  let n: i64[] = [];
  const a = h.row!.ns[count(n)];
  console.log(a, n.length);
  const b = (n.length === 1 ? rows : [new Row()])[0].ns[count(n)];
  console.log(b, n.length);
  rows[0].ns[count(n)] = 9;
  console.log(rows[0].ns[1], n.length);
}

// case: index_before_an_optional_index_runs_once
// expect: k1
// expect: k0
// expect: 6
// expect: pick
// expect: k1
// expect: 2
// expect: next
// expect: k1
// expect: 8
// expect: made
// expect: k0
// expect: 1
// expect: 8 1
// expect: 1
// expect: 2
// expect: 9
class Hit {
  n: Cell<i64> = new Cell(0);
  add(): i64 {
    this.n.set(this.n.get() + 1);
    return this.n.get();
  }
}
class Grid {
  xs: i64[] | null = [1, 2];
  rows: (i64[] | null)[] = [[5, 6], [6, 8]];
  hits: (Hit[] | null)[] = [[new Hit()]];
  at: usize = 0;
  get next(): Ref<Grid> {
    console.log("next");
    return this;
  }
  step(this: Mut<this>): usize {
    this.at += 1;
    return this.at;
  }
  read(this: Mut<this>): i64 {
    return this.rows[this.step()]?.[1] ?? 0;
  }
}
function pick<L extends Lifetime>(g: Ref<Grid, L>): Ref<Grid, L> {
  console.log("pick");
  return g;
}
function made(): Grid {
  console.log("made");
  return new Grid();
}
function k(n: usize): usize {
  console.log("k" + n);
  return n;
}
function swap(g: Mut<Grid>): usize {
  g.rows[0] = [9];
  return 0;
}
function main(): void {
  let g = new Grid();
  console.log(g.rows[k(1)]?.[k(0)] ?? -1);
  console.log(pick(g).xs?.[k(1)] ?? -1);
  console.log(g.next.rows[1]?.[k(1)] ?? -1);
  console.log(made().xs?.[k(0)] ?? -1);
  console.log(g.read(), g.at);
  const zero: usize = g.at - 1;
  console.log(g.hits[zero]?.[zero].add() ?? -1);
  console.log(g.hits[zero]?.[zero].add() ?? -1);
  console.log(g.rows[swap(g)]?.[0] ?? -1);
}

// case: indexes_run_in_order_across_a_check
// expect: k1
// expect: k0
// expect: 3
// expect: k0
// expect: k1
// expect: 7
type Pair = FixedArray<i64, 2>;
function k(n: usize): usize {
  console.log("k" + n);
  return n;
}
function main(): void {
  const rows: (Pair | null)[] = [null, [3, 4]];
  console.log(rows[k(1)]![k(0)]);
  const mixed: (Pair | string)[] = [[6, 7], "a"];
  console.log((mixed[k(0)] as Pair)[k(1)]);
}

// case: index_that_changes_what_an_assignment_gave
// error: cannot mutably lend 's' while 's' is lent to the read of '(...)[...]' for this call; take the index into a 'const' first
function cut(xs: Mut<string[]>): usize {
  xs = ["c".repeat(30)];
  return 0;
}
function main(): void {
  let s = ["a".repeat(30)];
  console.log((s = ["b".repeat(30)])[cut(s)]);
}

// case: index_that_changes_a_field_of_what_an_assignment_gave
// error: is lent to the read of '(...).names[...]' for this call; take the index into a 'const' first
class Row {
  names: string[] = ["a".repeat(30)];
}
function reset(h: Mut<{ row: Row }>): usize {
  h.row = new Row();
  return 0;
}
function main(): void {
  let h = { row: new Row() };
  console.log((h.row = new Row()).names[reset(h)]);
}

// case: index_that_moves_its_array
// error: 'xs[...]' can't be used here because 'xs' was moved
function last(xs: string[]): usize {
  let mine = xs;
  mine.push("c");
  return 1;
}
function main(): void {
  const xs = ["a".repeat(30), "b".repeat(30)];
  console.log(xs[last(xs)]);
}

// case: index_that_moves_what_holds_its_fixed_array
// error: 'p.f[...]' can't be used here because 'p' was moved
type Pair = { f: FixedArray<string, 2> };
function take(p: Pair): usize {
  let mine = p;
  mine.f[0] = "z";
  return 1;
}
function main(): void {
  let p: Pair = { f: ["a".repeat(30), "b".repeat(30)] };
  console.log(p.f[take(p)]);
}
