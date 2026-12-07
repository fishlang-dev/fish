// case: variance_annotations
// expect: 3 2 9 x
// Variance annotations on a class's, an interface's and a type alias's parameters are checked
// against where each parameter is used, and change nothing else.
interface Source<out T> { get(): T; }
type Pair<in out T> = { a: T; b: T };
type Make<out T> = () => T;
type Take<in T> = (value: T) => void;
class Box<out T> {
  value: T;
  constructor(value: T) { this.value = value; }
  get(): Ref<T> { return this.value; }
}
class Counter<in T> {
  count: i64 = 0;
  put(this: Mut<this>, value: Ref<T>): void { this.count += 1; }
}
function main() {
  const b = new Box<i64>(3);
  let c = new Counter<string>();
  c.put("x");
  c.put("y");
  const p: Pair<i64> = { a: 4, b: 5 };
  const m: Make<string> = () => "x";
  console.log(b.get(), c.count, p.a + p.b, m());
}
// case: variance_out_in_parameter
// error: type parameter 'T' is marked 'out', so it can only be used where values come out
interface Sink<out T> { put(value: T): void; }
function main() {}
// case: variance_in_field
// error: type parameter 'T' is marked 'in', so it can only be used where values go in
class Box<in T> {
  value: T;
  constructor(value: T) { this.value = value; }
}
function main() { const b = new Box<i64>(1); }
// case: variance_in_return
// error: type parameter 'T' is marked 'in', so it can only be used where values go in
type Make<in T> = () => T;
function main() {}
// case: variance_out_callback_parameter
// error: type parameter 'T' is marked 'out', so it can only be used where values come out
type Handler<out T> = { on: (value: T) => void };
function main() {}
// case: variance_on_function
// error: 'in' can only be written on a type parameter of a class, an interface or a type alias
function first<in T>(x: T): T { return x; }
function main() { console.log(first(1)); }
