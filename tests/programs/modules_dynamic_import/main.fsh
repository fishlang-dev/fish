// expect: 5 3 7 4 2 6 2
// expect: 3 hi a/b
// A dynamic import with a literal path is resolved while compiling. Bound whole, its name reaches
// the module's functions, constants, classes and types; destructured, each name is an export, the
// default included. A parameter of the same name shadows it, and two functions may bind one name
// to different modules.
async function first(): Promise<i64> {
  const m = await import("./other");
  return m.LIMIT;
}
async function second(): Promise<string> {
  const m = await import("./greeting");
  return m.greet();
}
async function main() {
  const m = await import("./other");
  const { add, LIMIT: limit, default: twice } = await import("./other");
  const path = await import("node:path");
  const p: m.Pair = { left: 3, right: 4 };
  const pt = new m.Point(1, 2);
  const bump = (m: i64): i64 => m + 1;
  console.log(m.add(2, 3), limit, p.left + p.right, twice(2), pt.y, bump(5), add(1, 1));
  const a = await first();
  const b = await second();
  console.log(a, b, path.join("a", "b"));
}
