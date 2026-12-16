// case: recursive_union_pop_asserted
// expect: id
// expect: array
// An element popped from an array of optional recursive unions and asserted is owned once.
type X =
  | { kind: "call"; callee: X; args: X[] }
  | { kind: "array"; elements: (X | undefined)[]; e: string }
  | { kind: "arrow"; body: X }
  | { kind: "id"; n: string };

function popAll(x: X) {
  if (x.kind !== "array") return;
  let rows = x.elements;
  while (rows.length > 0) {
    const r = rows.pop()!;
    console.log(r.kind);
  }
}

function main() {
  popAll({
    kind: "array",
    elements: [
      {
        kind: "array",
        elements: [],
        e: "a string long enough to own its block",
      },
      { kind: "id", n: "a name long enough to own its block" },
    ],
    e: "e",
  });
}
