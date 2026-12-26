// Operators on an accessor in comptime code, whose getter's prints count how often it is called.
import { join } from "std:path";
import { fishc, removed, same, scratch, write } from "./support.fsh";

test("an operator on an accessor calls its getter once in comptime code", () => {
  const dir = scratch("fish-accessors-");
  for (const op of ["c.x += 1", "c.x++", "--c.x"]) {
    write(
      join(dir, "main.fsh"),
      `class C {
  v: i64 = 10;
  get x(): i64 {
    console.log("got");
    return this.v;
  }
  set x(v: i64) {
    this.v = v;
  }
}
function f(): i64 {
  let c = new C();
  ${op};
  return c.v;
}
function main(): void {
  console.log(comptime f());
}
`,
    );
    const run = fishc(dir, ["run", "main.fsh"]);
    same(run.out, op === "--c.x" ? "9\n" : "11\n", op);
    same(`${run.err.split("note: got").length - 1}`, "1", `${op}: ${run.err}`);
  }
  removed(dir);
});
