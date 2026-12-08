// case: group_by_map
// expect: Map(2) { 'adult' => [ 'a', 'c' ], 'minor' => [ 'b' ] }
// expect: Map(2) { 0 => [ 1.5, 3.5 ], 1 => [ 2.5 ] }
// expect: 3 0
// Map.groupBy groups an array's elements by the key the function gives each, in the order keys
// first appear; the array is borrowed and stays usable.
type Person = { name: string; age: i64 };
function main() {
  const people: Person[] = [{ name: "a", age: 30 }, { name: "b", age: 15 }, { name: "c", age: 40 }];
  const byAge = Map.groupBy(people, (p) => p.age >= 18 ? "adult" : "minor");
  let names = new Map<string, string[]>();
  byAge.forEach((group, k) => { names.set(k, group.map((p) => p.name)); });
  console.log(names);
  console.log(Map.groupBy([1.5, 2.5, 3.5], (_x, i) => i % 2));
  const empty: i64[] = [];
  console.log(people.length, Map.groupBy(empty, (n) => n % 2).size);
}
// case: group_by_object
// expect: { big: [ 3, 4, 5 ], small: [ 1, 1 ] }
// expect: { '1': [ 'x', 'z' ], '2': [ 'yy' ] } [ '1', '2' ]
// expect: [ 7 ] false
// Object.groupBy gives a dictionary of the groups, keyed by strings or string literals, read back
// as any dictionary, its keys in JavaScript's object order.
type Size = "big" | "small";
function size(n: i64): Size { return n > 2 ? "big" : "small"; }
function main() {
  console.log(Object.groupBy([3, 1, 4, 1, 5], (n) => n > 2 ? "big" : "small"));
  const lengths = Object.groupBy(["x", "yy", "z"], (s) => `${s.length}`);
  console.log(lengths, Object.keys(lengths));
  const sized = Object.groupBy([1, 7], (n) => size(n));
  console.log(sized["big"], "medium" in sized);
}
// case: group_by_not_array
// error: 'Map.groupBy' groups an array's elements, not 'Set<i64>'
function main() { const s = new Set([1]); Map.groupBy(s, (n) => n); }
// case: group_by_arity
// error: 'Object.groupBy' takes an array and a function giving each element's key
function main() { Object.groupBy([1]); }
// case: group_by_key
// error: a 'Map' is keyed by strings or numbers
function main() { Map.groupBy([1, 2], (n) => n > 1); }
