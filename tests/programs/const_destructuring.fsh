// case: const_destructuring_object
// expect: localhost 8080
// expect: 8081
// A top-level const destructures as a local one does, each name a const of its own.
const config = { host: "localhost", port: 8080 };
export const { host, port } = config;
const next = port + 1;
function main() {
  console.log(host, port);
  console.log(next);
}
// case: const_destructuring_array
// expect: 1 3
// Array patterns take holes.
const [first, , third] = [1, 2, 3];
function main() {
  console.log(first, third);
}
// case: const_destructuring_nested
// expect: db 5432 info
// Renames, nesting and defaults.
type Settings = { db: { name: string; port: i64 }; level?: string };
const settings: Settings = { db: { name: "db", port: 5432 } };
const { db: { name: dbName, port: dbPort }, level = "info" } = settings;
function main() {
  console.log(dbName, dbPort, level);
}
// case: const_destructuring_typed
// expect: 2 3
// A written type applies to the whole value.
const { x, y }: { x: i64; y: i64 } = { x: 2, y: 3 };
function main() {
  console.log(x, y);
}
// case: const_destructuring_once
// expect: 1 2
// expect: 10 20
// The value is computed once, while compiling, however many names it gives.
function pair(): i64[] {
  return [1, 2];
}
const [a, b] = pair();
const { p, q } = { p: a * 10, q: b * 10 };
function main() {
  console.log(a, b);
  console.log(p, q);
}
// case: const_destructuring_taken
// error: 'print' already names something every program has
const { print } = { print: 1 };
function main() {}
// case: const_destructuring_duplicate
// error: 'host' is already defined
const host = "a";
const { host } = { host: "b" };
function main() {}
// case: const_destructuring_atomic
// expect: 5 1
// expect: 7
// A part that changes in place is borrowed from the constant, not copied out of it.
class Hits {
  n = 1;
  a: Atomic<i64> = new Atomic(3);
}
const hits: Hits = new Hits();
const pair: [i64, Atomic<i64>] = [1, new Atomic(3)];
function main() {
  const { a, n } = hits;
  a.add(2);
  console.log(hits.a.load(), n);
  const [, b] = pair;
  b.add(4);
  console.log(pair[1].load());
}
// case: const_destructuring_atomic_own
// expect: 5 2
// The parts of a value made for the pattern are the only ones there are.
const { hits, misses } = { hits: new Atomic<i64>(3), misses: new Atomic<i64>(1) };
function main() {
  hits.add(2);
  misses.add(1);
  console.log(hits.load(), misses.load());
}
