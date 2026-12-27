// case: object_literal_methods_basic
// expect: 25 7
// expect: hi fish
// Methods and getters in an object literal read its properties through 'this'.
function main() {
  const p = { x: 3, y: 4, norm() { return this.x * this.x + this.y * this.y; }, get sum() { return this.x + this.y; } };
  console.log(p.norm(), p.sum);
  const name = "fish";
  const g = { name, greet(): string { return "hi " + this.name; } };
  console.log(g.greet());
}
// case: object_literal_methods_mut_this
// expect: 5 10
// expect: 10
// A method declaring 'this: Mut<this>' changes the object, and a setter does, as in a class.
function main() {
  let counter = {
    count: 0,
    inc(this: Mut<this>, by: i64) { this.count += by; },
    get doubled() { return this.count * 2; },
    set value(v: i64) { this.count = v; },
  };
  counter.inc(2);
  counter.inc(3);
  console.log(counter.count, counter.doubled);
  counter.value = 10;
  console.log(counter.count);
}
// case: object_literal_methods_read_only
// error: cannot assign to 'this.n' because 'this' is read-only here; declare 'this: Mut<this>'
function main() {
  let o = { n: 0, bump() { this.n = 1; } };
  o.bump();
}
// case: object_literal_methods_fits
// expect: 6 2
// The object fits an object type with a method, and one with its fields.
type Area = { area(): i64 };
function measure(s: Area): i64 { return s.area(); }
function width(o: { w: i64 }): i64 { return o.w; }
function main() {
  const r = { w: 2, h: 3, area() { return this.w * this.h; } };
  const s = { w: 2, h: 3, area() { return this.w * this.h; } };
  console.log(measure(r), width(s));
}
// case: object_literal_methods_factories
// expect: hi fish 42
// Literals returned from a function and from an arrow, each an instance of its own type.
function make(name: string) { return { name, greet() { return "hi " + this.name; } }; }
const twice = (n: i64) => ({ n, doubled(): i64 { return this.n * 2; } });
function main() {
  console.log(make("fish").greet(), twice(21).doubled());
}
// case: object_literal_methods_nested
// expect: 3
// A literal inside a method is made inside it.
function main() {
  const outer = { k: 2, inner() { return { v: this.k, next(): i64 { return this.v + 1; } }; } };
  console.log(outer.inner().next());
}
// case: object_literal_methods_generic_types
// expect: 3 two
// Each literal's properties keep the types they were given.
function main() {
  const a = { v: 1, plus(x: i64): i64 { return this.v + x; } };
  const b = { v: "two", shown(): string { return this.v; } };
  console.log(a.plus(2), b.shown());
}
// case: object_literal_methods_capture
// error: a method in an object literal can't use 'base' from the function around it yet
function main() {
  const base = 10;
  const o = { add(x: i64) { return base + x; } };
  console.log(o.add(1));
}
// case: object_literal_methods_as_function_fields
// expect: start 1
// expect: start 2
// expect: start 3
// expect: named fish 4
// expect: 9
// expect: inner 5
// expect: nothing
// expect: pushed y
// A method written where a type holds a function in a field is that function.
type Hooks = { name?: string; start?: (n: i64) => void; end?: () => void };
type Needed = { add: (a: i64, b: i64) => i64 };
type Nested = { make?: () => i64 };
type Source<T> = { push?: (x: T) => void };

class Holder<T> {
  private source: Source<T>;
  constructor(source?: Source<T>) {
    this.source = source ?? {};
  }
  push(x: T): void {
    if (this.source.push !== null) this.source.push(x);
    else console.log("nothing");
  }
}

function run(h: Hooks, n: i64): void {
  const start = h.start;
  if (start !== null) start(n);
  else console.log("no start");
  const end = h.end;
  if (end !== null) end();
}

function maybe(h?: Hooks): void {
  if (h !== null) run(h, 2);
}

function hooks(): Hooks {
  return {
    start(n: i64) {
      console.log("start", n);
    },
  };
}

function main(): void {
  run(
    {
      start(n: i64) {
        console.log("start", n);
      },
    },
    1,
  );
  maybe({
    start(n: i64) {
      console.log("start", n);
    },
  });
  run(hooks(), 3);
  const named: Hooks = {
    name: "fish",
    start(n: i64) {
      console.log("named fish", n);
    },
  };
  run(named, 4);
  const needed: Needed = {
    add(a: i64, b: i64) {
      return a + b;
    },
  };
  console.log(needed.add(4, 5));
  const nested: Nested = {
    make() {
      const inner = {
        n: 5,
        get(): i64 {
          return this.n;
        },
      };
      console.log("inner", inner.get());
      return inner.n;
    },
  };
  const make = nested.make;
  if (make !== null) make();
  new Holder<string>({}).push("x");
  const pushed = new Holder<string>({
    push(x: string) {
      console.log("pushed", x);
    },
  });
  pushed.push("y");
}
// case: object_literal_methods_this_as_function_field
// error: error[E0101]
// error: 'start' is a method of
// A function field has no `this` to give the method, so it is refused rather than left out.
type Hooks = { n?: i64; start?: () => void };
function run(h: Hooks): void {
  const start = h.start;
  if (start !== null) start();
}
function main(): void {
  run({
    n: 1,
    start() {
      console.log(this.n);
    },
  });
}
// case: object_literal_methods_class_as_function_field
// error: error[E0101]
// error: 'start' is a method of 'Runner'
type Hooks = { start?: () => void };
class Base {
  start(): void {
    console.log("started");
  }
}
class Runner extends Base {}
function run(h: Hooks): void {
  const start = h.start;
  if (start !== null) start();
}
function main(): void {
  run(new Runner());
}
// case: object_literal_methods_getter_as_optional_field
// error: error[E0101]
// error: 'y' is a getter or setter of 'Point', and '{ x: i64; y?: i64 }' holds it as a field; pass an object made of its values, as in '{ y: value.y }'
class Point {
  constructor(public x: i64) {}
  get y(): i64 {
    return 5;
  }
}
type Place = { x: i64; y?: i64 };
function sum(p: Place): i64 {
  return p.x + (p.y ?? 0);
}
function main(): void {
  console.log(sum(new Point(1)));
}
