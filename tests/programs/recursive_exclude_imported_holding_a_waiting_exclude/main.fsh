// expect: 0
import type { T } from "./t.fsh";
import type { A } from "./a.fsh";
function main() {
  const a: A = { tag: "a", kids: [{ tag: "a", kids: [] }] };
  console.log(a.kids[0]!.kids.length);
}
