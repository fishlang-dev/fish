// case: empty_object_as_record
// expect: {} 0
// expect: { a: 2, b: 1 } 2
// expect: { hi: 'world' }
// expect: { x: 10 } { s: 'ok' }
// expect: { k: 42 }
// expect: 0
// An empty object literal cast to a dictionary type produces an empty dictionary,
// including inside Array.reduce, index-signature types, aliases, generics, and comptime.
type Counts = Record<string, i64>;
type Dict<T> = Record<string, T>;

function empty<T>(): Record<string, T> {
  return {} as Record<string, T>;
}

function emptyAlias<T>(): Dict<T> {
  return {} as Dict<T>;
}

function ctLen(): usize {
  const d = {} as Record<string, i64>;
  return Object.keys(d).length;
}
const CT_LEN = comptime ctLen();

function main() {
  const plain = {} as Record<string, i64>;
  console.log(plain, Object.keys(plain).length);

  const words = ["a", "b", "a"];
  const counts = words.reduce((acc, w) => {
    acc[w] = (acc[w] ?? 0) + 1;
    return acc;
  }, {} as Record<string, i64>);
  console.log(counts, Object.keys(counts).length);

  let indexed = {} as { [k: string]: string };
  indexed["hi"] = "world";
  console.log(indexed);

  let nums = empty<i64>();
  nums["x"] = 10;
  let strs = empty<string>();
  strs["s"] = "ok";
  console.log(nums, strs);

  let aliased = {} as Counts;
  aliased["k"] = 42;
  const genAlias = emptyAlias<i64>();
  console.log(aliased);
  console.log(CT_LEN + Object.keys(genAlias).length);
}
// case: empty_object_as_required_fields
// error: E0111
function main() {
  const o = {} as { a: i64 };
  console.log(o.a);
}
// case: empty_object_as_closed_record
// error: E0111
function main() {
  const o = {} as Record<"a" | "b", i64>;
  console.log(o.a);
}
// case: non_empty_object_as_record
// error: E0111
function main() {
  const d = { a: 1 } as Record<string, i64>;
  console.log(d);
}
// case: empty_object_as_i64
// error: E0111
function main() {
  const n = {} as i64;
  console.log(n);
}
// case: empty_object_as_string
// error: E0111
function main() {
  const s = {} as string;
  console.log(s);
}
