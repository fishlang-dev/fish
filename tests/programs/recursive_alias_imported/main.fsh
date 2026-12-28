import { item, type Alias, type Item } from "./tree.fsh";

type Mine = Alias;

function main() {
  const m: Map<string, Mine> = new Map([
    ["a", item("a")],
    ["b", item("b")],
  ]);
  for (const i of m.values()) console.log(i.name, i.a);
  const all: Item[] = [...m.values()];
  console.log(all.length);
}
// expect: a 1
// expect: b 1
// expect: 2
