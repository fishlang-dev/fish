// `fishc ownership-diff`: which changes between two revisions' ownership are reported, how they
// read, and the command run on a scratch git repository as the native fishc.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import {
  changesJson,
  changesText,
  ownershipChanges,
  type Owned,
} from "../../src/ownerdiff.fsh";
import { fishc, ranFor, removed, same, scratch } from "./support.fsh";

function owned(
  name: string,
  modes: [string, string][],
  clones: usize,
  moved: string[],
  lent: string[],
): Owned {
  return {
    file: "main.fsh",
    name,
    start: 0,
    end: 0,
    modes: new Map<string, string>(modes),
    clones,
    moved: new Set<string>(moved),
    lent: new Set<string>(lent),
  };
}

function keyed(fns: Owned[]): Map<string, Owned> {
  let out = new Map<string, Owned>();
  for (const f of fns) out.set(`${f.file}:${f.name}`, f);
  return out;
}

test("ownership-diff reports changed modes, added clones and places now moved where they were lent", () => {
  const base = keyed([
    owned("show", [["p", "Ref"]], 0, [], []),
    owned("main", [], 1, [], ["a"]),
    owned("C.m", [["this", "Ref"]], 0, ["b"], []),
  ]);
  const head = keyed([
    owned("show", [["p", "owned"]], 0, [], []),
    owned("main", [], 3, ["a"], []),
    owned("C.m", [["this", "Mut"]], 0, ["b"], []),
  ]);
  const changes = ownershipChanges(base, head);
  same(
    changesText(changes, "v1", "v2"),
    "ownership changes from v1 to v2:\nmain.fsh: C.m\n  'this' is now a Mut, was a Ref\nmain.fsh: main\n  2 clones added, 3 now\n  'a' is now moved where it was lent\nmain.fsh: show\n  parameter 'p' is now owned, was a Ref",
    "the changes",
  );
  same(
    changesJson(changes, "v1", "v2"),
    `{"version":1,"base":"v1","head":"v2","changes":[{"file":"main.fsh","function":"C.m","modes":[{"name":"this","was":"Ref","now":"Mut"}],"moved":[]},{"file":"main.fsh","function":"main","modes":[],"clones":{"was":1,"now":3},"moved":["a"]},{"file":"main.fsh","function":"show","modes":[{"name":"p","was":"Ref","now":"owned"}],"moved":[]}]}`,
    "the changes as JSON",
  );
});

test("ownership-diff stays quiet on functions added or removed, clones taken out, new parameters and new moves of what wasn't lent", () => {
  const base = keyed([
    owned("gone", [["p", "Ref"]], 0, [], []),
    owned("f", [["p", "Ref"]], 4, [], []),
  ]);
  const head = keyed([
    owned("added", [["p", "owned"]], 2, ["x"], []),
    owned(
      "f",
      [
        ["p", "Ref"],
        ["q", "owned"],
      ],
      1,
      ["fresh"],
      [],
    ),
  ]);
  same(
    changesText(ownershipChanges(base, head), "a", "b"),
    "no ownership changes from a to b",
    "the changes",
  );
});

function committed(dir: string, src: string, message: string): void {
  writeFileSync(join(dir, "main.fsh"), src);
  ranFor("git", ["add", "main.fsh"], dir);
  const made = ranFor(
    "git",
    [
      "-c",
      "user.name=fish",
      "-c",
      "user.email=fish@example.com",
      "-c",
      "commit.gpgsign=false",
      "commit",
      "--quiet",
      "-m",
      message,
    ],
    dir,
  );
  assert(made.status === 0, `git commit failed: ${made.stderr}`);
}

const V1 = `class P { n: i64; constructor(n: i64) { this.n = n; } }
export function show(p: Ref<P>): void { console.log(p.n); }
function main() {
  const a = new P(1);
  show(a);
  const xs = [1, 2];
  console.log(xs.length);
}
`;

const V2 = `class P { n: i64; constructor(n: i64) { this.n = n; } }
export function show(p: P): void { console.log(p.n); }
function main() {
  const xs = [1, 2];
  const ys = xs.clone();
  console.log(xs.length + ys.length);
  const a = new P(1);
  show(a);
}
`;

test("fishc ownership-diff compares two commits of a repository and says nothing of a commit that only moves code", () => {
  const dir = scratch("fish-ownership-diff-");
  ranFor("git", ["init", "--quiet"], dir);
  committed(dir, V1, "one");
  committed(dir, V2, "two");
  committed(dir, `// shown\n\n${V2}`, "three");
  const changed = fishc(dir, [
    "ownership-diff",
    "HEAD~2",
    "HEAD~1",
    "main.fsh",
  ]);
  const kept = fishc(dir, ["ownership-diff", "HEAD~1", "HEAD", "main.fsh"]);
  const listed = ranFor("git", ["worktree", "list"], dir);
  removed(dir);
  assert(changed.code === 0, `the diff failed: ${changed.err}`);
  for (const line of [
    "ownership changes from HEAD~2 to HEAD~1:",
    "  parameter 'p' is now owned, was a Ref",
    "  1 clone added, 1 now",
    "  'a' is now moved where it was lent",
  ]) {
    assert(
      changed.out.split("\n").includes(line),
      `no '${line}' in:\n${changed.out}`,
    );
  }
  same(
    kept.out,
    "no ownership changes from HEAD~1 to HEAD\n",
    "a commit adding only a comment",
  );
  assert(
    listed.stdout.trim().split("\n").length === 1,
    `a revision's worktree was left behind:\n${listed.stdout}`,
  );
});
