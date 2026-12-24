// case: loop_over_a_choice_changes_the_elements
// expect: 3
// expect: 2 2
// expect: 2 1
class Seat {
  count: Cell<i64> = new Cell(1);
  add(): void {
    this.count.set(this.count.get() + 1);
  }
  get n(): i64 {
    return this.count.get();
  }
}
function two(): Seat[] {
  return [new Seat(), new Seat()];
}
function run(first: boolean, xs: Ref<Seat[]>, ys: Ref<Seat[]>): void {
  for (const s of first ? xs : ys) s.add();
}
function main(): void {
  const xs = two();
  const ys = two();
  for (let i = 0; i < 2; i++) for (const s of i < 5 ? xs : ys) s.add();
  console.log(xs[0].n);
  run(false, xs, ys);
  console.log(ys[0].n, ys[1].n);
  for (const s of xs.length > 5 ? xs : ys.length > 5 ? ys : [new Seat()]) s.add();
  const zs = [new Seat()];
  for (const s of xs.length > 5 ? xs : ys.length > 5 ? ys : zs) s.add();
  console.log(zs[0].n, new Seat().n);
}

// case: loop_over_a_fallback_changes_the_elements
// expect: 2 1
// expect: 2
// expect: 3
class Seat {
  count: Cell<i64> = new Cell(1);
  add(): void {
    this.count.set(this.count.get() + 1);
  }
  get n(): i64 {
    return this.count.get();
  }
}
function two(): Seat[] {
  return [new Seat(), new Seat()];
}
function each(xs: Ref<Seat[] | null>, ys: Ref<Seat[]>): void {
  for (const s of xs ?? ys) s.add();
}
function some(xs: Ref<Seat[] | null>): void {
  for (const s of xs ?? []) s.add();
}
function main(): void {
  const xs: Seat[] | null = two();
  const ys = two();
  each(xs, ys);
  if (xs !== null) console.log(xs[1].n, ys[1].n);
  each(null, ys);
  console.log(ys[1].n);
  some(xs);
  some(null);
  if (xs !== null) console.log(xs[0].n);
}

// case: loop_over_a_match_changes_the_elements
// expect: 2 1
// expect: 2 2
class Seat {
  count: Cell<i64> = new Cell(1);
  add(): void {
    this.count.set(this.count.get() + 1);
  }
  get n(): i64 {
    return this.count.get();
  }
}
function two(): Seat[] {
  return [new Seat(), new Seat()];
}
function run(k: i64, both: Ref<{ xs: Seat[]; ys: Seat[] }>): void {
  for (const s of match (k) { case 0 => both.xs, case _ => both.ys }) s.add();
}
function main(): void {
  const both = { xs: two(), ys: two() };
  run(0, both);
  console.log(both.xs[1].n, both.ys[1].n);
  run(1, both);
  console.log(both.xs[1].n, both.ys[1].n);
}

// case: loop_over_a_choice_of_atomics
// expect: 3 1
class Hits {
  n: Atomic<i64> = new Atomic(1);
}
function main(): void {
  const xs = [new Hits()];
  const ys = [new Hits()];
  for (let i = 0; i < 2; i++) for (const h of i < 5 ? xs : ys) h.n.add(1);
  console.log(xs[0].n.load(), ys[0].n.load());
}

// case: loop_takes_apart_the_elements_of_a_choice
// expect: a
// expect: b
// expect: 2 2
// expect: k 2
class Seat {
  count: Cell<i64> = new Cell(1);
  add(): void {
    this.count.set(this.count.get() + 1);
  }
  get n(): i64 {
    return this.count.get();
  }
}
function two(): Seat[] {
  return [new Seat(), new Seat()];
}
type Named = { seat: Seat; name: string };
function run(first: boolean, xs: Ref<Named[]>, ys: Ref<Named[]>): void {
  for (const { seat, name } of first ? xs : ys) {
    seat.add();
    console.log(name);
  }
}
function main(): void {
  const xs: Named[] = [{ seat: new Seat(), name: "a" }];
  const ys: Named[] = [{ seat: new Seat(), name: "b" }];
  run(true, xs, ys);
  run(false, xs, ys);
  console.log(xs[0].seat.n, ys[0].seat.n);
  let m = new Map<string, Seat>();
  m.set("k", new Seat());
  const none = new Map<string, Seat>();
  for (const [_, s] of xs.length === 1 ? m : none) s.add();
  for (const [k, s] of m) console.log(k, s.n);
}

