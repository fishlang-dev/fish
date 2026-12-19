// case: generic_base_of_an_option_field
// expect: 1 2
// expect: 3
// A base whose type argument has an optional field is reached from its subclass.
class Held<T extends { w: i64 | undefined }> {
  v: T;
  constructor(v: T) { this.v = v; }
  get(): i64 { return this.v.w ?? 0; }
  put(this: Mut<this>, v: T): void { this.v = v; }
}
class Named extends Held<{ w: i64 | undefined }> {
  name(): string { return `${super.get() + 1}`; }
}
class Plain<T> { v: T; constructor(v: T) { this.v = v; } }
class Both extends Plain<{ a?: i64; b: string | undefined }> {}
function main() {
  let x = new Named({ w: 1 });
  console.log(x.get(), x.name());
  x.put({ w: 3 });
  console.log(x.get());
  const y = new Both({ a: 1, b: "b" });
  if (y.v.b !== "b") console.log("wrong");
}
// case: generic_base_levels_and_disposers
// expect: 3
// expect: drop top
// expect: drop held
// expect: 3
// Through several levels, an interface, and each level's disposer.
interface Get { get(): i64; }
class Held<T extends { w: i64 | undefined }> {
  v: T;
  constructor(v: T) { this.v = v; }
  get(): i64 { return this.v.w ?? 0; }
  [Symbol.dispose](): void { console.log("drop held"); }
}
class Mid extends Held<{ w: i64 | undefined }> { get(): i64 { return super.get() + 1; } }
class Top extends Mid {
  get(): i64 { return super.get() + 1; }
  [Symbol.dispose](): void { console.log("drop top"); }
}
function ask(g: Get): i64 { return g.get(); }
function main() {
  const t = new Top({ w: 1 });
  console.log(t.get());
  console.log(ask(t));
}
