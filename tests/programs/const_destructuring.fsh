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
// case: const_destructuring_disposer
// expect: open file
// expect: open log
// expect: open a
// expect: open b
// expect: open c
// expect: close c
// expect: open one
// expect: open two
// expect: open three
// expect: close two
// expect: main
// expect: file 1 log
// expect: a b
// expect: one [ 'three' ]
// expect: file
// expect: close one
// expect: close three
// expect: close a
// expect: close b
// expect: close file
// expect: close log
// Each part is made once and closed once: at exit, or as the pattern is taken apart when it has no
// name.
class Res {
  name: string;
  constructor(name: string) {
    this.name = name;
    console.log("open", name);
  }
  [Symbol.dispose](): void {
    console.log("close", this.name);
  }
}
function opened(): { file: Res; size: i64; log?: Res } {
  return { file: new Res("file"), size: 1 };
}
const { file: f, size, log = new Res("log") } = opened();
const {
  x: { a, b },
} = { x: { a: new Res("a"), b: new Res("b"), c: new Res("c") } };
const [one, , ...others] = [new Res("one"), new Res("two"), new Res("three")];
function named(r: Ref<Res>): string {
  return r.name;
}
function main() {
  console.log("main");
  console.log(f.name, size, log.name);
  console.log(named(a), named(b));
  console.log(
    one.name,
    others.map((r) => r.name),
  );
  const again = f;
  const read = () => again.name;
  console.log(read());
}
// case: const_destructuring_disposer_awaited
// expect: main
// expect: conn 2
// expect: conn
// expect: close conn
class Conn {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log("close", this.name);
  }
}
async function connect(): Promise<{ conn: Conn; tries: i64 }> {
  await sleep(1);
  return { conn: new Conn("conn"), tries: 2 };
}
const { conn, tries } = await connect();
async function name(): Promise<string> {
  await sleep(1);
  return conn.name;
}
async function main(): Promise<void> throws TaskPanic {
  console.log("main");
  console.log(conn.name, tries);
  console.log(await spawn(name()).join());
}
// case: const_destructuring_shared
// expect: 3 kept
// expect: close kept
// A part that one const could hold on its own can be held as a part too.
class Kept {
  name = "kept";
  [Symbol.dispose](): void {
    console.log("close", this.name);
  }
}
const { kept, count } = { kept: shared(new Kept()), count: new Cell(1) };
function main() {
  count.set(count.get() + 2);
  console.log(count.get(), kept.name);
}
// case: const_destructuring_cell_in_a_task
// error: const_destructuring_cell_in_a_task.fsh:4:3: error[E0303]: this can run beside another task, so it can't read 'count', whose 'Cell<i64>' changes without a lock
const { count } = { count: new Cell(1) };
async function w(): Promise<void> {
  count.set(2);
}
async function main(): Promise<void> throws TaskPanic {
  await spawn(w()).join();
}
// case: const_part_moved_out
// errors: 2
// error: const_part_moved_out.fsh:10:11: error[E0202]: 'W.r' can't be moved out of 'W', a top-level const, which keeps its value until the program ends; read it in place or pass it as a 'Ref', or use 'W.r.clone()'
// error: const_part_moved_out.fsh:12:10: error[E0202]: 'W.r' can't be moved out of 'W'
class Res {
  name = "r";
  [Symbol.dispose](): void {}
}
type Held = { r: Res; n: i64 };
const W: Held = { r: new Res(), n: 1 };
const z = W.r;
export function given(): Res {
  return W.r;
}
function main() {}
// case: const_element_part_moved_out
// error: const_element_part_moved_out.fsh:9:8: error[E0202]: 'W[0]!.r' can't be moved out of 'W', a top-level const
class Res {
  name = "r";
  [Symbol.dispose](): void {}
}
const W: { r: Res }[] = [{ r: new Res() }];
function take(_r: Res): void {}
function main() {
  take(W[0]!.r);
}
