// case: function_field_from_constructor
// expect: closed
class Button {
  onClose: () => void;
  constructor(cb: () => void) {
    this.onClose = cb;
  }
  close(): void {
    this.onClose();
  }
}
function main() {
  const b = new Button(() => console.log("closed"));
  b.close();
}
// case: function_field_optional
// expect: bye
class Dialog {
  onClose: (() => void) | undefined = undefined;
  close(): void {
    this.onClose?.();
  }
}
function main() {
  let d = new Dialog();
  d.close();
  d.onClose = () => console.log("bye");
  d.close();
}
// case: function_field_initializer
// expect: 3
// expect: 6
class Ops {
  add = (a: i64, b: i64): i64 => a + b;
  scale: (n: i64) => i64 = (n) => n * 3;
}
function main() {
  const o = new Ops();
  console.log(o.add(1, 2));
  console.log(o.scale(2));
}
// case: function_field_captures_this
// error: error[E0210]: this arrow uses 'this', so storing it in a field would leave the object holding a borrow of itself; make it a method
class Counter {
  n: i64 = 0;
  bump = () => this.n + 1;
}
function main() {
  const c = new Counter();
  console.log(c.bump());
}
// case: function_field_assigned_captures_this
// error: error[E0210]: this arrow uses 'this'
class Counter {
  n: i64 = 0;
  bump: () => i64 = () => 0;
  wire(this: Mut<this>): void {
    this.bump = () => this.n;
  }
}
function main() {
  let c = new Counter();
  c.wire();
}
// case: function_field_arrow_return_type
// expect: 1
class Holder {
  make = (): i64 => 1;
}
function main() {
  const h = new Holder();
  console.log(h.make());
}
// case: field_function_returns_a_function
type Adder = { made: () => (n: i64) => i64 };
type Deep = { a: () => () => (n: i64) => i64 };
class Holder {
  made: (by: i64) => (n: i64) => i64;
  constructor(made: (by: i64) => (n: i64) => i64) {
    this.made = made;
  }
}
interface Maker {
  make(by: i64): (n: i64) => i64;
}
class Adding implements Maker {
  make(by: i64): (n: i64) => i64 {
    return (n: i64) => n + by;
  }
}
function use(m: Dyn<Maker>): i64 {
  const g = m.make(3);
  return g(4);
}
function main(): void {
  const unused: Adder = { made: () => (n: i64) => n + 1 };
  const p: Adder = { made: () => (n: i64) => n + 1 };
  const g = p.made();
  console.log(g(1), p.made()(2));
  const d: Deep = { a: () => () => (n: i64) => n * 2 };
  console.log(d.a()()(4));
  const h = new Holder((by: i64) => (n: i64) => n + by);
  console.log(h.made(10)(5));
  console.log(use(new Adding()));
}
// expect: 2 3
// expect: 8
// expect: 15
// expect: 7
// case: parameter_function_result_called
// expect: 8
function direct(f: () => (n: i64) => i64): i64 {
  return f()(1);
}
function main(): void {
  console.log(direct(() => (n: i64) => n + 7));
}
// case: generic_interface_method_returns_a_function
// expect: 7 8
interface Maker {
  make<T>(x: Ref<T>, by: i64): (n: i64) => i64;
}
class Adding implements Maker {
  make<T>(_x: Ref<T>, by: i64): (n: i64) => i64 {
    return (n: i64) => n + by;
  }
}
function use(m: Ref<Maker>): string {
  const g = m.make("a", 3);
  return `${g(4)} ${m.make([1], 3)(5)}`;
}
function main(): void {
  console.log(use(new Adding()));
}
