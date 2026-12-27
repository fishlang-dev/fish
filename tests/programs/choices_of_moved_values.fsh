// case: loop_over_a_reference_or_a_variable
// expect: 1
// expect: 2
// expect: 1
// expect: 1
// expect: 2 1
// expect: free 2
// expect: free 1
class Item {
  constructor(public k: i64) {}
  [Symbol.dispose](this: Mut<this>): void {
    console.log("free", this.k);
    this.k = -1;
  }
}

function last<T>(_n: i64, value: Ref<T>): Ref<T> {
  return value;
}

function main() {
  let a = [new Item(1)];
  let b = [new Item(2)];
  const yes = a.length === 1;
  for (const x of yes ? last(1, a) : b) console.log(x.k);
  for (const x of yes ? b : last(1, a)) console.log(x.k);
  for (const x of yes ? last(1, a) : last(1, b)) console.log(x.k);
  for (const x of yes ? (b.length > 1 ? b : last(1, a)) : b) console.log(x.k);
  console.log(b[0]!.k, a[0]!.k);
}
// case: loop_over_a_reference_or_a_variable_awaits
// expect: 1
// expect: 2
// expect: free 2
// expect: free 1
class Item {
  constructor(public k: i64) {}
  [Symbol.dispose](this: Mut<this>): void {
    console.log("free", this.k);
    this.k = -1;
  }
}

function last<T>(_n: i64, value: Ref<T>): Ref<T> {
  return value;
}

async function main(): Promise<void> {
  let a = [new Item(1)];
  let b = [new Item(2)];
  for (const x of a.length === 1 ? last(1, a) : b) {
    await sleep(1);
    console.log(x.k);
  }
  console.log(b[0]!.k);
}
// case: loop_over_a_reference_or_a_variable_yields
// expect: 1
// expect: 2
// expect: free 2
// expect: free 1
class Item {
  constructor(public k: i64) {}
  [Symbol.dispose](this: Mut<this>): void {
    console.log("free", this.k);
    this.k = -1;
  }
}

function last<T>(_n: i64, value: Ref<T>): Ref<T> {
  return value;
}

class Shelf {
  items: Item[] = [new Item(2)];
}

function* each(
  yes: boolean,
  a: Ref<Item[]>,
  shelf: Ref<Shelf>,
): Generator<i64> {
  for (const x of yes ? last(1, a) : shelf.items) yield x.k;
}

function main() {
  const a = [new Item(1)];
  const shelf = new Shelf();
  for (const k of each(true, a, shelf)) console.log(k);
  for (const k of each(false, a, shelf)) console.log(k);
}
// case: loop_over_a_fixed_array_reference_or_variable
// expect: 1
// expect: free 2
// expect: free 1
class Item {
  constructor(public k: i64) {}
  [Symbol.dispose](this: Mut<this>): void {
    console.log("free", this.k);
    this.k = -1;
  }
}

function last<T>(_n: i64, value: Ref<T>): Ref<T> {
  return value;
}

function main() {
  const a: FixedArray<Item, 1> = [new Item(1)];
  const b: FixedArray<Item, 1> = [new Item(2)];
  for (const x of a[0].k === 1 ? last(1, a) : b) console.log(x.k);
}
// case: loop_over_a_map_reference_or_variable
// expect: x 1
// expect: free 1
class Item {
  constructor(public k: i64) {}
  [Symbol.dispose](this: Mut<this>): void {
    console.log("free", this.k);
    this.k = -1;
  }
}

function last<T>(_n: i64, value: Ref<T>): Ref<T> {
  return value;
}

function main() {
  const a = new Map<string, Item>([["x", new Item(1)]]);
  const b = new Map<string, Item>();
  for (const [k, v] of a.size === 1 ? last(1, a) : b) console.log(k, v.k);
}
// case: use_of_a_reference_or_a_variable
// expect: 1
// expect: 1
// expect: 1
// expect: 2
// expect: free 2
// expect: free 1
class Item {
  constructor(public k: i64) {}
  [Symbol.dispose](this: Mut<this>): void {
    console.log("free", this.k);
    this.k = -1;
  }
}

function last<T>(_n: i64, value: Ref<T>): Ref<T> {
  return value;
}

function pick<T>(yes: boolean, a: Ref<T[]>, b: Ref<T[]>): usize {
  const q = yes ? last(1, a) : b;
  return q.length;
}

function main() {
  let a = [new Item(1)];
  let b = [new Item(2)];
  const yes = a.length === 1;
  const q = yes ? last(1, a) : b;
  console.log(q[0]!.k);
  console.log((yes ? last(1, a) : b).length);
  console.log(pick(yes, a, b));
  const o = { v: yes ? b : last(1, a) };
  console.log(o.v[0]!.k);
}
// case: loop_over_a_reference_or_a_variable_changing_the_reference
// error: error[E0203]: cannot change 'a' while
class Item {
  constructor(public k: i64) {}
  [Symbol.dispose](this: Mut<this>): void {
    console.log("free", this.k);
    this.k = -1;
  }
}

