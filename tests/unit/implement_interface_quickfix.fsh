// LSP quick fix tests for implementing missing interface members on a class.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { pathToFileURL } from "std:url";
import { cachedSession } from "../../src/mathlib.fsh";
import { diagnose, Server, type Params } from "../../src/lsp.fsh";
import { fishcPath, removed, same, scratch } from "./support.fsh";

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

function openDoc(server: Mut<Server>, uri: string, text: string): void {
  server.notifications = [];
  const params: Params = { textDocument: { uri, text } };
  try {
    server.notified("textDocument/didOpen", params);
  } catch (e) {
    assert(false, `didOpen failed: ${e.message}`);
  }
}

function spot(src: string, needle: string): Range {
  const at = src.indexOf(needle);
  assert(at >= 0, `needle not found: ${needle}`);
  const startOff = at as usize;
  const endOff = startOff + needle.length;
  return { start: posAt(src, startOff), end: posAt(src, endOff) };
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

function findImplementFix(actions: Ref<CodeActionJson[]>): CodeActionJson {
  for (const a of actions) {
    if (
      a.kind === "quickfix" &&
      a.title.startsWith("Implement missing members of ")
    )
      return a.clone();
  }
  assert(false, "expected an 'Implement missing members of ...' quickfix");
  return { title: "" };
}

function editsFor(fix: Ref<CodeActionJson>, uri: string): TextEditJson[] {
  assert(
    fix.edit !== undefined && fix.edit!.changes !== undefined,
    "expected workspace edit",
  );
  const changes: Ref<Record<string, TextEditJson[]>> = fix.edit!.changes!;
  const found = changes[uri];
  assert(found !== undefined, "expected edits for uri");
  return found!.clone();
}

function assertChecksCleanly(dir: string, name: string, edited: string): void {
  const path = writeDoc(dir, name, edited);
  let open = new Map<string, string>();
  open.set(path, edited);
  try {
    const found = diagnose(cachedSession(), path, edited, open, undefined);
    const errors = found.diagnostics.filter((d) => d.severity === 1);
    assert(
      errors.length === 0,
      `expected 0 errors after applying quickfix, got: ${errors.map((e) => e.message).join("; ")}`,
    );
  } catch (e) {
    assert(false, `diagnose threw: ${e.message}`);
  }
  const checked = spawnSync(fishcPath(), ["check", path]);
  assert(
    checked.status === 0,
    `fishc check failed:\n${checked.stderr}\n--- source ---\n${edited}`,
  );
}

test("generic interface quick fix substitutes type arguments, preserves Ref/Mut/async/throws, and checks cleanly", () => {
  const dir = scratch("fishc-implfix-");
  const src = [
    "class RepoError extends Error {}",
    "class User {",
    "  id: i64;",
    "  constructor(id: i64) {",
    "    this.id = id;",
    "  }",
    "}",
    "interface Repository<T> {",
    "  readonly table: string;",
    "  find(this: Ref<this>, key: Ref<string>): T throws RepoError;",
    "  save(this: Mut<this>, item: Mut<T>): void;",
    "  fetch(id: i64): Promise<T>;",
    "  batch(first: T, label?: string, ...rest: T[]): T[];",
    "  static empty(): this;",
    "}",
    "class UserRepo implements Repository<User> {",
    "}",
    "function main() {",
    "  const _u = new User(1);",
    "}",
    "",
  ].join("\n");
  const path = writeDoc(dir, "repo.fsh", src);
  const uri = pathToFileURL(path).href;
  let server = new Server();
  openDoc(server, uri, src);

  const actions = codeActionsAt(server, uri, spot(src, "Repository<User>"));
  const fix = findImplementFix(actions);
  same(
    fix.title,
    "Implement missing members of Repository<User>",
    "quickfix title",
  );
  assert(fix.isPreferred === true, "quickfix isPreferred");
  assert(
    fix.diagnostics !== undefined &&
      fix.diagnostics!.length === 1 &&
      fix.diagnostics![0]!.code === "E0702",
    "quickfix attached to E0702 diagnostic",
  );
  const edits = editsFor(fix, uri);
  assert(edits.length === 1, "single text edit");
  const edited = applyEdits(src, edits);

  assert(
    edited.includes("  readonly table: string = todo();"),
    `expected readonly field:\n${edited}`,
  );
  assert(
    edited.includes(
      "  find(this: Ref<this>, key: Ref<string>): User throws RepoError {\n    todo();\n  }",
    ),
    `expected Ref receiver, Ref param, substituted return, and throws:\n${edited}`,
  );
  assert(
    edited.includes(
      "  save(this: Mut<this>, item: Mut<User>): void {\n    todo();\n  }",
    ),
    `expected Mut receiver and Mut param:\n${edited}`,
  );
  assert(
    edited.includes("  async fetch(id: i64): Promise<User> {\n    todo();\n  }"),
    `expected async Promise method:\n${edited}`,
  );
  assert(
    edited.includes(
      "  batch(first: User, label?: string, ...rest: User[]): User[] {\n    todo();\n  }",
    ),
    `expected optional and rest params:\n${edited}`,
  );
  assert(
    edited.includes("  static empty(): UserRepo {\n    todo();\n  }"),
    `expected static method with this substituted to class:\n${edited}`,
  );

  assertChecksCleanly(dir, "repo.fsh", edited);
  removed(dir);
});

test("missing getters, fields, setter-backed property, and partial implementation do not duplicate existing members", () => {
  const dir = scratch("fishc-implfix-");
  const src = [
    "interface Widget {",
    "  id: i64;",
    "  title: string;",
    "  count: i64;",
    "  get label(): string;",
    "  render(this: Ref<this>): string;",
    "  reset(this: Mut<this>): void;",
    "}",
    "class Button implements Widget {",
    "  id: i64 = 1;",
    "  _count: i64 = 0;",
    "  set count(value: i64) {",
    "    this._count = value;",
    "  }",
    "  render(this: Ref<this>): string {",
    '    return "btn";',
    "  }",
    "}",
    "function main() {}",
    "",
  ].join("\n");
  const path = writeDoc(dir, "widget.fsh", src);
  const uri = pathToFileURL(path).href;
  let server = new Server();
  openDoc(server, uri, src);

  const actions = codeActionsAt(server, uri, spot(src, "implements Widget"));
  const fix = findImplementFix(actions);
  same(fix.title, "Implement missing members of Widget", "quickfix title");
  const edits = editsFor(fix, uri);
  assert(edits.length === 1, "single text edit");
  const edited = applyEdits(src, edits);

  // Existing members must not be duplicated.
  assert(
    edited.split("id: i64").length - 1 === 2,
    "id field appears once in interface and once in class",
  );
  assert(
    edited.split("render(this: Ref<this>): string").length - 1 === 2,
    "render method appears once in interface and once in class",
  );
  // Missing members are generated cleanly.
  assert(
    edited.includes("  title: string = todo();"),
    `expected missing title field:\n${edited}`,
  );
  assert(
    edited.includes("  get count(): i64 {\n    todo();\n  }"),
    `expected getter for setter-backed count property:\n${edited}`,
  );
  assert(
    edited.includes("  get label(): string {\n    todo();\n  }"),
    `expected missing getter label:\n${edited}`,
  );
  assert(
    edited.includes("  reset(this: Mut<this>): void {\n    todo();\n  }"),
    `expected missing mutating method reset:\n${edited}`,
  );

  assertChecksCleanly(dir, "widget.fsh", edited);
  removed(dir);
});

test("single-line empty class expands cleanly with file indentation and four-space style is preserved", () => {
  const dir = scratch("fishc-implfix-");
  const src = [
    "interface Greeter {",
    "    greet(name: Ref<string>): string;",
    "}",
    "class Hello implements Greeter {}",
    "function main() {}",
    "",
  ].join("\n");
  const path = writeDoc(dir, "hello.fsh", src);
  const uri = pathToFileURL(path).href;
  let server = new Server();
  openDoc(server, uri, src);

  const actions = codeActionsAt(server, uri, spot(src, "Greeter {}"));
  const fix = findImplementFix(actions);
  const edits = editsFor(fix, uri);
  assert(edits.length === 1, "single text edit");
  const edited = applyEdits(src, edits);

  assert(
    edited.includes(
      "class Hello implements Greeter {\n    greet(name: Ref<string>): string {\n        todo();\n    }\n}",
    ),
    `expected 4-space indented expansion:\n${edited}`,
  );
  assertChecksCleanly(dir, "hello.fsh", edited);
  removed(dir);
});

test("no implement quick fix is offered when all members exist and only a signature mismatches", () => {
  const dir = scratch("fishc-implfix-");
  const src = [
    "interface Counter {",
    "  value(): i64;",
    "}",
    "class BadCounter implements Counter {",
    "  value(): string {",
    '    return "bad";',
    "  }",
    "}",
    "function main() {}",
    "",
  ].join("\n");
  const path = writeDoc(dir, "mismatch.fsh", src);
  const uri = pathToFileURL(path).href;
  let server = new Server();
  openDoc(server, uri, src);

  const actions = codeActionsAt(server, uri, spot(src, "implements Counter"));
  const hasImpl = actions.some(
    (a) =>
      a.kind === "quickfix" &&
      a.title.startsWith("Implement missing members of "),
  );
  assert(!hasImpl, "should not offer empty implement quickfix on type mismatch");
  removed(dir);
});
