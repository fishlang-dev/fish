// case: setter_in_rc_update
// expect: 12
class Row {
  n: i64 = 1;
  set v(x: i64) {
    this.n = x;
  }
  get v(): i64 {
    return this.n;
  }
}
function main(): void {
  let row = new Rc<Row>(new Row());
  row.update((r) => {
    r.v = 6;
    r.v += 5;
    r.v++;
  });
  console.log(row.n);
}

// case: setter_in_shared_update
// expect: 12
class Row {
  n: i64 = 1;
  set v(x: i64) {
    this.n = x;
  }
  get v(): i64 {
    return this.n;
  }
}
function main(): void {
  const row = shared(new Row());
  row.update((r) => {
    r.v = 6;
    r.v += 5;
    r.v++;
  });
  console.log(row.n);
}

// case: setter_in_lock_update
// expect: 12
class Row {
  n: i64 = 1;
  set v(x: i64) {
    this.n = x;
  }
  get v(): i64 {
    return this.n;
  }
}
function main(): void {
  const row = new Lock<Row>(new Row());
  row.update((r) => {
    r.v = 6;
    r.v += 5;
    r.v++;
    console.log(r.n);
  });
}

// case: setter_in_concurrent_map_update
// expect: 7
class Row {
  n: i64 = 1;
  set v(x: i64) {
    this.n = x;
  }
  get v(): i64 {
    return this.n;
  }
}
function main(): void {
  const rows = new ConcurrentMap<string, Row>();
  rows.set("a", new Row());
  rows.update("a", (r) => {
    r.v = 6;
    r.v++;
  });
  console.log(rows.get("a")!.n);
}

// case: setter_in_map_update
// expect: 7
class Row {
  n: i64 = 1;
  set v(x: i64) {
    this.n = x;
  }
  get v(): i64 {
    return this.n;
  }
}
function main(): void {
  let rows = new Map<string, Row>();
  rows.set("a", new Row());
  rows.update("a", (r) => {
    r.v = 6;
    r.v++;
  });
  console.log(rows.get("a")!.n);
}

// case: setter_below_a_place_in_update
// expect: 6 7 8
class Row {
  n: i64 = 1;
  set v(x: i64) {
    this.n = x;
  }
  get v(): i64 {
    return this.n;
  }
}
class Table {
  row: Row = new Row();
  rows: Row[] = [new Row()];
  last?: Row = new Row();
}
function main(): void {
  let table = new Rc<Table>(new Table());
  table.update((t) => {
    t.row.v = 6;
    t.rows[0].v = 7;
    if (t.last !== undefined) t.last.v = 8;
  });
  console.log(table.row.n, table.rows[0].n, table.last?.n ?? 0);
}

// case: setter_of_a_variable_outside_the_update
// expect: 2
// expect: 6
class Row {
  n: i64 = 1;
  set v(x: i64) {
    this.n = x;
  }
  get v(): i64 {
    return this.n;
  }
}
function main(): void {
  let kept = new Row();
  let list = new Rc<i64[]>([1]);
  list.update((xs) => {
    kept.v = 6;
    xs.push(2);
    console.log(xs.length);
  });
  console.log(kept.n);
}

// case: setter_inherited_in_update
// expect: 6
class Row {
  n: i64 = 1;
  set v(x: i64) {
    this.n = x;
  }
  get v(): i64 {
    return this.n;
  }
}
class Named extends Row {
  name: string = "a";
}
function main(): void {
  let row = new Rc<Named>(new Named());
  row.update((r) => {
    r.v = 6;
  });
  console.log(row.n);
}

// case: setter_of_a_generic_class_in_update
// expect: ab b
class Held<T> {
  value: T;
  constructor(value: T) {
    this.value = value;
  }
  set v(x: T) {
    this.value = x;
  }
}
function main(): void {
  let held = new Rc<Held<string>>(new Held<string>("a"));
  const next = "a" + "b";
  held.update((h) => {
    h.v = next;
  });
  console.log(held.value, next.slice(1));
}

// case: setter_static_in_update
// expect: 2
// expect: 6
class Count {
  static readonly n: Atomic<i64> = new Atomic<i64>(1);
  static set v(x: i64) {
    Count.n.store(x);
  }
}
function main(): void {
  let list = new Rc<i64[]>([1]);
  list.update((xs) => {
    Count.v = 6;
    xs.push(2);
    console.log(xs.length);
  });
  console.log(Count.n.load());
}

