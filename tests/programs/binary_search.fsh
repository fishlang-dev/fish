// case: binary_search
// expect: { found: true, index: 2 } { found: false, index: 2 }
// expect: { found: false, index: 0 } { found: false, index: 4 }
// expect: { found: false, index: 2 } { found: true, index: 1 }
// expect: { found: true, index: 1 }
// expect: 2 2 0 4
// binarySearch on a sorted array finds an element or where it would go, comparing numbers and
// strings by '<' or elements by a comparator; partitionPoint finds where a predicate turns false.
type Person = { name: string; age: i64 };
function main() {
  const xs = [1, 3, 5, 7];
  console.log(xs.binarySearch(5), xs.binarySearch(4));
  console.log(xs.binarySearch(0), xs.binarySearch(9));
  const words = ["a", "c", "e"];
  const fs = [0.5, 1.5];
  console.log(words.binarySearch("d"), fs.binarySearch(1.5));
  const people: Person[] = [{ name: "a", age: 1 }, { name: "b", age: 9 }];
  console.log(people.binarySearch({ name: "", age: 9 }, (a, b) => a.age - b.age));
  const empty: i64[] = [];
  console.log(xs.partitionPoint((v) => v < 5), words.partitionPoint((s) => s <= "c"), empty.partitionPoint((v) => v < 1), xs.partitionPoint((_v) => true));
}
// case: binary_search_no_comparator
// error: 'binarySearch(x)' without a comparator compares numbers and strings
type P = { n: i64 };
function main() { const ps: P[] = [{ n: 1 }]; ps.binarySearch({ n: 1 }); }
// case: binary_search_arity
// error: 'partitionPoint' takes a function telling whether an element comes before the point
function main() { [1, 2].partitionPoint(); }
