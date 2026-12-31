// `fishc fix` beyond ownership: misspelled names, `throws` clauses (rejected and reported when
// callers would fail), missing imports, and the trailing `fishc fix` hint line on fixable errors.
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { checkedWith } from "../../src/extract.fsh";
import {
  fixHint,
  fixProgram,
  isFixableError,
  type FixReport,
} from "../../src/fix.fsh";
import { removed, scratch, write } from "./support.fsh";

function runFix(file: string, dir: string): FixReport {
  try {
    return fixProgram(file, undefined, dir);
  } catch (e) {
    assert(false, `fixProgram threw: ${e.message}`);
    return {
      applied: [],
      skipped: [],
      remaining: [],
      edited: new Map<string, string>(),
      originals: new Map<string, string>(),
      hitLimit: false,
    };
  }
}

function checkErr(file: string): CompileError | undefined {
  try {
    const _ok = checkedWith(file, new Map<string, string>(), false);
    return undefined;
  } catch (e) {
    if (e instanceof CompileError) return e.clone();
    assert(false, `unexpected error: ${e.message}`);
    return undefined;
  }
}

test(
  "fishc fix repairs misspelled variable and function names and rejects type-breaking renames",
  () => {
    const dir = scratch("fish-fix-typo-");
    try {
      const file = join(dir, "typo.fsh");
      write(
        file,
        `function computeTotal(x: i64): i64 {
  return x * 2;
}

function main() {
  const counter = 21;
  const answer = computeTotla(countre);
  console.log(answer);
}
`,
      );
      const report = runFix(file, dir);
      assert(
        report.remaining.length === 0,
        `expected 0 remaining errors, got ${report.remaining.length}`,
      );
      assert(
        report.applied.length === 2,
        `expected 2 applied fixes, got ${report.applied.length}`,
      );
      for (const a of report.applied) {
        assert(a.kind === "rename", `expected kind 'rename', got '${a.kind}'`);
      }
      const after = report.edited.get(file) ?? "";
      assert(
        after.includes("const answer = computeTotal(counter);"),
        `expected misspelled names repaired, got:\n${after}`,
      );

      // A misspelled name whose suggestion has the wrong type must be rejected rather than
      // introducing a new type error.
      const badFile = join(dir, "bad_typo.fsh");
      const badSrc = `function main() {
  const count = 42;
  const label: string = cont;
  console.log(label);
}
`;
      write(badFile, badSrc);
      const badReport = runFix(badFile, dir);
      assert(
        badReport.applied.length === 0,
        `expected 0 applied fixes for type-breaking typo, got ${badReport.applied.length}`,
      );
      assert(
        badReport.edited.size === 0,
        "expected no edited files when typo fix introduces type error",
      );
      assert(
        badReport.remaining.length === 1,
        `expected 1 remaining error, got ${badReport.remaining.length}`,
      );
    } finally {
      removed(dir);
    }
  },
  { timeout: 60_000 },
);

test(
  "fishc fix adds and extends throws clauses when callers handle them, and rejects + reports when callers would fail",
  () => {
    const dir = scratch("fish-fix-throws-");
    try {
      // Case 1: caller already declares `throws Error`, so adding `throws Error` to callee succeeds.
      const okFile = join(dir, "throws_ok.fsh");
      write(
        okFile,
        `function parsePrice(s: string): i64 throws Error {
  const n = parseInt(s) ?? 0;
  if (n < 0) throw new Error("negative");
  return n;
}

function total(): i64 {
  return parsePrice("10");
}

function main() throws Error {
  console.log(total());
}
`,
      );
      const okReport = runFix(okFile, dir);
      assert(
        okReport.remaining.length === 0,
        `expected 0 remaining errors, got ${okReport.remaining.length}`,
      );
      assert(
        okReport.applied.length === 1 && okReport.applied[0]!.kind === "throws",
        `expected 1 throws fix, got ${okReport.applied.length}`,
      );
      const okAfter = okReport.edited.get(okFile) ?? "";
      assert(
        okAfter.includes("function total(): i64 throws Error {"),
        `expected throws Error added to total, got:\n${okAfter}`,
      );

      // Case 2: extending an existing `throws` clause with a second error type.
      const extFile = join(dir, "throws_ext.fsh");
      write(
        extFile,
        `class BadInput extends Error {}
class Overflow extends Error {}

function step(n: i64): i64 throws BadInput {
  if (n < 0) throw new BadInput("neg");
  if (n > 100) throw new Overflow("big");
  return n;
}

function main() throws BadInput | Overflow {
  console.log(step(5));
}
`,
      );
      const extReport = runFix(extFile, dir);
      assert(
        extReport.remaining.length === 0,
        `expected 0 remaining errors after extending throws, got ${extReport.remaining.length}`,
      );
      assert(
        extReport.applied.length === 1 &&
          extReport.applied[0]!.kind === "throws",
        `expected 1 throws fix when extending, got ${extReport.applied.length}`,
      );
      const extAfter = extReport.edited.get(extFile) ?? "";
      assert(
        extAfter.includes("throws BadInput | Overflow {"),
        `expected throws clause extended, got:\n${extAfter}`,
      );

      // Case 3: adding `throws Error` to `report` would break `main`, so it must be rejected
      // and reported without modifying `report` or propagating `throws` to `main`.
      const failFile = join(dir, "throws_caller_fail.fsh");
      const failSrc = `function parsePrice(s: string): i64 throws Error {
  const n = parseInt(s) ?? 0;
  if (n < 0) throw new Error("negative");
  return n;
}

function report(s: string) {
  parsePrice(s);
}

function main() {
  report("3");
}
`;
      write(failFile, failSrc);
      const failReport = runFix(failFile, dir);
      assert(
        failReport.applied.length === 0,
        `expected 0 applied fixes when caller would fail, got ${failReport.applied.length}`,
      );
      assert(
        failReport.edited.size === 0,
        "expected file left untouched when throws fix breaks caller",
      );
      assert(
        failReport.skipped.length === 1 &&
          failReport.skipped[0]!.kind === "throws",
        `expected 1 skipped throws report, got ${failReport.skipped.length}`,
      );
      assert(
        failReport.skipped[0]!.message.includes("'main'") &&
          failReport.skipped[0]!.message.includes("would fail to handle it"),
        `expected skipped message to name failing caller, got: ${failReport.skipped[0]!.message}`,
      );
      assert(
        failReport.remaining.length === 1,
        `expected 1 remaining error, got ${failReport.remaining.length}`,
      );
    } finally {
      removed(dir);
    }
  },
  { timeout: 60_000 },
);

