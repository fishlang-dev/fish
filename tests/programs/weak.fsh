// case: weak_map_by_identity
// expect: again true second
// expect: false 2
// expect: true false false
class Node {
  name: string;
  constructor(name: string) { this.name = name; }
}

function main() {
  let m = new WeakMap<Rc<Node>, string>();
  const a = new Rc(new Node("a"));
  const b = new Rc(new Node("b"));
  m.set(a, "first");
  m.set(b.clone(), "second");
  m.set(a, "again");
  console.log(m.get(a) ?? "none", m.has(b), m.get(b) ?? "none");
  const twin = new Rc(new Node("a"));
  let counts = new WeakMap<Rc<Node>, i64>();
  counts.set(a, 1);
  counts.set(a.clone(), 2);
  console.log(counts.has(twin), counts.get(a) ?? 0);
  console.log(m.delete(b), m.has(b), m.delete(b));
}
// case: weak_set_by_identity
// expect: true true false
// expect: true false
class Node {
  name: string;
  constructor(name: string) { this.name = name; }
}

function main() {
  let seen = new WeakSet<Rc<Node>>();
  const a = new Rc(new Node("a"));
  const b = new Rc(new Node("b"));
  seen.add(a);
  seen.add(a.clone());
  console.log(seen.has(a), seen.has(a.clone()), seen.has(b));
  console.log(seen.delete(a), seen.has(a));
}
// case: weak_map_drops_entries_with_their_key
// expect: made t0
// expect: dropped t0
// expect: made t1
// expect: dropped t1
// expect: made t2
// expect: dropped t2
// expect: kept true
// expect: dropped kept
class Node {
  name: string;
  constructor(name: string) { this.name = name; }
}

class Note {
  text: string;
  constructor(text: string) { this.text = text; }
  [Symbol.dispose]() { console.log("dropped", this.text); }
}

function main() {
  let notes = new WeakMap<Rc<Node>, Note>();
  for (let i = 0; i < 3; i++) {
    const t = new Rc(new Node(`t${i}`));
    notes.set(t, new Note(`t${i}`));
    console.log("made", t.name);
  }
  const kept = new Rc(new Node("kept"));
  notes.set(kept, new Note("kept"));
  console.log("kept", notes.has(kept));
}
// case: weak_map_value_lets_another_key_go
// expect: a goes
// expect: tag of a
// expect: tag of b
// expect: item b
// expect: item a
// expect: done
// A value whose drop lets another key of the same map go drops that key's entry too.
class Item {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose]() { console.log("item", this.name); }
}

class Tag {
  label: string;
  keep: Rc<Item>[];
  constructor(label: string, keep: Rc<Item>[]) {
    this.label = label;
    this.keep = keep;
  }
  [Symbol.dispose]() { console.log("tag", this.label); }
}

function main() {
  let m = new WeakMap<Rc<Item>, Tag>();
  {
    const a = new Rc(new Item("a"));
    {
      const b = new Rc(new Item("b"));
      m.set(b, new Tag("of b", []));
      m.set(a, new Tag("of a", [b.clone()]));
    }
    console.log("a goes");
  }
  console.log("done");
}
// case: weak_map_dropped_before_its_key
// expect: true true
// expect: tag brief
// expect: brief gone
// expect: tag kept
// expect: item k
// A map dropped while its key lives stops watching it; one still there drops its entry with it.
class Item {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose]() { console.log("item", this.name); }
}

class Tag {
  label: string;
  constructor(label: string) { this.label = label; }
  [Symbol.dispose]() { console.log("tag", this.label); }
}

function main() {
  let kept = new WeakMap<Rc<Item>, Tag>();
  const k = new Rc(new Item("k"));
  kept.set(k, new Tag("kept"));
  {
    let brief = new WeakMap<Rc<Item>, Tag>();
    brief.set(k, new Tag("brief"));
    console.log(brief.has(k), kept.has(k));
  }
  console.log("brief gone");
}
// case: weak_map_delete_then_key_goes
// expect: tag one
// expect: true false
// expect: tag two
// expect: item k
// expect: done
class Item {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose]() { console.log("item", this.name); }
}

class Tag {
  label: string;
  constructor(label: string) { this.label = label; }
  [Symbol.dispose]() { console.log("tag", this.label); }
}

function main() {
  let m = new WeakMap<Rc<Item>, Tag>();
  {
    const k = new Rc(new Item("k"));
    m.set(k, new Tag("one"));
    console.log(m.delete(k), m.has(k));
    m.set(k, new Tag("two"));
  }
  console.log("done");
}
// case: weak_entries_leave_before_identity_reuse
// expect: false false
// expect: false false
// expect: false false
// A key gone takes its entries with it, so a new Rc at the same address isn't found.
class Node {
  name: string;
  constructor(name: string) { this.name = name; }
}

function main() {
  let s = new WeakSet<Rc<Node>>();
  let m = new WeakMap<Rc<Node>, string>();
  for (let i = 0; i < 3; i++) {
    const k = new Rc(new Node(`k${i}`));
    console.log(s.has(k), m.has(k));
    s.add(k);
    m.set(k, "v");
  }
}
// case: weak_map_get_copies
// expect: 1 2
function main() {
  let m = new WeakMap<Rc<string>, i64[]>();
  const k = new Rc("k" + "");
  m.set(k, [1]);
  let got = m.get(k) ?? [];
  got.push(2);
  console.log((m.get(k) ?? []).length, got.length);
}
// case: weak_map_typed_parameters
// expect: 3 a
class Node {
  name: string;
  constructor(name: string) { this.name = name; }
}

function visits<T>(seen: Ref<WeakSet<Rc<T>>>, all: Ref<Rc<T>[]>): i64 {
  let n = 0;
  for (const r of all) if (seen.has(r)) n++;
  return n;
}

function label(names: Ref<WeakMap<Rc<Node>, string>>, r: Ref<Rc<Node>>): string {
  return names.get(r) ?? "?";
}

function main() {
  const all = [new Rc(new Node("a")), new Rc(new Node("b")), new Rc(new Node("c"))];
  let seen = new WeakSet<Rc<Node>>();
  let names = new WeakMap<Rc<Node>, string>();
  for (const r of all) {
    seen.add(r);
    names.set(r, r.name);
  }
  console.log(visits(seen, all), label(names, all[0]!));
}
// case: weak_map_key_not_rc
// error: 'WeakMap' finds its entries by their key's identity and lets each go with its key, so its key is an Rc: write 'Rc<string>' in place of 'string'
function main() {
  let m = new WeakMap<string, i64>();
}
// case: weak_set_key_not_rc
// error: write 'Rc<{ n: i64 }>' in place of '{ n: i64 }'
function count(s: Ref<WeakSet<{ n: i64 }>>): i64 {
  return 0;
}

function main() {}
// case: weak_map_get_not_clone
// error: weak_map_get_not_clone.fsh:11:15: error[E0213]: can't clone a 'Note'
class Note {
  text: string;
  constructor(text: string) { this.text = text; }
  [Symbol.dispose]() { console.log("dropped", this.text); }
}

function main() {
  let notes = new WeakMap<Rc<string>, Note>();
  const k = new Rc("k" + "");
  console.log(notes.get(k) !== undefined);
}
