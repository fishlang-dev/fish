// expect: 7
import type { A } from "./a.fsh";
import type { S } from "./s.fsh";
function main() {
  const a: A = { tag: "a", kids: [{ tag: "b", v: 7 }] };
  console.log(a.kids[0]!.v);
}
