// expect: 5 7 3 1 2 hi 8
// A namespace import reaches its module's functions, constants, classes, types, re-exports and
// default through its name, and a parameter of the same name shadows it.
import * as m from "./other";
import * as all from "./all";
function first(p: m.Point): i64 { return p.x; }
function shadowed(m: i64): i64 { return m + 1; }
function main() {
  const p = new m.Point(1, 2);
  const q: m.Pair = { left: 3, right: 4 };
  console.log(m.add(2, 3), q.left + q.right, m.LIMIT, first(p), p.y, all.greet(), m.default(shadowed(3)));
}
