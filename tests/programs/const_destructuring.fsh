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
