// Misspelled, unexpected, and missing fields in object literals: spans, suggestions,
// missing/unexpected field lists, and LSP quick fixes across const, argument, return,
// nested literal, array element, optional field, interface, and shorthand contexts.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { pathToFileURL } from "std:url";
import { cachedSession } from "../../src/mathlib.fsh";
import { diagnose, Server, type Params } from "../../src/lsp.fsh";
import { removed, scratch } from "./support.fsh";

type Pos = { line: usize; character: usize };
type Range = { start: Pos; end: Pos };
type TextEditJson = { range: Range; newText: string };
type DiagJson = { code?: string; message?: string; range: Range };
type CodeActionJson = {
  title: string;
  kind?: string;
  isPreferred?: boolean;
  diagnostics?: DiagJson[];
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

function diagnoseDoc(path: string, text: string): DiagJson[] {
  let open = new Map<string, string>();
  open.set(path, text);
  try {
    const found = diagnose(cachedSession(), path, text, open, undefined);
    let out: DiagJson[] = [];
    for (const d of found.diagnostics) {
      if (d.severity !== 1) continue;
      out.push({
        code: d.code,
        message: d.message,
        range: d.range.clone(),
      });
    }
    return out;
  } catch (e) {
    assert(false, `diagnose threw: ${e.message}`);
    return [];
  }
}

function openDoc(server: Mut<Server>, uri: string, text: string): void {
  server.notifications = [];
  const params: Params = { textDocument: { uri, text } };
  try {
    server.notified("textDocument/didOpen", params);
  } catch (e) {
    assert(false, `didOpen failed: ${e.message}`);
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

function sliceRange(src: string, range: Ref<Range>): string {
  const s = offsetAt(src, range.start);
  const e = offsetAt(src, range.end);
  return src.slice(s as i64, e as i64);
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
    assert(false, `bad codeAction json: ${e.message}`);
    return [];
  }
}

function checkTypoAndFix(
  name: string,
  src: string,
  typo: string,
  expectedSuggestion: string,
  expectedFixedSnippet: string,
): void {
  const dir = scratch(`misspelled-field-${name}-`);
  try {
    const file = writeDoc(dir, "main.fsh", src);
    const uri = pathToFileURL(file).href;
    const diags = diagnoseDoc(file, src);
    assert(
      diags.length === 1,
      `${name}: expected 1 diagnostic, got ${diags.length}: ${diags.map((x) => x.message ?? "").join("; ")}`,
    );
    const d: Ref<DiagJson> = diags[0]!;
    assert(d.code === "E0101", `${name}: expected E0101, got ${d.code ?? ""}`);
    const msg = d.message ?? "";
    assert(
      msg.includes(`'${typo}'`) &&
        msg.includes(`did you mean '${expectedSuggestion}'?`),
      `${name}: unexpected diagnostic message: ${msg}`,
    );
    const spanned = sliceRange(src, d.range);
    assert(
      spanned === typo,
      `${name}: expected span '${typo}', got '${spanned}'`,
    );

    let server = new Server();
    openDoc(server, uri, src);
    const actions = codeActionsAt(server, uri, d.range.clone());
    assert(
      actions.length >= 1,
      `${name}: expected quickfix code action at '${typo}', got none`,
    );
    const fix: Ref<CodeActionJson> = actions[0]!;
    assert(
      fix.kind === "quickfix",
      `${name}: expected quickfix kind, got ${fix.kind ?? ""}`,
    );
    const changes = fix.edit?.changes?.clone();
    assert(changes !== undefined, `${name}: expected edit.changes`);
    const edits = changes![uri] ?? [];
    assert(edits.length === 1, `${name}: expected 1 edit, got ${edits.length}`);
    const fixed = applyEdits(src, edits);
    assert(
      fixed.includes(expectedFixedSnippet),
      `${name}: expected fixed source to contain '${expectedFixedSnippet}', got:\n${fixed}`,
    );

    const fixedPath = writeDoc(dir, "fixed.fsh", fixed);
    const afterDiags = diagnoseDoc(fixedPath, fixed);
    assert(
      afterDiags.length === 0,
      `${name}: expected fixed code to check cleanly, got: ${afterDiags.map((x) => x.message ?? "").join("; ")}`,
    );
  } finally {
    removed(dir);
  }
}

test("misspelled field in const initializer points at key and quick-fixes", () => {
  const src = [
    "type User = { name: string; email: string };",
    "function main() {",
    '  const u: User = { name: "a", emial: "b" };',
    "  console.log(u.name);",
    "}",
  ].join("\n");
  checkTypoAndFix("const", src, "emial", "email", 'email: "b"');
});

test("misspelled field in function argument points at key and quick-fixes", () => {
  const src = [
    "type User = { name: string; email: string };",
    "function greet(u: User) { console.log(u.name); }",
    "function main() {",
    '  greet({ name: "a", emial: "b" });',
    "}",
  ].join("\n");
  checkTypoAndFix("arg", src, "emial", "email", 'email: "b"');
});

test("misspelled field in return statement points at key and quick-fixes", () => {
  const src = [
    "type User = { name: string; email: string };",
    "function makeUser(): User {",
    '  return { name: "a", emial: "b" };',
    "}",
    "function main() { console.log(makeUser().name); }",
  ].join("\n");
  checkTypoAndFix("return", src, "emial", "email", 'email: "b"');
});

test("misspelled field in nested object literal points at key and quick-fixes", () => {
  const src = [
    "type User = { name: string; email: string };",
    "type Wrapper = { user: User };",
    "function main() {",
    '  const w: Wrapper = { user: { name: "a", emial: "b" } };',
    "  console.log(w.user.name);",
    "}",
  ].join("\n");
  checkTypoAndFix("nested", src, "emial", "email", 'email: "b"');
});

test("misspelled field in array element object literal points at key and quick-fixes", () => {
  const src = [
    "type User = { name: string; email: string };",
    "function main() {",
    '  const users: User[] = [{ name: "a", emial: "b" }];',
    "  console.log(users.length);",
    "}",
  ].join("\n");
  checkTypoAndFix("array-elem", src, "emial", "email", 'email: "b"');
});

test("misspelled optional field points at key and quick-fixes", () => {
  const src = [
    "type User = { name: string; email: string; phone?: string };",
    "function main() {",
    '  const u: User = { name: "a", email: "b", phnoe: "123" };',
    "  console.log(u.name);",
    "}",
  ].join("\n");
  checkTypoAndFix("optional", src, "phnoe", "phone", 'phone: "123"');
});

test("misspelled field against interface points at key and quick-fixes", () => {
  const src = [
    "interface User { name: string; email: string; }",
    "function main() {",
    '  const u: User = { name: "a", emial: "b" };',
    "  console.log(u.name);",
    "}",
  ].join("\n");
  checkTypoAndFix("interface", src, "emial", "email", 'email: "b"');
});

test("shorthand misspelled field rewrites to 'email: emial' without breaking variable reference", () => {
  const src = [
    "type User = { name: string; email: string };",
    "function main() {",
    '  const emial = "b";',
    '  const u: User = { name: "a", emial };',
    "  console.log(u.email);",
    "}",
  ].join("\n");
  checkTypoAndFix("shorthand", src, "emial", "email", "email: emial");
});

test("unexpected and missing fields with no near match list both by name and point at unexpected key", () => {
  const dir = scratch("misspelled-field-no-near-");
  try {
    const src = [
      "type User = { name: string; email: string };",
      "function main() {",
      '  const u: User = { name: "a", bogus: 1 };',
      "  console.log(u.name);",
      "}",
    ].join("\n");
    const file = writeDoc(dir, "main.fsh", src);
    const diags = diagnoseDoc(file, src);
    assert(diags.length === 1, `expected 1 diagnostic, got ${diags.length}`);
    const d: Ref<DiagJson> = diags[0]!;
    assert(d.code === "E0101", `expected E0101, got ${d.code ?? ""}`);
    const msg = d.message ?? "";
    assert(
      msg.includes("missing 'email'") && msg.includes("unexpected 'bogus'"),
      `expected missing 'email' and unexpected 'bogus' in: ${msg}`,
    );
    assert(
      !msg.includes("did you mean"),
      `expected no 'did you mean' for unrelated field: ${msg}`,
    );
    const spanned = sliceRange(src, d.range);
    assert(spanned === "bogus", `expected span 'bogus', got '${spanned}'`);
  } finally {
    removed(dir);
  }
});

test("missing-only fields list all missing required fields by name", () => {
  const dir = scratch("misspelled-field-missing-only-");
  try {
    const src = [
      "type User = { name: string; email: string; age: i64 };",
      "function main() {",
      '  const u: User = { name: "a" };',
      "  console.log(u.name);",
      "}",
    ].join("\n");
    const file = writeDoc(dir, "main.fsh", src);
    const diags = diagnoseDoc(file, src);
    assert(diags.length === 1, `expected 1 diagnostic, got ${diags.length}`);
    const d: Ref<DiagJson> = diags[0]!;
    assert(d.code === "E0101", `expected E0101, got ${d.code ?? ""}`);
    const msg = d.message ?? "";
    assert(
      msg.includes("missing 'email', 'age'") ||
        (msg.includes("'email'") && msg.includes("'age'")),
      `expected missing 'email' and 'age' in: ${msg}`,
    );
    assert(
      !msg.includes("unexpected"),
      `expected no 'unexpected' when only fields are missing: ${msg}`,
    );
  } finally {
    removed(dir);
  }
});

test("excess typo near an already-written field does not suggest a duplicate property", () => {
  const dir = scratch("misspelled-field-no-dup-excess-");
  try {
    const src = [
      "type User = { name: string; email: string };",
      "function main() {",
      '  const u: User = { name: "a", email: "b", emial: "c" };',
      "  console.log(u.name);",
      "}",
    ].join("\n");
    const file = writeDoc(dir, "main.fsh", src);
    const uri = pathToFileURL(file).href;
    const diags = diagnoseDoc(file, src);
    assert(diags.length === 1, `expected 1 diagnostic, got ${diags.length}`);
    const d: Ref<DiagJson> = diags[0]!;
    assert(d.code === "E0101", `expected E0101, got ${d.code ?? ""}`);
    const msg = d.message ?? "";
    assert(
      !msg.includes("did you mean"),
      `expected no duplicate-property suggestion in: ${msg}`,
    );
    let server = new Server();
    openDoc(server, uri, src);
    const actions = codeActionsAt(server, uri, d.range.clone());
    const editActions = actions.filter((a) => a.edit !== undefined);
    assert(
      editActions.length === 0,
      `expected no quickfix edit that would create a duplicate property, got: ${JSON.stringify(editActions)}`,
    );
  } finally {
    removed(dir);
  }
});

test("missing field with typo near an already-written field lists missing and unexpected without suggesting duplicate", () => {
  const dir = scratch("misspelled-field-no-dup-missing-");
  try {
    const src = [
      "type User = { name: string; email: string };",
      "function main() {",
      '  const u: User = { email: "a", emial: "b" };',
      "  console.log(u.email);",
      "}",
    ].join("\n");
    const file = writeDoc(dir, "main.fsh", src);
    const uri = pathToFileURL(file).href;
    const diags = diagnoseDoc(file, src);
    assert(diags.length === 1, `expected 1 diagnostic, got ${diags.length}`);
    const d: Ref<DiagJson> = diags[0]!;
    assert(d.code === "E0101", `expected E0101, got ${d.code ?? ""}`);
    const msg = d.message ?? "";
    assert(
      msg.includes("missing 'name'") && msg.includes("unexpected 'emial'"),
      `expected missing 'name' and unexpected 'emial' in: ${msg}`,
    );
    assert(
      !msg.includes("did you mean"),
      `expected no duplicate-property suggestion in: ${msg}`,
    );
    const spanned = sliceRange(src, d.range);
    assert(spanned === "emial", `expected span 'emial', got '${spanned}'`);
    let server = new Server();
    openDoc(server, uri, src);
    const actions = codeActionsAt(server, uri, d.range.clone());
    const editActions = actions.filter((a) => a.edit !== undefined);
    assert(
      editActions.length === 0,
      `expected no quickfix edit that would create a duplicate property, got: ${JSON.stringify(editActions)}`,
    );
  } finally {
    removed(dir);
  }
});
