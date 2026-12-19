// `fishc codemod`'s diff, and the command run as the native fishc over a scratch package.
import {
  mkdirSync,
  mkdtempSync,
  realpathSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { SIGNATURE, unifiedDiff } from "../../src/codemod.fsh";
import { usageOf } from "../../src/commands.fsh";
import { fishc, ran, read, same } from "./support.fsh";

function numbered(from: i64, to: i64, changed: i64 = 0): string {
  let out = "";
  for (let i = from; i <= to; i++)
    out += i === changed ? `new ${i}\n` : `line ${i}\n`;
  return out;
}

test("unifiedDiff gives nothing for the same lines", () => {
  same(unifiedDiff("f.fsh", "a\nb\n", "a\nb\n"), "", "same");
});

test("unifiedDiff keeps three lines of context around a change", () => {
  same(
    unifiedDiff("f.fsh", numbered(1, 10), numbered(1, 10, 5)),
    "--- a/f.fsh\n+++ b/f.fsh\n@@ -2,7 +2,7 @@\n line 2\n line 3\n line 4\n-line 5\n+new 5\n line 6\n line 7\n line 8\n",
    "middle",
  );
});

test("unifiedDiff counts an addition at the end and one to an empty file", () => {
  same(
    unifiedDiff("f.fsh", "a\n", "a\nb\n"),
    "--- a/f.fsh\n+++ b/f.fsh\n@@ -1,1 +1,2 @@\n a\n+b\n",
    "at the end",
  );
  same(
    unifiedDiff("f.fsh", "", "x\n"),
    "--- a/f.fsh\n+++ b/f.fsh\n@@ -0,0 +1,1 @@\n+x\n",
    "to an empty file",
  );
});

test("unifiedDiff gives far-apart changes a hunk each, and near ones one", () => {
  const far = unifiedDiff(
    "f.fsh",
    numbered(1, 20),
    numbered(1, 20, 2).replace("line 18\n", "new 18\n"),
  );
  assert(
    far.includes("@@ -1,5 +1,5 @@\n") && far.includes("@@ -15,6 +15,6 @@\n"),
    far,
  );
  const near = unifiedDiff(
    "f.fsh",
    numbered(1, 20),
    numbered(1, 20, 5).replace("line 9\n", "new 9\n"),
  );
  assert(
    near.split("@@ -").length === 2 && near.includes("@@ -2,11 +2,11 @@\n"),
    near,
  );
});

// Renames calls of `foo` to `bar`, points imports of ./a.fsh at ./b.fsh and, in a file that had
// one, adds a constant.
const TRANSFORM = `function statement(s: AstStmt): AstStmt {
  let d = s;
  if (d.kind === "import" && d.module === "./a.fsh") d.module = "./b.fsh";
  if (d.kind === "function" && d.body !== null) {
    let body: AstStmt[] = [];
    for (const b of d.body!) body.push(statement(b.clone()));
    d.body = body;
  }
  if (d.kind === "expr") d.expr = call(d.expr);
  return d;
}

function call(e: AstExpr): AstExpr {
  let x = e;
  if (x.kind === "call") {
    let callee = x.callee;
    if (callee.kind === "ident" && callee.name === "foo") callee.name = "bar";
    x.callee = callee;
  }
  return x;
}

export macro function transform(file: AstStmt[]): AstStmt[] {
  let out: AstStmt[] = [];
  let moved = false;
  for (const s of file) {
    if (s.kind === "import" && s.module === "./a.fsh") moved = true;
    out.push(statement(s.clone()));
  }
  const added: Ast = quote\`const added = 1;\`;
  if (moved && added.kind === "let") out.push(added);
  return out;
}
`;

const APP = `import { one } from "./a.fsh";

// calls foo
function main() {
  foo(); // trailing
  console.log(one);
}
`;

const PLAIN = "const   x=1\n";

// A scratch package holding `all`, by its real path.
function scratchWith(all: Ref<[string, string][]>): string {
  let dir = "";
  try {
    dir = realpathSync(mkdtempSync(join(tmpdir(), "fish-codemod-")));
    for (const [path, text] of all) {
      mkdirSync(dirname(join(dir, path)), { recursive: true });
      writeFileSync(join(dir, path), text);
    }
  } catch (e) {
    assert(false, `can't make a scratch package: ${e.message}`);
  }
  return dir;
}

function done(dir: string): void {
  try {
    rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
}

test(
  "fishc codemod --dry-run prints a diff and writes nothing",
  () => {
    const dir = scratchWith([
      ["transform.fsh", TRANSFORM],
      ["src/app.fsh", APP],
      ["src/plain.fsh", PLAIN],
    ]);
    const got = fishc(dir, ["codemod", "transform.fsh", "src", "--dry-run"]);
    assert(got.code === 0, `exited with ${got.code}: ${got.err}`);
    for (const line of [
      "--- a/src/app.fsh",
      "+++ b/src/app.fsh",
      '-import { one } from "./a.fsh";',
      '+import { one } from "./b.fsh";',
      "-  foo(); // trailing",
      "+  bar(); // trailing",
      " // calls foo",
      "+const added = 1;",
      "would change 1 of 2 files",
    ]) {
      assert(got.out.includes(`${line}\n`), `no '${line}' in:\n${got.out}`);
    }
    same(read(join(dir, "src/app.fsh")), APP, "app left as it was");
    done(dir);
  },
  { timeout: 60_000 },
);

test(
  "fishc codemod rewrites what it changes, with its comments, and leaves the rest byte for byte",
  () => {
    const dir = scratchWith([
      ["transform.fsh", TRANSFORM],
      ["src/app.fsh", APP],
      ["src/plain.fsh", PLAIN],
    ]);
    ran(
      fishc(dir, ["codemod", "transform.fsh", "src"]),
      0,
      "rewrote src/app.fsh\nchanged 1 of 2 files\n",
      "",
      "codemod",
    );
    const app = read(join(dir, "src/app.fsh"));
    for (const line of [
      'import { one } from "./b.fsh";',
      "// calls foo",
      "function main() {",
      "  bar(); // trailing",
      "  console.log(one);",
      "const added = 1;",
    ]) {
      assert(app.includes(`${line}\n`), `no '${line}' in:\n${app}`);
    }
    assert(app.indexOf("// calls foo") < app.indexOf("function main"), app);
    same(read(join(dir, "src/plain.fsh")), PLAIN, "plain left as it was");
    done(dir);
  },
  { timeout: 60_000 },
);

test(
  "fishc codemod refuses a transform of another shape, reports a file that doesn't parse, and checks its usage",
  () => {
    const dir = scratchWith([
      ["transform.fsh", TRANSFORM],
      [
        "wrong.fsh",
        "export function transform(file: AstStmt[]): AstStmt[] {\n  return file;\n}\n",
      ],
      ["src/app.fsh", APP],
      ["src/bad.fsh", "function (\n"],
    ]);
    const wrong = fishc(dir, ["codemod", "wrong.fsh", "src"]);
    assert(
      wrong.code === 1 && wrong.err.includes(SIGNATURE),
      `exited with ${wrong.code}: ${wrong.err}`,
    );
    const bad = fishc(dir, ["codemod", "transform.fsh", "src"]);
    assert(
      bad.code === 1 && bad.err.includes("src/bad.fsh:"),
      `exited with ${bad.code}: ${bad.err}`,
    );
    assert(bad.out.includes("rewrote src/app.fsh\n"), bad.out);
    ran(
      fishc(dir, ["codemod", "transform.fsh"]),
      2,
      "",
      `${usageOf("codemod")}\n`,
      "no path",
    );
    done(dir);
  },
  { timeout: 60_000 },
);
