// case: rest_arrow
// expect: 0 3 6
// expect: a:x,y b:
// A rest parameter on an arrow gathers a call's trailing arguments, spread ones too.
function main() {
  const count = (...xs: i64[]) => xs.length;
  const sum = (...xs: i64[]): i64 => { let t = 0; for (const x of xs) t += x; return t; };
  const ys = [1, 2];
  console.log(count(), count(1, ...ys), sum(1, 2, 3));
  const tag = (label: string, ...rest: string[]) => label + ":" + rest.join(",");
  console.log(tag("a", "x", "y"), tag("b"));
}
// case: rest_arrow_gathers
// error: '(...xs: i64[]) => usize' gathers its last arguments into an array, so this closure takes them as '...xs'
function apply(f: (...xs: i64[]) => usize): usize { return f(1); }
function main() { console.log(apply((xs) => xs.length)); }
// case: rest_arrow_one_by_one
// error: '(x: i64) => usize' passes its arguments one by one, so this closure can't gather them into '...xs'
function apply(f: (x: i64) => usize): usize { return f(1); }
function main() { console.log(apply((...xs) => xs.length)); }
// case: rest_arrow_too_few
// error: expected at least 1 argument, but got 0
function main() { const f = (a: i64, ...xs: i64[]) => xs.length + 1; console.log(f()); }
// case: rest_forms
// expect: 1 4
// expect: 0 0 2
// expect: 2 s1,s1 2
// expect: 3 2 a1
// expect: 2
// Rest parameters filled through super(...), an inherited constructor, after an optional
// parameter, in generic functions with and without trailing arguments, and on a generic class.
class A { xs: i64[]; constructor(...xs: i64[]) { this.xs = xs; } }
class B extends A { constructor(a: i64) { super(a); } }
class C extends A {}
class P { n: i64; constructor(n: i64) { this.n = n; } }
class Bag<T> { items: T[]; constructor(...items: T[]) { this.items = items; } }
function f(a?: i64, ...xs: i64[]): usize { return xs.length; }
function dup<T>(xs: Ref<T[]>): T[] { return [...xs, ...xs]; }
function wrap<T>(x: T, ...more: T[]): T[] { return [x, ...more]; }
function main() {
  console.log(new B(7).xs.length, new C(1, 2, 3, 4).xs.length);
  console.log(f(), f(5), f(5, 6, 7));
  const a = [new P(1)];
  console.log(dup(a).length, dup(["s" + 1]).join(), dup([1]).length);
  console.log(wrap(1, 2, 3).length, wrap(new P(1), new P(2)).length, wrap("a" + 1).join());
  console.log(new Bag<string>("a" + 1, "b").items.length);
}
// case: rest_function_type
// expect: 6 a:x,y 2
// A function type's rest parameter: an arrow given as one gathers, and a call of it, stored or
// passed, packs the trailing arguments.
type Sum = (...xs: i64[]) => i64;
function apply(f: Sum): i64 { return f(1, 2, 3); }
function label(f: (head: string, ...rest: string[]) => string): string { return f("a", "x", "y"); }
class Holder { f: Sum; constructor(f: Sum) { this.f = f; } }
function main() {
  const h = new Holder((...xs) => xs.length as i64);
  console.log(apply((...xs) => { let t = 0; for (const x of xs) t += x; return t; }), label((h, ...r) => h + ":" + r.join(",")), h.f(4, 5));
}
// case: rest_function_type_mismatch
// error: is not assignable to parameter of type '(...xs: i64[]) => usize'
function apply(f: (...xs: i64[]) => usize): usize { return f(1); }
function main() { const g = (xs: i64[]) => xs.length; console.log(apply(g)); }
// case: rest_interface
// expect: 6 2
// An interface method's rest parameter: a call through a bound or a Dyn packs the trailing arguments.
interface Sum { add(...xs: i64[]): i64; }
class Adder implements Sum { add(...xs: i64[]): i64 { let t = 0; for (const x of xs) t += x; return t; } }
class Counter implements Sum { add(...xs: i64[]): i64 { return xs.length as i64; } }
function total<S extends Sum>(s: Ref<S>): i64 { return s.add(1, 2, 3); }
function main() {
  const d: Dyn<Sum> = new Counter();
  console.log(total(new Adder()), d.add(4, 5));
}
// case: rest_not_last
// error: a rest parameter has to be the last one, since it takes every argument after those before it
function f(...xs: i64[], y: i64): i64 { return y; } function main() {}
// case: rest_parameter
function f(...xs: i64) {}