test(
  "fishc fix inserts missing std and local imports and extends existing imports",
  () => {
    const dir = scratch("fish-fix-import-");
    try {
      // Local helper module.
      write(
        join(dir, "math_helper.fsh"),
        `export function triple(n: i64): i64 {
  return n * 3;
}
`,
      );
      const file = join(dir, "app.fsh");
      write(
        file,
        `import { basename } from "std:path";

function main() {
  const p = join("a", basename("/x/b"));
  console.log(p, triple(7));
}
`,
      );
      const report = runFix(file, dir);
      assert(
        report.remaining.length === 0,
        `expected 0 remaining errors, got ${report.remaining.length}`,
      );
      assert(
        report.applied.length === 2,
        `expected 2 import fixes, got ${report.applied.length}`,
      );
      for (const a of report.applied) {
        assert(a.kind === "import", `expected kind 'import', got '${a.kind}'`);
      }
      const after = report.edited.get(file) ?? "";
      assert(
        after.includes('import { basename, join } from "std:path";'),
        `expected existing std:path import extended with join, got:\n${after}`,
      );
      assert(
        after.includes('import { triple } from "./math_helper.fsh";'),
        `expected local import inserted for triple, got:\n${after}`,
      );
    } finally {
      removed(dir);
    }
  },
  { timeout: 60_000 },
);

test(
  "fixable errors carry the trailing fishc fix hint line while non-fixable errors do not",
  () => {
    const dir = scratch("fish-fix-hint-");
    try {
      const typoFile = join(dir, "typo_hint.fsh");
      const typoSrc = `function main() {
  const counter = 1;
  console.log(countre);
}
`;
      write(typoFile, typoSrc);
      const typoErr = checkErr(typoFile);
      assert(typoErr !== undefined, "expected typo compile error");
      assert(isFixableError(typoErr!), "typo error should be fixable");
      const typoRendered =
        formatError(typoErr!, "typo_hint.fsh", typoSrc) + fixHint(typoErr!);
      assert(
        typoRendered.endsWith("\n\nhelp: run 'fishc fix' to apply a fix"),
        `expected trailing fishc fix hint on typo error, got:\n${typoRendered}`,
      );

      const throwsFile = join(dir, "throws_hint.fsh");
      const throwsSrc = `function boom() {
  throw new Error("x");
}
function main() {
  boom();
}
`;
      write(throwsFile, throwsSrc);
      const throwsErr = checkErr(throwsFile);
      assert(throwsErr !== undefined, "expected throws compile error");
      assert(isFixableError(throwsErr!), "throws error should be fixable");
      assert(
        fixHint(throwsErr!) === "\n\nhelp: run 'fishc fix' to apply a fix",
        `unexpected throws hint: ${fixHint(throwsErr!)}`,
      );

      const impFile = join(dir, "import_hint.fsh");
      const impSrc = `function main() {
  console.log(join("a", "b"));
}
`;
      write(impFile, impSrc);
      const impErr = checkErr(impFile);
      assert(impErr !== undefined, "expected missing-import compile error");
      assert(isFixableError(impErr!), "missing-import error should be fixable");
      assert(
        fixHint(impErr!) === "\n\nhelp: run 'fishc fix' to apply a fix",
        `unexpected import hint: ${fixHint(impErr!)}`,
      );

      const unfixFile = join(dir, "unfixable_hint.fsh");
      const unfixSrc = `function main() {
  const n: i64 = "not a number";
  console.log(n);
}
`;
      write(unfixFile, unfixSrc);
      const unfixErr = checkErr(unfixFile);
      assert(unfixErr !== undefined, "expected type mismatch error");
      assert(!isFixableError(unfixErr!), "type mismatch should not be fixable");
      assert(fixHint(unfixErr!) === "", "expected no fix hint on E0101");
    } finally {
      removed(dir);
    }
  },
  { timeout: 60_000 },
);
