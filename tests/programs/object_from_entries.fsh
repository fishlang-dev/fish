// case: object_from_entries_known
// expect: { name: 'ann', size: 3 }
// expect: ann 4
// expect: {}
// Keys written in place make an object, its fields typed as written.
function main() {
  const n = 3;
  const o = Object.fromEntries([["name", "ann"], ["size", n]]);
  console.log(o);
  console.log(o.name, o.size + 1);
  console.log(Object.fromEntries([]));
}
// case: object_from_entries_dict
// expect: { a: 1, b: 2 }
// expect: 2 null
// expect: {"x":"1","y":"2"}
// Pairs whose keys are only known as the program runs make a dictionary.
function main() {
  const keys = ["a", "b"];
  const d = Object.fromEntries(keys.map((k, i) => [k, i + 1] as [string, i64]));
  console.log(d);
  console.log(d.b, d["c"]);
  const m = new Map<string, string>([["x", "1"], ["y", "2"]]);
  console.log(JSON.stringify(Object.fromEntries(m)));
}
// case: object_from_entries_repeated
// expect: { a: 3, b: 2 }
// A key written twice keeps its first place and its last value.
function main() {
  console.log(Object.fromEntries([["a", 1], ["b", 2], ["a", 3]]));
}
// case: object_from_entries_expected
// expect: 2
// Where a dictionary is expected, even keys written in place make one.
function main() {
  let d: Record<string, i64> = Object.fromEntries([["a", 1]]);
  d["b"] = 2;
  console.log(d.b);
}
// case: object_from_entries_roundtrip
// expect: { a: 2, b: 4 }
// Entries read, mapped and made into an object again.
function main() {
  const o = { a: 1, b: 2 };
  console.log(Object.fromEntries(Object.entries(o).map(([k, v]) => [k, v * 2] as [string, i64])));
}
// case: object_from_entries_number_keys
// error: 'Object.fromEntries' makes an object, whose keys are strings, not 'i64'
function main() {
  const pairs: [i64, string][] = [[1, "a"]];
  console.log(Object.fromEntries(pairs));
}
// case: object_from_entries_not_pairs
// error: 'Object.fromEntries' takes an array of key and value pairs or a Map
function main() {
  console.log(Object.fromEntries(["a", "b"]));
}