// case: setter_in_rc_update_beside_a_lock
// error: cannot call the setter of 'v' on 'r' as a whole inside 'update'
class Row {
  n: i64 = 1;
  lock: Lock<i64[]> = new Lock<i64[]>([]);
  set v(x: i64) {
    this.n = x;
  }
  get v(): i64 {
    return this.n;
  }
}
function main(): void {
  let row = new Rc<Row>(new Row());
  row.update((r) => {
    r.v = 6;
  });
}

// case: setter_in_rc_update_beside_a_cell
// error: cannot call the setter of 'v' on 'r' as a whole inside 'update'
class Row {
  n: i64 = 1;
  cell: Cell<i64> = new Cell<i64>(1);
  set v(x: i64) {
    this.n = x;
  }
  get v(): i64 {
    return this.n;
  }
}
function main(): void {
  let row = new Rc<Row>(new Row());
  row.update((r) => {
    r.v += 5;
  });
}

// case: setter_in_shared_update_beside_an_atomic
// error: cannot call the setter of 'v' on 'r' as a whole inside 'update'
class Row {
  n: i64 = 1;
  hits: Atomic<i64> = new Atomic<i64>(1);
  set v(x: i64) {
    this.n = x;
  }
  get v(): i64 {
    return this.n;
  }
}
function main(): void {
  const row = shared(new Row());
  row.update((r) => {
    r.v++;
  });
}

// case: setter_below_a_place_holding_a_lock_in_update
// error: 't.row' is borrowed where it lives
class Row {
  n: i64 = 1;
  lock: Lock<i64[]> = new Lock<i64[]>([]);
  set v(x: i64) {
    this.n = x;
  }
  get v(): i64 {
    return this.n;
  }
}
class Table {
  row: Row = new Row();
}
function main(): void {
  let table = new Rc<Table>(new Table());
  table.update((t) => {
    t.row.v = 6;
  });
}

// case: setter_below_a_place_beside_a_lock_in_update
// expect: 6
class Row {
  n: i64 = 1;
  set v(x: i64) {
    this.n = x;
  }
  get v(): i64 {
    return this.n;
  }
}
class Table {
  row: Row = new Row();
  lock: Lock<i64[]> = new Lock<i64[]>([]);
}
function main(): void {
  let table = new Rc<Table>(new Table());
  table.update((t) => {
    t.row.v = 6;
  });
  console.log(table.row.n);
}

// case: setter_through_a_shared_reference
// error: cannot assign to 'r.v' because 'r' is a shared reference
class Row {
  n: i64 = 1;
  set v(x: i64) {
    this.n = x;
  }
  get v(): i64 {
    return this.n;
  }
}
function change(r: Ref<Row>): void {
  r.v = 6;
}
function main(): void {
  change(new Row());
}

// case: setter_through_a_type_parameter_in_update
// expect: 6
interface Valued {
  v: i64;
}
class Row {
  n: i64 = 1;
  set v(x: i64) {
    this.n = x;
  }
  get v(): i64 {
    return this.n;
  }
}
function change<T extends Valued>(r: Mut<T>): void {
  r.v = 6;
}
function main(): void {
  let row = new Rc<Row>(new Row());
  row.update((r) => {
    change(r);
  });
  console.log(row.n);
}

// case: setter_through_a_call
// The call runs once, then the getter, the value and the setter, inside `update` too.
// expect: row
// expect: get 1
// expect: value 5
// expect: set 6
// expect: row
// expect: get 6
// expect: set 7
// expect: row
// expect: set 1
// expect: 1 3
// expect: row
// expect: get 1
// expect: value 5
// expect: set 6
// expect: row
// expect: get 6
// expect: set 7
// expect: row
// expect: set 1
// expect: 1 3
class Row {
  n: i64 = 1;
  set v(x: i64) {
    console.log("set", x);
    this.n = x;
  }
  get v(): i64 {
    console.log("get", this.n);
    return this.n;
  }
}
class Table {
  held: Row = new Row();
  calls: i64 = 0;
  row(this: Mut<this>): Mut<Row> {
    console.log("row");
    this.calls += 1;
    return this.held;
  }
}
function value(x: i64): i64 {
  console.log("value", x);
  return x;
}
function change(t: Mut<Table>): void {
  t.row().v += value(5);
  t.row().v++;
  t.row().v = 1;
}
function main(): void {
  let table = new Table();
  change(table);
  console.log(table.held.n, table.calls);
  let counted = new Rc<Table>(new Table());
  counted.update((t) => {
    t.row().v += value(5);
    t.row().v++;
    t.row().v = 1;
  });
  console.log(counted.held.n, counted.calls);
}
