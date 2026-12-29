// An alias of a type that holds itself, first met inside that type, is that type outside it.
// case: recursive_alias_map_values
type One = { name: string; tree: Tree | null };
type Two = { name: string; left: Alias | null; right: Alias | null };
type Leaf = { name: string; a: i64; b: i64; c: i64; kids: Tree[] };
type Tree = Two | Leaf | One;
type Alias = Tree;

function leaf(name: string): Leaf {
  return { name, a: 1, b: 2, c: 3, kids: [] };
}

function main() {
  let m: Map<string, Alias> = new Map();
  for (let i: i64 = 0; i < 4; i++) m.set(`k${i}`, leaf(`n${i}`));
  m.set("p", { name: "p", left: leaf("l"), right: null });
  for (const t of m.values()) console.log(t.name);
  const spread = [...m.values()];
  const from: Tree[] = Array.from(m.values());
  console.log(spread[4]!.name, from[3]!.name, m.get("k1")!.name);
  const entries: [string, Alias][] = [...m];
  console.log(entries[2]![0], entries[2]![1].name);
}
// expect: n0
// expect: n1
// expect: n2
// expect: n3
// expect: p
// expect: p n3 n1
// expect: k2 n2
// case: recursive_alias_record_values
type Item = { name: string; next: Alias | null; kids: Alias[]; a: i64 };
type Alias = Item;
type Present = NonNullable<Alias | null>;

function main() {
  const r: Record<string, Alias> = {
    x: { name: "x", next: null, kids: [], a: 2 },
    y: {
      name: "y",
      next: { name: "z", next: null, kids: [], a: 4 },
      kids: [],
      a: 6,
    },
  };
  for (const i of Object.values(r)) console.log(i.name, i.a);
  const m: Map<string, Present> = new Map([["a", r["y"]!.clone()]]);
  for (const i of m.values()) console.log(i.next!.name, i.a);
}
// expect: x 2
// expect: y 6
// expect: z 6
// case: recursive_alias_promises
type Item = { name: string; next: Alias | null; b: i64; list: Alias[] };
type Alias = Item;
type Later = Promise<Alias>;
type Make = (name: string) => Alias;

async function load(name: string): Later {
  return { name, next: null, b: 2, list: [] };
}

function make(name: string): Item {
  return { name, next: null, b: 4, list: [] };
}

async function main() {
  const jobs: Later[] = [load("a"), load("b")];
  for (const i of await Promise.all(jobs)) console.log(i.name, i.b);
  const f: Make = make;
  console.log(f("c").name, f("d").b);
}
// expect: a 2
// expect: b 2
// expect: c 4
// case: recursive_alias_references
class Box<V> {
  v: V;
  constructor(v: V) {
    this.v = v;
  }
  see(): Ref<V> {
    return this.v;
  }
  all(): V[] {
    return [this.v.clone()];
  }
}
type Item = { name: string; next: Alias | null; kids: Alias[]; a: i64 };
type Alias = Item;

function item(name: string): Alias {
  return { name, next: null, kids: [], a: 1 };
}
function nameOf(i: Ref<Alias>): string {
  return i.name;
}
function rename(f: (i: Mut<Alias>) => void): string {
  let i = item("old");
  f(i);
  return i.name;
}

function main() {
  const m: Map<string, Alias> = new Map([["k", item("held")]]);
  const held = m.get("k");
  if (held !== undefined) console.log(nameOf(held));
  const b = new Box<Alias>(item("boxed"));
  console.log(nameOf(b.see()), b.all()[0]!.name);
  console.log(
    rename((i: Mut<Alias>): void => {
      i.name = "new";
    }),
  );
  const list = [item("a"), item("b")];
  console.log(list.map((i) => i.name).join());
}
// expect: held
// expect: boxed boxed
// expect: new
// expect: a,b
// case: recursive_alias_chained_before
type Far = Near;
type Pair = [string, Far];
type Near = Item;
type Item = { name: string; next: Near | null; last: Far | null; pair?: Pair };

function item(name: string): Far {
  return { name, next: null, last: null };
}

