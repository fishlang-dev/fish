// case: kept_reference_to_a_recursive_option_element
// expect: 6 7
// A loop's narrowed element, held in an object, refers to the element and not to a copy of it.
type E =
  | { kind: "num"; id: i64 }
  | { kind: "list"; id: i64; items: (E | undefined)[] }
  | { kind: "opt"; id: i64; left?: E }
  | { kind: "pair"; id: i64; a: E; b: E };
type Held<A extends Lifetime> = { of: "expr"; node: Ref<E, A> };
function kids<A extends Lifetime>(node: Ref<E, A>): Held<A>[] {
  let out: Held<A>[] = [];
  if (node.kind === "list")
    for (const x of node.items)
      if (x !== undefined) out.push({ of: "expr", node: x });
  return out;
}
function main() {
  const l: E = {
    kind: "list",
    id: 5,
    items: [undefined, { kind: "num", id: 6 }, { kind: "num", id: 7 }],
  };
  console.log(kids(l).map((k) => `${k.node.id}`).join(" "));
}
// case: kept_reference_to_a_recursive_option_element_release
// mode: release
// expect: 6 7
type E =
  | { kind: "num"; id: i64 }
  | { kind: "list"; id: i64; items: (E | undefined)[] }
  | { kind: "opt"; id: i64; left?: E }
  | { kind: "pair"; id: i64; a: E; b: E };
type Held<A extends Lifetime> = { of: "expr"; node: Ref<E, A> };
function kids<A extends Lifetime>(node: Ref<E, A>): Held<A>[] {
  let out: Held<A>[] = [];
  if (node.kind === "list")
    for (const x of node.items)
      if (x !== undefined) out.push({ of: "expr", node: x });
  return out;
}
function main() {
  const l: E = {
    kind: "list",
    id: 5,
    items: [undefined, { kind: "num", id: 6 }, { kind: "num", id: 7 }],
  };
  console.log(kids(l).map((k) => `${k.node.id}`).join(" "));
}
