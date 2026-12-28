// A generic enum of a type that holds itself is one type inside that type and outside it.
// case: recursive_enum_argument_moves
enum Opt<V> {
  Some(V),
  None,
}
enum Res<V, E> {
  Ok(V),
  Err(E),
}
type Item = {
  name: string;
  next: Opt<Item>;
  last: Opt<Item> | null;
  got: Res<Item, string>;
  a: i64;
  b: i64;
};
type Alias = Item;

function item(name: string): Item {
  return { name, next: Opt.None, last: null, got: Res.Err("no"), a: 1, b: 2 };
}

function show(o: Ref<Opt<Item>>): string {
  return match (o) {
    case Some(i) => `${i.name}${i.a}${i.b}`,
    case None => "-",
  };
}

function next(i: Item): Opt<Item> {
  return i.next;
}

function main() {
  const o: Opt<Alias> = Opt.Some(item("in"));
  const t: Item = { ...item("t"), next: o.clone(), last: o };
  console.log(show(t.next), show(t.last!));
  const copy: Opt<Item> = t.next.clone();
  console.log(show(copy), show(next(t)));

  const r: Res<Item, string> = Res.Ok(item("ok"));
  let u: Item = { ...item("u"), got: r };
  console.log(
    match (u.got) {
      case Ok(i) => i.name,
      case Err(e) => e,
    },
  );
  u.next = copy;
  const made: Opt<Item> = Opt.Some(item("new"));
  u.next = made;
  const list: Opt<Item>[] = [u.next.clone(), Opt.None, u.next];
  for (const i of list) console.log(show(i));
}
// expect: in12 in12
// expect: in12 in12
// expect: ok
// expect: new12
// expect: -
// expect: new12
// case: recursive_enum_argument_chain
enum Opt<V> {
  Some(V),
  None,
}
type Link = { name: string; next: Opt<Link> };

function main() {
  let head: Opt<Link> = Opt.None;
  for (let i: i64 = 0; i < 4; i++) {
    const next = head;
    head = Opt.Some({ name: `n${i}`, next });
  }
  let names: string[] = [];
  for (;;) {
    const link = match (head) {
      case Some(l) => l.clone(),
      case None => null,
    };
    if (link === null) break;
    names.push(link.name);
    head = link.next;
  }
  console.log(names.join(" "));
}
// expect: n3 n2 n1 n0
// case: recursive_enum_argument_lent_mutably
// error: is not assignable to parameter of type 'Mut<
enum Opt<V> {
  Some(V),
  None,
}
type Link = { name: string; next: Opt<Link> };

function clear(o: Mut<Opt<Link>>) {
  o = Opt.None;
}

function main() {
  let link: Link = { name: "a", next: Opt.None };
  clear(link.next);
  console.log(link.name);
}

// case: an_enum_holding_a_cell_is_not_lent_as_a_copy
// error: is not assignable to parameter of type 'Ref<
enum Opt<V> {
  Some(V, Cell<i64>),
  None,
}
type T = { o: Opt<T> };
function bump(o: Ref<Opt<T>>): void {
  match (o) {
    case Some(x, c) => c.set(c.get() + 1),
    case None => {}
  }
}
function main() {
  const t: T = { o: Opt.Some({ o: Opt.None }, new Cell<i64>(0)) };
  bump(t.o);
}
