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
