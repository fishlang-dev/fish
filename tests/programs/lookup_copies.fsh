// A change through what a lookup gives, as at() or a Map's get(), would reach a copy of what is held,
// so it is refused, and a change below a shared reference is refused wherever that came from.
// case: lookup_at_lent_by_reference
// error: can't lend this mutably through 'at()', which gives a copy
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function add(n: Mut<i64>): void {
  n += 1;
}
function bump(rows: Ref<Mark[]>): void {
  add(rows.at(0)!.n);
}
function main(): void {
  bump([new Mark()]);
}
// case: lookup_get_lent_by_reference
// error: can't lend this mutably through 'get()', which gives a copy
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function add(n: Mut<i64>): void {
  n += 1;
}
function bump(marks: Ref<Map<string, Mark>>): void {
  add(marks.get("a")!.n);
}
function main(): void {
  bump(new Map<string, Mark>([["a", new Mark()]]));
}
// case: lookup_at_lent
// error: can't lend this mutably through 'at()', which gives a copy
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function mark(m: Mut<Mark>): void {
  m.n += 1;
}
function main(): void {
  let rows = [new Mark()];
  mark(rows.at(0)!);
}
// case: lookup_at_element_lent
// error: can't lend this mutably through 'at()', which gives a copy
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function add(n: Mut<i64>): void {
  n += 1;
}
function main(): void {
  let rows = [new Mark()];
  add(rows.at(0)!.xs[0]);
}
// case: lookup_at_method
// error: 'inc' can change its object, and 'at()' gives a copy
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function main(): void {
  let rows = [new Mark()];
  rows.at(-1)!.inc();
}
// case: lookup_at_chained_method
// error: 'inc' can change its object, and 'at()' gives a copy
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function main(): void {
  let rows = [new Mark()];
  rows.at(0)?.inc();
}
// case: lookup_find_method
// error: 'inc' can change its object, and 'find()' gives a copy
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function main(): void {
  let rows = [new Mark()];
  rows.find((m) => m.n === 1)!.inc();
}
// case: lookup_find_last_lent
// error: can't lend this mutably through 'findLast()', which gives a copy
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function add(n: Mut<i64>): void {
  n += 1;
}
function main(): void {
  let rows = [new Mark()];
  add(rows.findLast((m) => m.n === 1)!.n);
}
// case: lookup_get_lent
// error: can't lend this mutably through 'get()', which gives a copy
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function add(n: Mut<i64>): void {
  n += 1;
}
function main(): void {
  let marks = new Map<string, Mark>([["a", new Mark()]]);
  add(marks.get("a")!.n);
}
// case: lookup_get_as
// error: can't lend this mutably through 'get()', which gives a copy
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function mark(m: Mut<Mark>): void {
  m.n += 1;
}
function main(): void {
  let marks = new Map<string, Mark>([["a", new Mark()]]);
  mark(marks.get("a") as Mark);
}
// case: lookup_get_or
// error: can't lend this mutably through 'get()', which gives a copy
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function mark(m: Mut<Mark>): void {
  m.n += 1;
}
function main(): void {
  let marks = new Map<string, Mark>([["a", new Mark()]]);
  mark(marks.get("a") ?? new Mark());
}
// case: lookup_get_method_in_value
// error: 'inc' can change its object, and 'get()' gives a copy
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function main(): void {
  let marks = new Map<string, Mark>([["a", new Mark()]]);
  console.log(marks.get("a")!.inc());
}
// case: lookup_get_number
// error: can't lend this mutably through 'get()', which gives a copy
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function add(n: Mut<i64>): void {
  n += 1;
}
function main(): void {
  let counts = new Map<string, i64>([["a", 1]]);
  add(counts.get("a")!);
}
// case: lookup_values_lent
// error: can't lend this mutably through 'values()', which gives a copy
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function mark(m: Mut<Mark>): void {
  m.n += 1;
}
function main(): void {
  let marks = new Map<string, Mark>([["a", new Mark()]]);
  mark(marks.values()[0]);
}
// case: lookup_slice_lent
// error: can't lend this mutably through 'slice()', which gives a copy
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function mark(m: Mut<Mark>): void {
  m.n += 1;
}
function main(): void {
  let rows = [new Mark()];
  mark(rows.slice()[0]);
}
// case: lookup_filter_method
// error: 'inc' can change its object, and 'filter()' gives a copy
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function main(): void {
  let rows = [new Mark()];
  rows.filter((m) => m.n === 1)[0].inc();
}
// case: lookup_spread_lent
// error: can't lend this mutably through '[...]', which gives a copy
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function mark(m: Mut<Mark>): void {
  m.n += 1;
}
function main(): void {
  let rows = [new Mark()];
  mark([...rows][0]);
}
// case: lookup_object_values_lent
// error: can't lend this mutably through 'values()', which gives a copy
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function mark(m: Mut<Mark>): void {
  m.n += 1;
}
function main(): void {
  let o = { a: new Mark() };
  mark(Object.values(o)[0]);
}
// case: lookup_array_from_lent
// error: can't lend this mutably through 'from()', which gives a copy
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function mark(m: Mut<Mark>): void {
  m.n += 1;
}
function main(): void {
  let rows = [new Mark()];
  mark(Array.from(rows)[0]);
}
// case: lookup_record_lent
// error: can't lend this mutably through '[key]', which gives a copy
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function add(n: Mut<i64>): void {
  n += 1;
}
function main(): void {
  let table: Record<string, Mark> = { a: new Mark() };
  add(table["a"]!.n);
}
// case: lookup_record_method
// error: 'inc' can change its object, and '[key]' gives a copy
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function main(): void {
  let table: Record<string, Mark> = { a: new Mark() };
  table["a"]!.inc();
}
// case: lookup_concurrent_get_lent
// error: can't lend this mutably through 'get()', which gives a copy
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function add(n: Mut<i64>): void {
  n += 1;
}
function main(): void {
  const marks = new ConcurrentMap<string, Mark>();
  marks.set("a", new Mark());
  add(marks.get("a")!.n);
}
// case: lookup_top_const
// error: 'inc' can change its object, and 'at()' gives a copy
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
const MARKS: Mark[] = [new Mark()];
function main(): void {
  MARKS.at(0)!.inc();
}
// case: top_const_element_method
// error: cannot call 'inc' on 'MARKS[0]' because 'MARKS' is a shared reference
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
const MARKS: Mark[] = [new Mark()];
function main(): void {
  MARKS[0].inc();
}
// case: top_const_element_lent
// error: cannot mutably borrow 'MARKS[0].n' because 'MARKS' is a shared reference
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function add(n: Mut<i64>): void {
  n += 1;
}
const MARKS: Mark[] = [new Mark()];
function main(): void {
  add(MARKS[0].n);
}
// case: top_const_field_lent
// error: cannot mutably borrow 'FIRST.n' because 'FIRST' is a shared reference
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function add(n: Mut<i64>): void {
  n += 1;
}
const FIRST: Mark = new Mark();
function main(): void {
  add(FIRST.n);
}
// case: getter_reference_lent
// error: because 'book.mark' is a shared reference
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function add(n: Mut<i64>): void {
  n += 1;
}
function mark(m: Mut<Mark>): void {
  m.n += 1;
}
class Book {
  own: Mark = new Mark();
  get mark(): Ref<Mark> {
    return this.own;
  }
}
function main(): void {
  const book = new Book();
  add(book.mark.n);
}
// case: getter_reference_looked_up
// error: 'inc' can change its object, and 'at()' gives a copy
class Mark {
  n: i64 = 1;
  inc(this: Mut<this>): void {
    this.n++;
  }
}
class Book {
  own: Mark[] = [new Mark()];
  get rows(): Ref<Mark[]> {
    return this.own;
  }
}
function main(): void {
  const book = new Book();
  book.rows.at(0)!.inc();
}
// case: lookup_below_a_returned_reference
// error: 'inc' can change its object, and 'at()' gives a copy
class Mark {
  n: i64 = 1;
  inc(this: Mut<this>): void {
    this.n++;
  }
}
class Row {
  marks: Mark[] = [new Mark()];
}
function pick(rows: Mut<Row[]>, i: usize): Mut<Row> | null {
  return i < rows.length ? rows[i] : null;
}
function main(): void {
  let rows = [new Row()];
  pick(rows, 0)!.marks.at(0)!.inc();
}
// case: lookup_below_an_optional_chain
// error: 'inc' can change its object, and 'at()' gives a copy
class Mark {
  n: i64 = 1;
  inc(this: Mut<this>): void {
    this.n++;
  }
}
class Row {
  marks: Mark[] = [new Mark()];
}
function pick(rows: Mut<Row[]>, i: usize): Mut<Row> | null {
  return i < rows.length ? rows[i] : null;
}
function main(): void {
  let rows = [new Row()];
  pick(rows, 0)?.marks.at(0)?.inc();
}
// case: change_below_a_returned_reference
// expect: 2
class Mark {
  n: i64 = 1;
  inc(this: Mut<this>): void {
    this.n++;
  }
}
class Row {
  marks: Mark[] = [new Mark()];
}
function pick(rows: Mut<Row[]>, i: usize): Mut<Row> | null {
  return i < rows.length ? rows[i] : null;
}
function main(): void {
  let rows = [new Row()];
  pick(rows, 0)!.marks[0].inc();
  console.log(rows[0].marks[0].n);
}
// case: lookup_statements_reach_the_map
// expect: 14 2 9
// expect: 3
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function main(): void {
  let marks = new Map<string, Mark>([["a", new Mark()]]);
  marks.get("a")!.twice = 20;
  marks.get("a")!.n += 2;
  marks.get("a")!.n++;
  marks.get("a")!.inc();
  marks.get("a")!.xs.push(4);
  marks.get("a")!.xs[0] = 9;
  const a = marks.get("a")!;
  console.log(a.n, a.xs.length, a.xs[0]);
  let nested = new Map<string, Mark[]>([["a", [new Mark()]]]);
  nested.get("a")![0].inc();
  nested.get("a")![0].n++;
  console.log(nested.get("a")![0].n);
}
// case: lookup_copy_in_a_let
// expect: 3 1
// expect: 2 2 1
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function add(n: Mut<i64>): void {
  n += 1;
}
function mark(m: Mut<Mark>): void {
  m.n += 1;
}
class Maker {
  make(): Mark {
    return new Mark();
  }
  get(_key: string): Mark {
    return new Mark();
  }
}
function fill(rows: Mut<Mark[]>): usize {
  rows.push(new Mark());
  return rows.length;
}
function main(): void {
  let rows = [new Mark()];
  let copy = rows.at(0)!;
  add(copy.n);
  mark(copy);
  console.log(copy.n, rows[0].n);
  // What a method makes, takes out or clones is the caller's own, and so is an array slice() makes.
  const maker = new Maker();
  maker.make().inc();
  const got = maker.get("a").inc();
  rows[0].clone().inc();
  console.log(got, fill(rows.slice()), rows.length);
  Array.from(rows, () => new Mark())[0].inc();
  rows.pop()!.inc();
}
// case: setter_through_a_shared_reference
// error: 'm' is a shared reference
class Mark {
  n: i64 = 1;
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function set(m: Ref<Mark>): void {
  m.twice = 8;
}
function main(): void {
  set(new Mark());
}
// case: setter_through_a_reference
// expect: 5 5 ab
class Mark {
  n: i64 = 1;
  xs: i64[] = [1];
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
  get twice(): i64 {
    return this.n * 2;
  }
  set twice(x: i64) {
    this.n = x / 2;
  }
}
function set(m: Mut<Mark>): void {
  m.twice = 8;
  m.twice += 2;
}
class Name {
  s: string = "a";
  get text(): string {
    return this.s;
  }
  set text(x: string) {
    this.s = x;
  }
}
function rename(n: Mut<Name>): void {
  n.text += "b";
}
function main(): void {
  let m = new Mark();
  set(m);
  let name = new Name();
  rename(name);
  let marks = new Map<string, Mark>([["a", new Mark()]]);
  marks.update("a", (v) => {
    v.twice = 10;
  });
  console.log(m.n, marks.get("a")!.n, name.s);
}

// case: lookup_upgraded_weak_lent
// error: cannot mutably borrow '(...)!.n' because '(...)!' is an 'Rc'
class Row {
  n: i64 = 1;
}
function add(n: Mut<i64>): void {
  n += 10;
}
function main(): void {
  const held = new Rc<Row>(new Row());
  const weak = held.downgrade();
  add(weak.upgrade()!.n);
  console.log(held.n);
}

// case: lookup_returned_rc_lent
// error: cannot mutably borrow '(...).n' because '(...)' is an 'Rc'
class Row {
  n: i64 = 1;
}
function add(n: Mut<i64>): void {
  n += 10;
}
function same(r: Ref<Rc<Row>>): Rc<Row> {
  return r.clone();
}
function main(): void {
  const held = new Rc<Row>(new Row());
  add(same(held).n);
  console.log(held.n);
}

// case: lookup_upgraded_weak_method
// error: cannot call 'grow' on '(...)!.pile' because '(...)!' is an 'Rc'
class Pile {
  n: i64 = 1;
  grow(this: Mut<this>): void {
    this.n += 10;
  }
}
class Row {
  pile: Pile = new Pile();
}
function main(): void {
  const held = new Rc<Row>(new Row());
  const weak = held.downgrade();
  weak.upgrade()!.pile.grow();
  console.log(held.pile.n);
}

// case: lookup_upgraded_weak_update
// expect: 11
class Row {
  n: i64 = 1;
}
function main(): void {
  const held = new Rc<Row>(new Row());
  const weak = held.downgrade();
  weak.upgrade()!.update((r) => {
    r.n += 10;
  });
  console.log(held.n);
}

// case: lookup_fresh_rows
// expect: 101 101 105 3 1
import { Database, RowError, SQLiteError, type SqlValue } from "bun:sqlite";
type Row = { id: i64; tags: string };
@derive(Json)
class Visit {
  id: i64 = 0;
  tags: string = "";
  next(this: Mut<this>): i64 {
    this.id++;
    return this.id;
  }
}
function up(row: Mut<Row>): i64 {
  row.id += 100;
  return row.id;
}
function widen(row: Mut<SqlValue[]>): usize {
  row.push(1);
  return row.length;
}
function main(): void throws SQLiteError | RowError {
  const db = new Database(":memory:");
  db.run("create table t (id integer, tags text)");
  const empty = db.query<Row>("select id, tags from t where id = 9");
  db.run("insert into t values (1, 'a')");
  const rows = db.query<Row>("select id, tags from t");
  const visits = db.query<Visit>("select id, tags from t");
  console.log(
    up(rows.get()!),
    up(rows.all()[0]),
    up(empty.get() ?? { id: 5, tags: "" }),
    widen(rows.values()[0]),
    visits.get()!.next() - 1,
  );
}

// case: lookup_sorted_map_lent
// error: can't lend this mutably through 'get()', which gives a copy
import { PersistentMap } from "std:collections";
class Row {
  n: i64 = 1;
}
function add(n: Mut<i64>): void {
  n += 10;
}
function main(): void {
  const rows = new PersistentMap<string, Row>().set("a", new Row());
  add(rows.get("a")!.n);
}

// case: lookup_tuple_element_named
// error: 'inc' can change its object, and 'at()' gives a copy
class Row {
  n: i64 = 1;
  inc(this: Mut<this>): void {
    this.n++;
  }
}
function main(): void {
  const pairs: [string, Row][] = [["a", new Row()]];
  pairs.at(0)![1].inc();
}

// case: lookup_entries_element_named
// error: 'inc' can change its object, and 'entries()' gives a copy
class Row {
  n: i64 = 1;
  inc(this: Mut<this>): void {
    this.n++;
  }
}
function main(): void {
  const rows = new Map<string, Row>([["a", new Row()]]);
  [...rows.entries()][0][1].inc();
}

// case: lookup_fixed_array_named
// error: 'inc' can change its object, and 'at()' gives a copy
class Row {
  n: i64 = 1;
  inc(this: Mut<this>): void {
    this.n++;
  }
}
function main(): void {
  const rows: FixedArray<Row, 2> = [new Row(), new Row()];
  rows.at(0)!.inc();
}

// case: lookup_record_advice
// error: put it in a 'let', call 'inc' on that, then store it back, as in 'r[key] = changed'
class Row {
  n: i64 = 1;
  inc(this: Mut<this>): void {
    this.n++;
  }
}
function main(): void {
  let rows: Record<string, Row> = { a: new Row() };
  const seen = rows["a"]!.inc();
}

// case: lookup_record_stored_back
// expect: 2
class Row {
  n: i64 = 1;
  inc(this: Mut<this>): void {
    this.n++;
  }
}
function main(): void {
  let rows: Record<string, Row> = { a: new Row() };
  let row = rows["a"]!;
  row.inc();
  rows["a"] = row;
  console.log(rows["a"]!.n);
}

// case: lookup_subclass_of_cache
// error: 'inc' can change its object, and 'get()' gives a copy
import { Cache } from "std:cache";
class Row {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Users<T> extends Cache<string, T> {
  tag: string = "u";
}
function main(): void {
  const users = new Users<Row>({ max: 5 });
  users.set("a", new Row());
  users.get("a")!.inc();
}

// case: lookup_subclass_of_concurrent_map_lent
// error: can't lend this mutably through 'get()', which gives a copy
class Row {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Users<T> extends ConcurrentMap<string, T> {
  tag: string = "u";
}
function mark(row: Mut<Row>): void {
  row.n = 9;
}
function main(): void {
  const users = new Users<Row>();
  users.set("a", new Row());
  mark(users.get("a")!);
}

// case: lookup_subclass_of_sorted_map
// error: 'inc' can change its object, and 'values()' gives a copy
import { SortedMap } from "std:collections";
class Row {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Users<T> extends SortedMap<i64, T> {
  tag: string = "u";
}
function main(): void {
  let users = new Users<Row>((a, b) => a - b);
  users.set(1, new Row());
  users.values()[0].inc();
}

// case: lookup_plain_subclass_of_concurrent_map
// error: 'inc' can change its object, and 'get()' gives a copy
class Row {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Users extends ConcurrentMap<string, Row> {
  tag: string = "u";
}
function main(): void {
  const users = new Users();
  users.set("a", new Row());
  users.get("a")!.inc();
}

// case: lookup_subclass_with_its_own_get
// expect: 2
class Row {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Users<T> extends ConcurrentMap<string, T> {
  tag: string = "u";
  get(key: string): Row | undefined {
    return new Row();
  }
}
function main(): void {
  const users = new Users<Row>();
  console.log(users.get("a")!.inc());
}

// case: lookup_or_set
// error: 'inc' can change its object, and 'getOrSet()' gives a copy
import { Cache } from "std:cache";
class Row {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
function main(): void {
  const rows = new Cache<string, Row>({ max: 5 });
  rows.getOrSet("a", () => new Row()).inc();
}

// case: lookup_sorted_map_keys
// error: 'inc' can change its object, and 'keys()' gives a copy
import { SortedMap } from "std:collections";
class Row {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
function main(): void {
  let rows = new SortedMap<Row, i64>((a, b) => a.n - b.n);
  rows.set(new Row(), 1);
  rows.keys()[0].inc();
}

// case: lookup_map_group_by
// error: 'inc' can change its object, and 'groupBy()' gives a copy
class Row {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
function main(): void {
  let rows = [new Row()];
  Map.groupBy(rows, (r) => r.n)
    .get(1)!
    .at(0)!
    .inc();
}

// case: lookup_object_group_by
// error: 'inc' can change its object, and '[key]' gives a copy
class Row {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
function main(): void {
  let rows = [new Row()];
  Object.groupBy(rows, (r) => `${r.n}`)["1"]![0].inc();
}

// case: lookup_element_sorted
// error: 'sort' can change its object, and 'at()' gives a copy
function main(): void {
  let rows = [[2, 1]];
  rows.at(0)!.sort();
}

// case: lookup_element_reversed
// error: 'reverse' can change its object, and 'find()' gives a copy
function main(): void {
  let rows = [[2, 1]];
  rows.find((r) => r.length > 1)!.reverse();
}

// case: lookup_new_array_sorted
// expect: 1 3 4 1 a 1 1
// expect: [ 3, 1 ]
function taken(): i64[] | null {
  return [2, 1];
}
function main(): void {
  const xs = [3, 1];
  let rows = [xs.clone()];
  const named = { b: 1, a: 2 };
  console.log(
    [...xs].sort()[0],
    xs.slice().sort()[1],
    xs.map((x) => x + 1).reverse()[1],
    xs.filter((x) => x > 0).sort()[0],
    Object.keys(named).sort()[0],
    rows.pop()!.sort()[0],
    (taken() ?? [2, 1]).sort()[0],
  );
  console.log(xs);
}

// case: lookup_sorted_copies
// expect: [ 1, 3 ] [ 1, 3 ] [ 1, 3 ] [ 1, 3 ] [ 1, 3 ]
// expect: [ 3, 1 ] [ 3, 1 ]
function main(): void {
  let rows = [[3, 1]];
  let byName = new Map<string, i64[]>([["a", [3, 1]]]);
  const first = rows.length > 0;
  console.log(
    rows.at(0)!.toSorted(),
    rows.find((r) => r.length > 1)!.toReversed(),
    (byName.get("a") ?? []).toSorted(),
    (first ? rows[0] : [2]).toSorted(),
    rows.at(0)!.slice().sort(),
  );
  console.log(rows[0], byName.get("a")!);
}

// case: lookup_default_sorted
// error: 'sort' can change its object, and 'get()' gives a copy
function main(): void {
  let byName = new Map<string, i64[]>([["a", [3, 1]]]);
  (byName.get("a") ?? []).sort();
}

// case: lookup_or_default_place_reversed
// error: can't call 'reverse' through '??', which would change a copy
function main(): void {
  let xs: i64[] | null = [3, 1];
  (xs ?? []).reverse();
}

// case: lookup_either_sorted
// error: can't call 'sort' through '?:', which would change a copy
function main(): void {
  let a = [3, 1];
  let b = [2, 1];
  (a.length > 1 ? a : b).sort();
}

// case: lookup_map_value_sorted_for_its_result
// error: 'sort' can change its object, and 'get()' gives a copy
function main(): void {
  let byName = new Map<string, i64[]>([["a", [3, 1]]]);
  const sorted = byName.get("a")!.sort();
  console.log(sorted, byName.get("a")!);
}

// case: lookup_map_value_part_reversed_for_its_result
// error: 'reverse' can change its object, and 'get()' gives a copy
class Book {
  rows: Map<string, { xs: i64[] }> = new Map([["a", { xs: [3, 1] }]]);
  turned(this: Mut<this>): i64[] {
    return this.rows.get("a")!.xs.reverse();
  }
}
function main(): void {
  let book = new Book();
  console.log(book.turned());
}

// case: lookup_map_value_sorted_in_an_arrow
// error: 'sort' can change its object, and 'get()' gives a copy
function main(): void {
  let byName = new Map<string, i64[]>([["a", [3, 1]]]);
  const sort = () => byName.get("a")!.sort();
  sort();
  console.log(byName.get("a")!);
}

// case: lookup_nullable_field_sorted_for_its_result
// error: can't call 'sort' through '!', which would change a copy; call it on the variable or field itself, or write 'toSorted()'
function main(): void {
  let held: { xs: i64[] | null } = { xs: [3, 1] };
  const sorted = held.xs!.sort();
  console.log(sorted, held.xs!);
}

// case: lookup_nullable_field_element_reversed_for_its_result
// error: can't call 'reverse' through '!', which would change a copy
function main(): void {
  let rows: i64[][] | null = [[3, 1]];
  if (rows!.length > 5) rows = null;
  console.log(rows![0].reverse());
}

// case: lookup_as_array_sorted_for_its_result
// error: can't call 'sort' through 'as', which would change a copy
function main(): void {
  let held: { v: string | i64[] } = { v: [3, 1] };
  console.log((held.v as i64[]).sort(), held.v);
}

// case: lookup_made_value_sorted_for_its_result
// expect: [ 1, 3 ] [ 1, 3 ] [ 1, 3 ] [ 1, 3 ]
// expect: [ 3, 1 ] [ 3, 1 ]
class Book {
  rows: Map<string, i64[]> = new Map([["a", [3, 1]]]);
  first: i64[] | null = [3, 1];
  get copy(): i64[] | null {
    return this.rows.get("a")!.clone();
  }
  get all(): Map<string, i64[]> {
    return this.rows.clone();
  }
}
function made(): Map<string, i64[]> {
  return new Map([["a", [3, 1]]]);
}
function main(): void {
  let book = new Book();
  console.log(
    made().get("a")!.sort(),
    book.copy!.sort(),
    book.all.get("a")!.sort(),
    book.first!.toSorted(),
  );
  console.log(book.first!, book.rows.get("a")!);
}

// case: lookup_nested_map_value_sorted_for_its_result
// error: 'sort' can change its object, and 'get()' gives a copy
function main(): void {
  let groups = new Map([["g", new Map([["a", [3, 1]]])]]);
  console.log(groups.get("g")!.get("a")!.sort());
}

// case: lookup_at_sorted_for_its_result
// error: 'sort' can change its object, and 'at()' gives a copy, so a change to that copy would be lost; change it where it is held, as in 'xs[i].sort()'
function main(): void {
  let rows = [[3, 1]];
  const sorted = rows.at(0)!.sort();
  console.log(sorted, rows);
}

// case: lookup_at_reversed_through_an_option
// error: 'reverse' can change its object, and 'at()' gives a copy
function main(): void {
  let rows = [[3, 1]];
  console.log(rows.at(-1)?.reverse(), rows);
}

// case: lookup_find_sorted_for_its_result
// error: 'sort' can change its object, and 'find()' gives a copy
function main(): void {
  let rows = [[3, 1]];
  console.log(rows.find((r) => r.length > 1)!.sort(), rows);
}

// case: lookup_find_last_reversed_for_its_result
// error: 'reverse' can change its object, and 'findLast()' gives a copy
function main(): void {
  let rows = [[3, 1]];
  console.log((rows.findLast((r) => r.length > 1) as i64[]).reverse(), rows);
}

// case: lookup_part_sorted_for_its_result
// error: 'sort' can change its object, and 'at()' gives a copy
function main(): void {
  let rows = [{ xs: [3, 1] }];
  console.log(rows.at(0)!.xs.sort(), rows);
}

// case: lookup_spread_value_sorted_for_its_result
// error: 'sort' can change its object, and 'values()' gives a copy
function main(): void {
  let byName = new Map<string, i64[]>([["a", [3, 1]]]);
  console.log([...byName.values()][0].sort(), byName);
}

// case: lookup_sliced_element_sorted_for_its_result
// error: 'sort' can change its object, and 'slice()' gives a copy
function main(): void {
  let rows = [[3, 1]];
  console.log(rows.slice()[0].sort(), rows);
}

// case: lookup_default_sorted_for_its_result
// error: 'sort' can change its object, and 'get()' gives a copy
function main(): void {
  let byName = new Map<string, i64[]>([["a", [3, 1]]]);
  console.log((byName.get("a") ?? []).sort(), byName);
}

// case: lookup_choice_sorted_for_its_result
// error: can't call 'sort' through '?:', which would change a copy; call it on the variable or field itself, or write 'toSorted()'
function main(): void {
  let a = [3, 1];
  let b = [2, 1];
  console.log((a.length > 1 ? a : b).sort(), a);
}

// case: lookup_at_popped
// error: 'pop' can change its object, and 'at()' gives a copy
function main(): void {
  let rows = [[3, 1]];
  console.log(rows.at(0)!.pop(), rows);
}

// case: lookup_at_spliced
// error: 'splice' can change its object, and 'at()' gives a copy
function main(): void {
  let rows = [[3, 1]];
  console.log(rows.at(0)!.splice(0, 1), rows);
}

// case: lookup_at_filled
// error: 'fill' can change its object, and 'at()' gives a copy
function main(): void {
  let rows = [[3, 1]];
  rows.at(0)!.fill(0);
  console.log(rows);
}

// case: lookup_record_default_sorted
// error: 'sort' can change its object, and '[key]' gives a copy, so a change to that copy would be lost; put it in a 'let', call 'sort' on that, then store it back, as in 'r[key] = changed', or write 'toSorted()' for a changed copy
function main(): void {
  let groups: Record<string, i64[]> = { a: [2, 1] };
  console.log((groups["b"] ?? []).sort().length);
}

// case: lookup_record_property_sorted
// error: 'sort' can change its object, and '[key]' gives a copy
function main(): void {
  let groups: Record<string, i64[]> = { a: [2, 1] };
  groups.a!.sort();
}

// case: lookup_given_by_a_getter_sorted_for_its_result
// error: 'sort' can change its object, and the getter 'row' gives a value of its own
class Book {
  rows: Map<string, i64[]> = new Map([["a", [3, 1]]]);
  get row(): i64[] {
    return this.rows.get("a")!;
  }
}
function main(): void {
  let book = new Book();
  console.log(book.row.sort());
}