function main() {
  const pairs: Pair[] = [
    ["x", item("a")],
    ["y", item("b")],
  ];
  const m: Map<string, Near> = new Map(pairs);
  for (const i of m.values()) console.log(i.name);
  const holder: Item = { name: "h", next: item("n"), last: item("l") };
  const all: Far[] = [holder, item("c")];
  console.log(all.map((i) => i.name + (i.last?.name ?? "-")).join());
}
// expect: a
// expect: b
// expect: hl,c-
// case: recursive_alias_function
type Item = { name: string; same: Same | null; size: i64 };
type Same = (item: Item) => Item;

function main() {
  const by: Map<string, Same> = new Map([["id", (item: Item): Item => item]]);
  const item = by.get("id")!({ name: "a", same: null, size: 3 });
  console.log(item.name, item.size);
}
// expect: a 3
// case: recursive_alias_local
function main() {
  type Item = { name: string; up: Alias | null; kids: Alias[] };
  type Alias = Item;
  let m: Map<string, Alias> = new Map();
  m.set("a", { name: "one", up: null, kids: [] });
  m.set("b", { name: "two", up: m.get("a")!.clone(), kids: [] });
  for (const i of m.values()) console.log(i.name, i.up?.name ?? "-");
}
// expect: one -
// expect: two one
// case: recursive_alias_before_implemented_interface
interface Maker<V> {
  make(name: string): V;
}
type Group = Item[];
type Item = {
  name: string;
  sort: ((g: Group) => Group) | null;
  parts: Map<string, Group>;
};

class Items implements Maker<Item> {
  make(name: string): Item {
    return { name, sort: null, parts: new Map() };
  }
}

function main() {
  const items = new Items();
  let top = items.make("top");
  top.parts.set("a", [items.make("a0"), items.make("a1")]);
  for (const g of top.parts.values()) console.log(top.name, g[1]!.name);
}
// expect: top a1
// case: recursive_map_of_array_alias
// expect: 0 1 1
type L = Map<string, L[]>;
type K = Map<string, K>[];
function main() {
  let m: L = new Map();
  const empty = m.size;
  let inner: L = new Map();
  m.set("a", [inner]);
  let k: K = [new Map()];
  console.log(empty, m.size, k.length);
}
// case: recursive_alias_nested_containers_outside
// expect: 2 1 1
type T = {
  name: string;
  opts: (X | null)[];
  pairs: [string, X][];
  byName: Map<string, X | null>;
};
type X = T;

function leaf(name: string): X {
  return { name, opts: [], pairs: [], byName: new Map() };
}

function main() {
  const opts: (X | null)[] = [leaf("a"), null];
  const pairs: [string, X][] = [["k", leaf("b")]];
  let byName = new Map<string, X | null>();
  byName.set("c", leaf("c"));
  const root: T = { name: "root", opts, pairs, byName };
  console.log(root.opts.length, root.pairs.length, root.byName.size);
}
// case: recursive_alias_box_container_diagnostic
// error: behind a recursive pointer
class Box<V> {
  v: V;
  constructor(v: V) {
    this.v = v;
  }
}
type T = { name: string; b: Box<X | null> | null };
type X = T;

function main() {
  const b: Box<X | null> = new Box<X | null>(null);
  const root: T = { name: "root", b };
  console.log(root.name);
}

// case: recursive_alias_from_closure_and_union_field_null_check
// expect: empty 7 42
type Link = { v: i64; next: Link } | null;
type Pair = { k: 1; next: Pair | null; v: i64 } | { k: 2; next: Pair | null; v: i64 };
function main(): void {
  const mk: (n: i64) => Link = (n) => (n === 0 ? null : { v: n, next: null });
  const a = mk(0);
  const b = mk(7);
  const s1 = a === null ? "empty" : "some";
  const s2 = match (b) {
    case null => 0,
    case { v } => v,
  };
  const p: Pair = { k: 1, next: null, v: 42 };
  const s3 = p.next === null ? p.v : 0;
  console.log(s1, s2, s3);
}
