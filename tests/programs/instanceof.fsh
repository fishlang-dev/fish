// case: instanceof_derived
class Animal {}

class Dog extends Animal {}

function main() {
  const pet: Animal | Dog = new Dog()
  print(pet instanceof Animal, pet instanceof Dog)
}
// expect: true true
// case: instanceof_not_class
function main() {
  const x: i64 | boolean = 1
  print(x instanceof i64)
}
// error: the right side of 'instanceof' must be a class
// case: instanceof_derived_comptime
class Animal { name: string; constructor(n: string) { this.name = n; } }
class Dog extends Animal { constructor(n: string) { super(n); } }
function test(): boolean { const d = new Dog("c"); return d instanceof Animal; }
function main() {
  const a = comptime test();
  console.log(a, test());
}
// expect: true true
// case: instanceof_extended_collection
class M extends Map<string, i64> {
  three(): i64 { return 3; }
}
class N extends M { z: i64 = 1; }
class S extends Set<string> {}
class G<K> extends Map<string, K> {}
class Failed extends RangeError {}

function nullable(u: M | null): boolean { return u instanceof Map; }
function reference(u: Ref<M> | null): boolean { return u instanceof Map; }
function plain(u: M): string { return `${u instanceof Map} ${u instanceof Set}`; }
function generic(u: G<i64> | null): boolean { return u instanceof Map; }
function argument<T>(u: T | null): boolean { return u instanceof Map; }
function beside(u: M | Map<string, i64> | null): boolean { return u instanceof Map; }
function failed(u: Failed | null): boolean { return u instanceof Error; }
function which(u: N | S | string): string {
  return u instanceof Map ? "map" : u instanceof Set ? "set" : u;
}
function narrowed(u: M | string): i64 {
  if (u instanceof Map) return u.three() + (u.size as i64);
  return u.length as i64;
}

function main() {
  let m = new M();
  m.set("a", 1);
  console.log(nullable(new M()), nullable(null), reference(m), plain(new M()));
  console.log(generic(new G<i64>()), argument<M>(new M()), argument<S>(new S()), argument<i64>(1));
  console.log(beside(new M()), beside(new Map<string, i64>()), beside(null), failed(new Failed("x")));
  console.log(which(new N()), which(new S()), which("text"), narrowed(m), narrowed("ab"));
  console.log(comptime nullable(new M()), comptime nullable(null), comptime which(new N()), comptime which(new S()));
}
// expect: true false true true false
// expect: true true false false
// expect: true true false true
// expect: map set text 4 2
// expect: true false map set
