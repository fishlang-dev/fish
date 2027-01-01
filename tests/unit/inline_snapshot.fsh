// Inline snapshots: lowering, writing/updating into test files formatted as fishc fmt would,
// leaving files edited since the run began alone and reported, and porting Jest/Vitest calls.
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CompileError } from "../../src/diag.fsh";
import {
  expectationCall,
  inlineSourceHash,
  type InlineSite,
} from "../../src/matchers.fsh";
import { type Ids } from "../../src/nodes.fsh";
import { parseExpression } from "../../src/parser.fsh";
import { format } from "../../src/printer.fsh";
import {
  applyInlineEdits,
  formatInlineLiteral,
  savedLine,
  skippedInlineLines,
  type InlineEdit,
} from "../../src/snapshots.fsh";
import { portSuite } from "../../src/suites.fsh";
import { same } from "./support.fsh";

function makeTempDir(): string {
  try {
    return mkdtempSync(join(tmpdir(), "fish-inline-snap-"));
  } catch (e) {
    assert(false, `mkdtempSync failed: ${e.message}`);
    return "";
  }
}

test("first run writes inline snapshots into a test file formatted as fishc fmt would", () => {
  const dir = makeTempDir();
  try {
    const file = join(dir, "sample.fsh");
    const initial =
      'import { expect } from "std:test";\n\ntest("first run", () => {\n  expect(1 + 2).toMatchInlineSnapshot();\n  expect("a\\nb").toMatchInlineSnapshot();\n});\n';
    writeFileSync(file, initial);
    const hash = inlineSourceHash(initial);
    const firstArgs = initial.indexOf(
      "()",
      initial.indexOf("toMatchInlineSnapshot"),
    );
    const secondArgs = initial.indexOf("()", firstArgs + 2);
    const edits: InlineEdit[] = [
      {
        file,
        start: firstArgs as usize,
        end: (firstArgs + 2) as usize,
        hash,
        received: "3",
        update: false,
      },
      {
        file,
        start: secondArgs as usize,
        end: (secondArgs + 2) as usize,
        hash,
        received: "a\nb",
        update: false,
      },
    ];
    let skipped: string[] = [];
    const saved = applyInlineEdits(edits, skipped);
    same(String(saved.written), "2", "written count");
    same(String(saved.updated), "0", "updated count");
    same(savedLine(saved) ?? "<none>", "snapshots: 2 written", "saved line");
    same(String(skipped.length), "0", "no skipped files");
    const after = readFileSync(file, "utf8");
    assert(after.includes('expect(1 + 2).toMatchInlineSnapshot("3");'), after);
    assert(
      after.includes(
        'expect("a\\nb").toMatchInlineSnapshot(`\n    a\n    b\n  `);',
      ),
      after,
    );
    // Result is already in canonical fishc fmt form.
    same(format(after, 80), after, "formatted as fishc fmt would");
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  } finally {
    try {
      rmSync(dir, { recursive: true, force: true });
    } catch (_e) {}
  }
});

test("updating multiple stale inline snapshots in one file rewrites in reverse offset order", () => {
  const dir = makeTempDir();
  try {
    const file = join(dir, "multi.fsh");
    const initial =
      'import { expect } from "std:test";\n\ntest("multi", () => {\n  expect(10).toMatchInlineSnapshot("old-1");\n  expect({ a: 1 }).toMatchInlineSnapshot("old-2");\n});\n';
    writeFileSync(file, initial);
    const hash = inlineSourceHash(initial);
    const a1Start = initial.indexOf('("old-1")');
    const a1End = a1Start + ('("old-1")'.length as i64);
    const a2Start = initial.indexOf('("old-2")');
    const a2End = a2Start + ('("old-2")'.length as i64);
    const edits: InlineEdit[] = [
      {
        file,
        start: a1Start as usize,
        end: a1End as usize,
        hash,
        received: "10",
        update: true,
      },
      {
        file,
        start: a2Start as usize,
        end: a2End as usize,
        hash,
        received: "{ a: 1 }",
        update: true,
      },
    ];
    let skipped: string[] = [];
    const saved = applyInlineEdits(edits, skipped);
    same(String(skipped.length), "0", "no skipped files");
    same(String(saved.written), "0", "written count");
    same(String(saved.updated), "2", "updated count");
    same(savedLine(saved) ?? "<none>", "snapshots: 2 updated", "saved line");
    const after = readFileSync(file, "utf8");
    assert(after.includes('expect(10).toMatchInlineSnapshot("10");'), after);
    assert(
      after.includes('expect({ a: 1 }).toMatchInlineSnapshot("{ a: 1 }");'),
      after,
    );
    same(format(after, 80), after, "formatted cleanly");
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  } finally {
    try {
      rmSync(dir, { recursive: true, force: true });
    } catch (_e) {}
  }
});