// case: loop_over_a_choice_keeps_a_new_array_until_it_ends
// expect: gone 2 2
// expect: gone 3 2
// expect: after
// expect: gone 1 1
// expect: after
// expect: gone 1 2
// expect: gone 4 2
// expect: gone 5 1
// expect: returned
// expect: gone 6 2
// expect: gone 7 1
// expect: stop
// expect: end
// expect: gone 8 1
class Seat {
  count: Cell<i64> = new Cell(1);
  id: i64;
  constructor(id: i64) {
    this.id = id;
  }
  add(): void {
    this.count.set(this.count.get() + 1);
  }
  [Symbol.dispose](): void {
    console.log("gone", this.id, this.count.get());
  }
}
function run(first: boolean): void {
  const xs = [new Seat(1)];
  for (const s of first ? xs : [new Seat(2), new Seat(3)]) {
    s.add();
    if (s.id === 2) continue;
  }
  console.log("after");
}
function returns(first: boolean, xs: Ref<Seat[]>): string {
  for (const s of first ? xs : [new Seat(4), new Seat(5)]) {
    s.add();
    return "returned";
  }
  return "";
}
function fails(first: boolean, xs: Ref<Seat[]>): void throws Error {
  for (const s of first ? xs : [new Seat(6), new Seat(7)]) {
    s.add();
    throw new Error("stop");
  }
}
function main(): void {
  run(false);
  run(true);
  const xs = [new Seat(8)];
  console.log(returns(false, xs));
  try {
    fails(false, xs);
  } catch (e) {
    console.log(e.message);
  }
  console.log("end");
}

// case: loop_over_a_choice_across_pauses
// expect: 2
// expect: 3
// expect: 2
// expect: 2
// expect: 1
// expect: 2
// expect: 1
// expect: 3 1
class Seat {
  count: Cell<i64> = new Cell(1);
  add(): void {
    this.count.set(this.count.get() + 1);
  }
  get n(): i64 {
    return this.count.get();
  }
}
function two(): Seat[] {
  return [new Seat(), new Seat()];
}
function* counts(first: boolean): Generator<i64> {
  const xs = [new Seat()];
  for (const s of first ? xs : two()) {
    s.add();
    yield s.n;
    s.add();
  }
  yield xs[0].n;
}
async function add(first: boolean, xs: Ref<Seat[]>): Promise<void> {
  for (const s of first ? xs : two()) {
    s.add();
    await sleep(1);
    s.add();
    break;
  }
}
async function main(): Promise<void> {
  for (const first of [true, false]) for (const n of counts(first)) console.log(n);
  for (const n of counts(false)) {
    console.log(n);
    break;
  }
  const xs = two();
  await add(true, xs);
  await add(false, xs);
  console.log(xs[1].n);
  console.log(xs[0].n, xs[1].n);
}

