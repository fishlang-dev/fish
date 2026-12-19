// Values printed by a Fish program and by the same program in
// JavaScript under node, which must print the same text. A data enum has no JavaScript form, so its
// line is written out.
import { spawnSync } from "std:child_process";
import {
  built,
  ranFor,
  reference,
  removed,
  same,
  scratch,
  text,
} from "./support.fsh";

function fish(): string {
  return `type P = { name: string; tags: string[]; n?: i64; v: i64 | null };
class Point { constructor(public x: i64, public y: i64) {} }
@allow("dead-code") class Named extends Point { #hidden: i64 = 1; constructor(public label: string) { super(1, 2); } }
enum Color { Red = "red", Green = "green" }
enum Num { One = 1, Two = 2 }
enum Shape { Circle(f64), Rect(i64, i64), Dot }
type Tree = { v: i64; kids: Tree[] };
function main() {
  const p: P = { name: "ann", tags: ["a", "b"], v: null };
  console.log(p);
  console.log(new Point(1, 2), new Named("n"));
  console.log([1, 2, 3], ["x", "y"], [[1, [2, [3, [4]]]]]);
  let m = new Map<string, Point>();
  m.set("a", new Point(3, 4));
  let s = new Set<string>();
  s.add("q");
  console.log(m, s);
  console.log(Color.Red, Num.Two, { c: Color.Green, n: Num.One });
  console.log(Shape.Circle(2.5), Shape.Rect(1, 2), Shape.Dot, [Shape.Dot, Shape.Circle(1)]);
  const t: Tree = { v: 1, kids: [{ v: 2, kids: [] }] };
  console.log(t);
  const u: i64 | string | Point = new Point(5, 6);
  const w: i64 | string | Point = "raw";
  console.log(u, w, "top", 1.5, true);
  const tup: [i64, string] = [1, "s"];
  console.log(tup, { tup });
  let big: i64[] = [];
  for (let i = 0; i < 130; i++) big.push(i);
  console.log(big);
}
`;
}

function node(): string {
  return `class Point { constructor(x, y) { this.x = x; this.y = y; } }
class Named extends Point { #hidden = 1; constructor(label) { super(1, 2); this.label = label; } }
const p = { name: "ann", tags: ["a", "b"], v: null };
console.log(p);
console.log(new Point(1, 2), new Named("n"));
console.log([1, 2, 3], ["x", "y"], [[1, [2, [3, [4]]]]]);
const m = new Map([["a", new Point(3, 4)]]); const s = new Set(["q"]);
console.log(m, s);
console.log("red", 2, { c: "green", n: 1 });
console.log("Circle(2.5) Rect(1, 2) Dot [ Dot, Circle(1) ]");
console.log({ kids: [{ kids: [], v: 2 }], v: 1 });
console.log(new Point(5, 6), "raw", "top", 1.5, true);
console.log([1, "s"], { tup: [1, "s"] });
console.log(Array.from({ length: 130 }, (_, i) => i));
`;
}

test(
  "console.log prints values as node prints them",
  () => {
    const dir = scratch("fish-print-");
    const out = built(dir, "main", fish());
    const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
    const want = reference("print-values", node(), () =>
      ranFor("node", ["-e", node()]),
    );
    same(text(ran.stdout), want.stdout, "the output");
    same(text(ran.stderr), "", "the program's stderr");
    removed(dir);
  },
  { timeout: 30_000 },
);
