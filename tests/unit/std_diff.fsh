// Line-based diffing in std:diff, plus its use in fmt and codemod, and a compiled program
// importing "std:diff" run under FISH_LEAKS=1.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { unifiedDiff as codemodUnifiedDiff } from "../../src/codemod.fsh";
import { CompileError, formatError } from "../../src/diag.fsh";
import { unifiedDiff as fmtUnifiedDiff } from "../../src/fmt.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import {
  diffHunks,
  diffLines,
  unifiedDiff,
  type DiffHunk,
  type DiffLine,
  type DiffOp,
} from "../../src/std/modules/diff.fsh";
import { same } from "./support.fsh";

function decode(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

function numbered(from: i64, to: i64, changed: i64 = 0): string {
  let parts: string[] = [];
  for (let i = from; i <= to; i++)
    parts.push(i === changed ? `new ${i}\n` : `line ${i}\n`);
  return parts.join("");
}

function reconstruct(lines: Ref<DiffLine[]>, side: "old" | "new"): string {
  let parts: string[] = [];
  for (const l of lines) {
    if (side === "old" && l.kind === "add") continue;
    if (side === "new" && l.kind === "remove") continue;
    parts.push(l.line);
    if (l.noNewline !== true) parts.push("\n");
  }
  return parts.join("");
}

test("identical and empty texts produce no hunks and empty unified diff", () => {
  assert(diffLines("", "").length === 0, "empty diffLines");
  assert(diffHunks("", "").length === 0, "empty diffHunks");
  same(unifiedDiff("", ""), "", "empty unifiedDiff");

  const eq = diffLines("alpha\nbeta\n", "alpha\nbeta\n");
  assert(eq.length === 2, "identical count");
  assert(
    eq[0]!.kind === "equal" &&
      eq[0]!.line === "alpha" &&
      eq[0]!.oldLine === 1 &&
      eq[0]!.newLine === 1,
    "first equal line",
  );
  assert(
    eq[1]!.kind === "equal" &&
      eq[1]!.line === "beta" &&
      eq[1]!.oldLine === 2 &&
      eq[1]!.newLine === 2,
    "second equal line",
  );
  assert(diffHunks("alpha\nbeta\n", "alpha\nbeta\n").length === 0, "no hunks");
  same(unifiedDiff("alpha\nbeta\n", "alpha\nbeta\n"), "", "empty diff");
});

test("pure additions and pure deletions set line numbers and hunk ranges", () => {
  const added: DiffOp[] = diffLines("", "x\ny\n");
  assert(added.length === 2, "added length");
  assert(
    added[0]!.kind === "add" &&
      added[0]!.line === "x" &&
      added[0]!.oldLine === undefined &&
      added[0]!.newLine === 1,
    "added 0",
  );
  assert(
    added[1]!.kind === "add" &&
      added[1]!.line === "y" &&
      added[1]!.oldLine === undefined &&
      added[1]!.newLine === 2,
    "added 1",
  );
  const addHunks: DiffHunk[] = diffHunks("", "x\ny\n");
  assert(addHunks.length === 1, "one add hunk");
  assert(
    addHunks[0]!.oldStart === 0 &&
      addHunks[0]!.oldCount === 0 &&
      addHunks[0]!.newStart === 1 &&
      addHunks[0]!.newCount === 2,
    "add hunk header",
  );
  same(
    unifiedDiff("", "x\n"),
    "--- a\n+++ b\n@@ -0,0 +1 @@\n+x\n",
    "unified pure add",
  );

  const removed = diffLines("x\n", "");
  assert(
    removed.length === 1 &&
      removed[0]!.kind === "remove" &&
      removed[0]!.line === "x" &&
      removed[0]!.oldLine === 1 &&
      removed[0]!.newLine === undefined,
    "removed 0",
  );
  same(
    unifiedDiff("x\n", ""),
    "--- a\n+++ b\n@@ -1 +0,0 @@\n-x\n",
    "unified pure delete",
  );
});

test("mixed edits preserve exact line numbers and reconstruct both sides", () => {
  const before = "a\nb\nc\nd\ne\n";
  const after = "a\nB\nc\nc2\ne\n";
  const ops = diffLines(before, after);
  same(reconstruct(ops, "old"), before, "reconstruct old");
  same(reconstruct(ops, "new"), after, "reconstruct new");
  let oldNum: i64 = 1;
  let newNum: i64 = 1;
  for (const op of ops) {
    if (op.kind === "equal") {
      assert(op.oldLine === oldNum && op.newLine === newNum, "equal numbering");
      oldNum++;
      newNum++;
    } else if (op.kind === "remove") {
      assert(op.oldLine === oldNum && op.newLine === undefined, "remove numbering");
      oldNum++;
    } else {
      assert(op.oldLine === undefined && op.newLine === newNum, "add numbering");
      newNum++;
    }
  }
});

test("trailing newline differences are preserved and marked in unified diffs", () => {
  const diff1 = unifiedDiff("let x=[1,2]", "let x = [1, 2];\n", {
    fromLabel: "a/c.fsh",
    toLabel: "b/c.fsh",
  });
  same(
    diff1,
    "--- a/c.fsh\n+++ b/c.fsh\n@@ -1 +1 @@\n-let x=[1,2]\n\\ No newline at end of file\n+let x = [1, 2];\n",
    "missing newline on old",
  );

  const diff2 = unifiedDiff("a\nb\n", "a\nb", {
    fromLabel: "a/f.txt",
    toLabel: "b/f.txt",
  });
  same(
    diff2,
    "--- a/f.txt\n+++ b/f.txt\n@@ -1,2 +1,2 @@\n a\n-b\n+b\n\\ No newline at end of file\n",
    "missing newline on new",
  );

  same(unifiedDiff("a\nb", "a\nb"), "", "both missing newline identical");
});

test("multi-hunk context folding respects default and custom context sizes", () => {
  const farBefore = numbered(1, 20);
  const farAfter = numbered(1, 20, 2).replace("line 18\n", "new 18\n");
  const farHunks = diffHunks(farBefore, farAfter);
  assert(farHunks.length === 2, "two far hunks");
  assert(
    farHunks[0]!.oldStart === 1 &&
      farHunks[0]!.oldCount === 5 &&
      farHunks[1]!.oldStart === 15 &&
      farHunks[1]!.oldCount === 6,
    "far hunk bounds",
  );

  const nearAfter = numbered(1, 20, 5).replace("line 9\n", "new 9\n");
  const nearDefault = diffHunks(farBefore, nearAfter, 3);
  assert(nearDefault.length === 1, "near changes fold at context 3");
  const nearZero = diffHunks(farBefore, nearAfter, 0);
  assert(nearZero.length === 2, "near changes split at context 0");
  assert(
    nearZero[0]!.oldStart === 5 &&
      nearZero[0]!.oldCount === 1 &&
      nearZero[1]!.oldStart === 9 &&
      nearZero[1]!.oldCount === 1,
    "zero-context hunk bounds",
  );
});

test("fmt and codemod unifiedDiff wrappers keep their exact output formats", () => {
  same(
    fmtUnifiedDiff("const   a=1\n", "const a = 1;\n", "a.fsh"),
    "--- a/a.fsh\n+++ b/a.fsh\n@@ -1 +1 @@\n-const   a=1\n+const a = 1;\n",
    "fmt single-line hunk omits ,1",
  );
  same(
    fmtUnifiedDiff("var n = 1;\n", "const n = 1;\n", "util.ts", "util.fsh"),
    "--- a/util.ts\n+++ b/util.fsh\n@@ -1 +1 @@\n-var n = 1;\n+const n = 1;\n",
    "fmt rename labels",
  );
  same(
    codemodUnifiedDiff("f.fsh", "a\n", "a\nb\n"),
    "--- a/f.fsh\n+++ b/f.fsh\n@@ -1,1 +1,2 @@\n a\n+b\n",
    "codemod keeps explicit ,1",
  );
  same(
    codemodUnifiedDiff("f.fsh", "", "x\n"),
    "--- a/f.fsh\n+++ b/f.fsh\n@@ -0,0 +1,1 @@\n+x\n",
    "codemod empty file add",
  );
});

test("large inputs stay bounded in time and memory and stay lossless", () => {
  let bigA: string[] = [];
  let bigB: string[] = [];
  for (let i: i64 = 0; i < 5500; i++) {
    bigA.push(`old-${i}\n`);
    bigB.push(`new-${i}\n`);
  }
  const before = bigA.join("");
  const after = bigB.join("");
  const ops = diffLines(before, after);
  assert(ops.length === 11000, "bounded fallback emits linear remove+add");
  same(reconstruct(ops, "old"), before, "bounded old round-trip");
  same(reconstruct(ops, "new"), after, "bounded new round-trip");
  const patch = unifiedDiff(before, after, {
    fromLabel: "a/big.txt",
    toLabel: "b/big.txt",
  });
  assert(
    patch.startsWith("--- a/big.txt\n+++ b/big.txt\n@@ -1,5500 +1,5500 @@\n"),
    "bounded unifiedDiff header",
  );

  // Large input with a small edit in the middle is handled by prefix/suffix trimming.
  let sharedA: string[] = [];
  let sharedB: string[] = [];
  for (let i: i64 = 0; i < 5000; i++) {
    sharedA.push(`same-${i}\n`);
    sharedB.push(i === 2500 ? "changed-2500\n" : `same-${i}\n`);
  }
  const hunks = diffHunks(sharedA.join(""), sharedB.join(""));
  assert(
    hunks.length === 1 &&
      hunks[0]!.oldStart === 2498 &&
      hunks[0]!.oldCount === 7 &&
      hunks[0]!.newCount === 7,
    "large shared file yields minimal single hunk",
  );
});

test(
  "a user program importing std:diff compiles and runs cleanly under FISH_LEAKS=1",
  () => {
    const src = `import { diffLines, diffHunks, unifiedDiff } from "std:diff";

function main(): void {
  const before = "one\\ntwo\\nthree\\n";
  const after = "one\\nTWO\\nthree\\nfour\\n";
  const lines = diffLines(before, after);
  const hunks = diffHunks(before, after, 1);
  const patch = unifiedDiff(before, after, {
    fromLabel: "a/demo.txt",
    toLabel: "b/demo.txt",
    context: 1,
  });
  console.log(lines.length, hunks.length, patch.includes("@@ -1,3 +1,4 @@"));
  console.log(unifiedDiff("same\\n", "same\\n").length);
}
`;
    let dir = "";
    try {
      dir = mkdtempSync(join(tmpdir(), "fish-std-diff-"));
      const program = join(dir, "main.fsh");
      writeFileSync(program, src);
      const out = join(dir, "main");
      let warnings: string[] = [];
      try {
        for (const w of build(cachedSession(), program, out))
          warnings.push(formatError(w, program, src, "warning"));
      } catch (e) {
        if (e instanceof CompileError)
          assert(false, formatError(e, program, src));
        else assert(false, e.message);
      }
      same(warnings.join("\n"), "", "std:diff build warnings");
      const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
      same(decode(ran.stderr), "", "std:diff FISH_LEAKS stderr");
      assert(ran.status === 0, `std:diff exited with ${ran.status ?? -1}`);
      same(decode(ran.stdout), "5 1 true\n0\n", "std:diff stdout");
    } catch (e) {
      assert(false, e.message);
    } finally {
      if (dir !== "") {
        try {
          rmSync(dir, { recursive: true, force: true });
        } catch (_e) {}
      }
    }
  },
  { timeout: 120_000 },
);
