// A `new Map()`, a `new Set()` or a generic enum's member inside an object literal passed as an
// argument takes its type arguments from the parameter's field.
// case: object_argument_collections
type Bag = {
  name: string;
  sizes: Map<string, u8>;
  tags: Set<string>;
  inner: { seen: Set<i64> | null; notes: Map<string, string | null> };
};

function show(b: Bag): string {
  return `${b.name} ${b.sizes.size} ${b.tags.size} ${b.inner.notes.size}`;
}

class Shop {
  sold: i64 = 0;
  first: string;
  constructor(b: Bag) {
    this.first = b.name;
  }
  sell(this: Mut<this>, b: Ref<Bag>): u8 {
    this.sold++;
    return b.sizes.get("s") ?? 0;
  }
}

function main() {
  const inner = { seen: null, notes: new Map<string, string | null>() };
  console.log(show({ name: "a", sizes: new Map(), tags: new Set(), inner }));
  console.log(
    show({
      name: "b",
      sizes: new Map([["s", 3]]),
      tags: new Set(["x", "y"]),
      inner: { seen: new Set<i64>([1]), notes: new Map([["n", null]]) },
    }),
  );
  let shop = new Shop({
    name: "c",
    sizes: new Map(),
    tags: new Set(),
    inner: { seen: null, notes: new Map() },
  });
  const paid = shop.sell({
    name: "d",
    sizes: new Map([["s", 7]]),
    tags: new Set(),
    inner: { seen: null, notes: new Map() },
  });
  console.log(shop.first, shop.sold, paid);
}
// expect: a 0 0 0
// expect: b 1 2 1
// expect: c 1 7
// case: object_argument_collections_recursive
type Node = { name: string; kids: Map<string, Node>; all: Node[] };

function count(n: Node): i64 {
  let total: i64 = 1;
  for (const k of n.kids.values()) total += count(k.clone());
  return total + (n.all.length as i64);
}

function main() {
  console.log(count({ name: "a", kids: new Map(), all: [] }));
  const leaf: Node = { name: "b", kids: new Map(), all: [] };
  console.log(
    count({
      name: "c",
      kids: new Map([["b", leaf]]),
      all: [{ name: "d", kids: new Map(), all: [] }],
    }),
  );
}
// expect: 1
// expect: 3
// case: object_argument_enum_members
enum Opt<V> {
  Some(V),
  None,
}
type Row = { name: string; age: Opt<u8>; next: Opt<Row> };

function show(r: Row): string {
  const age = match (r.age) {
    case Some(n) => `${n}`,
    case None => "?",
  };
  const next = match (r.next) {
    case Some(n) => n.name,
    case None => "-",
  };
  return `${r.name} ${age} ${next}`;
}

function main() {
  console.log(show({ name: "a", age: Opt.None, next: Opt.None }));
  const last: Row = { name: "z", age: Opt.None, next: Opt.None };
  const known = last.name === "z";
  console.log(
    show({
      name: "b",
      age: known ? Opt.Some(4) : Opt.None,
      next: Opt.Some(last),
    }),
  );
}
// expect: a ? -
// expect: b 4 z
// case: object_argument_wrong_collection
// error: 'new Set()' needs the type of its members, as in 'new Set<string>()'
type Bag = { sizes: Map<string, u8> };

function show(b: Bag): usize {
  return b.sizes.size;
}

function main() {
  console.log(show({ sizes: new Set() }));
}
