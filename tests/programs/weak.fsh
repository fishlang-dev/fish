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
// expect: swept next
// expect: dropped t7
// expect: dropped t6
// expect: dropped t5
// expect: dropped t4
// expect: dropped t3
// expect: dropped t2
// expect: dropped t1
// expect: dropped t0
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
  for (let i = 0; i < 8; i++) {
    const t = new Rc(new Node(`t${i}`));
    notes.set(t, new Note(`t${i}`));
  }
  const kept = new Rc(new Node("kept"));
  console.log("swept next");
  notes.set(kept, new Note("kept"));
  const note = notes.get(kept);
  if (note !== undefined) console.log(note.text, notes.has(kept));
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