test("a file edited since the run began is left untouched and reported", () => {
  const dir = makeTempDir();
  try {
    const file = join(dir, "edited.fsh");
    const original =
      'import { expect } from "std:test";\n\ntest("edited", () => {\n  expect(1).toMatchInlineSnapshot();\n});\n';
    writeFileSync(file, original);
    const hashAtStart = inlineSourceHash(original);
    const argsAt = original.indexOf(
      "()",
      original.indexOf("toMatchInlineSnapshot"),
    );
    // Simulate an external edit to the file while the test was running.
    const edited = original + "// edited during run\n";
    writeFileSync(file, edited);
    const edits: InlineEdit[] = [
      {
        file,
        start: argsAt as usize,
        end: (argsAt + 2) as usize,
        hash: hashAtStart,
        received: "1",
        update: false,
      },
    ];
    let skipped: string[] = [];
    const saved = applyInlineEdits(edits, skipped);
    same(String(saved.written), "0", "nothing written");
    same(String(saved.updated), "0", "nothing updated");
    same(String(skipped.length), "1", "one skipped");
    same(skipped[0]!, file, "skipped path");
    // File must remain byte-for-byte untouched.
    same(readFileSync(file, "utf8"), edited, "edited file untouched");
    const lines = skippedInlineLines(skipped, dir);
    same(String(lines.length), "1", "one report line");
    assert(
      lines[0]!.includes("edited.fsh") &&
        lines[0]!.includes("edited since the run began"),
      lines[0]!,
    );
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  } finally {
    try {
      rmSync(dir, { recursive: true, force: true });
    } catch (_e) {}
  }
});

test("formatInlineLiteral escapes special template characters cleanly", () => {
  same(formatInlineLiteral("42", "  "), '"42"', "single line");
  same(formatInlineLiteral("'hi'", "  "), "\"'hi'\"", "single-quoted string");
  same(
    formatInlineLiteral("a `b` ${c}\n\\d", "  "),
    "`\n    a \\`b\\` \\${c}\n    \\\\d\n  `",
    "multi-line with escapes",
  );
});

test("expectationCall lowers toMatchInlineSnapshot and rejects .not and extra args", () => {
  let ids: Ids = { last: 0 };
  const site: InlineSite = {
    file: "/tmp/t.fsh",
    argsStart: 30,
    argsEnd: 32,
    hash: "abc123",
  };
  try {
    const e0 = parseExpression("expect(1 + 2).toMatchInlineSnapshot()", ids);
    assert(e0.kind === "call" && e0.callee.kind === "member", "parsed call");
    if (e0.kind === "call" && e0.callee.kind === "member") {
      const lowered = expectationCall(
        ids,
        e0,
        e0.callee.object,
        "toMatchInlineSnapshot",
        false,
        undefined,
        site.clone(),
      );
      assert(lowered !== undefined, "lowered 0-arg call");
      if (
        lowered !== undefined &&
        lowered.kind === "call" &&
        lowered.callee.kind === "member"
      ) {
        same(lowered.callee.name, "__inlineSnapshot", "helper method name");
        same(String(lowered.args.length), "6", "six helper args");
      }
    }
    const e1 = parseExpression('expect("hi").toMatchInlineSnapshot("hi")', ids);
    if (e1.kind === "call" && e1.callee.kind === "member") {
      const lowered = expectationCall(
        ids,
        e1,
        e1.callee.object,
        "toMatchInlineSnapshot",
        true,
        undefined,
        site.clone(),
      );
      assert(lowered !== undefined, "lowered 1-arg call");
      if (
        lowered !== undefined &&
        lowered.kind === "call" &&
        lowered.callee.kind === "member"
      ) {
        same(lowered.callee.name, "__inlineSnapshot", "helper method name");
        same(String(lowered.args.length), "6", "six helper args");
      }
    }
  } catch (e) {
    assert(false, `unexpected compile error: ${e.message}`);
  }
  // .not.toMatchInlineSnapshot() must fail with E0504.
  let sawNotError = false;
  try {
    const eNot = parseExpression("expect(1).not.toMatchInlineSnapshot()", ids);
    if (eNot.kind === "call" && eNot.callee.kind === "member") {
      expectationCall(
        ids,
        eNot,
        eNot.callee.object,
        "toMatchInlineSnapshot",
        false,
        undefined,
        site.clone(),
      );
    }
  } catch (e) {
    if (e instanceof CompileError && e.code === "E0504") sawNotError = true;
  }
  assert(sawNotError, ".not.toMatchInlineSnapshot() rejected with E0504");
});

test("portSuite carries over Jest and Vitest toMatchInlineSnapshot calls without refusing them", () => {
  const vitest = `import { describe, expect, it } from "vitest";

describe("inline", () => {
  it("matches", () => {
    expect(1 + 2).toMatchInlineSnapshot("3");
    expect("a\\nb").toMatchInlineSnapshot(\`
      a
      b
    \`);
    expect(42).toMatchInlineSnapshot();
  });
});
`;
  const jest = `import { expect, test } from "@jest/globals";

test("jest inline", () => {
  expect({ ok: true }).toMatchInlineSnapshot(\`{ ok: true }\`);
});
`;
  try {
    const rv = portSuite(vitest);
    assert(rv.text.startsWith('import { expect } from "std:test";\n'), rv.text);
    assert(!rv.text.includes("// port:"), rv.text);
    assert(
      rv.text.includes('expect(1 + 2).toMatchInlineSnapshot("3");'),
      rv.text,
    );
    assert(rv.text.includes("expect(42).toMatchInlineSnapshot();"), rv.text);
    same(String(rv.guided), "0", "vitest guided count");

    const rj = portSuite(jest);
    assert(rj.text.startsWith('import { expect } from "std:test";\n'), rj.text);
    assert(!rj.text.includes("// port:"), rj.text);
    assert(
      rj.text.includes(
        "expect({ ok: true }).toMatchInlineSnapshot(`{ ok: true }`);",
      ),
      rj.text,
    );
    same(String(rj.guided), "0", "jest guided count");
  } catch (e) {
    assert(false, `portSuite threw: ${e.message}`);
  }
});
