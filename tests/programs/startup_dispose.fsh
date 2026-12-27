// case: startup_dispose_using
// A disposer a scope's end runs counts as a call where the variable is declared.
// error: this value's '[Symbol.dispose]' reads 'tag' as the scope ends
class Res {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log("closing", this.name, tag);
  }
}
{
  using r = new Res("a");
  console.log(r.name);
}
const tag = (process.env.NOT_SET_HERE ?? "log").trim();
function main(): void {
  console.log(tag);
}
// case: startup_dispose_in_function
// What an array may not hold is left to the run.
// expect: 1
// panic: 'tag' is read before the start-up code makes it
class Res {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log("closing", this.name, tag);
  }
}
function open(): void {
  const all = [new Res("a")];
  console.log(all.length);
}
open();
const tag = (process.env.NOT_SET_HERE ?? "log").trim();
function main(): void {
  console.log(tag);
}
// case: startup_dispose_temporary
// expect: a
// panic: 'tag' is read before the start-up code makes it
class Res {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log("closing", this.name, tag);
  }
}
console.log(new Res("a").name);
const tag = (process.env.NOT_SET_HERE ?? "log").trim();
function main(): void {
  console.log(tag);
}
// case: startup_dispose_statement
// expect: before
// panic: 'tag' is read before the start-up code makes it
class Res {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log("closing", this.name, tag);
  }
}
console.log("before");
new Res("a");
const tag = (process.env.NOT_SET_HERE ?? "log").trim();
function main(): void {
  console.log(tag);
}
// case: startup_dispose_popped
// expect: 2
// panic: 'tag' is read before the start-up code makes it
class Res {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log("closing", this.name, tag);
  }
}
{
  const both = [new Res("a"), new Res("b")];
  let all = both;
  console.log(all.length);
  all.pop();
}
const tag = (process.env.NOT_SET_HERE ?? "log").trim();
function main(): void {
  console.log(tag);
}
// case: startup_dispose_unwound
// The error leaves the function holding the value, which drops on the way out.
// expect: opened a
// panic: 'tag' is read before the start-up code makes it
class Res {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log("closing", this.name, tag);
  }
}
class Refused {
  code = 1;
}
function check(name: string): void throws Refused {
  if (name !== "") throw new Refused();
}
function open(): Res throws Refused {
  const r = new Res("a");
  console.log("opened", r.name);
  check(r.name);
  return r;
}
try {
  open();
} catch (e) {
  console.log("caught");
}
const tag = (process.env.NOT_SET_HERE ?? "log").trim();
function main(): void {
  console.log(tag);
}
// case: startup_dispose_release
// mode: release
// expect: a
// panic: 'tag' is read before the start-up code makes it
class Res {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log("closing", this.name, tag);
  }
}
console.log(new Res("a").name);
const tag = (process.env.NOT_SET_HERE ?? "log").trim();
function main(): void {
  console.log(tag);
}
// case: startup_dispose_number
// A number read before it was made was 0.
// expect: true
// panic: 'limit' is read before the start-up code makes it
class Gate {
  open = true;
  [Symbol.dispose](): void {
    console.log("limit", limit);
  }
}
console.log(new Gate().open);
const limit = Number(process.env.NOT_SET_HERE ?? "5");
function main(): void {
  console.log(limit);
}
// case: startup_dispose_dyn
// panic: 'tag' is read before the start-up code makes it
interface Named {
  name(): string;
}
class Shape implements Named {
  name(): string {
    return tag;
  }
}
{
  const shape: Dyn<Named> = new Shape();
  console.log(shape.name());
}
const tag = (process.env.NOT_SET_HERE ?? "log").trim();
function main(): void {
  console.log(tag);
}
// case: startup_dispose_equals
// panic: 'tag' is read before the start-up code makes it
class Point {
  x = 1;
  equals(other: Ref<Point>): boolean {
    console.log(tag);
    return this.x === other.x;
  }
}
{
  const a = new Point();
  const b = new Point();
  console.log(a === b);
}
const tag = (process.env.NOT_SET_HERE ?? "log").trim();
function main(): void {
  console.log(tag);
}
// case: startup_dispose_kept
// A value kept for the whole run is dropped as the program ends, when every const is made.
// expect: a 1
// expect: false
// expect: b
// expect: closing b log
// expect: log
// expect: closing c log
// expect: closing a log
class Res {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log("closing", this.name, tag);
  }
}
function made(name: string): Res {
  const r = new Res(name);
  return r;
}
class Quiet {
  loud = false;
  [Symbol.dispose](): void {
    if (this.loud) console.log(tag);
  }
}
const first = made("a");
const pool = [made("c")];
console.log(first.name, pool.length);
console.log(new Quiet().loud);
const tag = (process.env.NOT_SET_HERE ?? "log").trim();
{
  const r = new Res("b");
  console.log(r.name);
}
function main(): void {
  console.log(tag);
}
// case: startup_dispose_at_exit
// Consts whose drop runs code go before those it may read, the last made first.
// expect: main
// expect: closing two AUDITAUDITAUDITAUDIT
// expect: closing one AUDITAUDITAUDITAUDIT
class Res {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log("closing", this.name, audit);
  }
}
const audit = (process.env.NOT_SET_HERE ?? "audit").repeat(4).toUpperCase();
const z = new Res("one");
const b = new Res("two");
function main(): void {
  console.log("main");
}
// case: startup_dispose_lazy_at_exit
// The pool is made first, so it is dropped last, whichever is declared first.
// expect: 40 40
// expect: closing b aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
// expect: closing a
class Pool {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log("closing", this.name.slice(0, 1));
  }
}
class User {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log("closing", this.name.slice(0, 1), pool.name);
  }
}
const user = lazy(() => new User("b".repeat(40)));
const pool = lazy(() => new Pool("a".repeat(40)));
function main(): void {
  console.log(pool.name.length, user.name.length);
}
// case: startup_dispose_at_exit_own
// An array's elements are disposed where they are, so each can read them all.
// expect: 2
// expect: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
// expect: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
class Res {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log(both[0]!.name, both[1]!.name);
  }
}
const both = [new Res("a".repeat(40)), new Res("b".repeat(40))];
function main(): void {
  console.log(both.length);
}
// case: startup_dispose_at_exit_dropped
// What a disposer reads is freed after the last disposer.
// expect: main
// expect: closing two
// expect: closing one
// expect: two
class Res {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log("closing", this.name);
    if (this.name.startsWith("one")) console.log(two.name);
  }
}
const one = new Res("one");
const two = new Res("two");
function main(): void {
  console.log("main");
}
// case: startup_dispose_part_early
// A part of what a pattern takes is missing until the const holding every part is made.
// expect: before
// panic: 'first' is read before the start-up code makes it, or after the program's end drops it
class Res {
  name: string;
  constructor(name: string) {
    this.name = name + "!".repeat(20);
  }
  [Symbol.dispose](): void {
    console.log("closing", this.name.slice(0, 5));
  }
}
class User {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log("closing", this.name, first.name.slice(0, 5));
  }
}
async function late(): Promise<{ first: Res; second: i64 }> {
  await sleep(1);
  return { first: new Res("first"), second: 2 };
}
console.log("before");
new User("early");
const { first, second } = await late();
function main(): void {
  console.log("main");
}
// case: startup_dispose_part_refused
// error: this value's '[Symbol.dispose]' reads 'first' as the scope ends
class Res {
  name: string;
  constructor(name: string) {
    this.name = name + "!".repeat(20);
  }
  [Symbol.dispose](): void {
    console.log("closing", this.name.slice(0, 5));
  }
}
class User {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log("closing", this.name, first.name.slice(0, 5));
  }
}
async function late(): Promise<{ first: Res; second: i64 }> {
  await sleep(1);
  return { first: new Res("first"), second: 2 };
}
{
  const user = new User("early");
  console.log(user.name);
}
const { first, second } = await late();
function main(): void {
  console.log("main");
}
// case: startup_dispose_part_of_itself
// It waited for ever.
// panic: 'whole' is read while its value is being made, after making it panicked, or after the program's end drops it
function size(): usize {
  return whole.length;
}
const { whole, length } = {
  whole: "x".repeat(process.pid > 0 ? 20 : 1),
  length: size(),
};
function main(): void {
  console.log(whole, length);
}
// case: startup_dispose_lazy_of_itself
// It waited for ever.
// panic: 'config' is read while its value is being made, after making it panicked, or after the program's end drops it
function size(): usize {
  return config.length;
}
const config = lazy(() => "x".repeat(size()));
function main(): void {
  console.log(config);
}
// case: startup_dispose_parts_at_exit
// Plain consts and destructured ones drop in one order, the last made first.
// expect: main
// expect: closing fourth first
// expect: closing third first
// expect: closing second first
// expect: closing first
class Res {
  name: string;
  constructor(name: string) {
    this.name = name + "!".repeat(20);
  }
  [Symbol.dispose](): void {
    console.log("closing", this.name.slice(0, 5));
  }
}
class User {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log("closing", this.name, first.name.slice(0, 5));
  }
}
const { first } = { first: new Res("first") };
const second = new User("second");
const { third } = { third: new User("third") };
const fourth = new User("fourth");
function main(): void {
  console.log("main");
}
// case: startup_dispose_part_after_exit
// expect: main
// expect: closing first
// expect: closing second first
class Res {
  name: string;
  constructor(name: string) {
    this.name = name + "!".repeat(20);
  }
  [Symbol.dispose](): void {
    console.log("closing", this.name.slice(0, 5));
  }
}
class User {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log("closing", this.name, first.name.slice(0, 5));
  }
}
const second = new User("second");
const { first } = { first: new Res("first") };
function main(): void {
  console.log("main");
}
// case: startup_dispose_awaited_part_after_exit
// expect: main
// expect: closing first
// expect: closing user first
class Res {
  name: string;
  constructor(name: string) {
    this.name = name + "!".repeat(20);
  }
  [Symbol.dispose](): void {
    console.log("closing", this.name.slice(0, 5));
  }
}
class User {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log("closing", this.name, first.name.slice(0, 5));
  }
}
async function late(): Promise<{ first: Res; second: i64 }> {
  await sleep(1);
  return { first: new Res("first"), second: 2 };
}
const user = new User("user");
const { first, second } = await late();
function main(): void {
  console.log("main");
}
// case: startup_dispose_made_order
// Consts made at start-up and on their first read are dropped in one order, the last made first.
// expect: log start
// expect: 2
// expect: log db closed
// expect: log closed
class Logger {
  info(s: string): void {
    console.log("log", s);
  }
  [Symbol.dispose](): void {
    console.log("log closed");
  }
}
class Db {
  n = 2;
  [Symbol.dispose](): void {
    log.info("db closed");
  }
}
const db = lazy(() => new Db());
const log = new Logger();
function main(): void {
  log.info("start");
  console.log(db.n);
}
// case: startup_dispose_made_by_reading
// The lazy const is made while the start-up one is, so it is dropped after it.
// expect: base
// expect: user base
// expect: close base
class Base {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    console.log("close", this.name);
  }
}
class User {
  base: string;
  constructor() {
    this.base = name();
  }
  [Symbol.dispose](): void {
    console.log("user", name());
  }
}
function name(): string {
  return base.name;
}
const user = new User();
const base = lazy(() => new Base("base"));
function main(): void {
  console.log(user.base);
}
// case: startup_dispose_first_read_at_exit
// expect: main
// expect: job log
// expect: log closed
class Log {
  name = "log";
  [Symbol.dispose](): void {
    console.log("log closed");
  }
}
class Job {
  [Symbol.dispose](): void {
    console.log("job", log.name);
  }
}
const log = lazy(() => new Log());
const job = new Job();
function main(): void {
  console.log("main");
}
// case: startup_dispose_reads_itself
// A const is whole while its own disposer runs, and until the last disposer has.
// expect: hello
// expect: pool closed
// expect: hello|bye|pool closed
class Logger {
  lines: Lock<string[]> = new Lock<string[]>([]);
  add(s: string): void {
    this.lines.update((l) => {
      l.push(s);
    });
  }
  show(): void {
    this.lines.update((l) => {
      console.log(l.join("|"));
    });
  }
  [Symbol.dispose](): void {
    info("bye");
  }
}
class Pool {
  [Symbol.dispose](): void {
    info("pool closed");
    console.log("pool closed");
  }
}
class First {
  [Symbol.dispose](): void {
    log.show();
  }
}
const first = new First();
const pool = new Pool();
const log = new Logger();
function info(s: string): void {
  log.add(s);
}
function main(): void {
  info("hello");
  console.log("hello");
}
// case: startup_dispose_reads_itself_rc
// expect: aaa aaa
// expect: close aaa aaa
class Res {
  name: string;
  constructor(name: string) {
    this.name = name.repeat(3);
  }
  [Symbol.dispose](): void {
    console.log("close", this.name, a.name);
  }
}
const a = new Rc(new Res("a"));
const b = a.clone();
function main(): void {
  console.log(a.name, b.name);
}
// case: startup_dispose_changes_itself
// A disposer that may change its value can't have it read by name meanwhile; one run later can.
// expect: main
// expect: closed 0
// expect: later 0 true
// expect: holder 3
// expect: closed 0
// panic: 'own' is read before the start-up code makes it, or after the program's end drops it
class Conns {
  open: i64[] = [1, 2, 3];
  closed = false;
  [Symbol.dispose](this: Mut<this>): void {
    this.open = [];
    this.closed = true;
    console.log("closed", this.open.length);
  }
}
class Later {
  [Symbol.dispose](): void {
    console.log("later", conns.open.length, conns.closed);
  }
}
class Holder {
  conns = new Conns();
  [Symbol.dispose](): void {
    console.log("holder", holder.conns.open.length);
  }
}
class Own {
  open: i64[] = [1, 2, 3];
  [Symbol.dispose](this: Mut<this>): void {
    this.open = [];
    console.log(own.open.length);
  }
}
const own = new Own();
const holder = new Holder();
const later = new Later();
const conns = new Conns();
function main(): void {
  console.log("main");
}
// case: startup_dispose_lets_go_outside
// What a foreign function let go of isn't Fish's to keep, so the const is gone once disposed.
// expect: main
// expect: released
// panic: 'handle' is read before the start-up code makes it, or after the program's end drops it
declare function labs(n: i64): i64;
class Handle {
  id: i64;
  constructor(id: i64) {
    this.id = id;
  }
  close(): void {
    unsafe {
      labs(this.id);
    }
  }
  [Symbol.dispose](): void {
    this.close();
    console.log("released");
  }
}
class First {
  [Symbol.dispose](): void {
    console.log(handle.id);
  }
}
const first = new First();
const handle = new Handle(process.pid);
function main(): void {
  console.log("main");
}
// case: startup_dispose_maybe_empty
// Whether these read the const depends on the run, and in this one they don't.
// expect: 0
// expect: false
// expect: true
// expect: log
class Res {
  quiet = true;
  [Symbol.dispose](): void {
    if (!this.quiet) console.log("closing", tag);
  }
}
class Loud {
  [Symbol.dispose](): void {
    console.log("closing", tag);
  }
}
function find(b: boolean): Loud | null {
  return b ? new Loud() : null;
}
function has(): boolean {
  const r = find(false);
  return r !== null;
}
{
  let open: Loud[] = [];
  console.log(open.length);
}
console.log(has());
{
  using r = new Res();
  console.log(r.quiet);
}
if (process.argv.length > 50) {
  using r = new Loud();
}
const tag = (process.env.NOT_SET_HERE ?? "log").trim();
function main(): void {
  console.log(tag);
}
// case: startup_dispose_exits_first
// A program ended on the way drops nothing.
// expect: usage
class Res {
  [Symbol.dispose](): void {
    console.log("closing", tag);
  }
}
function usage(): void {
  console.log("usage");
  process.exit(0);
}
{
  const r = new Res();
  if (process.argv.length < 50) usage();
}
const tag = (process.env.NOT_SET_HERE ?? "log").trim();
function main(): void {
  console.log(tag);
}
// case: startup_const_read_on_some_path
// expect: booting
// expect: 1
// expect: log
function log(s: string): void {
  if (s === "") console.log(tag);
  console.log(s);
}
log("booting");
const show = () => {
  console.log(tag);
};
if (process.argv.length > 50) show();
for (const _ of [1].slice(1)) console.log(tag);
console.log([1].filter((n) => n > 0 || tag === "").length);
const tag = (process.env.NOT_SET_HERE ?? "log").trim();
function main(): void {
  show();
}
// case: startup_const_read_on_this_path
// expect: booting
// panic: 'tag' is read before the start-up code makes it
function log(s: string): void {
  console.log(s);
  if (s === "booting") console.log(tag);
}
log("booting");
const tag = (process.env.NOT_SET_HERE ?? "log").trim();
function main(): void {
  console.log(tag);
}
// case: startup_const_read_in_a_branch
// expect: before
// panic: 'tag' is read before the start-up code makes it
console.log("before");
if (process.argv.length < 50) console.log(tag);
const tag = (process.env.NOT_SET_HERE ?? "log").trim();
function main(): void {
  console.log(tag);
}
// case: startup_const_read_by_a_closure
// A closure start-up code makes may run before that code is done.
// expect: before
// panic: 'tag' is read before the start-up code makes it
{
  const show = () => {
    console.log("tag", tag);
  };
  console.log("before");
  if (process.argv.length < 50) show();
}
const tag = (process.env.NOT_SET_HERE ?? "log").trim();
function main(): void {
  console.log(tag);
}
// case: startup_dispose_filled_lock
// What a Lock computed while compiling was given later is dropped before the consts its disposers
// read, in the order the consts are declared.
// expect: main
// expect: closed 1 one
// expect: last
class Conn {
  id: i64;
  constructor(id: i64) {
    this.id = id;
  }
  [Symbol.dispose](): void {
    console.log("closed", this.id, names.get(this.id) ?? "none");
  }
}
class Last {
  [Symbol.dispose](): void {
    console.log("last");
  }
}
const names = new Map<i64, string>([[1, "one"]]);
const last = new Last();
const pool = new Lock<Conn[]>([]);
function main(): void {
  pool.update((p) => {
    p.push(new Conn(1));
  });
  console.log("main");
}
// case: startup_dispose_filled_lock_early_exit
// The same with start-up code that panics before the declaration.
// expect: closed 1 one
// panic: stop
class Conn {
  id: i64;
  constructor(id: i64) {
    this.id = id;
  }
  [Symbol.dispose](): void {
    console.log("closed", this.id, names.get(this.id) ?? "none");
  }
}
const names = new Map<i64, string>([[1, "one"]]);
function fill(): void {
  pool.update((p) => {
    p.push(new Conn(1));
  });
  if (process.argv.length < 50) panic("stop");
}
fill();
const pool = new Lock<Conn[]>([]);
function main(): void {
  console.log("main");
}
// case: startup_dispose_client_list
// Clients that take themselves out of the list they are in as they close find it whole and empty,
// and a const dropped later can still read it.
// expect: open 2
// expect: bye 1 of 0
// expect: bye 2 of 0
// expect: ended with 0
class Client {
  id: i64;
  name: string;
  constructor(id: i64) {
    this.id = id;
    this.name = "client number ".repeat(3) + id;
  }
  [Symbol.dispose](): void {
    clients.update((m) => {
      m.delete(this.id);
    });
    console.log("bye", this.name.slice(-1), "of", open());
  }
}
class Service {
  [Symbol.dispose](): void {
    console.log("ended with", open());
  }
}
const service = new Service();
const clients = new Lock(new Map<i64, Client>());
function open(): usize {
  return clients.update((m) => m.size);
}
function main(): void {
  clients.update((m) => {
    m.set(1, new Client(1));
    m.set(2, new Client(2));
  });
  console.log("open", open());
}
// case: startup_dispose_locks_read_themselves
// An array, a value or null, and the parts of an object or an instance in a Lock are the same, each
// emptied in its turn.
// expect: main
// expect: array 0
// expect: array 0
// expect: maybe true
// expect: object 0 tag
// expect: instance 0 1
// expect: instance 0 0
class Conn {
  from: string;
  constructor(from: string) {
    this.from = from;
  }
  [Symbol.dispose](): void {
    if (this.from === "array") {
      const n = list.read((l) => l.map((c) => c.from.length).length);
      console.log("array", n);
    }
    if (this.from === "maybe")
      maybe.update((m) => {
        console.log("maybe", m === null);
      });
    if (this.from === "object")
      object.update((o) => {
        o.open.pop();
        console.log("object", o.open.length, o.tag);
      });
    if (this.from === "instance")
      instance.update((r) => {
        r.all.clear();
        console.log("instance", r.all.size, r.spare.length);
      });
  }
}
class Registry {
  all = new Map<i64, Conn>();
  spare: Conn[] = [];
}
const instance = new Lock(new Registry());
const object = new Lock<{ tag: string; open: Conn[] }>({
  tag: "tag",
  open: [],
});
const maybe = new Lock<Conn | null>(null);
const list = new RwLock<Conn[]>([]);
function main(): void {
  list.update((l) => {
    l.push(new Conn("array"));
    l.push(new Conn("array"));
  });
  maybe.update((m) => {
    m = new Conn("maybe");
  });
  object.update((o) => {
    o.open.push(new Conn("object"));
  });
  instance.update((r) => {
    r.all.set(1, new Conn("instance"));
    r.spare.push(new Conn("instance"));
  });
  console.log("main");
}
// case: startup_dispose_adds_to_a_list
// What a disposer adds, to its own list or to one already emptied, is dropped too.
// expect: main
// expect: closed 1 beside 1
// expect: closed 2 beside 1
// expect: done
// expect: closed 11 beside 0
// expect: closed 20 beside 0
class Conn {
  id: i64;
  constructor(id: i64) {
    this.id = id;
  }
  [Symbol.dispose](): void {
    if (this.id === 1) add(11);
    console.log("closed", this.id, "beside", count());
  }
}
class Done {
  [Symbol.dispose](): void {
    add(20);
    console.log("done");
  }
}
const done = new Done();
const conns = new Lock<Conn[]>([]);
function count(): usize {
  let n: usize = 0;
  conns.update((l) => {
    for (const c of l) if (c.id > 0) n++;
  });
  return n;
}
function add(id: i64): void {
  conns.update((l) => {
    l.push(new Conn(id));
  });
}
function main(): void {
  add(1);
  add(2);
  console.log("main");
}
// case: startup_dispose_refills_a_list
// One whose disposer always adds another doesn't keep the program from ending.
// expect: main
class Conn {
  [Symbol.dispose](): void {
    pool.update((p) => {
      p.push(new Conn());
    });
  }
}
const pool = new Lock<Conn[]>([]);
function main(): void {
  pool.update((p) => {
    p.push(new Conn());
  });
  console.log("main");
}
// case: startup_dispose_lists_without_a_lock
// With no Lock, what an array, a Map or a union holds stays there to be read, in a const start-up code
// makes or a first read does.
// expect: main 2 1
// expect: lazy 2
// expect: lazy 2
// expect: holder 1 1
// expect: list 1 1
// expect: map 1 1
// expect: last 1 1
class Conn {
  from: string;
  constructor(from: string) {
    this.from = from;
  }
  [Symbol.dispose](): void {
    if (this.from === "lazy") console.log("lazy", later.length);
    else console.log(this.from, holder.list.length, holder.map.size);
  }
}
class Holder {
  list = [new Conn("list")];
  map = new Map<i64, Conn>([[process.pid, new Conn("map")]]);
  last: Conn | string = process.pid > 0 ? new Conn("last") : "none";
  [Symbol.dispose](): void {
    console.log("holder", holder.list.length, this.map.size);
  }
}
const holder = new Holder();
const later: Lazy<Conn[]> = lazy(() => [new Conn("lazy"), new Conn("lazy")]);
function main(): void {
  console.log("main", later.length, holder.list.length);
}
// case: startup_dispose_list_of_outside_handles
// What let go of something outside Fish went with the list, which stays to be read.
// expect: main
// expect: released
// expect: left 0
declare function labs(n: i64): i64;
class Handle {
  id: i64 = 3;
  [Symbol.dispose](): void {
    unsafe {
      labs(this.id);
    }
    console.log("released");
  }
}
class First {
  [Symbol.dispose](): void {
    console.log(
      "left",
      handles.update((h) => h.length),
    );
  }
}
const first = new First();
const handles = new Lock<Handle[]>([]);
function main(): void {
  handles.update((h) => {
    h.push(new Handle());
  });
  console.log("main");
}
// case: startup_dispose_a_shared_list
// A list or a Map in a `shared` or an Rc is empty as its connections close, so one taking itself
// out, or adding another, finds it whole.
// expect: main
// expect: map 1 0
// expect: rc 1 0
// expect: rc 2 0
// expect: list 1 0
// expect: list 2 1
// expect: list 3 1
// expect: list 4 0
class Conn {
  from: string;
  id: i64;
  constructor(from: string, id: i64) {
    this.from = from;
    this.id = id;
  }
  [Symbol.dispose](): void {
    const id = this.id;
    if (this.from === "list") {
      open.update((v) => {
        const at = v.findIndex((c) => c.id === id);
        if (at >= 0) v.splice(at as i64, 1);
      });
      console.log(
        "list",
        id,
        open.update((v) => v.length),
      );
      if (id === 1)
        open.update((v) => {
          v.push(new Conn("list", 4));
        });
    } else if (this.from === "rc") {
      console.log(
        "rc",
        id,
        mine.read((v) => v.list.length),
      );
    } else {
      byId.update((v) => {
        v.delete(id);
      });
      console.log(
        "map",
        id,
        byId.update((v) => v.size),
      );
    }
  }
}
const open = shared<Conn[]>([]);
const mine = new Rc<{ list: Conn[] }>({ list: [] });
const byId = shared<Map<i64, Conn>>(new Map<i64, Conn>());
function main(): void {
  for (let i = 1; i < 4; i++)
    open.update((v) => {
      v.push(new Conn("list", i));
    });
  for (let i = 1; i < 3; i++)
    mine.update((v) => {
      v.list.push(new Conn("rc", i));
    });
  byId.update((v) => {
    v.set(1, new Conn("map", 1));
  });
  console.log("main");
}
// case: startup_dispose_a_shared_instance
// An instance a `shared` holds stays there for its own disposer to read and to count in, and the
// list in it is empty as its connections close.
// expect: main 2
// expect: pool main 2 1
// expect: conn 0
// expect: conn 1
// expect: conn 0
class Conn {
  id: i64;
  constructor(id: i64) {
    this.id = id;
  }
  [Symbol.dispose](): void {
    const n = pool.update((p) => p.list.length);
    console.log("conn", n);
    if (this.id < 2)
      pool.update((p) => {
        p.list.push(new Conn(2));
      });
  }
}
class Pool {
  name: string;
  closes: i64 = 0;
  list: Conn[] = [new Conn(1), new Conn(2)];
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    pool.update((p) => {
      p.closes++;
    });
    console.log("pool", pool.name, this.list.length, this.closes);
  }
}
const pool = shared(new Pool("main"));
function main(): void {
  console.log(
    "main",
    pool.update((p) => p.list.length),
  );
}
// case: startup_dispose_a_shared_instance_replaced
// Its disposer reads what it is replacing, so that panics.
// expect: main
// panic: this value is being disposed, so an `update` can't change what its disposer may be reading
class State {
  names: string[] = ["a".repeat(40)];
  [Symbol.dispose](): void {
    for (const n of this.names) {
      state.update((s) => {
        s = new State();
      });
      console.log(n);
    }
  }
}
const state = shared(new State());
function main(): void {
  console.log("main");
}
// case: startup_dispose_a_shared_or_null
// expect: main
// expect: 1 true
// expect: 2 true
class Conn {
  id: i64;
  constructor(id: i64) {
    this.id = id;
  }
  [Symbol.dispose](): void {
    let gone = false;
    last.update((v) => {
      gone = v === null;
      if (this.id === 1) v = new Conn(2);
    });
    console.log(this.id, gone);
  }
}
const last = shared<Conn | null>(null);
function main(): void {
  last.update((v) => {
    v = new Conn(1);
  });
  console.log("main");
}
// case: startup_dispose_instance_in_a_lock
// An instance a Lock holds, with nothing to leave in its place, is gone as its disposer runs, which
// could replace it.
// expect: main
// panic: 'state' is read before the start-up code makes it, or after the program's end drops it
class State {
  id: i64 = 1;
  [Symbol.dispose](): void {
    state.update((s) => {
      s = new State();
    });
  }
}
const state = new Lock(new State());
function main(): void {
  console.log("main");
}
// case: startup_dispose_logs_through_a_dyn
// A Dyn that holds nothing with a disposer can be read to the end, whenever it was made.
// expect: con main
// expect: con db closed
interface Sink {
  write(s: string): void;
}
class Con {
  name = "con";
  write(s: string): void {
    console.log(this.name, s);
  }
}
function sink(): Dyn<Sink> {
  return new Con();
}
const log: Lazy<Dyn<Sink>> = lazy(() => sink());
class Db {
  [Symbol.dispose](): void {
    log.write("db closed");
  }
}
const db = new Db();
function main(): void {
  log.write("main");
}
// case: startup_dispose_dyn_with_a_disposer
// One that holds one deeper takes its turn, before what that disposer reads.
// expect: con main
// expect: bye con
interface Sink {
  write(s: string): void;
}
class Name {
  text = "con";
  [Symbol.dispose](): void {
    console.log(bye.get("en") ?? "none", this.text);
  }
}
class Con {
  name = shared(new Name());
  write(s: string): void {
    console.log(this.name.text, s);
  }
}
function sink(): Dyn<Sink> {
  return new Con();
}
const log: Lazy<Dyn<Sink>> = lazy(() => sink());
const bye = new Map<string, string>([["en", "bye"]]);
function main(): void {
  log.write("main");
}
// case: startup_lazy_maker_panicked
// A task that panics making a const leaves it unmade for good, and who reads it next is told.
// expect: caught
// panic: 'config' is read while its value is being made, after making it panicked
const config = lazy(() => made());
function made(): string {
  if (process.argv.length < 50) panic("no config");
  return "config";
}
async function main(): Promise<void> {
  const first = spawnBlocking(() => config.length);
  try {
    console.log(await first.join());
  } catch (e) {
    console.log("caught");
  }
  console.log(config);
}
// case: startup_lazy_two_threads
// Two consts reading each other on two threads: the thread that would close the ring is told, then
// the other is.
// expect: caught 2
const left: Lazy<string> = lazy(() => "l" + slowly(() => right.length));
const right: Lazy<string> = lazy(() => "r" + slowly(() => left.length));
function slowly(read: () => usize): string {
  const from = performance.now();
  while (performance.now() - from < 200.0) {}
  return read().toString();
}
async function main(): Promise<void> {
  const a = spawnBlocking(() => left.length);
  const b = spawnBlocking(() => right.length);
  let caught: i64 = 0;
  try {
    await a.join();
  } catch (e) {
    caught++;
  }
  try {
    await b.join();
  } catch (e) {
    caught++;
  }
  console.log("caught", caught);
}
