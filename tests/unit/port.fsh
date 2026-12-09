// `fishc port --skeleton` over a small project in a fresh directory, removed at the test's end.
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { formatPort, skeleton } from "../../src/port.fsh";
import { fishc, root } from "./support.fsh";

const A = `export type User = { name: string; nick?: string };

export function rename(user: User, name: string): void {
  user.name = name;
}

export function count(xs: number[]): number {
  var n = 0;
  for (const x of xs) n += x;
  return n;
}

export function names(users: User[]): string[] {
  const out = [];
  for (const u of users) out.push(u.name);
  return out;
}

export function later(): string {
  return eval("'x'");
}
`;

const B = `import { rename, type User } from "./a.ts";

export function renamed(user: User): void {
  rename(user, "b");
}
`;

test("fishc port --skeleton writes .fsh files that check, with the fixes, borrows and todo()", () => {
  const dir = mkdtempSync(join(tmpdir(), "port-"));
  writeFileSync(join(dir, "a.ts"), A);
  writeFileSync(join(dir, "b.ts"), B);
  try {
    const p = skeleton(dir, undefined);
    const report = formatPort(p);
    assert(p.unparsed.length === 0 && p.skeletons.length === 2, report);
    const a = readFileSync(join(dir, "a.fsh"), "utf8");
    assert(a.includes("nick: Option<string>"), a);
    assert(a.includes("user: Mut<User> /* fish: review */"), a);
    assert(a.includes("let n"), a);
    assert(a.includes("todo("), a);
    assert(!a.includes("eval("), a);
    const b = readFileSync(join(dir, "b.fsh"), "utf8");
    assert(b.includes(`from "./a.fsh"`), b);
    assert(report.includes("a.fsh") && report.includes("todo() later"), report);
    for (const s of p.skeletons) assert(s.unchecked === undefined, `${s.file}: ${s.unchecked ?? ""}`);
    const checked = fishc(root(), ["check", join(dir, "b.fsh")]);
    assert(checked.code === 0, checked.err);
    // A second run would overwrite the skeleton, so it writes nothing.
    const again = fishc(root(), ["port", "--skeleton", dir]);
    assert(again.code !== 0 && again.err.includes("is already there"), again.err);
    const elsewhere = join(dir, "out");
    const moved = fishc(root(), ["port", "--skeleton", dir, "-o", elsewhere]);
    assert(moved.code === 0 && existsSync(join(elsewhere, "a.fsh")), moved.err);
  } catch (e) {
    assert(false, `port throws ${e.message}`);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