// case: match_over_a_choice_changes_what_it_binds
// expect: 2 1
// expect: 3 1
// expect: 2
// expect: 2
class Seat {
  count: Cell<i64> = new Cell(1);
  add(): void {
    this.count.set(this.count.get() + 1);
  }
  get n(): i64 {
    return this.count.get();
  }
}
function two(): Seat[] {
  return [new Seat(), new Seat()];
}
type Named = { seat: Seat; name: string };
function run(first: boolean, a: Ref<Named>, b: Ref<Named>): void {
  match (first ? a : b) {
    case { seat, name } if name === "z" => seat.count.set(9),
    case { seat } => seat.add(),
  };
}
type Slot = { held: Named | null };
function either(slot: Ref<Slot>, other: Ref<{ held: Named }>): void {
  match (slot.held ?? other.held) { case { seat } => seat.add() };
}
function main(): void {
  const a: Named = { seat: new Seat(), name: "a" };
  const b: Named = { seat: new Seat(), name: "b" };
  run(true, a, b);
  console.log(a.seat.n, b.seat.n);
  const full: Slot = { held: { seat: new Seat(), name: "c" } };
  const other = { held: { seat: new Seat(), name: "d" } };
  either(full, other);
  either(full, other);
  if (full.held !== null) console.log(full.held.seat.n, other.held.seat.n);
  either({ held: null }, other);
  console.log(other.held.seat.n);
  match (a.name === "z" ? a : b) { case one => one.seat.add() };
  console.log(b.seat.n);
}

// case: match_over_a_choice_drops_a_new_value_once
// expect: in 1
// expect: in 2
// expect: gone 2 2
// expect: end
// expect: gone 1 2
class Seat {
  count: Cell<i64> = new Cell(1);
  id: i64;
  constructor(id: i64) {
    this.id = id;
  }
  add(): void {
    this.count.set(this.count.get() + 1);
  }
  [Symbol.dispose](): void {
    console.log("gone", this.id, this.count.get());
  }
}
function run(first: boolean, a: Ref<Seat>): void {
  match (first ? a : new Seat(2)) {
    case s => {
      s.add();
      console.log("in", s.id);
    },
  };
}
function main(): void {
  const a = new Seat(1);
  run(true, a);
  run(false, a);
  console.log("end");
}

// case: loop_over_a_choice_keeps_its_first_array
// error: cannot change 'xs' while a 'for...of' loop is reading 'xs'
class Seat {
  count: Cell<i64> = new Cell(1);
  add(): void {
    this.count.set(this.count.get() + 1);
  }
  get n(): i64 {
    return this.count.get();
  }
}
function two(): Seat[] {
  return [new Seat(), new Seat()];
}
function main(): void {
  let xs = two();
  let ys = two();
  for (const s of xs.length === 2 ? xs : ys) {
    s.add();
    xs.push(new Seat());
  }
}

// case: loop_over_a_choice_keeps_its_second_array
// error: cannot change 'ys' while a 'for...of' loop is reading 'ys'
class Seat {
  count: Cell<i64> = new Cell(1);
  add(): void {
    this.count.set(this.count.get() + 1);
  }
  get n(): i64 {
    return this.count.get();
  }
}
function two(): Seat[] {
  return [new Seat(), new Seat()];
}
function main(): void {
  let xs = two();
  let ys = two();
  for (const s of xs.length === 2 ? xs : ys) {
    s.add();
    ys.pop();
  }
}

// case: loop_over_a_choice_of_a_part_of_a_new_value
// error: this choice may give a value that is changed in place wherever it is shared, and here it could only be read as a copy
class Seat {
  count: Cell<i64> = new Cell(1);
  add(): void {
    this.count.set(this.count.get() + 1);
  }
  get n(): i64 {
    return this.count.get();
  }
}
function two(): Seat[] {
  return [new Seat(), new Seat()];
}
function main(): void {
  const xs = two();
  const ys = two();
  const first = xs.length === 2;
  for (const s of first ? xs : first ? ys : { made: two() }.made) s.add();
}

// case: spreading_a_choice_of_cells
// error: 'a spread' gives clones of the array's elements, and can't clone a value holding a 'Cell'
class Seat {
  count: Cell<i64> = new Cell(1);
  add(): void {
    this.count.set(this.count.get() + 1);
  }
  get n(): i64 {
    return this.count.get();
  }
}
function two(): Seat[] {
  return [new Seat(), new Seat()];
}
function main(): void {
  const xs = two();
  const ys = two();
  const all = [...(xs.length === 2 ? xs : ys)];
  all[0].add();
}
