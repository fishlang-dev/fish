// case: getter_lent
// error: can't lend this mutably through the getter 'v', which gives a value of its own, so a change to it would be lost; read it into a 'let', lend that, then assign it back to 'v'
class Tally {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Box {
  a: i64 = 1;
  t: Tally = new Tally();
  xs: i64[] = [2, 1];
  get v(): i64 {
    return this.a;
  }
  set v(x: i64) {
    this.a = x;
  }
  get twice(): i64 {
    return this.a * 2;
  }
  get tally(): Tally {
    return this.t.clone();
  }
  set tally(x: Tally) {
    this.t = x;
  }
  get list(): i64[] {
    return this.xs.clone();
  }
  get maybe(): Tally | null {
    return this.t.clone();
  }
}
function add(x: Mut<i64>): void {
  x += 5;
}
function bump(t: Mut<Tally>): void {
  t.n += 5;
}
function main(): void {
  let box = new Box();
  add(box.v);
}

// case: getter_without_a_setter_lent
// error: can't lend this mutably through the getter 'twice', which gives a value of its own, so a change to it would be lost; read it into a 'let' and lend that
class Tally {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Box {
  a: i64 = 1;
  t: Tally = new Tally();
  xs: i64[] = [2, 1];
  get v(): i64 {
    return this.a;
  }
  set v(x: i64) {
    this.a = x;
  }
  get twice(): i64 {
    return this.a * 2;
  }
  get tally(): Tally {
    return this.t.clone();
  }
  set tally(x: Tally) {
    this.t = x;
  }
  get list(): i64[] {
    return this.xs.clone();
  }
  get maybe(): Tally | null {
    return this.t.clone();
  }
}
function add(x: Mut<i64>): void {
  x += 5;
}
function bump(t: Mut<Tally>): void {
  t.n += 5;
}
function main(): void {
  let box = new Box();
  add(box.twice);
}

// case: getter_object_lent
// error: can't lend this mutably through the getter 'tally', which gives a value of its own, so a change to it would be lost; read it into a 'let', lend that, then assign it back to 'tally'
class Tally {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Box {
  a: i64 = 1;
  t: Tally = new Tally();
  xs: i64[] = [2, 1];
  get v(): i64 {
    return this.a;
  }
  set v(x: i64) {
    this.a = x;
  }
  get twice(): i64 {
    return this.a * 2;
  }
  get tally(): Tally {
    return this.t.clone();
  }
  set tally(x: Tally) {
    this.t = x;
  }
  get list(): i64[] {
    return this.xs.clone();
  }
  get maybe(): Tally | null {
    return this.t.clone();
  }
}
function add(x: Mut<i64>): void {
  x += 5;
}
function bump(t: Mut<Tally>): void {
  t.n += 5;
}
function main(): void {
  let box = new Box();
  bump(box.tally);
}

// case: getter_field_lent
// error: can't lend this mutably through the getter 'tally', which gives a value of its own, so a change to it would be lost; read it into a 'let', lend that, then assign it back to 'tally'
class Tally {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Box {
  a: i64 = 1;
  t: Tally = new Tally();
  xs: i64[] = [2, 1];
  get v(): i64 {
    return this.a;
  }
  set v(x: i64) {
    this.a = x;
  }
  get twice(): i64 {
    return this.a * 2;
  }
  get tally(): Tally {
    return this.t.clone();
  }
  set tally(x: Tally) {
    this.t = x;
  }
  get list(): i64[] {
    return this.xs.clone();
  }
  get maybe(): Tally | null {
    return this.t.clone();
  }
}
function add(x: Mut<i64>): void {
  x += 5;
}
function bump(t: Mut<Tally>): void {
  t.n += 5;
}
function main(): void {
  let box = new Box();
  add(box.tally.n);
}

// case: getter_element_lent
// error: can't lend this mutably through the getter 'list', which gives a value of its own, so a change to it would be lost; read it into a 'let' and lend that
class Tally {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Box {
  a: i64 = 1;
  t: Tally = new Tally();
  xs: i64[] = [2, 1];
  get v(): i64 {
    return this.a;
  }
  set v(x: i64) {
    this.a = x;
  }
  get twice(): i64 {
    return this.a * 2;
  }
  get tally(): Tally {
    return this.t.clone();
  }
  set tally(x: Tally) {
    this.t = x;
  }
  get list(): i64[] {
    return this.xs.clone();
  }
  get maybe(): Tally | null {
    return this.t.clone();
  }
}
function add(x: Mut<i64>): void {
  x += 5;
}
function bump(t: Mut<Tally>): void {
  t.n += 5;
}
function main(): void {
  let box = new Box();
  add(box.list[0]);
}

// case: getter_method_called
// error: 'inc' can change its object, and the getter 'tally' gives a value of its own, so a change to it would be lost; read it into a 'let', call 'inc' on that, then assign it back to 'tally'
class Tally {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Box {
  a: i64 = 1;
  t: Tally = new Tally();
  xs: i64[] = [2, 1];
  get v(): i64 {
    return this.a;
  }
  set v(x: i64) {
    this.a = x;
  }
  get twice(): i64 {
    return this.a * 2;
  }
  get tally(): Tally {
    return this.t.clone();
  }
  set tally(x: Tally) {
    this.t = x;
  }
  get list(): i64[] {
    return this.xs.clone();
  }
  get maybe(): Tally | null {
    return this.t.clone();
  }
}
function add(x: Mut<i64>): void {
  x += 5;
}
function bump(t: Mut<Tally>): void {
  t.n += 5;
}
function main(): void {
  let box = new Box();
  box.tally.inc();
}

// case: getter_option_lent
// error: can't lend this mutably through the getter 'maybe', which gives a value of its own, so a change to it would be lost; read it into a 'let' and lend that
class Tally {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Box {
  a: i64 = 1;
  t: Tally = new Tally();
  xs: i64[] = [2, 1];
  get v(): i64 {
    return this.a;
  }
  set v(x: i64) {
    this.a = x;
  }
  get twice(): i64 {
    return this.a * 2;
  }
  get tally(): Tally {
    return this.t.clone();
  }
  set tally(x: Tally) {
    this.t = x;
  }
  get list(): i64[] {
    return this.xs.clone();
  }
  get maybe(): Tally | null {
    return this.t.clone();
  }
}
function add(x: Mut<i64>): void {
  x += 5;
}
function bump(t: Mut<Tally>): void {
  t.n += 5;
}
function main(): void {
  let box = new Box();
  bump(box.maybe!);
}

// case: getter_option_method_called
// error: 'inc' can change its object, and the getter 'maybe' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'inc' on that
class Tally {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Box {
  a: i64 = 1;
  t: Tally = new Tally();
  xs: i64[] = [2, 1];
  get v(): i64 {
    return this.a;
  }
  set v(x: i64) {
    this.a = x;
  }
  get twice(): i64 {
    return this.a * 2;
  }
  get tally(): Tally {
    return this.t.clone();
  }
  set tally(x: Tally) {
    this.t = x;
  }
  get list(): i64[] {
    return this.xs.clone();
  }
  get maybe(): Tally | null {
    return this.t.clone();
  }
}
function add(x: Mut<i64>): void {
  x += 5;
}
function bump(t: Mut<Tally>): void {
  t.n += 5;
}
function main(): void {
  let box = new Box();
  box.maybe!.inc();
}

// case: getter_chained_method_called
// error: 'inc' can change its object, and the getter 'maybe' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'inc' on that
class Tally {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Box {
  a: i64 = 1;
  t: Tally = new Tally();
  xs: i64[] = [2, 1];
  get v(): i64 {
    return this.a;
  }
  set v(x: i64) {
    this.a = x;
  }
  get twice(): i64 {
    return this.a * 2;
  }
  get tally(): Tally {
    return this.t.clone();
  }
  set tally(x: Tally) {
    this.t = x;
  }
  get list(): i64[] {
    return this.xs.clone();
  }
  get maybe(): Tally | null {
    return this.t.clone();
  }
}
function add(x: Mut<i64>): void {
  x += 5;
}
function bump(t: Mut<Tally>): void {
  t.n += 5;
}
function main(): void {
  let box = new Box();
  box.maybe?.inc();
}

// case: getter_lent_through_as
// error: can't lend this mutably through the getter 'tally', which gives a value of its own, so a change to it would be lost; read it into a 'let', lend that, then assign it back to 'tally'
class Tally {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Box {
  a: i64 = 1;
  t: Tally = new Tally();
  xs: i64[] = [2, 1];
  get v(): i64 {
    return this.a;
  }
  set v(x: i64) {
    this.a = x;
  }
  get twice(): i64 {
    return this.a * 2;
  }
  get tally(): Tally {
    return this.t.clone();
  }
  set tally(x: Tally) {
    this.t = x;
  }
  get list(): i64[] {
    return this.xs.clone();
  }
  get maybe(): Tally | null {
    return this.t.clone();
  }
}
function add(x: Mut<i64>): void {
  x += 5;
}
function bump(t: Mut<Tally>): void {
  t.n += 5;
}
function main(): void {
  let box = new Box();
  bump(box.tally as Tally);
}

// case: getter_array_sorted
// error: 'sort' can change its object, and the getter 'list' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'sort' on that
class Tally {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Box {
  a: i64 = 1;
  t: Tally = new Tally();
  xs: i64[] = [2, 1];
  get v(): i64 {
    return this.a;
  }
  set v(x: i64) {
    this.a = x;
  }
  get twice(): i64 {
    return this.a * 2;
  }
  get tally(): Tally {
    return this.t.clone();
  }
  set tally(x: Tally) {
    this.t = x;
  }
  get list(): i64[] {
    return this.xs.clone();
  }
  get maybe(): Tally | null {
    return this.t.clone();
  }
}
function add(x: Mut<i64>): void {
  x += 5;
}
function bump(t: Mut<Tally>): void {
  t.n += 5;
}
function main(): void {
  let box = new Box();
  box.list.sort();
}

// case: getter_lent_to_a_constructor
// error: can't lend this mutably through the getter 'tally', which gives a value of its own, so a change to it would be lost; read it into a 'let', lend that, then assign it back to 'tally'
class Tally {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Box {
  a: i64 = 1;
  t: Tally = new Tally();
  xs: i64[] = [2, 1];
  get v(): i64 {
    return this.a;
  }
  set v(x: i64) {
    this.a = x;
  }
  get twice(): i64 {
    return this.a * 2;
  }
  get tally(): Tally {
    return this.t.clone();
  }
  set tally(x: Tally) {
    this.t = x;
  }
  get list(): i64[] {
    return this.xs.clone();
  }
  get maybe(): Tally | null {
    return this.t.clone();
  }
}
function add(x: Mut<i64>): void {
  x += 5;
}
function bump(t: Mut<Tally>): void {
  t.n += 5;
}
class Taker {
  constructor(t: Mut<Tally>) {
    t.n = 9;
  }
}
function main(): void {
  let box = new Box();
  new Taker(box.tally);
}

// case: getter_lent_to_a_generic
// error: can't lend this mutably through the getter 'v', which gives a value of its own, so a change to it would be lost; read it into a 'let', lend that, then assign it back to 'v'
class Tally {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Box {
  a: i64 = 1;
  t: Tally = new Tally();
  xs: i64[] = [2, 1];
  get v(): i64 {
    return this.a;
  }
  set v(x: i64) {
    this.a = x;
  }
  get twice(): i64 {
    return this.a * 2;
  }
  get tally(): Tally {
    return this.t.clone();
  }
  set tally(x: Tally) {
    this.t = x;
  }
  get list(): i64[] {
    return this.xs.clone();
  }
  get maybe(): Tally | null {
    return this.t.clone();
  }
}
function add(x: Mut<i64>): void {
  x += 5;
}
function bump(t: Mut<Tally>): void {
  t.n += 5;
}
function touch<T>(x: Mut<T>): void {}
function main(): void {
  let box = new Box();
  touch(box.v);
}

// case: getter_lent_to_a_closure
// error: can't lend this mutably through the getter 'v', which gives a value of its own, so a change to it would be lost; read it into a 'let', lend that, then assign it back to 'v'
class Tally {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Box {
  a: i64 = 1;
  t: Tally = new Tally();
  xs: i64[] = [2, 1];
  get v(): i64 {
    return this.a;
  }
  set v(x: i64) {
    this.a = x;
  }
  get twice(): i64 {
    return this.a * 2;
  }
  get tally(): Tally {
    return this.t.clone();
  }
  set tally(x: Tally) {
    this.t = x;
  }
  get list(): i64[] {
    return this.xs.clone();
  }
  get maybe(): Tally | null {
    return this.t.clone();
  }
}
function add(x: Mut<i64>): void {
  x += 5;
}
function bump(t: Mut<Tally>): void {
  t.n += 5;
}
function main(): void {
  let box = new Box();
  const f = (x: Mut<i64>): void => {
    x += 5;
  };
  f(box.v);
}

// case: getter_inherited_lent
// error: can't lend this mutably through the getter 'v', which gives a value of its own, so a change to it would be lost; read it into a 'let', lend that, then assign it back to 'v'
class Tally {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Box {
  a: i64 = 1;
  t: Tally = new Tally();
  xs: i64[] = [2, 1];
  get v(): i64 {
    return this.a;
  }
  set v(x: i64) {
    this.a = x;
  }
  get twice(): i64 {
    return this.a * 2;
  }
  get tally(): Tally {
    return this.t.clone();
  }
  set tally(x: Tally) {
    this.t = x;
  }
  get list(): i64[] {
    return this.xs.clone();
  }
  get maybe(): Tally | null {
    return this.t.clone();
  }
}
function add(x: Mut<i64>): void {
  x += 5;
}
function bump(t: Mut<Tally>): void {
  t.n += 5;
}
class Named extends Box {
  name: string = "a";
}
function main(): void {
  let box = new Named();
  add(box.v);
}

// case: getter_of_an_interface_lent
// error: can't lend this mutably through the getter 'v', which gives a value of its own, so a change to it would be lost; read it into a 'let', lend that, then assign it back to 'v'
class Tally {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Box {
  a: i64 = 1;
  t: Tally = new Tally();
  xs: i64[] = [2, 1];
  get v(): i64 {
    return this.a;
  }
  set v(x: i64) {
    this.a = x;
  }
  get twice(): i64 {
    return this.a * 2;
  }
  get tally(): Tally {
    return this.t.clone();
  }
  set tally(x: Tally) {
    this.t = x;
  }
  get list(): i64[] {
    return this.xs.clone();
  }
  get maybe(): Tally | null {
    return this.t.clone();
  }
}
function add(x: Mut<i64>): void {
  x += 5;
}
function bump(t: Mut<Tally>): void {
  t.n += 5;
}
interface Valued {
  v: i64;
}
function change<T extends Valued>(x: Mut<T>): void {
  add(x.v);
}
function main(): void {
  let box = new Box();
  change(box);
}

// case: getter_lent_in_update
// error: can't lend this mutably through the getter 'v', which gives a value of its own, so a change to it would be lost; read it into a 'let', lend that, then assign it back to 'v'
class Tally {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Box {
  a: i64 = 1;
  t: Tally = new Tally();
  xs: i64[] = [2, 1];
  get v(): i64 {
    return this.a;
  }
  set v(x: i64) {
    this.a = x;
  }
  get twice(): i64 {
    return this.a * 2;
  }
  get tally(): Tally {
    return this.t.clone();
  }
  set tally(x: Tally) {
    this.t = x;
  }
  get list(): i64[] {
    return this.xs.clone();
  }
  get maybe(): Tally | null {
    return this.t.clone();
  }
}
function add(x: Mut<i64>): void {
  x += 5;
}
function bump(t: Mut<Tally>): void {
  t.n += 5;
}
function main(): void {
  let box = new Rc<Box>(new Box());
  box.update((b) => {
    add(b.v);
  });
}

// case: getter_static_lent
// error: can't lend this mutably through the getter 'v', which gives a value of its own, so a change to it would be lost; read it into a 'let', lend that, then assign it back to 'v'
class Count {
  static readonly n: Atomic<i64> = new Atomic<i64>(1);
  static get v(): i64 {
    return Count.n.load();
  }
  static set v(x: i64) {
    Count.n.store(x);
  }
  static get next(): i64 {
    return Count.n.load() + 1;
  }
}
function add(x: Mut<i64>): void {
  x += 5;
}
function main(): void {
  add(Count.v);
}

// case: getter_static_without_a_setter_lent
// error: can't lend this mutably through the getter 'next', which gives a value of its own, so a change to it would be lost; read it into a 'let' and lend that
class Count {
  static readonly n: Atomic<i64> = new Atomic<i64>(1);
  static get v(): i64 {
    return Count.n.load();
  }
  static set v(x: i64) {
    Count.n.store(x);
  }
  static get next(): i64 {
    return Count.n.load() + 1;
  }
}
function add(x: Mut<i64>): void {
  x += 5;
}
function main(): void {
  add(Count.next);
}

// case: getter_value_in_a_let_changed
// expect: 6 7
class Tally {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Box {
  a: i64 = 1;
  t: Tally = new Tally();
  xs: i64[] = [2, 1];
  get v(): i64 {
    return this.a;
  }
  set v(x: i64) {
    this.a = x;
  }
  get twice(): i64 {
    return this.a * 2;
  }
  get tally(): Tally {
    return this.t.clone();
  }
  set tally(x: Tally) {
    this.t = x;
  }
  get list(): i64[] {
    return this.xs.clone();
  }
  get maybe(): Tally | null {
    return this.t.clone();
  }
}
function add(x: Mut<i64>): void {
  x += 5;
}
function bump(t: Mut<Tally>): void {
  t.n += 5;
}
function main(): void {
  let box = new Box();
  let v = box.v;
  add(v);
  box.v = v;
  let tally = box.tally;
  bump(tally);
  tally.inc();
  box.tally = tally;
  console.log(box.a, box.t.n);
}

// case: getter_value_read
// expect: 1 2 1 1
class Tally {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Box {
  a: i64 = 1;
  t: Tally = new Tally();
  xs: i64[] = [2, 1];
  get v(): i64 {
    return this.a;
  }
  set v(x: i64) {
    this.a = x;
  }
  get twice(): i64 {
    return this.a * 2;
  }
  get tally(): Tally {
    return this.t.clone();
  }
  set tally(x: Tally) {
    this.t = x;
  }
  get list(): i64[] {
    return this.xs.clone();
  }
  get maybe(): Tally | null {
    return this.t.clone();
  }
}
function add(x: Mut<i64>): void {
  x += 5;
}
function bump(t: Mut<Tally>): void {
  t.n += 5;
}
function peek(t: Ref<Tally>): i64 {
  return t.n;
}
function main(): void {
  let box = new Box();
  console.log(
    peek(box.tally),
    box.list.length,
    box.maybe?.n ?? 0,
    box.maybe!.n,
  );
}

// case: getter_giving_a_counted_value
// expect: 3 6 8
class Tally {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Box {
  a: i64 = 1;
  t: Tally = new Tally();
  xs: i64[] = [2, 1];
  get v(): i64 {
    return this.a;
  }
  set v(x: i64) {
    this.a = x;
  }
  get twice(): i64 {
    return this.a * 2;
  }
  get tally(): Tally {
    return this.t.clone();
  }
  set tally(x: Tally) {
    this.t = x;
  }
  get list(): i64[] {
    return this.xs.clone();
  }
  get maybe(): Tally | null {
    return this.t.clone();
  }
}
function add(x: Mut<i64>): void {
  x += 5;
}
function bump(t: Mut<Tally>): void {
  t.n += 5;
}
class Pair {
  r: Rc<Tally> = new Rc<Tally>(new Tally());
  l: shared<Tally> = shared(new Tally());
  hits: Atomic<i64> = new Atomic<i64>(1);
  get count(): Ref<Atomic<i64>> {
    return this.hits;
  }
  get rc(): Rc<Tally> {
    return this.r.clone();
  }
  get lock(): shared<Tally> {
    return this.l.clone();
  }
}
function change(t: Mut<shared<Tally>>): void {
  t.update((x) => {
    x.n += 5;
  });
}
function main(): void {
  let pair = new Pair();
  pair.rc.update((t) => {
    t.n = 3;
  });
  change(pair.lock);
  pair.count.store(8);
  console.log(pair.r.n, pair.l.n, pair.hits.load());
}

// case: call_result_lent
// expect: 1
class Tally {
  n: i64 = 1;
  inc(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Box {
  a: i64 = 1;
  t: Tally = new Tally();
  xs: i64[] = [2, 1];
  get v(): i64 {
    return this.a;
  }
  set v(x: i64) {
    this.a = x;
  }
  get twice(): i64 {
    return this.a * 2;
  }
  get tally(): Tally {
    return this.t.clone();
  }
  set tally(x: Tally) {
    this.t = x;
  }
  get list(): i64[] {
    return this.xs.clone();
  }
  get maybe(): Tally | null {
    return this.t.clone();
  }
}
function add(x: Mut<i64>): void {
  x += 5;
}
function bump(t: Mut<Tally>): void {
  t.n += 5;
}
function fresh(): i64 {
  return 1;
}
function main(): void {
  let box = new Box();
  add(fresh());
  console.log(box.a);
}

// case: getter_array_sorted_for_its_result
// expect: [ 1, 2, 3 ] [ 2, 1, 3 ] [ 3, 1, 2 ]
// expect: [ 3, 2, 1 ]
// expect: [ [ 1, 2, 3 ] ] [ 1, 2, 3 ]
class Box {
  xs: i64[] = [3, 1, 2];
  get list(): i64[] {
    return this.xs.clone();
  }
}
function given(f: () => i64[]): i64[] {
  return f();
}
function main(): void {
  let box = new Box();
  const sorted = box.list.sort();
  console.log(sorted, box.list.reverse(), box.xs);
  console.log(box.list.sort().reverse());
  const boxes = [box];
  console.log(
    boxes.map((b) => b.list.sort()),
    given(() => boxes[0].list.sort()),
  );
}

// case: getter_array_void_sort
// error: 'sort' can change its object, and the getter 'list' gives a value of its own
class Box {
  xs: i64[] = [3, 1, 2];
  get list(): i64[] {
    return this.xs.clone();
  }
}
function main(): void {
  let box = new Box();
  void box.list.sort();
}

// case: getter_array_sort_before_a_comma
// error: 'sort' can change its object, and the getter 'list' gives a value of its own
class Box {
  xs: i64[] = [3, 1, 2];
  get list(): i64[] {
    return this.xs.clone();
  }
}
function main(): void {
  let box = new Box();
  let n: i64 = 0;
  (box.list.sort(), n++);
}

// case: getter_array_sort_in_a_for_each
// error: 'sort' can change its object, and the getter 'list' gives a value of its own
class Box {
  xs: i64[] = [3, 1, 2];
  get list(): i64[] {
    return this.xs.clone();
  }
}
function main(): void {
  let boxes = [new Box()];
  boxes.forEach((b) => b.list.sort());
}

// case: getter_array_sort_in_a_map_for_each
// error: 'sort' can change its object, and the getter 'list' gives a value of its own
class Box {
  xs: i64[] = [3, 1, 2];
  get list(): i64[] {
    return this.xs.clone();
  }
}
function main(): void {
  let boxes = new Map<string, Box>([["a", new Box()]]);
  boxes.forEach((b) => b.list.sort());
}

// case: getter_array_reverse_in_a_void_callback
// error: 'reverse' can change its object, and the getter 'list' gives a value of its own
class Box {
  xs: i64[] = [3, 1, 2];
  get list(): i64[] {
    return this.xs.clone();
  }
}
function run(f: () => void): void {
  f();
}
function main(): void {
  let box = new Box();
  run(() => box.list.reverse());
}

// case: getter_array_reverse_in_a_stored_void_callback
// error: 'reverse' can change its object, and the getter 'list' gives a value of its own
class Box {
  xs: i64[] = [3, 1, 2];
  get list(): i64[] {
    return this.xs.clone();
  }
}
function main(): void {
  let box = new Box();
  const f: () => void = () => box.list.reverse();
  f();
}

// case: getter_array_sort_through_a_chain
// error: 'sort' can change its object, and the getter 'list' gives a value of its own
class Box {
  xs: i64[] = [3, 1, 2];
  get list(): i64[] {
    return this.xs.clone();
  }
}
function sorted(box: Box | null): void {
  box?.list.sort();
}
function main(): void {
  sorted(new Box());
}

// case: getter_array_sort_in_a_branch
// error: 'sort' can change its object, and the getter 'list' gives a value of its own
class Box {
  xs: i64[] = [3, 1, 2];
  get list(): i64[] {
    return this.xs.clone();
  }
}
function main(): void {
  let box = new Box();
  box.xs.length > 1 ? box.list.sort() : box.xs.slice();
}

// case: getter_array_sorted_and_reversed
// error: 'reverse' can change its object, and the getter 'list' gives a value of its own
class Box {
  xs: i64[] = [3, 1, 2];
  get list(): i64[] {
    return this.xs.clone();
  }
}
function main(): void {
  let box = new Box();
  box.list.sort().reverse();
}

// case: getter_array_sorted_for_an_inferred_result
// expect: [ 1, 2, 3 ] [ 2, 1, 3 ]
// expect: [ 1, 2, 3 ] [ 1, 2, 3 ] [ 2, 1, 3 ]
// expect: [ 1, 2, 3 ] [ 2, 1, 3 ] [ 3, 1, 2 ]
class Box {
  xs: i64[] = [3, 1, 2];
  get list(): i64[] {
    return this.xs.clone();
  }
  timed<T>(run: () => T): T {
    return run();
  }
  static once<T>(run: () => T): T {
    return run();
  }
}
function timed<T>(run: () => T): T {
  return run();
}
function maybe<T>(run: () => T | null): T | null {
  return run();
}
function many<T>(run: () => T[]): T[] {
  return run();
}
function main(): void {
  let box = new Box();
  const sorted = timed(() => box.list.sort());
  console.log(sorted, timed(() => box.list.reverse()));
  console.log(
    maybe(() => box.list.sort()),
    many(() => box.list.sort()),
    timed(() => (sorted.length > 5 ? box.list.sort() : box.list.reverse())),
  );
  console.log(
    box.timed(() => box.list.sort()),
    Box.once(() => box.list.reverse()),
    box.xs,
  );
}

// case: getter_array_sort_in_a_written_void_callback
// error: 'sort' can change its object, and the getter 'list' gives a value of its own
class Box {
  xs: i64[] = [3, 1, 2];
  get list(): i64[] {
    return this.xs.clone();
  }
}
function timed<T>(run: () => T): T {
  return run();
}
function main(): void {
  let box = new Box();
  timed<void>(() => box.list.sort());
}

// case: getter_array_sort_in_a_class_void_callback
// error: 'sort' can change its object, and the getter 'list' gives a value of its own
class Box {
  xs: i64[] = [3, 1, 2];
  get list(): i64[] {
    return this.xs.clone();
  }
}
class Runner<T> {
  last: i64 = 0;
  run(f: () => T): void {
    f();
  }
}
function main(): void {
  let box = new Box();
  const runner = new Runner<void>();
  runner.run(() => box.list.sort());
}

// case: getter_array_sort_in_an_optional_callback
// error: 'sort' can change its object, and the getter 'list' gives a value of its own
class Box {
  xs: i64[] = [3, 1, 2];
  get list(): i64[] {
    return this.xs.clone();
  }
}
function run(done?: () => void): void {
  if (done !== undefined) done();
}
function main(): void {
  let box = new Box();
  run(() => box.list.sort());
}

// case: getter_array_reverse_in_a_named_callback_type
// error: 'reverse' can change its object, and the getter 'list' gives a value of its own
class Box {
  xs: i64[] = [3, 1, 2];
  get list(): i64[] {
    return this.xs.clone();
  }
}
type Done = () => void;
function run(done: Done): void {
  done();
}
function main(): void {
  let box = new Box();
  run(() => box.list.reverse());
}

// case: getter_array_sort_in_a_constructor_callback
// error: 'sort' can change its object, and the getter 'list' gives a value of its own
class Box {
  xs: i64[] = [3, 1, 2];
  get list(): i64[] {
    return this.xs.clone();
  }
}
class Runner {
  constructor(done: () => void) {
    done();
  }
}
function main(): void {
  let box = new Box();
  const runner = new Runner(() => box.list.sort());
}

// case: getter_array_sort_in_a_timer
// error: 'sort' can change its object, and the getter 'list' gives a value of its own
class Box {
  xs: i64[] = [3, 1, 2];
  get list(): i64[] {
    return this.xs.clone();
  }
}
function main(): void {
  let box = new Box();
  setTimeout(() => box.list.sort(), 1);
}

// case: getter_fluent_call_for_its_result
// expect: a b
// expect: c
// expect: 1 1
// expect: true
class Query {
  parts: string[] = [];
  where(this: Mut<this>, s: string): Mut<this> {
    this.parts.push(s);
    return this;
  }
  add(this: Mut<this>, s: string): void {
    this.parts.push(s);
  }
  async load(this: Mut<this>): Promise<string> {
    await sleep(1);
    this.parts.push("loaded");
    return this.parts.join(" ");
  }
  run(): string {
    return this.parts.join(" ");
  }
}
class Steps {
  n: i64 = 0;
  next(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Db {
  steps: Map<string, Steps> = new Map<string, Steps>([["a", new Steps()]]);
  list: Steps[] = [new Steps()];
  get query(): Query {
    return new Query();
  }
  get counter(): Steps {
    return new Steps();
  }
  get first(): Steps {
    return this.steps.get("a")!;
  }
  get all(): Steps[] {
    return this.list.slice();
  }
  static get fresh(): Query {
    return new Query();
  }
}
function main(): void {
  let db = new Db();
  console.log(db.query.where("a").where("b").run());
  console.log(Db.fresh.where("c").run());
  console.log(db.counter.next(), db.counter.next());
  if (db.query.where("a").run() === "a") console.log(true);
}

// case: getter_fluent_call_repeated
// expect: a0 b
// expect: a1 b
class Query {
  parts: string[] = [];
  where(this: Mut<this>, s: string): Mut<this> {
    this.parts.push(s);
    return this;
  }
  add(this: Mut<this>, s: string): void {
    this.parts.push(s);
  }
  async load(this: Mut<this>): Promise<string> {
    await sleep(1);
    this.parts.push("loaded");
    return this.parts.join(" ");
  }
  run(): string {
    return this.parts.join(" ");
  }
}
class Steps {
  n: i64 = 0;
  next(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Db {
  steps: Map<string, Steps> = new Map<string, Steps>([["a", new Steps()]]);
  list: Steps[] = [new Steps()];
  get query(): Query {
    return new Query();
  }
  get counter(): Steps {
    return new Steps();
  }
  get first(): Steps {
    return this.steps.get("a")!;
  }
  get all(): Steps[] {
    return this.list.slice();
  }
  static get fresh(): Query {
    return new Query();
  }
}
function main(): void {
  let db = new Db();
  for (let i = 0; i < 2; i++) console.log(db.query.where(`a${i}`).where("b").run());
}

// case: getter_fluent_call_awaited
// expect: a b loaded
// expect: ab
class Query {
  parts: string[] = [];
  where(this: Mut<this>, s: string): Mut<this> {
    this.parts.push(s);
    return this;
  }
  add(this: Mut<this>, s: string): void {
    this.parts.push(s);
  }
  async load(this: Mut<this>): Promise<string> {
    await sleep(1);
    this.parts.push("loaded");
    return this.parts.join(" ");
  }
  run(): string {
    return this.parts.join(" ");
  }
}
class Steps {
  n: i64 = 0;
  next(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Db {
  steps: Map<string, Steps> = new Map<string, Steps>([["a", new Steps()]]);
  list: Steps[] = [new Steps()];
  get query(): Query {
    return new Query();
  }
  get counter(): Steps {
    return new Steps();
  }
  get first(): Steps {
    return this.steps.get("a")!;
  }
  get all(): Steps[] {
    return this.list.slice();
  }
  static get fresh(): Query {
    return new Query();
  }
}
async function later(): Promise<string> {
  await sleep(1);
  return "a";
}
async function main(): Promise<void> {
  let db = new Db();
  let query = db.query;
  console.log(await query.where("a").where("b").load());
  const joined = (await later()) + db.query.where("b").run();
  console.log(joined);
}

// case: getter_fluent_call_unused
// error: 'where' can change its object, and the getter 'query' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'where' on that
class Query {
  parts: string[] = [];
  where(this: Mut<this>, s: string): Mut<this> {
    this.parts.push(s);
    return this;
  }
  add(this: Mut<this>, s: string): void {
    this.parts.push(s);
  }
  async load(this: Mut<this>): Promise<string> {
    await sleep(1);
    this.parts.push("loaded");
    return this.parts.join(" ");
  }
  run(): string {
    return this.parts.join(" ");
  }
}
class Steps {
  n: i64 = 0;
  next(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Db {
  steps: Map<string, Steps> = new Map<string, Steps>([["a", new Steps()]]);
  list: Steps[] = [new Steps()];
  get query(): Query {
    return new Query();
  }
  get counter(): Steps {
    return new Steps();
  }
  get first(): Steps {
    return this.steps.get("a")!;
  }
  get all(): Steps[] {
    return this.list.slice();
  }
  static get fresh(): Query {
    return new Query();
  }
}
function main(): void {
  let db = new Db();
  db.query.where("a").where("b");
}

// case: getter_fluent_call_ending_in_void
// error: 'where' can change its object, and the getter 'query' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'where' on that
class Query {
  parts: string[] = [];
  where(this: Mut<this>, s: string): Mut<this> {
    this.parts.push(s);
    return this;
  }
  add(this: Mut<this>, s: string): void {
    this.parts.push(s);
  }
  async load(this: Mut<this>): Promise<string> {
    await sleep(1);
    this.parts.push("loaded");
    return this.parts.join(" ");
  }
  run(): string {
    return this.parts.join(" ");
  }
}
class Steps {
  n: i64 = 0;
  next(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Db {
  steps: Map<string, Steps> = new Map<string, Steps>([["a", new Steps()]]);
  list: Steps[] = [new Steps()];
  get query(): Query {
    return new Query();
  }
  get counter(): Steps {
    return new Steps();
  }
  get first(): Steps {
    return this.steps.get("a")!;
  }
  get all(): Steps[] {
    return this.list.slice();
  }
  static get fresh(): Query {
    return new Query();
  }
}
function main(): void {
  let db = new Db();
  db.query.where("a").add("b");
}

// case: getter_void_call_in_a_callback
// error: 'add' can change its object, and the getter 'query' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'add' on that
class Query {
  parts: string[] = [];
  where(this: Mut<this>, s: string): Mut<this> {
    this.parts.push(s);
    return this;
  }
  add(this: Mut<this>, s: string): void {
    this.parts.push(s);
  }
  async load(this: Mut<this>): Promise<string> {
    await sleep(1);
    this.parts.push("loaded");
    return this.parts.join(" ");
  }
  run(): string {
    return this.parts.join(" ");
  }
}
class Steps {
  n: i64 = 0;
  next(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Db {
  steps: Map<string, Steps> = new Map<string, Steps>([["a", new Steps()]]);
  list: Steps[] = [new Steps()];
  get query(): Query {
    return new Query();
  }
  get counter(): Steps {
    return new Steps();
  }
  get first(): Steps {
    return this.steps.get("a")!;
  }
  get all(): Steps[] {
    return this.list.slice();
  }
  static get fresh(): Query {
    return new Query();
  }
}
function main(): void {
  let db = new Db();
  [1].forEach((x) => db.query.add(`${x}`));
}

// case: getter_held_value_changed_for_its_result
// error: 'next' can change its object, and the getter 'first' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'next' on that
class Query {
  parts: string[] = [];
  where(this: Mut<this>, s: string): Mut<this> {
    this.parts.push(s);
    return this;
  }
  add(this: Mut<this>, s: string): void {
    this.parts.push(s);
  }
  async load(this: Mut<this>): Promise<string> {
    await sleep(1);
    this.parts.push("loaded");
    return this.parts.join(" ");
  }
  run(): string {
    return this.parts.join(" ");
  }
}
class Steps {
  n: i64 = 0;
  next(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Db {
  steps: Map<string, Steps> = new Map<string, Steps>([["a", new Steps()]]);
  list: Steps[] = [new Steps()];
  get query(): Query {
    return new Query();
  }
  get counter(): Steps {
    return new Steps();
  }
  get first(): Steps {
    return this.steps.get("a")!;
  }
  get all(): Steps[] {
    return this.list.slice();
  }
  static get fresh(): Query {
    return new Query();
  }
}
function main(): void {
  let db = new Db();
  console.log(db.first.next());
}

// case: getter_held_element_changed_for_its_result
// error: 'next' can change its object, and the getter 'all' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'next' on that
class Query {
  parts: string[] = [];
  where(this: Mut<this>, s: string): Mut<this> {
    this.parts.push(s);
    return this;
  }
  add(this: Mut<this>, s: string): void {
    this.parts.push(s);
  }
  async load(this: Mut<this>): Promise<string> {
    await sleep(1);
    this.parts.push("loaded");
    return this.parts.join(" ");
  }
  run(): string {
    return this.parts.join(" ");
  }
}
class Steps {
  n: i64 = 0;
  next(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Db {
  steps: Map<string, Steps> = new Map<string, Steps>([["a", new Steps()]]);
  list: Steps[] = [new Steps()];
  get query(): Query {
    return new Query();
  }
  get counter(): Steps {
    return new Steps();
  }
  get first(): Steps {
    return this.steps.get("a")!;
  }
  get all(): Steps[] {
    return this.list.slice();
  }
  static get fresh(): Query {
    return new Query();
  }
}
function main(): void {
  let db = new Db();
  console.log(db.all[0].next());
}

// case: getter_fluent_call_kept
// error: 'kept' would keep borrowing this temporary, which is gone once its statement ends; give it a name first
class Query {
  parts: string[] = [];
  where(this: Mut<this>, s: string): Mut<this> {
    this.parts.push(s);
    return this;
  }
}
class Db {
  get query(): Query {
    return new Query();
  }
}
function main(): void {
  let db = new Db();
  const kept = db.query.where("a");
  console.log(kept.parts.length);
}

// case: getter_fluent_call_assigned_into
// error: 'where' can change its object, and the getter 'query' gives a value of its own
class Query {
  parts: string[] = [];
  where(this: Mut<this>, s: string): Mut<this> {
    this.parts.push(s);
    return this;
  }
}
class Db {
  get query(): Query {
    return new Query();
  }
}
function main(): void {
  let db = new Db();
  db.query.where("a").parts = [];
}

// case: getter_call_dropped_after_a_condition
// error: 'next' can change its object, and the getter 'counter' gives a value of its own
class Steps {
  n: i64 = 0;
  next(this: Mut<this>): boolean {
    this.n++;
    return this.n > 1;
  }
}
class Db {
  n: i64 = 1;
  get counter(): Steps {
    return new Steps();
  }
}
function main(): void {
  let db = new Db();
  db.n > 0 && db.counter.next();
}
// case: getter_giving_another_getters_copy
// error: 'add' can change its object, and the getter 'value' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'add' on that
class Q {
  n: i64 = 1;
  add(this: Mut<this>, k: i64): i64 {
    this.n += k;
    return this.n;
  }
}
class Holder {
  m: Map<string, Q> = new Map([["a", new Q()]]);
  yes: boolean = true;
  get held(): Q {
    return this.m.get("a")!;
  }
  find(): Q {
    return this.m.get("a")!;
  }
  get value(): Q {
    return this.held;
  }
}
function main(): void {
  let h = new Holder();
  console.log(h.value.add(5));
}
// case: getter_giving_a_methods_copy
// error: 'add' can change its object, and the getter 'value' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'add' on that
class Q {
  n: i64 = 1;
  add(this: Mut<this>, k: i64): i64 {
    this.n += k;
    return this.n;
  }
}
class Holder {
  m: Map<string, Q> = new Map([["a", new Q()]]);
  yes: boolean = true;
  get held(): Q {
    return this.m.get("a")!;
  }
  find(): Q {
    return this.m.get("a")!;
  }
  get value(): Q {
    return this.find();
  }
}
function main(): void {
  let h = new Holder();
  console.log(h.value.add(5));
}
// case: getter_giving_a_functions_copy
// error: 'add' can change its object, and the getter 'value' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'add' on that
function lookup(m: Ref<Map<string, Q>>): Q {
  return m.get("a")!;
}
class Q {
  n: i64 = 1;
  add(this: Mut<this>, k: i64): i64 {
    this.n += k;
    return this.n;
  }
}
class Holder {
  m: Map<string, Q> = new Map([["a", new Q()]]);
  yes: boolean = true;
  get held(): Q {
    return this.m.get("a")!;
  }
  find(): Q {
    return this.m.get("a")!;
  }
  get value(): Q {
    return lookup(this.m);
  }
}
function main(): void {
  let h = new Holder();
  console.log(h.value.add(5));
}
// case: getter_giving_a_copy_through_a_variable
// error: 'add' can change its object, and the getter 'value' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'add' on that
class Q {
  n: i64 = 1;
  add(this: Mut<this>, k: i64): i64 {
    this.n += k;
    return this.n;
  }
}
class Holder {
  m: Map<string, Q> = new Map([["a", new Q()]]);
  yes: boolean = true;
  get held(): Q {
    return this.m.get("a")!;
  }
  find(): Q {
    return this.m.get("a")!;
  }
  get value(): Q {
    let q = new Q();
    if (this.yes) q = this.held;
    return q;
  }
}
function main(): void {
  let h = new Holder();
  console.log(h.value.add(5));
}
// case: getter_giving_a_copy_from_a_choice
// error: 'add' can change its object, and the getter 'value' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'add' on that
class Q {
  n: i64 = 1;
  add(this: Mut<this>, k: i64): i64 {
    this.n += k;
    return this.n;
  }
}
class Holder {
  m: Map<string, Q> = new Map([["a", new Q()]]);
  yes: boolean = true;
  get held(): Q {
    return this.m.get("a")!;
  }
  find(): Q {
    return this.m.get("a")!;
  }
  get value(): Q {
    return this.yes ? this.held : new Q();
  }
}
function main(): void {
  let h = new Holder();
  console.log(h.value.add(5));
}
// case: getter_giving_a_copy_or_a_default
// error: 'add' can change its object, and the getter 'value' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'add' on that
class Q {
  n: i64 = 1;
  add(this: Mut<this>, k: i64): i64 {
    this.n += k;
    return this.n;
  }
}
class Holder {
  m: Map<string, Q> = new Map([["a", new Q()]]);
  yes: boolean = true;
  get held(): Q {
    return this.m.get("a")!;
  }
  find(): Q {
    return this.m.get("a")!;
  }
  get value(): Q {
    const none: Q | null = null;
    return none ?? this.find();
  }
}
function main(): void {
  let h = new Holder();
  console.log(h.value.add(5));
}
// case: getter_giving_a_copy_through_as
// error: 'add' can change its object, and the getter 'value' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'add' on that
class Q {
  n: i64 = 1;
  add(this: Mut<this>, k: i64): i64 {
    this.n += k;
    return this.n;
  }
}
class Holder {
  m: Map<string, Q> = new Map([["a", new Q()]]);
  yes: boolean = true;
  get held(): Q {
    return this.m.get("a")!;
  }
  find(): Q {
    return this.m.get("a")!;
  }
  get value(): Q {
    return this.held as Q;
  }
}
function main(): void {
  let h = new Holder();
  console.log(h.value.add(5));
}
// case: getter_giving_a_copy_from_a_match
// error: 'add' can change its object, and the getter 'value' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'add' on that
class Q {
  n: i64 = 1;
  add(this: Mut<this>, k: i64): i64 {
    this.n += k;
    return this.n;
  }
}
class Holder {
  m: Map<string, Q> = new Map([["a", new Q()]]);
  yes: boolean = true;
  get held(): Q {
    return this.m.get("a")!;
  }
  find(): Q {
    return this.m.get("a")!;
  }
  get value(): Q {
    return match (this.yes) {
      case true => this.held,
      case false => new Q(),
    };
  }
}
function main(): void {
  let h = new Holder();
  console.log(h.value.add(5));
}
// case: getter_giving_a_copy_early
// error: 'add' can change its object, and the getter 'value' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'add' on that
class Q {
  n: i64 = 1;
  add(this: Mut<this>, k: i64): i64 {
    this.n += k;
    return this.n;
  }
}
class Holder {
  m: Map<string, Q> = new Map([["a", new Q()]]);
  yes: boolean = true;
  get held(): Q {
    return this.m.get("a")!;
  }
  find(): Q {
    return this.m.get("a")!;
  }
  get value(): Q {
    if (this.yes) return this.find();
    return new Q();
  }
}
function main(): void {
  let h = new Holder();
  console.log(h.value.add(5));
}
// case: getter_giving_a_copy_inside_an_object
// error: 'add' can change its object, and the getter 'value' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'add' on that
class Q {
  n: i64 = 1;
  add(this: Mut<this>, k: i64): i64 {
    this.n += k;
    return this.n;
  }
}
class Holder {
  m: Map<string, Q> = new Map([["a", new Q()]]);
  yes: boolean = true;
  get held(): Q {
    return this.m.get("a")!;
  }
  find(): Q {
    return this.m.get("a")!;
  }
  get value(): Q {
    const all = [new Q(), this.held];
    return all.at(1)!;
  }
}
function main(): void {
  let h = new Holder();
  console.log(h.value.add(5));
}
// case: getter_giving_a_copy_put_in_an_array
// error: 'add' can change its object, and the getter 'value' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'add' on that
function fill(all: Mut<Q[]>, m: Ref<Map<string, Q>>): void {
  all.push(m.get("a")!);
}
class Q {
  n: i64 = 1;
  add(this: Mut<this>, k: i64): i64 {
    this.n += k;
    return this.n;
  }
}
class Holder {
  m: Map<string, Q> = new Map([["a", new Q()]]);
  yes: boolean = true;
  get held(): Q {
    return this.m.get("a")!;
  }
  find(): Q {
    return this.m.get("a")!;
  }
  get value(): Q {
    let all: Q[] = [];
    fill(all, this.m);
    return all.at(0)!;
  }
}
function main(): void {
  let h = new Holder();
  console.log(h.value.add(5));
}
// case: getter_giving_a_copy_from_a_closure
// error: 'add' can change its object, and the getter 'value' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'add' on that
class Q {
  n: i64 = 1;
  add(this: Mut<this>, k: i64): i64 {
    this.n += k;
    return this.n;
  }
}
class Holder {
  m: Map<string, Q> = new Map([["a", new Q()]]);
  yes: boolean = true;
  get held(): Q {
    return this.m.get("a")!;
  }
  find(): Q {
    return this.m.get("a")!;
  }
  get value(): Q {
    const get = () => this.held;
    return get();
  }
}
function main(): void {
  let h = new Holder();
  console.log(h.value.add(5));
}
// case: getter_giving_a_copy_from_a_generic
// error: 'add' can change its object, and the getter 'value' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'add' on that
function first<T>(xs: Ref<T[]>): T {
  return xs.at(0)!;
}
class Q {
  n: i64 = 1;
  add(this: Mut<this>, k: i64): i64 {
    this.n += k;
    return this.n;
  }
}
class Holder {
  m: Map<string, Q> = new Map([["a", new Q()]]);
  yes: boolean = true;
  get held(): Q {
    return this.m.get("a")!;
  }
  find(): Q {
    return this.m.get("a")!;
  }
  get value(): Q {
    return first([...this.m.values()]);
  }
}
function main(): void {
  let h = new Holder();
  console.log(h.value.add(5));
}
// case: getter_giving_a_copy_from_recursion
// error: 'add' can change its object, and the getter 'value' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'add' on that
function deep(m: Ref<Map<string, Q>>, n: i64): Q {
  return n > 0 ? deep(m, n - 1) : m.get("a")!;
}
class Q {
  n: i64 = 1;
  add(this: Mut<this>, k: i64): i64 {
    this.n += k;
    return this.n;
  }
}
class Holder {
  m: Map<string, Q> = new Map([["a", new Q()]]);
  yes: boolean = true;
  get held(): Q {
    return this.m.get("a")!;
  }
  find(): Q {
    return this.m.get("a")!;
  }
  get value(): Q {
    return deep(this.m, 3);
  }
}
function main(): void {
  let h = new Holder();
  console.log(h.value.add(5));
}
// case: getter_static_giving_a_copy
// error: 'add' can change its object, and the getter 'value' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'add' on that
class Q {
  n: i64 = 1;
  add(this: Mut<this>, k: i64): i64 {
    this.n += k;
    return this.n;
  }
}
const all = new Map<string, Q>([["a", new Q()]]);
class Registry {
  static find(): Q {
    return all.get("a")!;
  }
  static get value(): Q {
    return Registry.find();
  }
}
function main(): void {
  console.log(Registry.value.add(5));
}
// case: getter_giving_a_base_getters_copy
// error: 'add' can change its object, and the getter 'value' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'add' on that
class Q {
  n: i64 = 1;
  add(this: Mut<this>, k: i64): i64 {
    this.n += k;
    return this.n;
  }
}
class Base {
  m: Map<string, Q> = new Map([["a", new Q()]]);
  get first(): Q {
    return this.m.get("a")!;
  }
}
class Sub extends Base {
  get value(): Q {
    return this.first;
  }
}
function main(): void {
  let s = new Sub();
  console.log(s.value.add(5));
}
// case: getter_overriding_to_give_a_copy
// error: 'add' can change its object, and the getter 'first' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'add' on that
class Q {
  n: i64 = 1;
  add(this: Mut<this>, k: i64): i64 {
    this.n += k;
    return this.n;
  }
}
class Base {
  m: Map<string, Q> = new Map([["a", new Q()]]);
  get first(): Q {
    return new Q();
  }
}
class Sub extends Base {
  override get first(): Q {
    return this.m.get("a")!;
  }
}
function main(): void {
  let s = new Sub();
  console.log(s.first.add(5));
}
// case: getter_giving_an_interfaces_copy
// error: 'add' can change its object, and the getter 'value' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'add' on that
class Q {
  n: i64 = 1;
  add(this: Mut<this>, k: i64): i64 {
    this.n += k;
    return this.n;
  }
}
interface Source {
  take(): Q;
}
class Fresh implements Source {
  take(): Q {
    return new Q();
  }
}
class Kept implements Source {
  m: Map<string, Q> = new Map([["a", new Q()]]);
  take(): Q {
    return this.m.get("a")!;
  }
}
class Holder {
  source: Dyn<Source>;
  constructor(source: Dyn<Source>) {
    this.source = source;
  }
  get value(): Q {
    return this.source.take();
  }
}
function main(): void {
  let h = new Holder(new Fresh());
  console.log(h.value.add(5));
  let k = new Holder(new Kept());
  console.log(k.value.add(5));
}
// case: getter_giving_a_methods_array_sorted
// error: 'sort' can change its object, and the getter 'row' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'sort' on that
class Holder {
  rows: Map<string, i64[]> = new Map([["a", [3, 1]]]);
  find(): i64[] {
    return this.rows.get("a")!;
  }
  get row(): i64[] {
    return this.find();
  }
}
function main(): void {
  let h = new Holder();
  console.log(h.row.sort());
}
// case: getter_giving_a_methods_array_reversed
// error: 'reverse' can change its object, and the getter 'row' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'reverse' on that
class Holder {
  rows: Map<string, i64[]> = new Map([["a", [3, 1]]]);
  find(): i64[] {
    return this.rows.get("a")!;
  }
  get row(): i64[] {
    return this.find();
  }
}
function main(): void {
  let h = new Holder();
  console.log(h.row.reverse());
}
// case: getter_giving_made_values
// expect: 6 6 6 7 6 6
// expect: 6 6 1
// expect: [ 1, 3 ] [ 1, 3 ]
class Q {
  n: i64 = 1;
  add(this: Mut<this>, k: i64): i64 {
    this.n += k;
    return this.n;
  }
}
function make(): Q {
  return new Q();
}
function same<T>(x: T): T {
  return x;
}
function run<T>(f: () => T): T {
  return f();
}
class Holder {
  m: Map<string, Q> = new Map([["a", new Q()]]);
  rows: Map<string, i64[]> = new Map([["a", [3, 1]]]);
  yes: boolean = true;
  find(): Q {
    return this.m.get("a")!;
  }
  get made(): Q {
    return make();
  }
  get again(): Q {
    return this.made;
  }
  get cloned(): Q {
    return this.find().clone();
  }
  get changed(): Q {
    let q = new Q();
    if (this.yes) q.add(1);
    return q;
  }
  get chosen(): Q {
    const q: Q | null = this.yes ? null : same(new Q());
    return match (this.yes) {
      case true => q ?? this.made,
      case false => new Q(),
    };
  }
  get called(): Q {
    return run(() => same(new Q()));
  }
  get listed(): Q {
    let all: Q[] = [];
    all.push(new Q());
    return all.at(0)!;
  }
  get row(): i64[] {
    return this.rows.get("a")!.slice();
  }
  get counts(): i64[] {
    return [...this.rows.get("a")!];
  }
}
function main(): void {
  let h = new Holder();
  console.log(h.made.add(5), h.again.add(5), h.cloned.add(5), h.changed.add(5), h.chosen.add(5), h.called.add(5));
  console.log(h.listed.add(5), h.find().add(5), h.m.get("a")!.n);
  console.log(h.row.sort(), h.counts.reverse());
}
// case: getter_taking_out_a_copy_a_method_put_in
// error: 'add' can change its object, and the getter 'value' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'add' on that
class Q {
  n: i64 = 1;
  add(this: Mut<this>, k: i64): i64 {
    this.n += k;
    return this.n;
  }
}
class Holder {
  m: Map<string, Q> = new Map([["a", new Q()]]);
  yes: boolean = true;
  get held(): Q {
    return this.m.get("a")!;
  }
  find(): Q {
    return this.m.get("a")!;
  }
  fill(all: Mut<Q[]>): void {
    all.push(this.m.get("a")!);
  }
  get value(): Q {
    let all: Q[] = [];
    this.fill(all);
    return all.pop()!;
  }
}
function main(): void {
  let h = new Holder();
  console.log(h.value.add(5));
}
// case: getter_taking_out_a_copy_another_object_put_in
// error: 'add' can change its object, and the getter 'value' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'add' on that
class Filler {
  m: Map<string, Q> = new Map([["a", new Q()]]);
  fill(all: Mut<Q[]>): void {
    all.push(this.m.get("a")!);
  }
}
class Q {
  n: i64 = 1;
  add(this: Mut<this>, k: i64): i64 {
    this.n += k;
    return this.n;
  }
}
class Holder {
  m: Map<string, Q> = new Map([["a", new Q()]]);
  yes: boolean = true;
  get held(): Q {
    return this.m.get("a")!;
  }
  find(): Q {
    return this.m.get("a")!;
  }
  filler: Filler = new Filler();
  get value(): Q {
    let all: Q[] = [];
    this.filler.fill(all);
    return all.at(0)!;
  }
}
function main(): void {
  let h = new Holder();
  console.log(h.value.add(5));
}
// case: getter_taking_out_a_copy_a_recursive_method_put_in
// error: 'add' can change its object, and the getter 'value' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'add' on that
class Q {
  n: i64 = 1;
  add(this: Mut<this>, k: i64): i64 {
    this.n += k;
    return this.n;
  }
}
class Holder {
  m: Map<string, Q> = new Map([["a", new Q()]]);
  yes: boolean = true;
  get held(): Q {
    return this.m.get("a")!;
  }
  find(): Q {
    return this.m.get("a")!;
  }
  walk(all: Mut<Q[]>, n: i64): void {
    if (n > 0) this.walk(all, n - 1);
    else all.push(this.m.get("a")!);
  }
  get value(): Q {
    let all: Q[] = [];
    this.walk(all, 2);
    return all.shift()!;
  }
}
function main(): void {
  let h = new Holder();
  console.log(h.value.add(5));
}
// case: getter_taking_out_a_copy_a_closure_put_in
// error: 'add' can change its object, and the getter 'value' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'add' on that
class Q {
  n: i64 = 1;
  add(this: Mut<this>, k: i64): i64 {
    this.n += k;
    return this.n;
  }
}
class Holder {
  m: Map<string, Q> = new Map([["a", new Q()]]);
  yes: boolean = true;
  get held(): Q {
    return this.m.get("a")!;
  }
  find(): Q {
    return this.m.get("a")!;
  }
  get value(): Q {
    let all: Q[] = [];
    const fill = (x: Mut<Q[]>) => {
      x.push(this.m.get("a")!);
    };
    fill(all);
    const { q } = { q: all.pop()! };
    return q;
  }
}
function main(): void {
  let h = new Holder();
  console.log(h.value.add(5));
}
// case: getter_taking_out_a_copy_an_interface_put_in
// error: 'add' can change its object, and the getter 'value' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'add' on that
interface Fills {
  fill(all: Mut<Q[]>): void;
}
class Filler implements Fills {
  m: Map<string, Q> = new Map([["a", new Q()]]);
  fill(all: Mut<Q[]>): void {
    all.push(this.m.get("a")!);
  }
}
class Q {
  n: i64 = 1;
  add(this: Mut<this>, k: i64): i64 {
    this.n += k;
    return this.n;
  }
}
class Holder {
  m: Map<string, Q> = new Map([["a", new Q()]]);
  yes: boolean = true;
  get held(): Q {
    return this.m.get("a")!;
  }
  find(): Q {
    return this.m.get("a")!;
  }
  filler: Dyn<Fills> = new Filler();
  get value(): Q {
    let all: Q[] = [];
    this.filler.fill(all);
    return all.pop()!;
  }
}
function main(): void {
  let h = new Holder();
  console.log(h.value.add(5));
}
// case: getter_taking_out_a_copy_put_in_through_a_kept_reference
// error: 'add' can change its object, and the getter 'value' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'add' on that
class Into<A extends Lifetime> {
  all: Mut<Q[], A>;
  constructor(all: Mut<Q[], A>) {
    this.all = all;
  }
  put(this: Mut<this>, q: Q): void {
    this.all.push(q);
  }
}
class Q {
  n: i64 = 1;
  add(this: Mut<this>, k: i64): i64 {
    this.n += k;
    return this.n;
  }
}
class Holder {
  m: Map<string, Q> = new Map([["a", new Q()]]);
  yes: boolean = true;
  get held(): Q {
    return this.m.get("a")!;
  }
  find(): Q {
    return this.m.get("a")!;
  }
  get value(): Q {
    let all: Q[] = [];
    {
      let into = new Into(all);
      into.put(this.held);
    }
    return all.pop()!;
  }
}
function main(): void {
  let h = new Holder();
  console.log(h.value.add(5));
}
// case: getter_giving_a_variable_a_function_replaced
// error: 'add' can change its object, and the getter 'value' gives a value of its own, so a change to it would be lost; read it into a 'let' and call 'add' on that
function replace(q: Mut<Q>, m: Ref<Map<string, Q>>): void {
  q = m.get("a")!;
}
class Q {
  n: i64 = 1;
  add(this: Mut<this>, k: i64): i64 {
    this.n += k;
    return this.n;
  }
}
class Holder {
  m: Map<string, Q> = new Map([["a", new Q()]]);
  yes: boolean = true;
  get held(): Q {
    return this.m.get("a")!;
  }
  find(): Q {
    return this.m.get("a")!;
  }
  get value(): Q {
    let q = new Q();
    replace(q, this.m);
    return q;
  }
}
function main(): void {
  let h = new Holder();
  console.log(h.value.add(5));
}
// case: getter_giving_an_array_a_closure_fills
// expect: 1,2 2,1 a,b 1,2 a1,a2,b1,b2
// expect: 6 6 7 7
import { take } from "std:mem";
class Row {
  n: i64;
  constructor(n: i64) {
    this.n = n;
  }
  add(this: Mut<this>, k: i64): i64 {
    this.n += k;
    return this.n;
  }
}
function build(n: i64): Row {
  if (n === 0) return new Row(1);
  return build(n - 1);
}
class Rows {
  rows: Row[] = [new Row(2), new Row(1)];
  byName: Map<string, Row> = new Map([
    ["b", new Row(2)],
    ["a", new Row(1)],
  ]);
  get numbers(): i64[] {
    let out: i64[] = [];
    this.rows.forEach((r) => {
      out.push(r.n);
    });
    return out;
  }
  get added(): i64[] {
    let out: i64[] = [];
    const add = (n: i64) => {
      out.push(n);
    };
    add(1);
    this.rows.forEach((r) => {
      if (r.n > 1) add(r.n);
    });
    return out;
  }
  get names(): string[] {
    let out: string[] = [];
    this.byName.forEach((_, name) => {
      out.push(name);
    });
    return out;
  }
  get reduced(): i64[] {
    const none: i64[] = [];
    return this.rows.reduce((all, r) => {
      all.push(r.n);
      return all;
    }, none);
  }
  get pairs(): string[] {
    let out: string[] = [];
    this.byName.forEach((_, name) => {
      this.rows.forEach((r) => {
        out.push(`${name}${r.n}`);
      });
    });
    return out;
  }
  get built(): Row {
    return build(3);
  }
  get filled(): Row {
    let all: Row[] = [];
    this.fill(all);
    return all.pop()!;
  }
  get made(): Row {
    let all: Row[] = [];
    const add = (r: Row) => {
      all.push(r);
    };
    add(new Row(2));
    return all.pop()!;
  }
  get taken(): Row {
    let all: Row[] = [new Row(2)];
    let got = take(all);
    return got.pop()!;
  }
  fill(all: Mut<Row[]>): void {
    this.rows.forEach((r) => {
      all.push(new Row(r.n));
    });
  }
}
function main(): void {
  let r = new Rows();
  console.log(
    r.numbers.sort().join(),
    r.added.reverse().join(),
    r.names.sort().join(),
    r.reduced.sort().join(),
    r.pairs.sort().join(),
  );
  console.log(r.built.add(5), r.filled.add(5), r.made.add(5), r.taken.add(5));
}
