// case: map_async
// expect: a x1
// expect: 1
// A Map held across an await and moved into a spawned task.
async function main() {
  let m = new Map([["a", "x" + 1]]);
  for (const [k, v] of m) {
    await sleep(1);
    console.log(k, v);
  }
  const h = spawn(async () => m.size);
  const n = await h;
  console.log(n);
}
// case: map_const_set
// error: cannot add to 'm' because it is a constant
function main() { const m = new Map<string, i64>(); m.set("a", 1); }
// case: map_dyn_change
// error: 'set' changes its Map, and this one is read through a Dyn, which gives a copy; change it through a method
interface HasMap { m: Map<string, i64>; }
class H { m: Map<string, i64> = new Map(); }
function main() { let h: Dyn<HasMap> = new H(); h.m.set("a", 1); console.log(h.m.size); }
// case: map_dyn_nested
// error: 'set' changes its Map, and this one is read through a Dyn, which gives a copy; change it through a method
interface HasInner { inner: Inner; }
class Inner { m: Map<string, i64> = new Map(); xs: i64[] = []; o: Map<string, i64> | null = new Map<string, i64>(); t: [Map<string, i64>, i64] = [new Map<string, i64>(), 1]; }
class H { inner: Inner = new Inner(); }
interface HasM { m: Map<string, i64>; }
class M { m: Map<string, i64> = new Map(); }
interface HasOpt { o: Map<string, i64> | null; }
class O { o: Map<string, i64> | null = new Map<string, i64>(); }
function main() { let h: Dyn<HasInner> = new H(); h.inner.m.set("a", 1); console.log(h.inner.m.size); }
// case: map_edges
// expect: 0 0
// expect: x x
// expect: y y
// expect: 1
// A typed Map made from an empty array, a Set's forEach given each member twice, and a key
// made before a panicking value is dropped.
function main() {
  const m = new Map<string, i64>([]);
  const s = new Set<i64>([]);
  console.log(m.size, s.size);
  const t = new Set(["x", "y"]);
  t.forEach((a, b) => console.log(a, b));
  let n = new Map<string, i64>();
  n.set("k" + 1, 1);
  console.log(n.size);
}
// case: map_foreach_change
// error: cannot mutably lend 'm' while 'm' is lent to 'forEach' for this call
function main() { let m = new Map<string, i64>(); m.set("a", 1); m.forEach((v, k) => { m.delete(k); }); }
// case: map_from
// expect: 2 3 a,b1 2 x,y1 2
// expect: 1 v1
// expect: 2 1
// new Map(entries) and new Set(xs) take over an array's pairs or members, a later key replacing
// an earlier, with their types written, expected or taken from the array.
class P { n: i64; constructor(n: i64) { this.n = n; } }
function f<T>(x: T): Map<string, T> { return new Map([["k", x]]); }
function main() {
  const m = new Map([["a", 1], ["b" + 1, 2], ["a", 3]]);
  const s = new Set(["x", "y" + 1, "x"]);
  const ps = new Map<string, P>([["p", new P(1)], ["p", new P(2)]]);
  const g = ps.get("p");
  console.log(m.size, m.get("a"), m.keys().join(), s.size, s.values().join(), g === null ? 0 : g.n);
  const k = f("v" + 1);
  console.log(k.size, k.get("k"));
  const ns: i64[] = [3, 1, 3];
  const unique = new Set(ns);
  const lists: Map<string, string[]> = new Map([["k", ["v" + 1]]]);
  console.log(unique.size, lists.size);
}
// case: map_from_numbers
// error: 'new Map' takes an array of key and value pairs, as in 'new Map([["a", 1]])', not 'i64[]'
function main() { const m = new Map([1, 2]); }
// case: map_generic
// expect: 2 2 q
// expect: 2
// Map and Set types inferred in generic calls, and set chained through a Mut borrow.
function count<K>(m: Ref<Map<K, i64>>): usize { return m.size; }
function members<T>(s: Ref<Set<T>>): T[] { return s.values(); }
function fill(m: Mut<Map<string, i64>>) { m.set("a", 1).set("b", 2); }
function main() {
  let m = new Map<u8, i64>();
  m.set(1, 1);
  m.set(255, 2);
  let s = new Set<string>();
  s.add("q");
  console.log(count(m), m.get(255), members(s).join());
  let n = new Map<string, i64>();
  fill(n);
  console.log(n.size);
}
// case: map_instances
// expect: 0 50 102 50
// expect: 7 0,1,2,3,4,5,6 999
// expect: a1,b
// Maps owning instances and arrays: replaced, deleted and cleared values are dropped, a clone is
// deep, and the table grows and compacts without losing order.
class P { n: i64; constructor(n: i64) { this.n = n; } }
function main() {
  let ps = new Map<i64, P>();
  for (let i = 0; i < 100; i++) ps.set(i, new P(i * 2));
  for (let i = 0; i < 100; i += 2) ps.delete(i);
  const copy = ps.clone();
  ps.clear();
  const got = copy.get(51);
  console.log(ps.size, copy.size, got === null ? -1 : got.n, copy.keys().length);
  for (let i = 0; i < 1000; i++) ps.set(i % 7, new P(i));
  const last = ps.get(5);
  console.log(ps.size, ps.keys().join(), last === null ? -1 : last.n);
  let lists = new Map<i64, string[]>();
  lists.set(1, ["a" + 1]);
  lists.update(1, (v) => { v.push("b"); });
  const v = lists.get(1);
  console.log(v === null ? "" : v.join());
}
// case: map_key_float
// expect: 3 c y y true false
// expect: Map(3) { 1.5 => 'a', NaN => 'c', 0 => 'y' }
// expect: NaN c
// expect: 0 y
// expect: 1.5,NaN,0
// expect: true 2 3 y
// expect: 4 true true Set(4) { 1, 2, NaN, 0 }
// expect: 1 Map(1) { 0 => 2 }
// expect: 1.25 2
// expect: Infinity 3
// Float keys compare as JavaScript's SameValueZero does: every NaN is one key, and -0 is 0.
function main() {
  const nan: number = 0.0 / 0.0;
  const inf: number = 1.0 / 0.0;
  let m = new Map<number, string>();
  m.set(1.5, "a");
  m.set(nan, "b");
  m.set(-nan, "c");
  m.set(-0.0, "z");
  m.set(0, "y");
  console.log(m.size, m.get(nan), m.get(0), m.get(-0.0), m.has(1.5), m.has(2.5));
  console.log(m);
  for (const [k, v] of m) if (k !== 1.5) console.log(k, v);
  console.log(m.keys().join());
  const c = m.clone();
  console.log(m.delete(-0.0), m.size, c.size, c.get(0));
  let s = new Set<number>([1, 2, 1, nan, nan, -0.0, 0]);
  console.log(s.size, s.has(nan), s.has(0), s);
  let f = new Map<f32, i64>();
  f.set(-0.0, 1);
  f.set(0, 2);
  console.log(f.size, f);
  let n = new Map<number, i64>([[1.25, 1], [1.25, 2], [inf, 3]]);
  n.forEach((v, k) => console.log(k, v));
}
// case: map_key_float_generic
// expect: Map(2) { 0.5 => 2, 0 => 2 }
function count<K>(xs: K[]): Map<K, i64> {
  let m = new Map<K, i64>();
  for (const x of xs) m.set(x.clone(), (m.get(x.clone()) ?? 0) + 1);
  return m;
}
function main() { console.log(count<number>([0.5, -0.0, 0.0, 0.5])); }
// case: map_key_object
// error: a 'Map' is keyed by strings or numbers, or unions of their literals, not 'P'; a tuple, or a class or an enum with '@derive(Hash, Eq)', is a key when everything in it is, and a float never is
class P {} function main() { const m = new Map<P, i64>(); }
// case: map_key_class_hash
// expect: 2 10 30 true false
// expect: 1 -1
// expect: 2
@derive(Hash, Eq)
class Point {
  constructor(public x: i64, public y: i64) {}
}
@derive(Hash, Eq)
class Named {
  constructor(public name: string, public at: Point) {}
}
function main() {
  let m = new Map<Point, i64>();
  m.set(new Point(1, 2), 10);
  m.set(new Point(2, 1), 20);
  m.set(new Point(2, 1), 30);
  console.log(m.size, m.get(new Point(1, 2)) ?? 0, m.get(new Point(2, 1)) ?? 0, m.has(new Point(1, 2)), m.has(new Point(3, 3)));
  m.delete(new Point(2, 1));
  console.log(m.size, m.get(new Point(2, 1)) ?? -1);
  let s = new Set<Named>();
  s.add(new Named("a", new Point(0, 0)));
  s.add(new Named("a", new Point(0, 0)));
  s.add(new Named("a", new Point(0, 1)));
  console.log(s.size);
}
// case: map_key_tuple
// expect: 2 3 -1
// expect: x,1 y,2
// expect: 2 2
function main() {
  let m = new Map<[string, i32], i64>();
  m.set(["x", 1], 1);
  m.set(["y", 2], 2);
  m.set(["x", 1], 3);
  console.log(m.size, m.get(["x", 1]) ?? 0, m.get(["x", 2]) ?? -1);
  console.log([...m.keys()].map((k) => `${k[0]},${k[1]}`).join(" "));
  const copy = m.clone();
  let s = new Set<[i64, boolean]>([[1, true], [1, false], [1, true]]);
  console.log(copy.size, s.size);
}
// case: map_key_enum_hash
// expect: 3 move say stop
// expect: none
@derive(Hash, Eq)
enum Cmd { Move(i64, i64), Say(string), Stop }
function main() {
  let m = new Map<Cmd, string>();
  m.set(Cmd.Move(1, 2), "move");
  m.set(Cmd.Say("hi"), "say");
  m.set(Cmd.Stop, "stop");
  m.set(Cmd.Move(1, 2), "move");
  console.log(m.size, m.get(Cmd.Move(1, 2)) ?? "", m.get(Cmd.Say("hi")) ?? "", m.get(Cmd.Stop) ?? "");
  console.log(m.get(Cmd.Move(2, 1)) ?? "none");
}
// case: map_key_hash_needs_eq
// error: 'derive(Hash)' needs 'Eq' beside it, as in '@derive(Hash, Eq)'
@derive(Hash)
class P { x: i64 = 1; }
function main() {}
// case: map_key_class_without_hash
// error: a 'Map' is keyed by strings or numbers, or unions of their literals, not 'P'
@derive(Eq)
class P { x: i64 = 1; }
function main() { const m = new Map<P, i64>(); }
// case: map_key_tuple_float
// error: a 'Set' holds strings or numbers, or unions of their literals, not '[i64, number]'
function main() { const s = new Set<[i64, f64]>(); }
// case: map_key_enum_without_hash
// error: a 'Map' is keyed by strings or numbers, or unions of their literals, not 'Cmd'
@derive(Eq)
enum Cmd { Move(i64, i64), Stop }
function main() { const m = new Map<Cmd, i64>(); }
// case: map_keys
// expect: 3 2 false true n,s
// expect: 2 2
// Keys of literal unions, enum members and sized integers.
type Dir = "n" | "s";
enum E { A, B }
function main() {
  let m = new Map<Dir, i64>();
  m.set("n", 1);
  m.set("s", 2);
  m.set("n", 3);
  let e = new Set<E>();
  e.add(E.B);
  console.log(m.get("n"), m.size, e.has(E.A), e.has(E.B), m.keys().join());
  let bytes = new Map<u8, i64>();
  bytes.set(1, 1);
  bytes.set(255, 2);
  console.log(bytes.size, bytes.get(255));
}
// case: map_loop_change
// error: cannot change 'm' while a 'for...of' loop is reading 'm'
function main() { let m = new Map<string, i64>(); m.set("a", 1); for (const [k, v] of m) m.set(k, v + 1); }
// case: map_loops
// expect: a 1
// expect: c 3
// expect: b 4
// expect: a c b
// expect: 3 1 2
// expect: t 1
// expect: 3
// expect: p!
// expect: q!
// for...of over a Map's entries and a Set's members in insertion order, through a Ref, in a
// generator, and over a Map made for the loop.
class P { n: i64; constructor(n: i64) { this.n = n; } }
function sum(m: Ref<Map<string, i64>>): i64 {
  let t = 0;
  for (const [_, v] of m) t += v;
  return t;
}
function* marked(s: Ref<Set<string>>): Generator<string> {
  for (const x of s) yield x + "!";
}
function main() {
  let m = new Map<string, P>();
  m.set("a", new P(1));
  m.set("b", new P(2));
  m.set("c", new P(3));
  m.delete("b");
  m.set("b", new P(4));
  for (const [k, v] of m) console.log(k, v.n);
  let keys: string[] = [];
  for (const e of m) keys.push(e[0]);
  console.log(keys.join(" "));
  let order: i64[] = [];
  for (const x of new Set([3, 1, 2])) order.push(x);
  console.log(order.join(" "));
  for (const [k, v] of new Map([["t", 1]])) console.log(k, v);
  console.log(sum(new Map([["a", 1], ["b", 2]])));
  const s = new Set(["p", "q"]);
  for (const y of marked(s)) console.log(y);
}
// case: map_methods
// expect: 3 10 2 null true false
// expect: true false 2
// expect: a,c,b2 10,3,20
// expect: false 103
// expect: a 10
// expect: c 103
// expect: b2 20
// expect: 2 true x,y 2
// Map and Set methods as JavaScript's behave, chaining through set and add, insertion order kept
// after deletes and re-sets.
function main() {
  let m = new Map<string, i64>();
  m.set("a", 1).set("b" + 2, 2);
  m.set("c", 3);
  m.set("a", 10);
  console.log(m.size, m.get("a"), m.get("b2"), m.get("zz"), m.has("c"), m.has("d"));
  console.log(m.delete("b2"), m.delete("b2"), m.size);
  m.set("b2", 20);
  console.log(m.keys().join(), m.values().join());
  m.update("c", (v) => { v = v + 100; });
  console.log(m.update("nope", (v) => { v = 0; }), m.get("c"));
  m.forEach((v, k) => console.log(k, v));
  let s = new Set<string>();
  s.add("x").add("y").add("x");
  console.log(s.size, s.has("x"), s.values().join(), s.entries().length);
}
// case: map_moved_source
// error: 'xs.length' can't be used here because 'xs' was moved
function main() { let xs = ["a", "b"]; const s = new Set(xs); console.log(xs.length); }
// case: map_no_types
// error: 'new Map()' needs its key and value types, as in 'new Map<string, i64>()'
function main() { const m = new Map(); }
// case: map_print
// expect: Map(0) {}
function main() { const m = new Map<string, i64>(); console.log(m); }
// case: map_ref_set
// error: cannot add to 'm' because 'm' is a shared reference ('Ref'), which only reads
function f(m: Ref<Map<string, i64>>) { m.set("a", 1); } function main() {}
// case: map_ref_values
// error: maps of references are not supported yet
function f(m: Map<string, Ref<string>>) {} function main() {}
// case: map_set_held
// error: cannot use 'm' while 'r' borrows 'm' mutably and is used later
function main() { let m = new Map<string, i64>(); let r = m.set("a", 1); m.clear(); r.set("b", 2); }
// case: map_shared
// expect: 2 a,b
// A Map in a shared value, changed from another task through update.
class S { m: Map<string, i64> = new Map(); }
async function main() {
  const s = shared(new S());
  s.update((x) => { x.m.set("a", 1); });
  const c = s.clone();
  const t = spawn(async () => { c.update((x) => { x.m.set("b", 2); }); });
  await t;
  s.update((x) => { console.log(x.m.size, x.m.keys().join()); });
}
// case: map_size_assign
// error: a Map's or a Set's 'size' can't be set; use 'delete' or 'clear' to remove entries
function main() { let m = new Map<string, i64>(); m.size = 3; }
// case: map_temporary_set
// error: 'set' changes its Map, so call it on a variable or a field
function main() { const m = new Map<string, i64>().set("a", 1); }
// case: map_threads
// expect: 0
// Maps made at once on many worker threads all hash with one seed.
async function work(n: i64): Promise<i64> {
  let m = new Map<i64, i64>();
  for (let i = 0; i < 64; i++) m.set(i * 1000 + n, i);
  await yieldNow();
  let lost = 0;
  for (let i = 0; i < 64; i++) if (!m.has(i * 1000 + n)) lost++;
  return lost;
}
async function main() {
  let hs: JoinHandle<i64>[] = [];
  for (let n = 0; n < 16; n++) hs.push(spawn(work(n)));
  let lost = 0;
  while (hs.length > 0) { const h = hs.pop()!; const l = await h; lost += l; }
  console.log(lost);
}
// case: map_unknown_method
// error: 'Map' has no method 'emplace' yet
function main() { let m = new Map<string, i64>(); m.emplace("a", 1); }
// case: map_get_or_insert
// expect: 2 1
// expect: 1,2
// expect: made y
// expect: y! 2
// Upsert's getOrInsert and getOrInsertComputed give the entry's value to change in place, the
// computed one calling its callback only for a missing key.
function main() {
  let counts = new Map<string, i64>();
  for (const w of ["a", "b", "a"]) {
    let c = counts.getOrInsert(w, 0);
    c += 1;
  }
  console.log(counts.get("a"), counts.get("b"));
  let groups = new Map<string, string[]>();
  groups.getOrInsert("x", []).push("1");
  groups.getOrInsert("x", ["unused"]).push("2");
  console.log(groups.get("x")!.join());
  groups.getOrInsertComputed("y", (k) => { console.log("made", k); return [k + "!"]; });
  groups.getOrInsertComputed("y", (k): string[] => { console.log("made again", k); return []; });
  console.log(groups.get("y")!.join(), groups.size);
}
// case: map_get_or_insert_computed_throws
// expect: caught no
// expect: false 0
// A throw from the callback leaves the Map as it was.
class No extends Error {}
function make(k: string): i64 throws No { if (k === "b") throw new No("no"); return 1; }
function main() {
  let m = new Map<string, i64>();
  try { m.getOrInsertComputed("b", (k) => make(k)); } catch (e) { console.log("caught", e.message); }
  console.log(m.has("b"), m.size);
}
// case: map_get_or_insert_computed_keeps_its_key
// expect: made
// expect: aaaa
// expect: true true
// expect: 40 0
// The callback drops the key it is given, and the Map and the key's owner keep theirs.
class Page { path: string; constructor(path: string) { this.path = path; } }
class No extends Error {}
function refuse(k: string): string throws No { if (k.length > 0) throw new No(k); return k; }
function main() {
  const page = new Page("a".repeat(60));
  let m = new Map<string, string>();
  console.log(m.getOrInsertComputed(page.path.clone(), (_k) => "made"));
  m.clear();
  let other: string[] = [];
  for (let i = 0; i < 4; i++) other.push("b".repeat(60));
  console.log(page.path.slice(0, 4));
  m.getOrInsertComputed("c".repeat(50), (k) => k);
  for (let i = 0; i < 4; i++) other.push("d".repeat(50));
  for (const [k, v] of m) console.log(k === "c".repeat(50), v === "c".repeat(50));
  m.clear();
  try { m.getOrInsertComputed("e".repeat(40), (k) => refuse(k)); } catch (e) { console.log(e.message.length, m.size); }
}
// case: map_get_or_insert_held
// error: cannot use 'm' while 'r' borrows 'm' mutably and is used later
function main() { let m = new Map<string, i64>(); let r = m.getOrInsert("a", 1); m.clear(); r += 1; }
// case: map_get_or_insert_on_set
// error: 'Set' has no method 'getOrInsert' yet
function main() { let s = new Set<string>(); s.getOrInsert("a", 1); }
// case: map_generic_key_instance_boolean
// error: a 'Set' holds strings or numbers, or unions of their literals, not 'boolean'
function makeSet<K>(): Set<K> { return new Set(); }
function main() { let s = makeSet<boolean>(); s.add(true); console.log(s.size); }
// case: map_generic_key_instance_i128
// error: a 'Set' holds strings or numbers, or unions of their literals, not 'i128'
function makeSet<K>(): Set<K> { return new Set(); }
function main() { const s = makeSet<i128>(); console.log(s.size); }
// case: map_generic_key_instance_object
// error: a 'Map' is keyed by strings or numbers, or unions of their literals, not '{ a: i64 }'
function makeMap<K>(): Map<K, i64> { return new Map(); }
function main() { let m = makeMap<{ a: i64 }>(); m.set({ a: 1 }, 1); console.log(m.size); }
// case: map_generic_key_instance_union
// error: a 'Map' is keyed by strings or numbers, or unions of their literals, not 'i64 | string'
function makeMap<K>(): Map<K, i64> { return new Map(); }
function main() { let m = makeMap<string | i64>(); m.set("a", 1); console.log(m.size); }
// case: map_generic_key_inferred_from_the_expected_type
// error: a 'Set' holds strings or numbers, or unions of their literals, not 'boolean'
function makeSet<K>(): Set<K> { return new Set(); }
function main() { let s: Set<boolean> = makeSet(); s.add(true); console.log(s.size); }
// case: map_value_changed_in_place
// expect: 3 2
// expect: 7 a,b
// expect: 4
type Tally = { count: i64; tags: string[] };
function main() {
  let groups = new Map<string, i64[]>();
  groups.set("a", [1]);
  groups.get("a")!.push(2);
  groups.get("a")!.push(3);
  groups.get("a")![0] = 5;
  let tallies = new Map<string, Tally>();
  tallies.set("x", { count: 0, tags: [] });
  tallies.get("x")!.count++;
  tallies.get("x")!.count += 6;
  const tag = "b";
  tallies.get("x")!.tags.push("a");
  tallies.get("x")!.tags.push(tag);
  console.log(groups.get("a")!.length, tallies.get("x")!.tags.length);
  console.log(tallies.get("x")!.count, tallies.get("x")!.tags.join(","));
  console.log(groups.get("a")![0]! - 1);
}
// case: map_value_changed_in_place_through_a_field
// expect: 2
class Index {
  byWord = new Map<string, i64[]>();
  add(this: Mut<this>, word: string, at: i64): void {
    if (!this.byWord.has(word)) this.byWord.set(word, []);
    this.byWord.get(word)!.push(at);
  }
}
function main() {
  let index = new Index();
  index.add("fish", 1);
  index.add("fish", 4);
  console.log(index.byWord.get("fish")!.length);
}
// case: map_value_changed_in_place_missing
// panic: called `Option::unwrap()` on a `None` value
function main() {
  let groups = new Map<string, i64[]>();
  groups.get("a")!.push(1);
}
// case: map_value_changed_in_place_constant
// error: cannot update 'groups' because it is a constant
function main() {
  const groups = new Map<string, i64[]>();
  groups.get("a")!.push(1);
}
// case: map_keys_picked_to_share_a_hash
// Strings alike but for the last byte of each eight, and pairs whose second part undoes the first
// under a hash that isn't keyed: a table whose slots could be told from outside takes seconds.
// expect: 200000 true
// expect: 40000 true
function main() {
  const letters =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
  let keys: string[] = [];
  for (let i = 0; i < 200000; i++)
    keys.push(
      `aaaaaaa${letters.charAt(i % 64)}aaaaaaa${letters.charAt((i / 64) % 64)}aaaaaaa${letters.charAt(i / 4096)}`,
    );
  let started = performance.now();
  let names = new Set<string>();
  for (const k of keys) names.add(k);
  console.log(names.size, performance.now() - started < 1500);
  started = performance.now();
  let pairs = new Map<[i64, i64], i64>();
  for (let i = 0; i < 40000; i++)
    pairs.set([i, i.wrappingMul(-7046029254386353131) ^ 12345], i);
  console.log(pairs.size, performance.now() - started < 1500);
}
// case: map_instance_keys_while_compiling
@derive(Hash, Eq)
class Key {
  constructor(
    public a: i64,
    public b: string,
  ) {}
}
function kept(a: i64, b: i64): i64 {
  let seen = new Set<Key>()
  seen.add(new Key(a, "x"))
  seen.add(new Key(b, "x"))
  return seen.size as i64
}
function found(a: string, b: string): string {
  let m = new Map<Key, string>()
  m.set(new Key(1, a), a)
  m.set(new Key(1, b), b)
  return m.get(new Key(1, a)) ?? "none"
}
const made = comptime kept(1, 2)
function main() {
  console.log(kept(1, 1), kept(1, 2), found("p", "q"), made)
}
// expect: 1 2 p 2
// case: map_instance_keys_while_compiling_release
// mode: release
@derive(Hash, Eq)
class Key {
  constructor(
    public a: i64,
    public b: string,
  ) {}
}
function kept(a: i64, b: i64): i64 {
  let seen = new Set<Key>()
  seen.add(new Key(a, "x"))
  seen.add(new Key(b, "x"))
  return seen.size as i64
}
function found(a: string, b: string): string {
  let m = new Map<Key, string>()
  m.set(new Key(1, a), a)
  m.set(new Key(1, b), b)
  return m.get(new Key(1, a)) ?? "none"
}
const made = comptime kept(1, 2)
function main() {
  console.log(kept(1, 1), kept(1, 2), found("p", "q"), made)
}
// expect: 1 2 p 2
// case: map_keys_holding_equal_numbers
@derive(Hash, Eq)
class Key {
  v: i64 | u8 | u128 | string | null
  constructor(v: i64 | u8 | u128 | string | null) {
    this.v = v
  }
}
enum Low {
  One = 1,
}
enum Other {
  Uno = 1,
}
@derive(Hash, Eq)
class Level {
  v: Low | Other | null
  constructor(v: Low | Other | null) {
    this.v = v
  }
}
type Tree = i64 | [Tree, Tree]
@derive(Hash, Eq)
class Holder {
  v: u8 | Tree
  constructor(v: u8 | Tree) {
    this.v = v
  }
}
function counted(): string {
  const wide: i64 = 5
  const narrow: u8 = 5
  const widest: u128 = 5
  let names = new Map<Key, string>()
  names.set(new Key(wide), "wide")
  names.set(new Key(narrow), "narrow")
  names.set(new Key("5"), "text")
  names.set(new Key(null), "none")
  let levels = new Set<Level>()
  levels.add(new Level(Low.One))
  levels.add(new Level(Other.Uno))
  levels.add(new Level(null))
  const tree: Tree = wide
  let trees = new Map<Holder, i64>()
  trees.set(new Holder(tree), 1)
  trees.set(new Holder(narrow), 2)
  return `${trees.size} ${names.size} ${names.get(new Key(widest)) ?? "missing"} ${names.get(new Key("5")) ?? "missing"} ${levels.size}`
}
const made = comptime counted()
function main() {
  console.log(counted(), counted() === made)
}
// expect: 1 3 narrow text 2 true
// case: map_keys_holding_equal_numbers_release
// mode: release
@derive(Hash, Eq)
class Key {
  v: i64 | u8 | u128 | string | null
  constructor(v: i64 | u8 | u128 | string | null) {
    this.v = v
  }
}
enum Low {
  One = 1,
}
enum Other {
  Uno = 1,
}
@derive(Hash, Eq)
class Level {
  v: Low | Other | null
  constructor(v: Low | Other | null) {
    this.v = v
  }
}
type Tree = i64 | [Tree, Tree]
@derive(Hash, Eq)
class Holder {
  v: u8 | Tree
  constructor(v: u8 | Tree) {
    this.v = v
  }
}
function counted(): string {
  const wide: i64 = 5
  const narrow: u8 = 5
  const widest: u128 = 5
  let names = new Map<Key, string>()
  names.set(new Key(wide), "wide")
  names.set(new Key(narrow), "narrow")
  names.set(new Key("5"), "text")
  names.set(new Key(null), "none")
  let levels = new Set<Level>()
  levels.add(new Level(Low.One))
  levels.add(new Level(Other.Uno))
  levels.add(new Level(null))
  const tree: Tree = wide
  let trees = new Map<Holder, i64>()
  trees.set(new Holder(tree), 1)
  trees.set(new Holder(narrow), 2)
  return `${trees.size} ${names.size} ${names.get(new Key(widest)) ?? "missing"} ${names.get(new Key("5")) ?? "missing"} ${levels.size}`
}
const made = comptime counted()
function main() {
  console.log(counted(), counted() === made)
}
// expect: 1 3 narrow text 2 true
// case: map_keys_of_classes_alike
@derive(Hash, Eq)
class UserId {
  constructor(public id: i64) {}
}
@derive(Hash, Eq)
class OrderId {
  constructor(public id: i64) {}
}
@derive(Hash, Eq)
class Base {
  constructor(public n: i64) {}
}
@derive(Hash, Eq)
class Derived extends Base {
  constructor(n: i64) {
    super(n)
  }
}
@derive(Hash, Eq)
class Of<T> {
  constructor(public v: T) {}
}
@derive(Hash, Eq)
class Holder {
  constructor(public id: UserId | OrderId, public n: i64 | u8) {}
}
function users(): Map<UserId | OrderId, string> {
  let names = new Map<UserId | OrderId, string>()
  names.set(new UserId(1), "user")
  names.set(new OrderId(1), "order")
  return names
}
function sizes(): string {
  const wide: i64 = 1
  const narrow: u8 = 1
  let bases = new Set<Base | Derived>()
  bases.add(new Base(1))
  bases.add(new Derived(1))
  bases.add(new Derived(1))
  let generic = new Set<Of<i64> | Of<u8>>()
  generic.add(new Of(wide))
  generic.add(new Of(narrow))
  let nested = new Set<[UserId | OrderId, i64]>()
  nested.add([new UserId(1), 2])
  nested.add([new OrderId(1), 2])
  let tuples = new Set<[i64, string] | [u8, string]>()
  const first: [i64, string] = [wide, "k"]
  const second: [u8, string] = [narrow, "k"]
  tuples.add(first)
  tuples.add(second)
  let held = new Set<Holder>()
  held.add(new Holder(new UserId(1), wide))
  held.add(new Holder(new UserId(1), narrow))
  held.add(new Holder(new OrderId(1), narrow))
  const names = users()
  const found = `${names.get(new UserId(1)) ?? "none"} ${names.get(new OrderId(1)) ?? "none"}`
  return `${found} ${bases.size} ${generic.size} ${nested.size} ${tuples.size} ${held.size}`
}
const named = users()
const made = comptime sizes()
function main() {
  console.log(sizes(), sizes() === made)
  console.log(named.size, named.get(new UserId(1)) ?? "none", named.get(new OrderId(1)) ?? "none")
}
// expect: user order 2 2 2 2 2 true
// expect: 2 user order
// case: map_keys_of_classes_alike_release
// mode: release
@derive(Hash, Eq)
class UserId {
  constructor(public id: i64) {}
}
@derive(Hash, Eq)
class OrderId {
  constructor(public id: i64) {}
}
@derive(Hash, Eq)
class Base {
  constructor(public n: i64) {}
}
@derive(Hash, Eq)
class Derived extends Base {
  constructor(n: i64) {
    super(n)
  }
}
@derive(Hash, Eq)
class Of<T> {
  constructor(public v: T) {}
}
@derive(Hash, Eq)
class Holder {
  constructor(public id: UserId | OrderId, public n: i64 | u8) {}
}
function users(): Map<UserId | OrderId, string> {
  let names = new Map<UserId | OrderId, string>()
  names.set(new UserId(1), "user")
  names.set(new OrderId(1), "order")
  return names
}
function sizes(): string {
  const wide: i64 = 1
  const narrow: u8 = 1
  let bases = new Set<Base | Derived>()
  bases.add(new Base(1))
  bases.add(new Derived(1))
  bases.add(new Derived(1))
  let generic = new Set<Of<i64> | Of<u8>>()
  generic.add(new Of(wide))
  generic.add(new Of(narrow))
  let nested = new Set<[UserId | OrderId, i64]>()
  nested.add([new UserId(1), 2])
  nested.add([new OrderId(1), 2])
  let tuples = new Set<[i64, string] | [u8, string]>()
  const first: [i64, string] = [wide, "k"]
  const second: [u8, string] = [narrow, "k"]
  tuples.add(first)
  tuples.add(second)
  let held = new Set<Holder>()
  held.add(new Holder(new UserId(1), wide))
  held.add(new Holder(new UserId(1), narrow))
  held.add(new Holder(new OrderId(1), narrow))
  const names = users()
  const found = `${names.get(new UserId(1)) ?? "none"} ${names.get(new OrderId(1)) ?? "none"}`
  return `${found} ${bases.size} ${generic.size} ${nested.size} ${tuples.size} ${held.size}`
}
const named = users()
const made = comptime sizes()
function main() {
  console.log(sizes(), sizes() === made)
  console.log(named.size, named.get(new UserId(1)) ?? "none", named.get(new OrderId(1)) ?? "none")
}
// expect: user order 2 2 2 2 2 true
// expect: 2 user order
// case: map_keys_of_enums_sharing_a_value
enum E {
  A = 1,
  B = 2,
}
enum F {
  A = 1,
  C = 3,
}
enum Z {
  X = "x",
  Y = "y",
}
function enums(): string {
  let m = new Map<E | F, string>()
  m.set(E.A, "first")
  m.set(E.B, "b")
  m.set(F.C, "c")
  m.set(F.A, "second")
  let out = `${m.size} ${m.get(E.A) ?? "-"} ${m.get(F.A) ?? "-"} ${m.get(E.B) ?? "-"}`
  for (const [k, v] of m) out += ` ${k}=${v}`
  const copy = m.clone()
  return `${out} ${m.delete(E.A)} ${m.has(F.A)} ${m.size} ${copy.get(F.A) ?? "-"}`
}
function literals(): string {
  const one: 1 = 1
  let m = new Map<E | 1 | 7, i64>()
  m.set(one, 1)
  m.set(E.A, 2)
  m.set(7, 3)
  let t = new Map<Z | "x" | "w", i64>()
  t.set("x", 1)
  t.set(Z.X, 2)
  t.set("w", 3)
  return `${m.size} ${m.get(one) ?? 0} ${m.has(E.B)} ${t.size} ${t.get("x") ?? 0} ${t.has(Z.Y)}`
}
function sets(): string {
  const a = new Set<E | F>([E.A, F.A, F.C])
  const b = new Set<E | F>([F.A, E.B])
  return `${a.size} ${a.union(b).size} ${a.intersection(b).size}`
}
function all(): string {
  return `${enums()}; ${literals()}; ${sets()}`
}
const made = comptime all()
function main() {
  console.log(all())
  console.log(all() === made)
}
// expect: 3 second second b 1=second 2=b 3=c true false 2 second; 2 2 false 2 2 false; 2 3 1
// expect: true
// case: map_keys_of_enums_sharing_a_value_release
// mode: release
enum E {
  A = 1,
  B = 2,
}
enum F {
  A = 1,
  C = 3,
}
enum Z {
  X = "x",
  Y = "y",
}
function enums(): string {
  let m = new Map<E | F, string>()
  m.set(E.A, "first")
  m.set(E.B, "b")
  m.set(F.C, "c")
  m.set(F.A, "second")
  let out = `${m.size} ${m.get(E.A) ?? "-"} ${m.get(F.A) ?? "-"} ${m.get(E.B) ?? "-"}`
  for (const [k, v] of m) out += ` ${k}=${v}`
  const copy = m.clone()
  return `${out} ${m.delete(E.A)} ${m.has(F.A)} ${m.size} ${copy.get(F.A) ?? "-"}`
}
function literals(): string {
  const one: 1 = 1
  let m = new Map<E | 1 | 7, i64>()
  m.set(one, 1)
  m.set(E.A, 2)
  m.set(7, 3)
  let t = new Map<Z | "x" | "w", i64>()
  t.set("x", 1)
  t.set(Z.X, 2)
  t.set("w", 3)
  return `${m.size} ${m.get(one) ?? 0} ${m.has(E.B)} ${t.size} ${t.get("x") ?? 0} ${t.has(Z.Y)}`
}
function sets(): string {
  const a = new Set<E | F>([E.A, F.A, F.C])
  const b = new Set<E | F>([F.A, E.B])
  return `${a.size} ${a.union(b).size} ${a.intersection(b).size}`
}
function all(): string {
  return `${enums()}; ${literals()}; ${sets()}`
}
const made = comptime all()
function main() {
  console.log(all())
  console.log(all() === made)
}
// expect: 3 second second b 1=second 2=b 3=c true false 2 second; 2 2 false 2 2 false; 2 3 1
// expect: true
// case: map_keys_of_enums_sharing_a_value_elsewhere
import { PersistentMap } from "std:collections"
enum E {
  A = 1,
  B = 2,
}
enum F {
  A = 1,
  C = 3,
}
function main() {
  const p = new PersistentMap<E | F, i64>().set(E.A, 1).set(F.A, 2).set(F.C, 3)
  console.log(p.size, p.get(E.A) ?? 0, p.has(E.B))
  const c = new ConcurrentMap<E | F, i64>()
  c.set(E.A, 1)
  c.set(F.A, 2)
  console.log(c.size, c.get(E.A) ?? 0)
  const xs: (E | F)[] = [E.A, F.A, F.C]
  const g = Map.groupBy(xs, (x) => x.clone())
  console.log(g.size, g.get(F.A)?.length ?? 0, xs.lastIndexOf(E.A))
}
// expect: 2 2 false
// expect: 1 2
// expect: 2 2 1
// case: map_keys_of_enums_sharing_a_value_elsewhere_release
// mode: release
import { PersistentMap } from "std:collections"
enum E {
  A = 1,
  B = 2,
}
enum F {
  A = 1,
  C = 3,
}
function main() {
  const p = new PersistentMap<E | F, i64>().set(E.A, 1).set(F.A, 2).set(F.C, 3)
  console.log(p.size, p.get(E.A) ?? 0, p.has(E.B))
  const c = new ConcurrentMap<E | F, i64>()
  c.set(E.A, 1)
  c.set(F.A, 2)
  console.log(c.size, c.get(E.A) ?? 0)
  const xs: (E | F)[] = [E.A, F.A, F.C]
  const g = Map.groupBy(xs, (x) => x.clone())
  console.log(g.size, g.get(F.A)?.length ?? 0, xs.lastIndexOf(E.A))
}
// expect: 2 2 false
// expect: 1 2
// expect: 2 2 1
