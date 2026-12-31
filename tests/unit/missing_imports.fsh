// Missing-import diagnostics and quick fixes: naming the module(s) exporting an unresolved
// function or value, attaching an automatic import fix when unambiguous (for both LSP and
// `fishc fix`), and listing every candidate without an automatic fix when several modules match.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { pathToFileURL } from "std:url";
import { exportingModules, Importable } from "../../src/completion.fsh";
import { CompileError } from "../../src/diag.fsh";
import { fixBuffers } from "../../src/fix.fsh";
import { diagnose, Server, type Params } from "../../src/lsp.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { Queries } from "../../src/queries.fsh";
import { removed, same, scratch } from "./support.fsh";

type Pos = { line: usize; character: usize };
type Range = { start: Pos; end: Pos };
type TextEditJson = { range: Range; newText: string };
type CodeActionJson = {
  title: string;
  kind?: string;
  isPreferred?: boolean;
  edit?: { changes?: Record<string, TextEditJson[]> };
};

function writeDoc(dir: string, name: string, src: string): string {
  const path = join(dir, name);
  try {
    writeFileSync(path, src);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
  return path;
}

function checkError(path: string, src: string): CompileError | undefined {
  let open = new Map<string, string>();
  open.set(path, src);
  let queries = new Queries(path, undefined, open, true);
  let looked: string[] = [];
  try {
    queries.checked(cachedSession(), looked, undefined);
    return undefined;
  } catch (e) {
    if (e instanceof CompileError) return e;
    assert(false, `unexpected error: ${e.message}`);
    return undefined;
  }
}

function posAt(src: string, target: usize): Pos {
  let line: usize = 0;
  let col: usize = 0;
  for (let i: usize = 0; i < target; i++) {
    if (src.charCodeAt(i) === 10) {
      line += 1;
      col = 0;
    } else {
      col += 1;
    }
  }
  return { line, character: col };
}

function spot(src: string, needle: string): Range {
  const at = src.indexOf(needle);
  assert(at >= 0, `needle not found: ${needle}`);
  const startOff = at as usize;
  return {
    start: posAt(src, startOff),
    end: posAt(src, startOff + needle.length),
  };
}

function offsetAt(src: string, pos: Ref<Pos>): usize {
  let start: usize = 0;
  for (let line: usize = 0; line < pos.line; line++) {
    const nl = src.indexOf("\n", start as i64);
    if (nl < 0) return src.length;
    start = (nl as usize) + 1;
  }
  const nl = src.indexOf("\n", start as i64);
  const end: usize = nl < 0 ? src.length : (nl as usize);
  return Math.min(start + pos.character, end);
}

function applyEdits(src: string, edits: Ref<TextEditJson[]>): string {
  let out = src;
  for (let i = edits.length; i > 0; i--) {
    const ed: Ref<TextEditJson> = edits[i - 1]!;
    const s = offsetAt(out, ed.range.start);
    const e = offsetAt(out, ed.range.end);
    out = out.slice(0, s as i64) + ed.newText + out.slice(e as i64);
  }
  return out;
}

function openDoc(server: Mut<Server>, uri: string, text: string): void {
  const params: Params = { textDocument: { uri, text } };
  try {
    server.notified("textDocument/didOpen", params);
  } catch (e) {
    assert(false, `didOpen failed: ${e.message}`);
  }
}

function diagnoseCount(path: string, text: string): usize {
  try {
    let open = new Map<string, string>();
    open.set(path, text);
    return diagnose(
      cachedSession(),
      path,
      text,
      open,
      undefined,
    ).diagnostics.length;
  } catch (e) {
    assert(false, `diagnose failed: ${e.message}`);
    return 999;
  }
}

function editsFor(fix: Ref<CodeActionJson>, uri: string): TextEditJson[] {
  if (fix.edit === undefined || fix.edit!.changes === undefined) return [];
  const changes: Ref<Record<string, TextEditJson[]>> = fix.edit!.changes!;
  const found = changes[uri];
  if (found === undefined) return [];
  let out: TextEditJson[] = [];
  for (const e of found!) out.push(e.clone());
  return out;
}

function codeActionsAt(
  server: Mut<Server>,
  uri: string,
  range: Range,
): CodeActionJson[] {
  const params: Params = {
    textDocument: { uri },
    range,
    context: { diagnostics: [] },
  };
  const reply = server.request("textDocument/codeAction", params);
  assert("result" in reply, "textDocument/codeAction request failed");
  if (!("result" in reply)) return [];
  try {
    return JSON.parse<CodeActionJson[]>(reply.result);
  } catch (e) {
    assert(false, `bad codeAction JSON: ${e.message}`);
    return [];
  }
}

test("unknown std function names std:fs and attaches LSP quick fix", () => {
  const dir = scratch("fish-missing-std-");
  try {
    const src = `export function load(): u8[] throws IoError {
  return readFileSync("a.txt");
}
`;
    const path = writeDoc(dir, "main.fsh", src);
    const uri = pathToFileURL(path).href;

    const err = checkError(path, src);
    assert(err !== undefined, "expected compile error");
    same(
      err!.message,
      'unknown function \'readFileSync\'; import it from "std:fs"',
      "message names std:fs",
    );
    same(String(err!.fixes.length), "1", "single unambiguous import fix");
    same(err!.fixes[0]!.kind, "import", "fix kind is import");

    let server = new Server();
    openDoc(server, uri, src);
    const actions = codeActionsAt(server, uri, spot(src, "readFileSync"));
    const importActions = actions.filter((a) =>
      a.title.includes('Import readFileSync from "std:fs"'),
    );
    same(String(importActions.length), "1", "LSP offers import quick fix");
    const edits = editsFor(importActions[0]!, uri);
    same(String(edits.length), "1", "one text edit");
    const updated = applyEdits(src, edits);
    assert(
      updated.startsWith('import { readFileSync } from "std:fs";\n'),
      `expected import added at top, got:\n${updated}`,
    );
    same(
      String(diagnoseCount(path, updated)),
      "0",
      "clean after applying LSP fix",
    );
  } finally {
    removed(dir);
  }
});

test("missing std import merges into an existing import from std:fs", () => {
  const dir = scratch("fish-missing-merge-");
  try {
    const src = `import { existsSync } from "std:fs";

export function load(): u8[] throws IoError {
  if (!existsSync("a.txt")) return [];
  return readFileSync("a.txt");
}
`;
    const path = writeDoc(dir, "main.fsh", src);
    const uri = pathToFileURL(path).href;

    let server = new Server();
    openDoc(server, uri, src);
    const actions = codeActionsAt(server, uri, spot(src, "readFileSync"));
    const importActions = actions.filter((a) =>
      a.title.includes('Import readFileSync from "std:fs"'),
    );
    same(String(importActions.length), "1", "LSP offers merge quick fix");
    const edits = editsFor(importActions[0]!, uri);
    const updated = applyEdits(src, edits);
    assert(
      updated.startsWith('import { existsSync, readFileSync } from "std:fs";'),
      `expected merged import, got:\n${updated}`,
    );
    same(
      String(diagnoseCount(path, updated)),
      "0",
      "clean after applying merged import",
    );
  } finally {
    removed(dir);
  }
});

test("symbol exported by another package file names relative path and offers quick fix", () => {
  const dir = scratch("fish-missing-pkg-");
  try {
    writeDoc(
      dir,
      "helpers.fsh",
      `export const MAGIC: i64 = 42;
export function doubleIt(x: i64): i64 {
  return x * 2;
}
`,
    );
    const src = `export function main(): i64 {
  return doubleIt(MAGIC);
}
`;
    const path = writeDoc(dir, "main.fsh", src);

    const err = checkError(path, src);
    assert(err !== undefined, "expected compile error");
    same(
      err!.message,
      'unknown function \'doubleIt\'; import it from "./helpers.fsh"',
      "function error names relative file",
    );
    same(String(err!.fixes.length), "1", "single relative import fix");

    // Also verify `cannot find name` (non-call value) against the same package file.
    const valSrc = `function readMagic(): i64 {
  return MAGIC;
}
`;
    const valPath = writeDoc(dir, "val.fsh", valSrc);
    const valErr = checkError(valPath, valSrc);
    assert(valErr !== undefined, "expected cannot find name error");
    same(
      valErr!.message,
      'cannot find name \'MAGIC\'; import it from "./helpers.fsh"',
      "value error names relative file",
    );
    same(String(valErr!.fixes.length), "1", "single value import fix");

    // Current file itself is never suggested.
    let cache = new Importable();
    const selfFound = exportingModules(
      join(dir, "helpers.fsh"),
      "MAGIC",
      new Map<string, string>(),
      cache,
      true,
    );
    same(String(selfFound.length), "0", "does not suggest current file");
  } finally {
    removed(dir);
  }
});

test("symbol exported by multiple modules lists all sorted with no automatic fix", () => {
  const dir = scratch("fish-missing-multi-");
  try {
    writeDoc(dir, "beta.fsh", "export function sharedHelper(): i64 { return 2; }\n");
    writeDoc(dir, "alpha.fsh", "export function sharedHelper(): i64 { return 1; }\n");
    const src = `function run(): i64 {
  return sharedHelper();
}
`;
    const path = writeDoc(dir, "main.fsh", src);
    const uri = pathToFileURL(path).href;

    const err = checkError(path, src);
    assert(err !== undefined, "expected compile error");
    same(
      err!.message,
      'unknown function \'sharedHelper\'; import it from "./alpha.fsh" or "./beta.fsh"',
      "lists both modules in sorted order",
    );
    same(String(err!.fixes.length), "0", "no ambiguous automatic fix");

    let server = new Server();
    openDoc(server, uri, src);
    const actions = codeActionsAt(server, uri, spot(src, "sharedHelper"));
    const importActions = actions.filter((a) => a.title.startsWith("Import "));
    same(String(importActions.length), "0", "LSP offers no ambiguous fix");

    // Three modules: sorted list with comma and "or".
    writeDoc(dir, "gamma.fsh", "export function sharedHelper(): i64 { return 3; }\n");
    const err3 = checkError(path, src);
    assert(err3 !== undefined, "expected compile error with 3 modules");
    same(
      err3!.message,
      'unknown function \'sharedHelper\'; import it from "./alpha.fsh", "./beta.fsh" or "./gamma.fsh"',
      "lists all three modules in sorted order",
    );
    same(String(err3!.fixes.length), "0", "no automatic fix for 3 modules");
  } finally {
    removed(dir);
  }
});

test("fishc fix applies unambiguous std and local imports and skips ambiguous ones", () => {
  const dir = scratch("fish-fix-imports-");
  try {
    writeDoc(
      dir,
      "util.fsh",
      "export function triple(n: i64): i64 {\n  return n * 3;\n}\n",
    );
    const src = `import { existsSync } from "std:fs";

export function run() throws IoError {
  if (existsSync("a.txt")) {
    const data = readFileSync("a.txt");
    console.log(data.length, triple(7));
  }
}
`;
    const path = writeDoc(dir, "app.fsh", src);
    let open = new Map<string, string>();
    open.set(path, src);
    try {
      let report = fixBuffers(path, undefined, dir, open, true, 16);
      same(String(report.remaining.length), "0", "all missing imports fixed");
      same(String(report.applied.length), "2", "applied two import fixes");
      same(report.applied[0]!.kind, "import", "first fix kind is import");
      same(report.applied[1]!.kind, "import", "second fix kind is import");

      let fixedText = "";
      for (const [, text] of report.edited) fixedText = text;
      assert(
        fixedText.includes('import { existsSync, readFileSync } from "std:fs";'),
        `expected merged std:fs import, got:\n${fixedText}`,
      );
      assert(
        fixedText.includes('import { triple } from "./util.fsh";'),
        `expected relative util.fsh import, got:\n${fixedText}`,
      );

      // Ambiguous symbol must not be auto-fixed.
      writeDoc(dir, "one.fsh", "export const DUP: i64 = 1;\n");
      writeDoc(dir, "two.fsh", "export const DUP: i64 = 2;\n");
      const ambSrc = "function f(): i64 {\n  return DUP;\n}\n";
      const ambPath = writeDoc(dir, "amb.fsh", ambSrc);
      let ambOpen = new Map<string, string>();
      ambOpen.set(ambPath, ambSrc);
      let ambReport = fixBuffers(ambPath, undefined, dir, ambOpen, true, 8);
      same(String(ambReport.applied.length), "0", "ambiguous import not applied");
      same(String(ambReport.remaining.length), "1", "ambiguous error remains");
    } catch (e) {
      assert(false, `fixBuffers failed: ${e.message}`);
    }
  } finally {
    removed(dir);
  }
});