function main() {}
// error: a rest parameter takes an array of the values, as in '...xs: i64[]'
// error: function f(...xs: i64) {}
// error:                   ^^^
// case: rest_params
// expect: 0 1 6 6 16 3
// expect: a: b:x,y1 c:p,q
// expect: 2 1 0
// expect: 2 1 3 0
// Rest parameters on functions, generic functions, constructors, methods and statics, filled by
// trailing arguments and spread arguments.
class P { n: i64; constructor(n: i64) { this.n = n; } }
function sum(...xs: i64[]): i64 { let t = 0; for (const x of xs) t += x; return t; }
function tagged(label: string, ...rest: string[]): string { return label + ":" + rest.join(","); }
function count<T>(...xs: T[]): usize { return xs.length; }
class Bag { items: P[]; constructor(...items: P[]) { this.items = items; } add(...more: P[]): usize { return more.length; } static of(...ns: i64[]): usize { return ns.length; } }
function main() {
  const xs = [1, 2, 3];
  console.log(sum(), sum(1), sum(1, 2, 3), sum(...xs), sum(0, ...xs, 10), xs.length);
  console.log(tagged("a"), tagged("b", "x", "y" + 1), tagged("c", ...["p", "q"]));
  console.log(count(1, 2), count("a"), count<string>());
  const b = new Bag(new P(1), new P(2));
  console.log(b.items.length, b.add(new P(3)), Bag.of(1, 2, 3), new Bag().items.length);
}
// case: rest_too_few
// error: expected at least 1 argument, but got 0
function f(a: i64, ...xs: i64[]): usize { return xs.length; } function main() { console.log(f()); }

// case: rest_pattern_copying_what_changes_in_place
// A rest is a new object, so what a match only borrows would go into it as a copy.
// errors: 5
// error: '...q' would copy the Cell this value holds into a new object, and a change made there would be lost
// error: '...q' would copy the Lock this value holds into a new object
// error: '...q' would copy the Atomic this value holds into a new object
// error: '...q' would copy the Cell this value holds into a new object
// error: '...q' would copy the Cell this value holds into a new object
class Seat {
  taken: Cell<i64> = new Cell(1);
}
type Row = { seat: Seat; k: i64 };
const first: Row = { seat: new Seat(), k: 1 };

function plain(): void {
  const a: Row = { seat: new Seat(), k: 1 };
  match (a) {
    case { k, ...q } => q.seat.taken.set(5),
  };
}
function locked(): void {
  const a = { l: new Lock(1), k: 1 };
  match (a) {
    case { k, ...q } => q.l.update((v) => { v += 1; }),
  };
}
function counted(c: boolean): void {
  const a = { n: new Atomic<i64>(1), k: 1 };
  const b = { n: new Atomic<i64>(1), k: 1 };
  match (c ? a : b) {
    case { k, ...q } => {
      q.n.add(1);
    },
  };
}
function tested(): void {
  const a: Row = { seat: new Seat(), k: 1 };
  if (a matches { k, ...q }) q.seat.taken.set(5);
}
function declared(): void {
  const { k, ...q } = first;
  q.seat.taken.set(5);
}
function main(): void {}

// case: rest_pattern_over_what_changes_in_place
// expect: 5 t
// expect: 1 t
// expect: 6
// expect: 7
class Seat {
  taken: Cell<i64> = new Cell(1);
}
type Row = { seat: Seat; k: i64; tag: string };
function row(): Row {
  return { seat: new Seat(), k: 1, tag: "t" };
}
function main(): void {
  match (row()) {
    case { k, ...q } => {
      q.seat.taken.set(5);
      console.log(q.seat.taken.get(), q.tag);
    },
  };
  const a = row();
  match (a) {
    case { seat, ...q } => {
      seat.taken.set(6);
      console.log(q.k, q.tag);
    },
  };
  console.log(a.seat.taken.get());
  const { k, ...q } = a;
  q.seat.taken.set(7);
  console.log(q.seat.taken.get());
}