function last<T>(_n: i64, value: Ref<T>): Ref<T> {
  return value;
}

function main() {
  let a = [new Item(1)];
  let b = [new Item(2)];
  for (const x of a.length === 1 ? last(1, a) : b) {
    a = [new Item(3)];
    console.log(x.k);
  }
}
// case: loop_over_a_reference_or_a_variable_changing_the_variable
// error: error[E0203]: cannot change 'b' while
class Item {
  constructor(public k: i64) {}
  [Symbol.dispose](this: Mut<this>): void {
    console.log("free", this.k);
    this.k = -1;
  }
}

function last<T>(_n: i64, value: Ref<T>): Ref<T> {
  return value;
}

function main() {
  let a = [new Item(1)];
  let b = [new Item(2)];
  for (const x of a.length === 1 ? last(1, a) : b) {
    b = [new Item(3)];
    console.log(x.k);
  }
}
// case: loop_over_a_reference_or_a_new_value
// error: error[E0204]: 'for...of' would keep borrowing this temporary, which is gone once its statement ends; give it a name first
class Item {
  constructor(public k: i64) {}
  [Symbol.dispose](this: Mut<this>): void {
    console.log("free", this.k);
    this.k = -1;
  }
}

function last<T>(_n: i64, value: Ref<T>): Ref<T> {
  return value;
}

function main() {
  let a = [new Item(1)];
  let b = [new Item(2)];
  for (const x of a.length === 1 ? last(1, a) : [new Item(3)]) console.log(x.k);
  console.log(b.length);
}
// case: loop_over_an_owned_value_or_a_reference_fallback
// error: error[E0202]: can't move a value out of a reference to it
class Item {
  constructor(public k: i64) {}
  [Symbol.dispose](this: Mut<this>): void {
    console.log("free", this.k);
    this.k = -1;
  }
}

function last<T>(_n: i64, value: Ref<T>): Ref<T> {
  return value;
}

function make(n: usize): Item[] | null {
  return n > 1 ? null : [new Item(4)];
}

function main() {
  let a = [new Item(1)];
  let b = [new Item(2)];
  for (const x of make(b.length) ?? last(1, a)) console.log(x.k);
}
// case: reference_or_a_number_of_a_moved_value
// error: error[E0202]: can't move a value out of a reference to it
class Item {
  constructor(public k: i64) {}
  [Symbol.dispose](this: Mut<this>): void {
    console.log("free", this.k);
    this.k = -1;
  }
}

function last<T>(_n: i64, value: Ref<T>): Ref<T> {
  return value;
}

function main() {
  let a = [new Item(1)];
  let b = [new Item(2)];
  const q = a.length === 1 ? last(1, a) : 5;
  console.log(b.length);
}
// case: reference_or_a_variable_handed_over
// error: error[E0202]: can't move a value out of a reference to it
class Item {
  constructor(public k: i64) {}
  [Symbol.dispose](this: Mut<this>): void {
    console.log("free", this.k);
    this.k = -1;
  }
}

function last<T>(_n: i64, value: Ref<T>): Ref<T> {
  return value;
}

function count(items: Item[]): usize {
  return items.length;
}

function main() {
  let a = [new Item(1)];
  let b = [new Item(2)];
  console.log(count(a.length === 1 ? last(1, a) : b));
}
// case: use_of_a_reference_or_a_variable_holding_a_cell
// expect: 5
// expect: 5
// expect: free 2
// expect: free 5
class Item {
  n: Cell<i64>;
  constructor(k: i64) {
    this.n = new Cell(k);
  }
  get k(): i64 {
    return this.n.get();
  }
  put(k: i64): void {
    this.n.set(k);
  }
  [Symbol.dispose](this: Mut<this>): void {
    console.log("free", this.n.get());
  }
}

function last<T>(_n: i64, value: Ref<T>): Ref<T> {
  return value;
}

function main() {
  const a = [new Item(1)];
  const b = [new Item(2)];
  const q = a.length === 1 ? last(1, a) : b;
  q[0]!.put(5);
  console.log(q[0]!.k);
  for (const x of a.length === 1 ? last(1, a) : b) console.log(x.k);
}
// case: reference_or_a_new_value_holding_a_cell_kept
// error: error[E0202]: can't move a value out of a reference to it
class Item {
  n: Cell<i64>;
  constructor(k: i64) {
    this.n = new Cell(k);
  }
  get k(): i64 {
    return this.n.get();
  }
  put(k: i64): void {
    this.n.set(k);
  }
  [Symbol.dispose](this: Mut<this>): void {
    console.log("free", this.n.get());
  }
}

function last<T>(_n: i64, value: Ref<T>): Ref<T> {
  return value;
}

function main() {
  const a = [new Item(1)];
  const q = a.length === 1 ? last(1, a) : [new Item(2)];
  console.log(q[0]!.k);
}
