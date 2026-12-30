// Checking documents and splitting frames in process, through the compiler's own functions, and
// `fishc lsp` itself as the native fishc. A Fish child's output comes whole once it ends, while the
// server is driven message by message, so each server test builds a Fish driver that starts `fishc
// lsp` behind two named pipes, speaks the protocol to it, and prints what it saw once done: one fact
// per line, a name, a tab and a JSON string. Objects in a fact are written with their keys sorted,
// so the expected JSON below is written that way too.
import { spawnSync } from "std:child_process";
import { mkdirSync, readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { pathToFileURL } from "std:url";
import { newCompilation } from "../../src/compilation.fsh";
import { compiledOf } from "../../src/emit.fsh";
import { CompileError } from "../../src/diag.fsh";
import { type Kept } from "../../src/incremental.fsh";
import {
  diagnose,
  docAt,
  foldingRanges,
  frames,
  links,
  migrationDiagnostics,
  outline,
  packageDiagnostics,
  selectionRanges,
  workspaceSymbols,
} from "../../src/lsp.fsh";
import { analyze } from "../../src/main.fsh";
import { load } from "../../src/modules.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import {
  built,
  fishc,
  fishcPath,
  removed,
  same,
  scratch,
  text,
} from "./support.fsh";

// A file in the test's directory holding `src`, as an editor's file would be on disk.
function file(dir: string, name: string, src: string): string {
  const path = join(dir, name);
  try {
    writeFileSync(path, src);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
  return path;
}

function made(path: string): void {
  try {
    mkdirSync(path, { recursive: true });
  } catch (e) {
    assert(false, `can't make ${path}: ${e.message}`);
  }
}

test("a file without main is checked as a module", () => {
  const dir = scratch("fishc-lsp-");
  const src =
    "export class Oops { code: i64 = 1 }\nexport function f(n: i64): i64 throws Oops {\n  if (n < 0) throw new Oops();\n  return n;\n}\n";
  try {
    const { checked } = analyze(
      cachedSession(),
      src,
      file(dir, "module.fsh", src),
    );
    assert(
      compiledOf(checked).some((i) => i.symbol === "f"),
      "no instance of f",
    );
  } catch (e) {
    assert(false, e.message);
  }
  removed(dir);
});

// One of the server's checks of the document at `path`, from the last one.
function diagnosed(
  path: string,
  text: string,
  open: Map<string, string>,
  kept: Kept | undefined,
): { warnings: usize; checks: usize; kept: Kept | undefined } throws Error {
  try {
    let found = diagnose(cachedSession(), path, text, open, kept);
    const warnings = found.diagnostics.length;
    let checks: usize = 0;
    if (found.kept !== undefined)
      checks = found.kept!.checked.tables.counts.checks;
    return { warnings, checks, kept: found.kept };
  } catch (e) {
    throw new Error(`the check failed: ${(e as { message: string }).message}`);
  }
}

test(
  "a document checked again from the last check checks nothing again, and after an edit only the body that changed",
  () => {
    const dir = scratch("fishc-lsp-kept-");
    const lib = "export function twice(n: i64): i64 { return n * 2; }\n";
    const src =
      'import { twice } from "./lib.fsh";\n\nfunction main() {\n  console.log(twice(21));\n}\n';
    const libPath = file(dir, "lib.fsh", lib);
    const path = file(dir, "main.fsh", src);
    let open = new Map<string, string>();
    open.set(path, src);
    open.set(libPath, lib);
    let first = diagnosed(path, src, open.clone(), undefined);
    assert(
      first.warnings === 0,
      `the first check gave ${first.warnings} diagnostic(s)`,
    );
    assert(first.checks > 0, "the first check checked nothing");
    let second = diagnosed(path, src, open.clone(), first.kept);
    assert(
      second.checks === first.checks,
      `the second check checked ${second.checks - first.checks} instances again`,
    );
    // An unsaved edit to the imported file: only that body and what reads it are checked again, and
    // its unused local is reported, though the file on disk still has none.
    let edited = new Map<string, string>();
    edited.set(path, src);
    edited.set(
      libPath,
      "export function twice(n: i64): i64 { const spare = n; return n * 2; }\n",
    );
    let third = diagnosed(path, src, edited, second.kept);
    assert(
      third.checks > second.checks,
      "the check after an unsaved edit checked nothing again",
    );
    assert(
      third.checks < second.checks * 2,
      `the check after an edit checked ${third.checks - second.checks} instances, which is not only what changed`,
    );
    removed(dir);
  },
  { timeout: 120_000 },
);

// The diagnostics a check of the program at `entry` gives the file at `path`, as codes, or why there
// are none.
function codesIn(
  entry: string,
  open: Map<string, string>,
  path: string,
): string {
  try {
    const found = packageDiagnostics(cachedSession(), entry, open, undefined);
    const ds = found.files.get(pathToFileURL(path).href);
    if (ds === undefined) return "(not read)";
    return ds.map((d) => `${d.code}@${d.range.start.line}`).join(" ");
  } catch (e) {
    return `(failed: ${(e as { message: string }).message})`;
  }
}

test(
  "a package's check gives each file it read the problems found in it, unsaved text included",
  () => {
    const dir = scratch("fishc-lsp-package-");
    const lib =
      "export function twice(n: i64): i64 {\n  const spare = n;\n  return n * 2;\n}\n";
    const src =
      'import { twice } from "./lib.fsh";\n\nfunction main() {\n  console.log(twice(21));\n}\n';
    const libPath = file(dir, "lib.fsh", lib);
    const path = file(dir, "main.fsh", src);
    same(
      codesIn(path, new Map<string, string>(), libPath),
      "W0001@1",
      "the imported file's warning",
    );
    same(
      codesIn(path, new Map<string, string>(), path),
      "",
      "the entry's diagnostics",
    );
    // An unsaved edit making the imported file fail: its error is in it, and the entry is clean.
    let open = new Map<string, string>();
    open.set(
      libPath,
      "export function twice(n: i64): i64 {\n  return true;\n}\n",
    );
    same(
      codesIn(path, open.clone(), path),
      "",
      "the entry's diagnostics after the edit",
    );
    assert(
      codesIn(path, open, libPath).endsWith("@1"),
      "the imported file's error is not on its line",
    );
    removed(dir);
  },
  { timeout: 120_000 },
);

// The source an analysis of `src` is refused at, or what else happened.
function refusedAt(src: string, path: string): string {
  try {
    analyze(cachedSession(), src, path);
    return "(checked)";
  } catch (e) {
    if (e instanceof CompileError)
      return src.slice(e.start as i64, e.end as i64);
    return `(not a CompileError: ${e.message})`;
  }
}

// Each migration hint for `src` as a `.ts` file named `name`, as its code, source and severity
// and the line it starts on, sorted.
function portingHints(dir: string, name: string, src: string): string {
  let found: string[] = [];
  for (const d of migrationDiagnostics(file(dir, name, src), src))
    found.push(`${d.code} ${d.source} ${d.severity} ${d.range.start.line}`);
  found.sort();
  return found.join("\n");
}

test("a .ts file's migration hints are the lint's hits and the survey's other findings, each at its line", () => {
  const dir = scratch("fishc-lsp-");
  const src =
    'export function f(n: number) {\n  var m = n;\n  if (m == 1) eval("m");\n  return JSON.stringify(m, (k, v) => v);\n}\n';
  const got = portingHints(dir, "port.ts", src).split("\n");
  for (const want of [
    "A1 fish lint 3 1",
    "A3 fish lint 3 2",
    "R1 fish lint 2 2",
    "json fish survey 2 3",
  ])
    assert(got.includes(want), `expected ${want} among:\n${got.join("\n")}`);
  same(
    portingHints(dir, "quiet.ts", "export const n = 1;\n"),
    "",
    "a file with nothing to change",
  );
  same(
    portingHints(dir, "types.d.ts", "declare var x: number;\n"),
    "",
    "a declaration file",
  );
  same(
    portingHints(dir, "broken.ts", "export const = ;\n").split(" ")[2]!,
    "1",
    "an unparsable file's error severity",
  );
  removed(dir);
});

test("a suppression comment turns a lint hint off in the editor as it does for fishc lint", () => {
  const dir = scratch("fishc-lsp-");
  const src =
    "export function f(n: number): boolean {\n  // fish-ignore-next-line A3\n  return n == 1;\n}\n";
  same(portingHints(dir, "quiet.ts", src), "", "the hints with A3 turned off");
  removed(dir);
});

test("a type error is thrown at its span", () => {
  const dir = scratch("fishc-lsp-");
  const src = "function main() {\n  const n: i64 = true;\n}\n";
  same(refusedAt(src, file(dir, "bad.fsh", src)), "true", "the error's span");
  removed(dir);
});

test("a type error inside a test block is reported, though a build leaves the block out", () => {
  const dir = scratch("fishc-lsp-");
  const src =
    'function main() {}\ntest("adds", () => {\n  const n: i64 = "two";\n});\n';
  same(
    refusedAt(src, file(dir, "tested.fsh", src)),
    '"two"',
    "the error's span",
  );
  same(
    refusedAt(
      'function main() {}\ntest("adds", () => {\n  assert(1 + 1 === 2);\n});\n',
      file(dir, "passing.fsh", ""),
    ),
    "(checked)",
    "the passing test block",
  );
  removed(dir);
});

test("a document's syntax errors are each reported, with what checking the rest of it finds", () => {
  const dir = scratch("fishc-lsp-");
  const src =
    'function a(): void {\n  let x = ;\n}\nfunction b(): i64 {\n  return "s";\n}\nfunction c(): void {\n  const y = 1 "a";\n}\n';
  const path = file(dir, "editing.fsh", src);
  let found: string[] = [];
  try {
    const diagnosed = diagnose(
      cachedSession(),
      path,
      src,
      new Map<string, string>(),
      undefined,
    );
    for (const d of diagnosed.diagnostics)
      found.push(`${d.range.start.line + 1}: ${d.message}`);
  } catch (e) {
    assert(false, e.message);
  }
  found.sort();
  same(
    found.join("\n"),
    "2: expected an expression, found ';'\n5: type '\"s\"' is not assignable to return type 'i64'\n8: expected ';', found a string literal",
    "the diagnostics",
  );
  removed(dir);
});

test("imported files are read through the reader given", () => {
  const dir = scratch("fishc-lsp-");
  file(dir, "lib.fsh", "export function two(): i64 { return 2; }\n");
  const src =
    'import { three } from "./lib.fsh";\nfunction main() { print(three()); }\n';
  const read = (path: string): string | undefined =>
    path.endsWith("lib.fsh")
      ? "export function three(): i64 { return 3; }\n"
      : "";
  try {
    let compilation = newCompilation(cachedSession());
    const loaded = load(compilation, file(dir, "reader.fsh", src), src, read);
    assert(
      loaded.sources.some(
        (s) => s.src === "export function three(): i64 { return 3; }\n",
      ),
      "lib.fsh wasn't read through the reader",
    );
  } catch (e) {
    assert(false, `loading: ${e.message}`);
  }
  try {
    analyze(cachedSession(), src, join(dir, "reader.fsh"), read);
  } catch (e) {
    assert(false, `checking: ${e.message}`);
  }
  removed(dir);
});

function frame(body: string): string {
  return `Content-Length: ${Buffer.byteLength(body)}\r\n\r\n${body}`;
}

test("frames are split by their byte lengths, and a partial one waits", () => {
  const both = Buffer.from(
    frame('{"a":"é"}') + frame('{"b":2}') + 'Content-Length: 7\r\n\r\n{"c"',
  );
  const { bodies, rest } = frames(both);
  assert(
    bodies === ['{"a":"é"}', '{"b":2}'],
    `the bodies: ${JSON.stringify(bodies)}`,
  );
  const next = frames(Buffer.concat([rest, Buffer.from(":3}")])).bodies;
  assert(
    next === ['{"c":3}'],
    `the bodies after the rest: ${JSON.stringify(next)}`,
  );
});

test("functions, classes, match arms and an import group fold, each keeping its closing bracket in sight", () => {
  const src =
    'import { a } from "./a.fsh";\nimport {\n  b,\n} from "./b.fsh";\n\nclass Box {\n  n: i64;\n  constructor() {\n    this.n = 1;\n  }\n}\n\nfunction sign(n: i64): i64 {\n  return match (n) {\n    case 0 => {\n      return 0;\n    },\n    case _ => 1,\n  };\n}\n';
  same(
    foldingRanges(src),
    '[{"startLine":0,"endLine":3,"kind":"imports"},{"startLine":5,"endLine":9},{"startLine":7,"endLine":8},{"startLine":12,"endLine":18},{"startLine":14,"endLine":15}]',
    "the folding ranges",
  );
  same(
    foldingRanges("function main() {\n  print(1);\n"),
    "null",
    "the folding ranges of a document that doesn't parse",
  );
});

test("a selection grows from the node at the cursor through each node holding it to the whole document", () => {
  const src = "function f() {\n  return 1 + 2;\n}\n";
  // An object's fields are stringified in the order its type declares them.
  const range = (a: string, b: string): string => `{"start":${a},"end":${b}}`;
  const pos = (line: i64, character: i64): string =>
    `{"line":${line},"character":${character}}`;
  const document = `{"range":${range(pos(0, 0), pos(3, 0))}}`;
  const fn = `{"range":${range(pos(0, 0), pos(2, 1))},"parent":${document}}`;
  const ret = `{"range":${range(pos(1, 2), pos(1, 14))},"parent":${fn}}`;
  const sum = `{"range":${range(pos(1, 9), pos(1, 14))},"parent":${ret}}`;
  const one = `{"range":${range(pos(1, 9), pos(1, 10))},"parent":${sum}}`;
  same(
    selectionRanges(src, [
      { line: 1, character: 9 },
      { line: 3, character: 0 },
    ]),
    `[${one},${document}]`,
    "the selection ranges",
  );
  same(
    selectionRanges("function f( {", [{ line: 0, character: 0 }]),
    "null",
    "the selection ranges of a document that doesn't parse",
  );
});

// What every driver starts with: a running `fishc lsp` and the messages it has sent, the JSON it
// reads them as, and the requests and notifications the tests send.
function prelude(): string {
  return String.raw`import { open, FileHandle } from "node:fs/promises";
import { spawnSync } from "node:child_process";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import type { Subprocess } from "bun";

// A JSON value with its objects' keys sorted, so two runs print it alike.
export function canon(v: Ref<Json>): string {
  if (v === null) return "null";
  if (typeof v === "boolean") return v ? "true" : "false";
  if (typeof v === "number") return String(v);
  if (typeof v === "string") return JSON.stringify(v);
  if (Array.isArray(v)) {
    let parts: string[] = [];
    for (const x of v) parts.push(canon(x));
    return "[" + parts.join(",") + "]";
  }
  let keys: string[] = [];
  for (const k of v.keys()) keys.push(k);
  keys.sort();
  let parts: string[] = [];
  for (const k of keys) parts.push(JSON.stringify(k) + ":" + canon(v.get(k)!));
  return "{" + parts.join(",") + "}";
}

// The member 'key' of an object, or null for anything else or a key it lacks.
export function at(v: Ref<Json>, key: string): Json {
  if (v instanceof Map) {
    const got = v.get(key);
    if (got !== undefined) return got.clone();
  }
  return null;
}

// The element 'i' of an array, or null.
export function item(v: Ref<Json>, i: usize): Json {
  if (Array.isArray(v) && i < v.length) return v[i]!.clone();
  return null;
}

// The elements of an array, or none.
export function items(v: Ref<Json>): Json[] {
  let out: Json[] = [];
  if (Array.isArray(v)) for (const x of v) out.push(x.clone());
  return out;
}

// A value as a fact prints it: a string as it is, anything else as JSON.
export function shown(v: Ref<Json>): string {
  return typeof v === "string" ? v : canon(v);
}

export function has(v: Ref<Json>, key: string): boolean {
  return v instanceof Map && v.has(key);
}

export function frame(body: string): string {
  return "Content-Length: " + String(new TextEncoder().encode(body).length) + "\r\n\r\n" + body;
}

export function uriOf(path: string): string {
  return pathToFileURL(path).href;
}

// A running 'fishc lsp', spoken to through two named pipes, since a child's stdin can't be written
// while it runs, and the messages it has sent that nothing has taken yet.
class Server {
  child: Subprocess;
  toServer: FileHandle;
  fromServer: FileHandle;
  pending: u8[] = [];
  received: Json[] = [];
  ids: i64 = 0;

  constructor(child: Subprocess, toServer: FileHandle, fromServer: FileHandle) {
    this.child = child;
    this.toServer = toServer;
    this.fromServer = fromServer;
  }

  async raw(this: Mut<this>, text: string): Promise<void> throws IoError {
    await this.toServer.write(new TextEncoder().encode(text));
  }

  async notify(this: Mut<this>, method: string, params: string = "{}"): Promise<void> throws IoError {
    await this.raw(frame("{\"jsonrpc\":\"2.0\",\"method\":" + JSON.stringify(method) + ",\"params\":" + params + "}"));
  }

  async request(this: Mut<this>, method: string, params: string = "{}"): Promise<i64> throws IoError {
    this.ids += 1;
    const id = this.ids;
    await this.raw(frame("{\"jsonrpc\":\"2.0\",\"id\":" + String(id) + ",\"method\":" + JSON.stringify(method) + ",\"params\":" + params + "}"));
    return id;
  }

  // Takes whole frames out of what has arrived, parsing each body.
  private frames(this: Mut<this>): void throws JsonError {
    for (;;) {
      const text = new TextDecoder().decode(this.pending);
      const end = text.indexOf("\r\n\r\n");
      if (end < 0) return;
      const length = /content-length: *(\d+)/i.exec(text.slice(0, end));
      const start = new TextEncoder().encode(text.slice(0, end + 4)).length;
      if (length === null) {
        this.pending = this.pending.slice(start as i64);
        continue;
      }
      const size = (parseInt(length[1]!) ?? 0) as usize;
      if (this.pending.length < start + size) return;
      const body = new TextDecoder().decode(this.pending.slice(start as i64, (start + size) as i64));
      this.pending = this.pending.slice((start + size) as i64);
      this.received.push(JSON.parse(body));
    }
  }

  // The first message 'matches' holds for, dropping those before it, read as they arrive.
  async next(this: Mut<this>, matches: (m: Json) => boolean): Promise<Json> throws IoError | JsonError {
    for (;;) {
      for (let i: usize = 0; i < this.received.length; i++) {
        if (!matches(this.received[i]!.clone())) continue;
        const found = this.received[i]!.clone();
        this.received = this.received.slice((i + 1) as i64);
        return found;
      }
      let buffer: u8[] = new Array<u8>(65536).fill(0);
      const got = await this.fromServer.read(buffer);
      if (got.bytesRead === 0) throw new IoError("the server closed its output");
      for (const b of buffer.slice(0, got.bytesRead)) this.pending.push(b);
      this.frames();
    }
  }
}

// 'fishc lsp' started in 'dir', reading one named pipe and writing the other.
// With 'log', the server records its traffic there, as 'fishc lsp --log' does.
export async function server(fishc: string, dir: string, n: i64, log: string = ""): Promise<Server> throws IoError {
  const [inPipe, outPipe] = [join(dir, "lsp-in-" + String(n)), join(dir, "lsp-out-" + String(n))];
  const pipes = [inPipe.clone(), outPipe.clone()];
  const _made = await spawnBlocking(() => spawnSync("mkfifo", pipes));
  const logging = log === "" ? "" : " --log \"$4\"";
  const child = Bun.spawn(["sh", "-c", "exec env FISH_STUCK= \"$1\" lsp" + logging + " < \"$2\" > \"$3\"", "sh", fishc, inPipe, outPipe, log], { stdout: "ignore", stderr: "ignore" });
  const toServer = await open(inPipe, "w");
  const fromServer = await open(outPipe, "r");
  return new Server(child, toServer, fromServer);
}

export async function started(fishc: string, dir: string, n: i64): Promise<Server> throws IoError | JsonError {
  let s = await server(fishc, dir, n);
  const init = await s.request("initialize", "{\"capabilities\":{}}");
  const _done = await s.next(answering(init));
  await s.notify("initialized");
  return s;
}

// Whether a message answers the request 'id', or for 'id' -1, one that answers none.
export function answering(id: i64): (m: Json) => boolean {
  return (m) => has(m, "id") && canon(at(m, "id")) === (id < 0 ? "null" : String(id));
}

export function published(uri: string): (m: Json) => boolean {
  return (m) => at(m, "method") === "textDocument/publishDiagnostics" && at(at(m, "params"), "uri") === uri;
}

export function diagnostics(m: Ref<Json>): Json[] {
  return items(at(at(m, "params"), "diagnostics"));
}

export async function opened(s: Mut<Server>, uri: string, text: string): Promise<void> throws IoError {
  await s.notify("textDocument/didOpen", "{\"textDocument\":{\"uri\":" + JSON.stringify(uri) + ",\"languageId\":\"fish\",\"version\":1,\"text\":" + JSON.stringify(text) + "}}");
}

export async function changed(s: Mut<Server>, uri: string, version: i64, text: string): Promise<void> throws IoError {
  await s.notify("textDocument/didChange", "{\"textDocument\":{\"uri\":" + JSON.stringify(uri) + ",\"version\":" + String(version) + "},\"contentChanges\":[{\"text\":" + JSON.stringify(text) + "}]}");
}

// The result of the request 'method' at 'position' in the document at 'uri', with 'more' after it.
export async function asked(s: Mut<Server>, method: string, uri: string, position: string, more: string = ""): Promise<Json> throws IoError | JsonError {
  const id = await s.request(method, "{\"textDocument\":{\"uri\":" + JSON.stringify(uri) + "},\"position\":" + position + more + "}");
  const got = await s.next(answering(id));
  return at(got, "result");
}

// The starts of the ranges of the locations in 'v', as JSON.
export function starts(v: Ref<Json>): string {
  let out: string[] = [];
  for (const l of items(v)) out.push(canon(at(at(l, "range"), "start")));
  return "[" + out.join(",") + "]";
}

// Shuts the server down as the protocol asks and gives its exit code.
export async function finish(s: Mut<Server>): Promise<string> throws IoError {
  const _id = await s.request("shutdown");
  await s.notify("exit");
  await s.toServer.close();
  const code = await s.child.exited;
  return String(code);
}
`;
}

// The facts a driver whose body is `driver` printed, with `dir` the directory its files are in.
// `fishc` and `dir` are in scope there, and `facts`, which it fills; an error that stops it is the
// fact "error".
function run(dir: string, driver: string): string {
  const program = `${prelude()}
async function drive(fishc: string, dir: string, facts: Mut<Map<string, string>>): Promise<void> throws IoError | JsonError {
${driver}
}

async function main(): Promise<void> {
  let facts = new Map<string, string>();
  try {
    await drive(process.argv[2]!, process.argv[3]!, facts);
  } catch (e) {
    facts.set("error", e.message);
  }
  let lines: string[] = [];
  for (const [k, v] of facts) lines.push(k + "\\t" + JSON.stringify(v));
  console.log(lines.join("\\n"));
}
`;
  const out = built(dir, "drive", program);
  const ran = spawnSync(out, [fishcPath(), dir], { cwd: dir });
  return text(ran.stdout);
}

// The driver's fact `name`, failing the test when the driver stopped with an error.
function fact(facts: string, name: string): string {
  let found = "(no fact)";
  for (const l of facts.split("\n")) {
    const tab = l.indexOf("\t");
    if (tab < 0) continue;
    const key = l.slice(0, tab as i64);
    let value = "";
    try {
      value = JSON.parse<string>(l.slice((tab + 1) as i64));
    } catch (e) {
      assert(false, `an unreadable fact: ${l}`);
    }
    assert(key !== "error", `the driver failed: ${value}`);
    if (key === name) found = value;
  }
  return found;
}

function exited(facts: string, code: i64): void {
  same(fact(facts, "exit"), `${code}`, "the server's exit code");
}

test(
  "the server starts, refuses what it doesn't know, and shuts down",
  () => {
    const dir = scratch("fishc-lsp-");
    const r = run(
      dir,
      String.raw`let s = await server(fishc, dir, 0);
const init = await s.request("initialize", "{\"capabilities\":{}}");
const initialized = await s.next(answering(init));
facts.set("init", canon(at(initialized, "result")));
await s.notify("initialized");
await s.notify("$/somethingNew");
const unknown = await s.request("textDocument/somethingNew");
const refused = await s.next(answering(unknown));
facts.set("unknown", canon(at(at(refused, "error"), "code")));
await s.notify("textDocument/didChange", "{\"textDocument\":{\"uri\":\"file:///x.fsh\"}}");
const log = await s.next((m) => at(m, "method") === "window/logMessage");
facts.set("log", canon(at(at(log, "params"), "type")));
await s.raw(frame("{not json"));
const unreadable = await s.next(answering(-1));
facts.set("parse", canon(at(at(unreadable, "error"), "code")));
const shutdown = await s.request("shutdown");
const shut = await s.next(answering(shutdown));
facts.set("shutdown", canon(at(shut, "result")));
await s.notify("exit");
await s.toServer.close();
const code = await s.child.exited;
facts.set("exit", String(code));`,
    );
    same(
      fact(r, "init"),
      `{"capabilities":{"callHierarchyProvider":true,"codeActionProvider":{"codeActionKinds":["quickfix","refactor.extract","refactor.rewrite"],"resolveProvider":true},"codeLensProvider":{"resolveProvider":false},"completionProvider":{"triggerCharacters":["."]},"definitionProvider":true,"documentFormattingProvider":true,"documentHighlightProvider":true,"documentLinkProvider":{"resolveProvider":false},"documentRangeFormattingProvider":true,"documentSymbolProvider":true,"foldingRangeProvider":true,"hoverProvider":true,"implementationProvider":true,"inlayHintProvider":true,"referencesProvider":true,"renameProvider":true,"selectionRangeProvider":true,"semanticTokensProvider":{"full":true,"legend":{"tokenModifiers":["declaration","readonly","mutable","mutableBorrow"],"tokenTypes":["variable","parameter"]}},"signatureHelpProvider":{"triggerCharacters":["(",","]},"textDocumentSync":1,"typeDefinitionProvider":true,"typeHierarchyProvider":true,"workspace":{"fileOperations":{"willRename":{"filters":[{"pattern":{"glob":"**/*.fsh","matches":"file"},"scheme":"file"},{"pattern":{"glob":"**/*","matches":"folder"},"scheme":"file"}]}}},"workspaceSymbolProvider":true},"serverInfo":{"name":"fishc"}}`,
      "initialize's result",
    );
    same(fact(r, "unknown"), "-32601", "an unknown request's error code");
    same(fact(r, "log"), "1", "the logged message's type");
    same(fact(r, "parse"), "-32700", "unreadable JSON's error code");
    same(fact(r, "shutdown"), "null", "shutdown's result");
    exited(r, 0);
    removed(dir);
  },
  { timeout: 20_000 },
);

test(
  "exit without shutdown is a failure, as the protocol says",
  () => {
    const dir = scratch("fishc-lsp-");
    const r = run(
      dir,
      String.raw`let s = await server(fishc, dir, 0);
await s.notify("exit");
await s.toServer.close();
const code = await s.child.exited;
facts.set("exit", String(code));`,
    );
    exited(r, 1);
    removed(dir);
  },
  { timeout: 20_000 },
);

test(
  "a document's error is published at its place, and cleared when fixed or closed",
  () => {
    const dir = scratch("fishc-lsp-");
    const line = '  const _s: string = "😀"; const _n: i64 = true;';
    const src = `function main() {\n${line}\n}\n`;
    file(dir, "typo.fsh", src);
    const r = run(
      dir,
      `const src = ${JSON.stringify(src)};
const uri = uriOf(join(dir, "typo.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, src);
const first = await s.next(published(uri));
const found = diagnostics(first);
const d = item(at(at(first, "params"), "diagnostics"), 0);
const more: Json = found.slice(1);
facts.set("more", canon(more));
facts.set("range", canon(at(d, "range")));
facts.set("severity", shown(at(d, "severity")));
facts.set("code", shown(at(d, "code")));
facts.set("source", shown(at(d, "source")));
await changed(s, uri, 2, src.replace("true", "1"));
const fixed = await s.next(published(uri));
facts.set("fixed", canon(at(at(fixed, "params"), "diagnostics")));
await s.notify("textDocument/didClose", "{\\"textDocument\\":{\\"uri\\":" + JSON.stringify(uri) + "}}");
const closed = await s.next(published(uri));
facts.set("closed", canon(at(at(closed, "params"), "diagnostics")));
const code = await finish(s);
facts.set("exit", code);`,
    );
    const at = line.indexOf("true");
    same(fact(r, "more"), "[]", "the diagnostics after the first");
    same(
      fact(r, "range"),
      `{"end":{"character":${at + 4},"line":1},"start":{"character":${at},"line":1}}`,
      "the error's range",
    );
    same(fact(r, "severity"), "1", "the severity");
    same(fact(r, "code"), "E0101", "the code");
    same(fact(r, "source"), "fish", "the source");
    same(fact(r, "fixed"), "[]", "the diagnostics once fixed");
    same(fact(r, "closed"), "[]", "the diagnostics once closed");
    exited(r, 0);
    removed(dir);
  },
  { timeout: 20_000 },
);

test(
  "an open fish.toml's error is published at its span, cleared when fixed, and Fish's requests answer nothing for it",
  () => {
    const dir = scratch("fishc-lsp-");
    const src = '[package]\nname = "app"\nversion = "1.0"\n';
    // The manifest sits below the driver, which a broken one beside it would fail to build.
    made(join(dir, "app"));
    file(dir, "app/fish.toml", src);
    const r = run(
      dir,
      `const src = ${JSON.stringify(src)};
const uri = uriOf(join(dir, "app", "fish.toml"));
let s = await started(fishc, dir, 0);
await opened(s, uri, src);
const first = await s.next(published(uri));
const found = diagnostics(first);
const d = item(at(at(first, "params"), "diagnostics"), 0);
facts.set("count", String(found.length));
facts.set("line", shown(at(at(at(d, "range"), "start"), "line")));
facts.set("code", shown(at(d, "code")));
const id = await s.request("textDocument/formatting", "{\\"textDocument\\":{\\"uri\\":" + JSON.stringify(uri) + "},\\"options\\":{\\"tabSize\\":2,\\"insertSpaces\\":true}}");
const formatted = await s.next(answering(id));
facts.set("formatted", canon(at(formatted, "result")));
await changed(s, uri, 2, src.replace("1.0", "1.0.0"));
const fixed = await s.next(published(uri));
facts.set("fixed", canon(at(at(fixed, "params"), "diagnostics")));
await changed(s, uri, 3, src.replace("[package]", "[package]\\nnmae = \\"x\\"").replace("1.0", "1.0.0"));
const typo = await s.next(published(uri));
const t = item(at(at(typo, "params"), "diagnostics"), 0);
facts.set("typo", shown(at(at(at(t, "range"), "start"), "line")) + " " + shown(at(t, "code")));
const code = await finish(s);
facts.set("exit", code);`,
    );
    same(fact(r, "count"), "1", "the diagnostics published");
    same(fact(r, "line"), "2", "the version's line");
    same(fact(r, "code"), "E0905", "the code");
    same(fact(r, "formatted"), "null", "formatting the manifest");
    same(fact(r, "fixed"), "[]", "the diagnostics once fixed");
    same(fact(r, "typo"), "1 E0905", "a misspelled key at its line");
    exited(r, 0);
    removed(dir);
  },
  { timeout: 20_000 },
);

test(
  "each function's error in a document is published, in source order",
  () => {
    const dir = scratch("fishc-lsp-");
    const src =
      'function a(): i64 {\n  return "x";\n}\nfunction main() {\n  const _n: i64 = true;\n  console.log(a());\n}\n';
    file(dir, "several.fsh", src);
    const r = run(
      dir,
      `const src = ${JSON.stringify(src)};
const uri = uriOf(join(dir, "several.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, src);
const first = await s.next(published(uri));
let found: string[] = [];
for (const d of diagnostics(first)) found.push("[" + canon(at(d, "severity")) + "," + canon(at(d, "code")) + "," + canon(at(at(d, "range"), "start")) + "]");
facts.set("found", "[" + found.join(",") + "]");
const code = await finish(s);
facts.set("exit", code);`,
    );
    same(
      fact(r, "found"),
      `[[1,"E0101",{"character":9,"line":1}],[1,"E0101",{"character":18,"line":4}]]`,
      "the diagnostics",
    );
    exited(r, 0);
    removed(dir);
  },
  { timeout: 20_000 },
);

test(
  "a document's warnings are published with warning severity and unused or unreachable code tagged unnecessary, and an error replaces them",
  () => {
    const dir = scratch("fishc-lsp-");
    const src =
      "function main() {\n  const unused = 1;\n  return;\n  print(2);\n}\n";
    file(dir, "warned.fsh", src);
    const r = run(
      dir,
      `const src = ${JSON.stringify(src)};
const uri = uriOf(join(dir, "warned.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, src);
const first = await s.next(published(uri));
let found: string[] = [];
for (const d of diagnostics(first)) found.push("[" + canon(at(d, "severity")) + "," + canon(at(d, "code")) + "," + canon(at(d, "message")) + "," + canon(at(at(d, "range"), "start")) + "," + canon(at(d, "tags")) + "]");
facts.set("found", "[" + found.join(",") + "]");
await changed(s, uri, 2, src.replace("= 1", "= true + 1"));
const broken = await s.next(published(uri));
let severities: string[] = [];
for (const d of diagnostics(broken)) severities.push(canon(at(d, "severity")));
facts.set("broken", "[" + severities.join(",") + "]");
const code = await finish(s);
facts.set("exit", code);`,
    );
    same(
      fact(r, "found"),
      `[[2,"W0001","unused variable 'unused'; if it's intentional, name it '_unused'",{"character":8,"line":1},[1]],[2,"W0002","unreachable code after 'return'",{"character":2,"line":3},[1]]]`,
      "the warnings",
    );
    same(fact(r, "broken"), "[1]", "the severities once broken");
    exited(r, 0);
    removed(dir);
  },
  { timeout: 20_000 },
);

test(
  "a misspelled name's diagnostic suggests the near name",
  () => {
    const dir = scratch("fishc-lsp-");
    const src = "function main() {\n  const count = 1;\n  print(cont);\n}\n";
    file(dir, "suggest.fsh", src);
    const r = run(
      dir,
      `const src = ${JSON.stringify(src)};
const uri = uriOf(join(dir, "suggest.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, src);
const first = await s.next(published(uri));
const d = item(at(at(first, "params"), "diagnostics"), 0);
facts.set("message", shown(at(d, "message")));
facts.set("start", canon(at(at(d, "range"), "start")));
const code = await finish(s);
facts.set("exit", code);`,
    );
    same(
      fact(r, "message"),
      "cannot find name 'cont'; did you mean 'count'?",
      "the message",
    );
    same(fact(r, "start"), `{"character":8,"line":2}`, "where it starts");
    exited(r, 0);
    removed(dir);
  },
  { timeout: 20_000 },
);

test(
  "quick fixes rename an unused variable to start with '_' and replace a misspelled name",
  () => {
    const dir = scratch("fishc-lsp-");
    const unused = "function main() {\n  const unused = 1;\n  print(2);\n}\n";
    const misspelled =
      "function main() {\n  const count = 1;\n  print(cont);\n}\n";
    file(dir, "fixes.fsh", unused);
    const r = run(
      dir,
      `const uri = uriOf(join(dir, "fixes.fsh"));
function fixesAt(uri: string, line: i64): string {
  return "{\\"textDocument\\":{\\"uri\\":" + JSON.stringify(uri) + "},\\"range\\":{\\"start\\":{\\"line\\":" + String(line) + ",\\"character\\":0},\\"end\\":{\\"line\\":" + String(line) + ",\\"character\\":999}},\\"context\\":{\\"diagnostics\\":[]}}";
}
// A fix's title and its one edit.
function fixed(uri: string, v: Ref<Json>): string {
  let out: string[] = [];
  for (const a of items(v)) {
    if (shown(at(a, "kind")) !== "quickfix" || shown(at(a, "title")).startsWith("Explain ")) continue;
    const edits = at(at(at(a, "edit"), "changes"), uri);
    out.push(shown(at(a, "title")) + " " + shown(at(a, "kind")) + " " + canon(item(edits, 0)));
  }
  return out.join(" | ");
}
let s = await started(fishc, dir, 0);
await opened(s, uri, ${JSON.stringify(unused)});
await s.next(published(uri));
const rename = await s.request("textDocument/codeAction", fixesAt(uri, 1));
const renamed = await s.next(answering(rename));
facts.set("rename", fixed(uri, at(renamed, "result")));
const elsewhere = await s.request("textDocument/codeAction", fixesAt(uri, 2));
const none = await s.next(answering(elsewhere));
facts.set("elsewhere", fixed(uri, at(none, "result")));
await changed(s, uri, 2, ${JSON.stringify(misspelled)});
const replace = await s.request("textDocument/codeAction", fixesAt(uri, 2));
const replaced = await s.next(answering(replace));
facts.set("replace", fixed(uri, at(replaced, "result")));
const code = await finish(s);
facts.set("exit", code);`,
    );
    same(
      fact(r, "rename"),
      `Rename to '_unused' quickfix {"newText":"_unused","range":{"end":{"character":14,"line":1},"start":{"character":8,"line":1}}}`,
      "the rename",
    );
    same(fact(r, "elsewhere"), "", "the fixes on a line without a diagnostic");
    same(
      fact(r, "replace"),
      `Change to 'count' quickfix {"newText":"count","range":{"end":{"character":12,"line":2},"start":{"character":8,"line":2}}}`,
      "the replacement",
    );
    exited(r, 0);
    removed(dir);
  },
  { timeout: 20_000 },
);

test(
  "a document that can't be checked is logged, and the server keeps serving",
  () => {
    const dir = scratch("fishc-lsp-");
    made(join(dir, "sub", "fish.toml"));
    const r = run(
      dir,
      String.raw`const uri = uriOf(join(dir, "sub", "never-saved.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, "function main() {}\n");
const log = await s.next((m) => at(m, "method") === "window/logMessage");
facts.set("log", canon(at(at(log, "params"), "type")));
const shutdown = await s.request("shutdown");
const shut = await s.next(answering(shutdown));
facts.set("shutdown", canon(at(shut, "result")));
await s.notify("exit");
await s.toServer.close();
const code = await s.child.exited;
facts.set("exit", String(code));`,
    );
    same(fact(r, "log"), "1", "the logged message's type");
    same(fact(r, "shutdown"), "null", "shutdown's result");
    exited(r, 0);
    removed(dir);
  },
  { timeout: 20_000 },
);

test(
  "an error in an imported file shows on the importer, saying where it is",
  () => {
    const dir = scratch("fishc-lsp-");
    made(join(dir, "imports"));
    file(
      dir,
      "imports/util.fsh",
      "export function half(n: i64): i64 {\n  return n / true;\n}\n",
    );
    const src =
      'import { half } from "./util.fsh";\nfunction main() { print(half(4)); }\n';
    file(dir, "imports/main.fsh", src);
    const r = run(
      dir,
      `const src = ${JSON.stringify(src)};
const uri = uriOf(join(dir, "imports/main.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, src);
const first = await s.next(published(uri));
const d = item(at(at(first, "params"), "diagnostics"), 0);
facts.set("range", canon(at(d, "range")));
facts.set("message", shown(at(d, "message")));
facts.set("related", shown(at(at(item(at(d, "relatedInformation"), 0), "location"), "uri")));
facts.set("util", uriOf(join(dir, "imports/util.fsh")));
const code = await finish(s);
facts.set("exit", code);`,
    );
    same(
      fact(r, "range"),
      `{"end":{"character":0,"line":0},"start":{"character":0,"line":0}}`,
      "the range",
    );
    assert(
      fact(r, "message").startsWith("util.fsh:2:"),
      `the message: ${fact(r, "message")}`,
    );
    same(fact(r, "related"), fact(r, "util"), "the related location's uri");
    exited(r, 0);
    removed(dir);
  },
  { timeout: 20_000 },
);

test("each relative import specifier links to the file it resolves to, and nothing else links", () => {
  const dir = scratch("fishc-lsp-");
  made(join(dir, "links/lib"));
  file(dir, "links/a.fsh", "export const a = 1;\n");
  file(dir, "links/lib/index.fsh", "export const b = 2;\n");
  const src =
    'import { a } from "./a";\nexport * from "./lib";\nimport { readFileSync } from "node:fs";\nimport { gone } from "./missing.fsh";\nfunction main() {}\n';
  const path = file(dir, "links/main.fsh", src);
  const found = links(path, src);
  same(`${found.length}`, "2", "the links found");
  same(
    found[0]!.target,
    pathToFileURL(join(dir, "links/a.fsh")).href,
    "the first link's target",
  );
  same(
    `${found[0]!.range.start.line}:${found[0]!.range.start.character}-${found[0]!.range.end.line}:${found[0]!.range.end.character}`,
    "0:19-0:22",
    "the first specifier's range",
  );
  same(
    found[1]!.target,
    pathToFileURL(join(dir, "links/lib/index.fsh")).href,
    "a directory links to its index",
  );
  same(
    `${found[1]!.range.start.line}:${found[1]!.range.start.character}-${found[1]!.range.end.line}:${found[1]!.range.end.character}`,
    "1:15-1:20",
    "the re-export's specifier's range",
  );
  same(
    `${links(path, "import {").length}`,
    "0",
    "a document that doesn't parse links nowhere",
  );
  removed(dir);
});

test(
  "the uses of a name are highlighted in its own document only",
  () => {
    const dir = scratch("fishc-lsp-");
    made(join(dir, "marks"));
    file(
      dir,
      "marks/a.fsh",
      "export function twice(n: i64): i64 {\n  return n * 2;\n}\n",
    );
    const src =
      'import { twice } from "./a.fsh";\nfunction main() {\n  let total = twice(1);\n  total = total + twice(2);\n  console.log(total);\n}\n';
    file(dir, "marks/main.fsh", src);
    let driver = `const uri = uriOf(join(dir, "marks/main.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, ${JSON.stringify(src)});
const _first = await s.next(published(uri));
const total = await asked(s, "textDocument/documentHighlight", uri, ${JSON.stringify(spot(src, "total =", 1))});
facts.set("total", starts(total));
const twice = await asked(s, "textDocument/documentHighlight", uri, ${JSON.stringify(spot(src, "twice(1", 1))});
facts.set("twice", starts(twice));
const linked = await asked(s, "textDocument/documentLink", uri, ${JSON.stringify(spot(src, "twice"))});
facts.set("links", String(items(linked).length));
const code = await finish(s);
facts.set("exit", code);`;
    const r = run(dir, driver);
    same(
      fact(r, "total"),
      `[${spot(src, "total =")},${spot(src, "total = total")},${spot(src, "total + ")},${spot(src, "total);")}]`,
      "total's uses",
    );
    same(
      fact(r, "twice"),
      `[${spot(src, "twice(1")},${spot(src, "twice(2")},${spot(src, "twice")}]`,
      "the imported function's uses and its import here, not its declaration in a.fsh",
    );
    same(fact(r, "links"), "1", "the document's one import links");
    exited(r, 0);
    removed(dir);
  },
  { timeout: 60_000 },
);

test(
  "a written type, a class's heritage and a re-exported import go to their declarations",
  () => {
    const dir = scratch("fishc-lsp-");
    made(join(dir, "typerefs"));
    const declaring =
      "export interface Shape {\n  area(): i64;\n}\nexport class Base {\n  n: i64 = 2;\n}\nexport type Id = i64;\n";
    file(dir, "typerefs/a.fsh", declaring);
    file(
      dir,
      "typerefs/b.fsh",
      'export { Shape, Base } from "./a.fsh";\nexport * from "./a.fsh";\n',
    );
    const src =
      'import { Shape, Base, type Id } from "./b.fsh";\ntype Alias = Shape;\nclass Circle extends Base implements Shape {\n  area(): i64 {\n    return this.n * 3;\n  }\n}\nfunction first<Base>(xs: Base[]): usize {\n  return xs.length;\n}\nfunction main() {\n  const id: Id = 7;\n  const c: Alias = new Circle();\n  console.log(id, c.area(), first([1]));\n}\n';
    file(dir, "typerefs/main.fsh", src);
    const refs = ',"context":{"includeDeclaration":true}';
    let driver = `const uri = uriOf(join(dir, "typerefs/main.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, ${JSON.stringify(src)});
const _first = await s.next(published(uri));
facts.set("a", uriOf(join(dir, "typerefs/a.fsh")));
`;
    const asks: [string, string][] = [
      ["alias", "Shape;"],
      ["extends", "Base implements"],
      ["implements", "Shape {"],
      ["annotation", "Id = 7"],
      ["imported", "Shape, Base, type"],
      ["param", "Base[]"],
    ];
    for (const [name, text] of asks) {
      driver += `const ${name}At = await asked(s, "textDocument/definition", uri, ${JSON.stringify(spot(src, text, 1))});
facts.set("${name}", canon(${name}At));
`;
    }
    driver += `const aliased = await asked(s, "textDocument/references", uri, ${JSON.stringify(spot(src, "Alias =", 1))}, ${JSON.stringify(refs)});
facts.set("aliased", starts(aliased));
const code = await finish(s);
facts.set("exit", code);`;
    const r = run(dir, driver);
    const into = (text: string) =>
      `{"range":{"end":${spot(declaring, text, text.length)},"start":${spot(declaring, text)}},"uri":${JSON.stringify(fact(r, "a"))}}`;
    same(fact(r, "alias"), into("Shape"), "the alias's type");
    same(fact(r, "extends"), into("Base"), "the class's base");
    same(fact(r, "implements"), into("Shape"), "the implemented interface");
    same(fact(r, "annotation"), into("Id"), "the annotation's type");
    same(
      fact(r, "imported"),
      into("Shape"),
      "the import through the re-export",
    );
    assert(
      !fact(r, "param").includes("a.fsh"),
      `a type parameter goes nowhere else: ${fact(r, "param")}`,
    );
    same(
      fact(r, "aliased"),
      `[${spot(src, "Alias =")},${spot(src, "Alias = new")}]`,
      "the alias's references",
    );
    exited(r, 0);
    removed(dir);
  },
  { timeout: 60_000 },
);

test(
  "rename edits a name's declaration and every use across files, keeps a shorthand's key, and refuses a keyword",
  () => {
    const dir = scratch("fishc-lsp-");
    made(join(dir, "renamed"));
    const lib = "export function twice(n: i64): i64 {\n  return n * 2;\n}\n";
    file(dir, "renamed/lib.fsh", lib);
    const src =
      'import { twice } from "./lib.fsh";\nfunction main() {\n  const x = twice(2);\n  const p = { x };\n  console.log(twice(x), p.x);\n}\n';
    file(dir, "renamed/main.fsh", src);
    let driver = `const uri = uriOf(join(dir, "renamed/main.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, ${JSON.stringify(src)});
const _first = await s.next(published(uri));
`;
    const asks: [string, string, string][] = [
      ["twice", "twice(x)", "double"],
      ["x", "x = twice", "y"],
    ];
    for (const [name, text, to] of asks) {
      driver += `const ${name}Renamed = await asked(s, "textDocument/rename", uri, ${JSON.stringify(spot(src, text, 1))}, ${JSON.stringify(`,"newName":"${to}"`)});
let ${name}Edits: string[] = [];
const ${name}Changes = at(${name}Renamed, "changes");
if (${name}Changes instanceof Map) for (const k of ${name}Changes.keys()) for (const e of items(at(at(${name}Renamed, "changes"), k))) ${name}Edits.push((k === uri ? "main " : "lib ") + canon(at(at(e, "range"), "start")) + " " + shown(at(e, "newText")));
${name}Edits.sort();
facts.set("${name}", ${name}Edits.join("|"));
`;
    }
    driver += `const refusing = await s.request("textDocument/rename", "{\\"textDocument\\":{\\"uri\\":" + JSON.stringify(uri) + "},\\"position\\":" + ${JSON.stringify(spot(src, "x = twice", 1))} + ",\\"newName\\":\\"class\\"}");
const refused = await s.next(answering(refusing));
facts.set("refused", shown(at(at(refused, "error"), "message")));
const code = await finish(s);
facts.set("exit", code);`;
    const r = run(dir, driver);
    let twice = [
      `lib ${spot(lib, "twice")} double`,
      `main ${spot(src, "twice }")} double`,
      `main ${spot(src, "twice(2")} double`,
      `main ${spot(src, "twice(x")} double`,
    ];
    twice.sort();
    same(
      fact(r, "twice"),
      twice.join("|"),
      "the function's rename, in both files",
    );
    let x = [
      `main ${spot(src, "x = twice")} y`,
      `main ${spot(src, "x };")} x: y`,
      `main ${spot(src, "x), p")} y`,
    ];
    x.sort();
    same(
      fact(r, "x"),
      x.join("|"),
      "the local's rename, its shorthand keeping the key and the field read left alone",
    );
    same(
      fact(r, "refused"),
      "'class' isn't a name 'x' can be renamed to",
      "a keyword refused",
    );
    exited(r, 0);
    removed(dir);
  },
  { timeout: 60_000 },
);

// A program renamed in: its files, the first the entry, with `^^` before the name renamed; the name
// it is to have; and what the program prints, before and after, or what the refusal says.
type Renaming = {
  name: string;
  to: string;
  files: Record<string, string>;
  prints?: string;
  // How many references the same place has.
  uses?: i64;
  refused?: string;
};

// The rename each case asks for, in the file holding its mark, as facts: the edits, one to a line,
// as file, line, column and new text, and how many references the same place has.
function renamings(dir: string, cases: Ref<Renaming[]>): string {
  let driver = `let s = await started(fishc, dir, 0);
`;
  for (const c of cases) {
    made(join(dir, c.name));
    for (const [name, marked] of Object.entries(c.files)) {
      const at = marked.indexOf("^^");
      const src = marked.replace("^^", "");
      const path = file(dir, `${c.name}/${name}`, src);
      if (at < 0) continue;
      const before = src.slice(0, at);
      const line = before.split("\n").length - 1;
      const character = at - before.lastIndexOf("\n") - 1;
      const position = JSON.stringify(
        `{"line":${line},"character":${character}}`,
      );
      driver += `{
  const uri = uriOf(${JSON.stringify(path)});
  await opened(s, uri, ${JSON.stringify(src)});
  const asking = await s.request("textDocument/rename", "{\\"textDocument\\":{\\"uri\\":" + JSON.stringify(uri) + "},\\"position\\":" + ${position} + ",\\"newName\\":" + JSON.stringify(${JSON.stringify(c.to)}) + "}");
  const answer = await s.next(answering(asking));
  facts.set(${JSON.stringify(`${c.name} refused`)}, shown(at(at(answer, "error"), "message")));
  let edits: string[] = [];
  const changes = at(at(answer, "result"), "changes");
  if (changes instanceof Map) for (const k of changes.keys()) for (const e of items(at(at(at(answer, "result"), "changes"), k))) {
    const start = at(at(e, "range"), "start");
    edits.push([k.slice(k.lastIndexOf("/") + 1), canon(at(start, "line")), canon(at(start, "character")), canon(at(at(at(e, "range"), "end"), "character")), shown(at(e, "newText"))].join("\\t"));
  }
  facts.set(${JSON.stringify(`${c.name} edits`)}, edits.join("\\n"));
  const uses = await asked(s, "textDocument/references", uri, ${position});
  facts.set(${JSON.stringify(`${c.name} uses`)}, String(items(uses).length));
}
`;
    }
  }
  return `${driver}const code = await finish(s);
facts.set("exit", code);`;
}

// `src` with the edits of the file `name` made, the last first so each still finds its place.
function editedBy(src: string, name: string, edits: Ref<string[]>): string {
  let lines = src.split("\n");
  let own = edits
    .map((e) => e.split("\t"))
    .filter((e) => e[0] === name)
    .map((e) => ({
      line: (parseInt(e[1]!) ?? 0) as usize,
      from: parseInt(e[2]!) ?? 0,
      to: parseInt(e[3]!) ?? 0,
      text: e[4]!,
    }));
  own.sort((a, b) => b.from - a.from);
  for (const e of own) {
    const was = lines[e.line]!;
    lines[e.line] = was.slice(0, e.from) + e.text + was.slice(e.to);
  }
  return lines.join("\n");
}

// Makes each case's edits and runs what they give, or checks what refused them.
function renames(cases: Ref<Renaming[]>): void {
  const dir = scratch("fishc-lsp-rename-");
  const r = run(dir, renamings(dir, cases));
  for (const c of cases) {
    const refused = fact(r, `${c.name} refused`);
    if (c.refused !== undefined) {
      assert(
        refused.includes(c.refused!),
        `${c.name} gave '${refused}', not a refusal saying '${c.refused!}'`,
      );
      continue;
    }
    same(refused, "null", `${c.name} refused`);
    const edits = fact(r, `${c.name} edits`).split("\n");
    if (c.uses !== undefined)
      same(fact(r, `${c.name} uses`), `${c.uses!}`, `${c.name}'s uses`);
    let entry = "";
    for (const [name, marked] of Object.entries(c.files)) {
      const after = editedBy(marked.replace("^^", ""), name, edits);
      const path = file(dir, `${c.name}/${name}`, after);
      if (entry === "") entry = path;
    }
    const got = fishc(dir, ["run", entry]);
    assert(
      got.code === 0 && got.out === `${c.prints ?? ""}\n`,
      `${c.name} renamed gave ${got.code}: ${got.out}${got.err}\n${edits.join("\n")}`,
    );
  }
  exited(r, 0);
  removed(dir);
}

test(
  "rename changes every use of a variable, a type, a label and a function, and only those",
  () =>
    renames([
      {
        name: "closure",
        to: "k",
        files: {
          "main.fsh":
            "const n = 10;\nfunction main() {\n  const ^^n = 1;\n  const f = () => () => n + 1;\n  console.log(f()(), `${n}`);\n}\n",
        },
        uses: 3,
        prints: "2 1",
      },
      {
        name: "shadowed",
        to: "k",
        files: {
          "main.fsh":
            "function f(^^x: i64): i64 {\n  const g = (y: i64) => x + y;\n  const h = (x: i64) => x;\n  return g(1) + h(5);\n}\nfunction main() {\n  console.log(f(3));\n}\n",
        },
        prints: "9",
      },
      {
        name: "destructured",
        to: "m",
        files: {
          "main.fsh":
            "function main() {\n  let { ^^a, b } = { a: 1, b: 2 };\n  [a, b] = [b, a];\n  const o = { a };\n  console.log(o.a, a, b);\n}\n",
        },
        uses: 5,
        prints: "2 2 1",
      },
      {
        name: "outer until declared",
        to: "m",
        files: {
          "main.fsh":
            "const ^^n = 1;\nfunction main() {\n  {\n    const n = n + 1;\n    console.log(n);\n  }\n  {\n    console.log(n);\n    const n = 5;\n    console.log(n);\n  }\n  switch (n) {\n    case 1:\n      const n = 7;\n      console.log(n);\n  }\n}\n",
        },
        prints: "2\n1\n5\n7",
      },
      {
        name: "namespaces",
        to: "b",
        files: {
          "main.fsh":
            "const a = 9;\nnamespace N {\n  const ^^a = 1;\n  export function f(): i64 {\n    return a;\n  }\n}\nnamespace N {\n  export function g(): i64 {\n    return a;\n  }\n}\nfunction main() {\n  console.log(N.f(), N.g(), a);\n}\n",
        },
        prints: "1 9 9",
      },
      {
        name: "label",
        to: "top",
        files: {
          "main.fsh":
            "function main() {\n  ^^outer: for (let i = 0; i < 3; i++)\n    for (let j = 0; j < 3; j++) {\n      if (j === 1) continue outer;\n      if (i === 2) break outer;\n      console.log(i);\n    }\n}\n",
        },
        prints: "0\n1",
      },
      {
        name: "typeparam",
        to: "U",
        files: {
          "main.fsh":
            'type T = string;\nfunction id<^^T>(x: T): T {\n  const y: T = x;\n  return y;\n}\nfunction main() {\n  const t: T = id("s");\n  console.log(id(3), t);\n}\n',
        },
        prints: "3 s",
      },
      {
        name: "overloads",
        to: "put",
        files: {
          "main.fsh":
            'function ^^add(a: i64): i64;\nfunction add(a: string): string;\nfunction add(a: i64 | string): i64 | string {\n  return a;\n}\nfunction main() {\n  console.log(add(1), add("x"));\n}\n',
        },
        prints: "1 x",
      },
      {
        name: "builtins",
        to: "own",
        files: {
          "main.fsh":
            'function ^^log(s: string): void {\n  console.log(s, Math.log(1.0));\n}\nfunction main() {\n  log("a");\n}\n',
        },
        uses: 2,
        prints: "a 0",
      },
      {
        name: "meta",
        to: "own",
        files: {
          "main.fsh":
            "function f(^^path: i64): i64 {\n  return path + 1;\n}\nfunction main() {\n  console.log(f(1), import.meta.path.length > 0);\n}\n",
        },
        prints: "2 true",
      },
      {
        name: "handler",
        to: "find",
        files: {
          "main.fsh":
            'function ^^list(): string {\n  return "x";\n}\nfunction main() {\n  let app = new Router();\n  app.get("/s", list);\n  console.log(list());\n}\n',
        },
        uses: 3,
        prints: "x",
      },
      {
        name: "jsx",
        to: "Shown",
        files: {
          "main.fsh":
            'function ^^Hello(props: { who: string }): Html {\n  return <b>{props.who}</b>;\n}\nfunction main() {\n  console.log((<i><Hello who="a" /><Hello who="b"></Hello></i>).toString());\n}\n',
        },
        prints: "<i><b>a</b><b>b</b></i>",
      },
    ]),
  { timeout: 120_000 },
);

test(
  "rename changes a class's name and members wherever they are used, with what they override or implement",
  () =>
    renames([
      {
        name: "class",
        to: "Beast",
        files: {
          "main.fsh":
            'class ^^Animal {\n  static legs(): i64 {\n    return 4;\n  }\n  name: string;\n  constructor(name: string) {\n    this.name = name;\n  }\n}\nclass Dog extends Animal {\n  constructor() {\n    super("dog");\n  }\n}\nfunction main() {\n  const a: Animal = new Animal("a");\n  const d = new Dog();\n  console.log(a.name, d.name, Animal.legs(), d instanceof Animal);\n}\n',
        },
        uses: 6,
        prints: "a dog 4 true",
      },
      {
        name: "parameter",
        to: "v",
        files: {
          "main.fsh":
            "class P {\n  z: i64;\n  constructor(public ^^x: i64) {\n    this.z = x * 2;\n  }\n}\nfunction main() {\n  const p = new P(1);\n  const { x } = p;\n  const { x: y } = p;\n  console.log(p.x, p.z, x, y);\n}\n",
        },
        uses: 5,
        prints: "1 2 1 1",
      },
      {
        name: "accessors",
        to: "size",
        files: {
          "main.fsh":
            "class R {\n  private s: i64 = 3;\n  get ^^w(): i64 {\n    return this.s;\n  }\n  set w(v: i64) {\n    this.s = v;\n  }\n}\nfunction main() {\n  let r = new R();\n  r.w = 5;\n  r.w += 1;\n  console.log(r.w);\n}\n",
        },
        prints: "6",
      },
      {
        name: "override",
        to: "speak",
        files: {
          "main.fsh":
            'class A {\n  say(): string {\n    return "a";\n  }\n}\nclass B extends A {\n  override ^^say(): string {\n    return "b" + super.say();\n  }\n}\nclass C extends B {}\nclass D {\n  say(): string {\n    return "d";\n  }\n}\nfunction main() {\n  console.log(new A().say(), new C().say(), new D().say());\n}\n',
        },
        prints: "a ba d",
      },
      {
        name: "private name of a base too",
        to: "#m",
        files: {
          "main.fsh":
            "class A {\n  #n: i64 = 1;\n  a(): i64 {\n    return this.#n;\n  }\n}\nclass B extends A {\n  ^^#n: i64 = 2;\n  b(): i64 {\n    return this.#n;\n  }\n}\nfunction main() {\n  const b = new B();\n  console.log(b.a(), b.b());\n}\n",
        },
        uses: 2,
        prints: "1 2",
      },
      {
        name: "interface",
        to: "title",
        files: {
          "main.fsh":
            'interface Named {\n  ^^name(): string;\n}\nclass A implements Named {\n  name(): string {\n    return "a";\n  }\n}\nclass B {\n  name(): string {\n    return "b";\n  }\n}\nclass Z {\n  name(): i64 {\n    return 3;\n  }\n}\nfunction show(n: Named): string {\n  return n.name();\n}\nfunction main() {\n  console.log(show(new A()), show(new B()), new Z().name());\n}\n',
        },
        prints: "a b 3",
      },
      {
        name: "patterns",
        to: "Round",
        files: {
          "main.fsh":
            "enum Shape {\n  ^^Circle(i64),\n  Dot,\n}\nfunction size(s: Shape): i64 {\n  return match (s) {\n    case Circle(r) => r,\n    case Dot => 0,\n  };\n}\nfunction main() {\n  console.log(size(Shape.Circle(2)), size(Shape.Dot));\n}\n",
        },
        uses: 3,
        prints: "2 0",
      },
      {
        name: "thrown",
        to: "Worse",
        files: {
          "main.fsh":
            'class ^^Bad extends Error {}\n// Bad, as f says.\n/** @throws {Bad} */\nfunction f(n: i64): i64 throws Bad {\n  if (n > 1) throw new Bad("no");\n  return n;\n}\nfunction main() {\n  try {\n    console.log(f(2));\n  } catch (e) {\n    console.log(e.message);\n  }\n}\n',
        },
        uses: 3,
        prints: "no",
      },
      {
        name: "bare",
        to: "Crimson",
        files: {
          "main.fsh":
            'enum Color {\n  ^^Red,\n  Green,\n}\nfunction name(c: Color): string {\n  return match (c) {\n    case Red => "red",\n    case Green => "green",\n  };\n}\nfunction main() {\n  console.log(name(Color.Red), name(Color.Green));\n}\n',
        },
        prints: "red green",
      },
    ]),
  { timeout: 120_000 },
);

test(
  "rename follows imports, re-exports and aliases into files that aren't open",
  () =>
    renames([
      {
        name: "interface",
        to: "label",
        files: {
          "main.fsh":
            'import { Named, A } from "./shapes.fsh";\nfunction show(n: Named): string {\n  return n.^^name();\n}\nfunction main() {\n  console.log(show(new A()));\n}\n',
          "shapes.fsh":
            'export interface Named {\n  name(): string;\n}\nexport class A implements Named {\n  name(): string {\n    return "a";\n  }\n}\n',
        },
        prints: "a",
      },
      {
        name: "hidden import",
        to: "n",
        files: {
          "main.fsh":
            'import { twice } from "./lib.fsh";\nimport { size } from "./size.fsh";\nfunction show(): i64 {\n  let ^^size = 1;\n  return size;\n}\nfunction main() {\n  console.log(show(), size(1), twice(2));\n}\n',
          "lib.fsh":
            "export function twice(size: i64): i64 {\n  return size * 2;\n}\n",
          "size.fsh":
            "export function size(n: i64): i64 {\n  return n + 4;\n}\n",
        },
        prints: "1 5 4",
      },
      {
        name: "imported",
        to: "area",
        files: {
          "main.fsh":
            'import { size } from "./mid.fsh";\nimport * as mid from "./mid.fsh";\nimport { other } from "./named.fsh";\nfunction main() {\n  const o = { size: 3 };\n  console.log(size(o.size), mid.size(4), other(5));\n}\n',
          "mid.fsh": 'export * from "./lib.fsh";\n',
          "named.fsh":
            'import { size } from "./lib.fsh";\nexport function other(n: i64): i64 {\n  return size(n);\n}\n',
          "lib.fsh":
            "export function ^^size(n: i64): i64 {\n  return n + 1;\n}\n",
        },
        prints: "4 5 6",
      },
      {
        name: "member",
        to: "area",
        files: {
          "main.fsh":
            'import { S } from "./lib.fsh";\nimport { T } from "./sub.fsh";\nfunction main() {\n  const t = new T();\n  console.log(new S().size(), t.size());\n}\n',
          "sub.fsh":
            'import { S } from "./lib.fsh";\nexport class T extends S {\n  override size(): i64 {\n    return super.size() + 1;\n  }\n}\n',
          "lib.fsh":
            "export class S {\n  ^^size(): i64 {\n    return 1;\n  }\n}\n",
        },
        prints: "1 2",
      },
      {
        name: "satisfied by shape",
        to: "title",
        files: {
          "main.fsh":
            'import { show } from "./lib.fsh";\nimport { more } from "./sub.fsh";\nclass A {\n  name(): string {\n    return "a";\n  }\n}\nfunction main() {\n  console.log(show(new A()) + more());\n}\n',
          "sub.fsh":
            'import { show } from "./lib.fsh";\nclass B {\n  name(): string {\n    return "b";\n  }\n}\nclass C {\n  name(): string {\n    return "c";\n  }\n}\nexport function more(): string {\n  return show(new B()) + new C().name();\n}\n',
          "lib.fsh":
            "export interface Named {\n  ^^name(): string;\n}\nexport function show(n: Named): string {\n  return n.name();\n}\n",
        },
        prints: "abc",
      },
    ]),
  { timeout: 120_000 },
);

test(
  "rename refuses a name in the way, and what it can't change everywhere",
  () => {
    const one = (
      name: string,
      to: string,
      src: string,
      refused: string,
    ): Renaming => ({ name, to, files: { "main.fsh": src }, refused });
    // More than a rename checks again.
    const large = `export const pad = 1;\n${`// ${"x".repeat(96)}\n`.repeat(6_100)}`;
    renames([
      one(
        "same scope",
        "m",
        "function main() {\n  const ^^n = 1;\n  const m = 2;\n  console.log(n, m);\n}\n",
        "cannot redeclare 'm' in the same scope",
      ),
      one(
        "outer scope",
        "m",
        "const m = 2;\nfunction main() {\n  const ^^n = 1;\n  console.log(n, m);\n}\n",
        "'m' already names something else",
      ),
      one(
        "inner scope",
        "m",
        "function main() {\n  const ^^n = 1;\n  if (n === 1) {\n    const m = 3;\n    console.log(n, m);\n  }\n}\n",
        "'m' already names something else",
      ),
      one(
        "builtin",
        "console",
        "function main() {\n  const ^^n = 1;\n  console.log(n);\n}\n",
        "wouldn't check with 'n' named 'console'",
      ),
      one(
        "words",
        "a-b",
        "function main() {\n  const ^^n = 1;\n  console.log(n);\n}\n",
        "'a-b' isn't a name 'n' can be renamed to",
      ),
      one(
        "entry",
        "begin",
        "function ^^main() {\n  console.log(1);\n}\n",
        "a program starts at 'main'",
      ),
      one(
        "property",
        "y",
        "type P = { ^^x: i64 };\nfunction main() {\n  const p: P = { x: 1 };\n  console.log(p.x);\n}\n",
        "'x' is a property of an object type",
      ),
      one(
        "structural",
        "width",
        "class R {\n  ^^w: i64 = 1;\n}\nfunction f(p: { w: i64 }): i64 {\n  return p.w;\n}\nfunction main() {\n  console.log(f(new R()));\n}\n",
        "names this and something else",
      ),
      one(
        "sibling",
        "area",
        "class A {\n  ^^size(): i64 {\n    return 1;\n  }\n}\nclass B extends A {\n  area(): i64 {\n    return 2;\n  }\n}\nfunction main() {\n  const b = new B();\n  console.log(b.size(), b.area());\n}\n",
        "'area' already names something else",
      ),
      one(
        "component",
        "hello",
        'function ^^Hello(props: { who: string }): Html {\n  return <b>{props.who}</b>;\n}\nfunction main() {\n  console.log(<i><Hello who="a" /></i>);\n}\n',
        "already names something else",
      ),
      one(
        "spread",
        "label",
        'class P {\n  ^^name: string = "p";\n}\nfunction main() {\n  const o = { label: "default", ...new P() };\n  console.log(o.label);\n}\n',
        "a spread or a rest pattern takes 'name' by its name",
      ),
      one(
        "rest",
        "label",
        'class P {\n  ^^name: string = "p";\n  n: i64 = 1;\n}\nfunction main() {\n  const { n, ...rest } = new P();\n  console.log(n, JSON.stringify(rest));\n}\n',
        "a spread or a rest pattern takes 'name' by its name",
      ),
      one(
        "optional",
        "label",
        'class P {\n  ^^name: string = "p";\n}\nfunction show(o: { name?: string }): string {\n  return o.name ?? "none";\n}\nfunction main() {\n  console.log(show(new P()));\n}\n',
        "an optional member, a string or an 'in' names 'name'",
      ),
      one(
        "in",
        "tag",
        'class A {\n  ^^kind: i64 = 1;\n}\nclass B {\n  size: i64 = 2;\n}\nfunction f(v: A | B): string {\n  return "kind" in v ? "a" : "b";\n}\nfunction main() {\n  console.log(f(new A()), f(new B()));\n}\n',
        "an optional member, a string or an 'in' names 'kind'",
      ),
      {
        name: "large quoted",
        to: "twice",
        files: {
          "main.fsh":
            'import { pad } from "./pad.fsh";\nfunction ^^dbl(n: i64): i64 {\n  return n * 2;\n}\nmacro function mk(input: AstStmt): Ast[] {\n  return [input, quote`function ${ident("four")}(): i64 { return dbl(2); }`];\n}\n@mk\nfunction one(): i64 {\n  return pad;\n}\nfunction main() {\n  console.log(one(), four());\n}\n',
          "pad.fsh": large,
        },
        refused: "a macro's quote in main.fsh names 'dbl'",
      },
      {
        name: "large template",
        to: "show",
        files: {
          "main.fsh":
            'import { pad } from "./pad.fsh";\nclass P {\n  ^^toString(): string {\n    return "p";\n  }\n}\nfunction main() {\n  console.log(`${new P()}`, pad);\n}\n',
          "pad.fsh": large,
        },
        refused: "a template may call 'toString'",
      },
      {
        name: "star",
        to: "g",
        files: {
          "main.fsh":
            'import { f } from "./index.fsh";\nfunction main() {\n  console.log(f());\n}\n',
          "index.fsh":
            'export * from "./a.fsh";\nexport function g(): i64 {\n  return 2;\n}\n',
          "a.fsh": "export function ^^f(): i64 {\n  return 1;\n}\n",
        },
        refused: "'g' already names something else",
      },
      {
        name: "unparsed",
        to: "g",
        files: {
          "main.fsh":
            'import { f } from "./a.fsh";\nfunction main() {\n  console.log(f(;\n}\n',
          "a.fsh": "export function ^^f(): i64 {\n  return 1;\n}\n",
        },
        refused: "main.fsh may use 'f' and doesn't check",
      },
    ]);
  },
  { timeout: 60_000 },
);

test(
  "an importer sees an open file's unsaved text, breaking and fixing it",
  () => {
    const dir = scratch("fishc-lsp-");
    made(join(dir, "unsaved"));
    const good = "export function half(n: i64): i64 {\n  return n / 2;\n}\n";
    file(dir, "unsaved/util.fsh", good);
    const src =
      'import { half } from "./util.fsh";\nfunction main() { print(half(4)); }\n';
    file(dir, "unsaved/main.fsh", src);
    const r = run(
      dir,
      `const src = ${JSON.stringify(src)};
const good = ${JSON.stringify(good)};
const utilUri = uriOf(join(dir, "unsaved/util.fsh"));
const uri = uriOf(join(dir, "unsaved/main.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, src);
const before = await s.next(published(uri));
facts.set("before", canon(at(at(before, "params"), "diagnostics")));
await opened(s, utilUri, good.replace("/ 2", "/ true"));
const broken = await s.next(published(uri));
facts.set("broken", shown(at(item(at(at(broken, "params"), "diagnostics"), 0), "message")));
await changed(s, utilUri, 2, good);
const fixed = await s.next(published(uri));
facts.set("fixed", canon(at(at(fixed, "params"), "diagnostics")));
const code = await finish(s);
facts.set("exit", code);`,
    );
    same(fact(r, "before"), "[]", "the diagnostics before");
    assert(
      fact(r, "broken").startsWith("util.fsh:2:"),
      `the message once broken: ${fact(r, "broken")}`,
    );
    same(fact(r, "fixed"), "[]", "the diagnostics once fixed");
    exited(r, 0);
    removed(dir);
  },
  { timeout: 20_000 },
);

function hinted(): string {
  return `class Oops {
  code: i64 = 1;
}
class ApiError implements From<Oops> {
  why: string;
  constructor(why: string) {
    this.why = why;
  }
  static from(e: Oops): ApiError {
    return new ApiError("wrapped");
  }
}
function risky(n: i64): i64 throws Oops {
  if (n < 0) throw new Oops();
  return n;
}
async function later(n: i64): Promise<i64> throws Oops {
  return risky(n);
}
function wrapped(): i64 throws ApiError {
  return risky(1);
}
async function main() {
  try {
    print(risky(2));
    const three = await later(3);
    print(three);
  } catch (e) {
    print(e.code);
  }
}
`;
}

// A hint, as JSON with its keys sorted, at where `text` ends in the line holding it.
function hint(src: string, text: string, tooltip: string): string {
  const lines = src.split("\n");
  let line: usize = 0;
  while (line < lines.length && !lines[line].includes(text)) line++;
  const character = (lines[line].indexOf(text) as usize) + text.length;
  const tip = tooltip === "" ? "" : `,"tooltip":${JSON.stringify(tooltip)}`;
  return `{"label":"throws Oops","paddingLeft":true,"position":{"character":${character},"line":${line}}${tip}}`;
}

test(
  "fallible calls and awaits are hinted with what they throw",
  () => {
    const dir = scratch("fishc-lsp-");
    const src = hinted();
    file(dir, "hinted.fsh", src);
    const r = run(
      dir,
      `const src = ${JSON.stringify(src)};
const uri = uriOf(join(dir, "hinted.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, src);
const all = "{\\"start\\":{\\"line\\":0,\\"character\\":0},\\"end\\":{\\"line\\":99,\\"character\\":0}}";
const asked = (range: string): string => "{\\"textDocument\\":{\\"uri\\":" + JSON.stringify(uri) + "},\\"range\\":" + range + "}";
const id = await s.request("textDocument/inlayHint", asked(all));
const hinted = await s.next(answering(id));
facts.set("all", canon(at(hinted, "result")));
const some = await s.request("textDocument/inlayHint", asked("{\\"start\\":{\\"line\\":0,\\"character\\":0},\\"end\\":{\\"line\\":18,\\"character\\":0}}"));
const first = await s.next(answering(some));
let lines: string[] = [];
for (const h of items(at(first, "result"))) lines.push(canon(at(at(h, "position"), "line")));
facts.set("some", "[" + lines.join(",") + "]");
await changed(s, uri, 2, src.replace("return n;", "return true;"));
const broken = await s.request("textDocument/inlayHint", asked(all));
const none = await s.next(answering(broken));
facts.set("broken", canon(at(none, "result")));
const code = await finish(s);
facts.set("exit", code);`,
    );
    const three = spot(src, "three", 5);
    const want = [
      hint(src, "  return risky(n)", ""),
      hint(src, "  return risky(1)", "becomes 'ApiError' through 'From'"),
      hint(src, "print(risky(2)", ""),
      `{"label":": i64","paddingLeft":false,"position":${three}}`,
      hint(src, "await later(3)", ""),
    ];
    same(fact(r, "all"), `[${want.join(",")}]`, "the hints");
    same(fact(r, "some"), "[17]", "the lines hinted in the first lines");
    same(fact(r, "broken"), "[]", "the hints once broken");
    exited(r, 0);
    removed(dir);
  },
  { timeout: 20_000 },
);

test(
  "a use that moves a value is hinted, and still is once a later use of it fails the check",
  () => {
    const dir = scratch("fishc-lsp-");
    const src =
      'type Box = { items: string[] };\nfunction main() {\n  const b: Box = { items: ["a"] };\n  let kept: Box[] = [];\n  kept.push(b);\n  print(kept.length);\n}\n';
    const broken = src.replace(
      "  print(kept.length);",
      "  print(kept.length);\n  print(b.items.length);",
    );
    file(dir, "moved.fsh", src);
    const r = run(
      dir,
      `const uri = uriOf(join(dir, "moved.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, ${JSON.stringify(src)});
const all = "{\\"textDocument\\":{\\"uri\\":" + JSON.stringify(uri) + "},\\"range\\":{\\"start\\":{\\"line\\":0,\\"character\\":0},\\"end\\":{\\"line\\":99,\\"character\\":0}}}";
const id = await s.request("textDocument/inlayHint", all);
const hinted = await s.next(answering(id));
facts.set("clean", canon(at(hinted, "result")));
await changed(s, uri, 2, ${JSON.stringify(broken)});
const again = await s.request("textDocument/inlayHint", all);
const failed = await s.next(answering(again));
facts.set("broken", canon(at(failed, "result")));
const code = await finish(s);
facts.set("exit", code);`,
    );
    const move = `{"label":"move","paddingRight":true,"position":${spot(src, "kept.push(b", 10)}}`;
    const drop = `{"label":"drop kept","paddingLeft":true,"position":${spot(src, "}\n", 1)},"tooltip":"kept: dropped at end of scope"}`;
    same(fact(r, "clean"), `[${move},${drop}]`, "the move and drop hints");
    same(fact(r, "broken"), `[${move}]`, "the move hint once a later use fails");
    exited(r, 0);
    removed(dir);
  },
  { timeout: 20_000 },
);

function typedHints(): string {
  return `const LIMIT = 10;
const doubled = LIMIT * 2;
class Point {
  x: i64 = 0;
}
function pick<T>(items: T[]): T {
  const first = items[0]!.clone();
  return first;
}
function main() {
  let count = 1;
  const name = "fish";
  const point = new Point();
  const pair: [i64, string] = [1, "a"];
  let a = 1, b = "two";
  const longer = { alpha: 1, beta: "b", gamma: true, delta: 2 };
  const copy = longer;
  for (const n of [1, 2]) print(n);
  print(pick([count]), name, point.x, pair[0], a, b, copy.beta, doubled);
}
`;
}

// A type hint, as JSON with its keys sorted, where `text`, ending in the name, is first written.
function typeHint(
  src: string,
  text: string,
  label: string,
  tooltip: string = "",
): string {
  const tip = tooltip === "" ? "" : `,"tooltip":${JSON.stringify(tooltip)}`;
  return `{"label":${JSON.stringify(label)},"paddingLeft":false,"position":${spot(src, text, text.length)}${tip}}`;
}

test(
  "an unannotated let or const is hinted with its type, as TypeScript hints it",
  () => {
    const dir = scratch("fishc-lsp-");
    const src = typedHints();
    file(dir, "typed.fsh", src);
    const r = run(
      dir,
      `const src = ${JSON.stringify(src)};
const uri = uriOf(join(dir, "typed.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, src);
const all = "{\\"start\\":{\\"line\\":0,\\"character\\":0},\\"end\\":{\\"line\\":99,\\"character\\":0}}";
const id = await s.request("textDocument/inlayHint", "{\\"textDocument\\":{\\"uri\\":" + JSON.stringify(uri) + "},\\"range\\":" + all + "}");
const hinted = await s.next(answering(id));
facts.set("all", canon(at(hinted, "result")));
const code = await finish(s);
facts.set("exit", code);`,
    );
    const object = "{ alpha: i64; beta: string; delta: i64; gamma: boolean }";
    const want = [
      typeHint(src, "const doubled", ": i64"),
      typeHint(src, "const first", ": T"),
      typeHint(src, "let count", ": i64"),
      typeHint(src, "let a", ": i64"),
      typeHint(src, "1, b", ": string"),
      typeHint(src, "const copy", ": " + object.slice(0, 27) + "...", object),
      `{"label":"move","paddingRight":true,"position":${spot(src, "const copy = longer", 13)}}`,
      `{"label":"drop items","paddingLeft":true,"position":{"character":14,"line":7},"tooltip":"items: dropped on return"}`,
      `{"label":"drop copy","paddingLeft":true,"position":${spot(src, "doubled);\n}\n", 11)},"tooltip":"copy: dropped at end of scope"}`,
    ];
    same(fact(r, "all"), `[${want.join(",")}]`, "the hints");
    exited(r, 0);
    removed(dir);
  },
  { timeout: 20_000 },
);

test(
  "a TS-compat document is refused at its directive, pointing at fishc lint",
  () => {
    const dir = scratch("fishc-lsp-");
    const src = "// @fish-edition ts-compat\nfunction main() {}\n";
    file(dir, "compat.fsh", src);
    const r = run(
      dir,
      `const src = ${JSON.stringify(src)};
const uri = uriOf(join(dir, "compat.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, src);
const first = await s.next(published(uri));
const found = diagnostics(first);
const d = item(at(at(first, "params"), "diagnostics"), 0);
const more: Json = found.slice(1);
facts.set("more", canon(more));
facts.set("range", canon(at(d, "range")));
facts.set("message", shown(at(d, "message")));
await changed(s, uri, 2, src.replace("ts-compat", "native"));
const fixed = await s.next(published(uri));
facts.set("fixed", canon(at(at(fixed, "params"), "diagnostics")));
const code = await finish(s);
facts.set("exit", code);`,
    );
    same(fact(r, "more"), "[]", "the diagnostics after the first");
    same(
      fact(r, "range"),
      `{"end":{"character":26,"line":0},"start":{"character":0,"line":0}}`,
      "the range",
    );
    assert(
      fact(r, "message").includes("run 'fishc lint'"),
      `the message: ${fact(r, "message")}`,
    );
    same(fact(r, "fixed"), "[]", "the diagnostics once native");
    exited(r, 0);
    removed(dir);
  },
  { timeout: 20_000 },
);

// Where `text` is first written in `src`, `by` characters in, as a position with its keys sorted.
function spot(src: string, text: string, by: usize = 0): string {
  const found = src.indexOf(text);
  assert(found >= 0, `no '${text}' in the source`);
  const lines = src.slice(0, found + (by as i64)).split("\n");
  return `{"character":${lines[lines.length - 1]!.length},"line":${lines.length - 1}}`;
}

function navigated(): string {
  return `class Oops {
  code: i64 = 1;
}
function risky(n: i64): i64 throws Oops {
  if (n < 0) throw new Oops();
  return n;
}
function twice(n: i64): i64 {
  return n * 2;
}
function main() {
  try {
    const total = twice(risky(4));
    print(total);
  } catch (e) {
    print(e.code);
  }
}
`;
}

test(
  "hover, definition, references and hints answer at their places, and still do after a body edit moves the lines below it",
  () => {
    const dir = scratch("fishc-lsp-");
    const src = navigated();
    const edited = src.replace(
      "  return n * 2;",
      "  const doubled = n * 2;\n  return doubled;",
    );
    file(dir, "nav.fsh", src);
    const r = run(
      dir,
      `const uri = uriOf(join(dir, "nav.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, ${JSON.stringify(src)});
const _first = await s.next(published(uri));
const hovered = await asked(s, "textDocument/hover", uri, ${JSON.stringify(spot(src, "print(total", 7))});
facts.set("hover", shown(at(at(hovered, "contents"), "value")));
facts.set("hover range", canon(at(at(hovered, "range"), "start")));
const defined = await asked(s, "textDocument/definition", uri, ${JSON.stringify(spot(src, "risky(4", 1))});
facts.set("definition", canon(at(at(defined, "range"), "start")));
facts.set("definition uri", shown(at(defined, "uri")));
facts.set("uri", uri);
const refs = await asked(s, "textDocument/references", uri, ${JSON.stringify(spot(src, "function twice", 10))}, ",\\"context\\":{\\"includeDeclaration\\":true}");
facts.set("references", starts(refs));
const all = "{\\"start\\":{\\"line\\":0,\\"character\\":0},\\"end\\":{\\"line\\":99,\\"character\\":0}}";
const range = "{\\"textDocument\\":{\\"uri\\":" + JSON.stringify(uri) + "},\\"range\\":" + all + "}";
const before = await s.request("textDocument/inlayHint", range);
let hinted: string[] = [];
const hintedBefore = await s.next(answering(before));
for (const h of items(at(hintedBefore, "result"))) hinted.push(canon(at(h, "position")));
facts.set("hints", "[" + hinted.join(",") + "]");
await changed(s, uri, 2, ${JSON.stringify(edited)});
const _second = await s.next(published(uri));
const inside = await asked(s, "textDocument/hover", uri, ${JSON.stringify(spot(edited, "return doubled", 8))});
facts.set("edited hover", shown(at(at(inside, "contents"), "value")));
const local = await asked(s, "textDocument/definition", uri, ${JSON.stringify(spot(edited, "return doubled", 8))});
facts.set("edited local", canon(at(at(local, "range"), "start")));
const below = await asked(s, "textDocument/hover", uri, ${JSON.stringify(spot(edited, "print(total", 7))});
facts.set("edited below", canon(at(at(below, "range"), "start")));
const call = await asked(s, "textDocument/definition", uri, ${JSON.stringify(spot(edited, "risky(4", 1))});
facts.set("edited definition", canon(at(at(call, "range"), "start")));
const refsAfter = await asked(s, "textDocument/references", uri, ${JSON.stringify(spot(edited, "function twice", 10))}, ",\\"context\\":{\\"includeDeclaration\\":true}");
facts.set("edited references", starts(refsAfter));
const after = await s.request("textDocument/inlayHint", range);
let places: string[] = [];
const hintedAfter = await s.next(answering(after));
for (const h of items(at(hintedAfter, "result"))) places.push(canon(at(h, "position")));
facts.set("edited hints", "[" + places.join(",") + "]");
const code = await finish(s);
facts.set("exit", code);`,
    );
    same(
      fact(r, "hover"),
      "```fsh\ntotal: i64\n```\n\nDeclared in `nav.fsh:13`\n\n```text\ni64\n  llvm   i64\n  size   8 bytes, align 8\n  value  Copy\n  drop   no drop\n```",
      "the hover",
    );
    same(
      fact(r, "hover range"),
      spot(src, "total);"),
      "the hovered range's start",
    );
    same(fact(r, "definition"), spot(src, "risky(n"), "risky's definition");
    same(
      fact(r, "definition uri"),
      fact(r, "uri"),
      "the definition's document",
    );
    same(
      fact(r, "references"),
      `[${spot(src, "twice(n")},${spot(src, "twice(risky")}]`,
      "twice's references",
    );
    same(
      fact(r, "hints"),
      `[${spot(src, "const total", 11)},${spot(src, "risky(4)", 8)}]`,
      "the hints",
    );
    same(
      fact(r, "edited hover"),
      "```fsh\ndoubled: i64\n```\n\nDeclared in `nav.fsh:9`\n\n```text\ni64\n  llvm   i64\n  size   8 bytes, align 8\n  value  Copy\n  drop   no drop\n```",
      "the hover in the edited body",
    );
    same(
      fact(r, "edited local"),
      spot(edited, "doubled ="),
      "the edited body's local's definition",
    );
    same(
      fact(r, "edited below"),
      spot(edited, "total);"),
      "the hovered range below the edit",
    );
    same(
      fact(r, "edited definition"),
      spot(edited, "risky(n"),
      "risky's definition after the edit",
    );
    same(
      fact(r, "edited references"),
      `[${spot(edited, "twice(n")},${spot(edited, "twice(risky")}]`,
      "twice's references after the edit",
    );
    same(
      fact(r, "edited hints"),
      `[${spot(edited, "const doubled", 13)},${spot(edited, "const total", 11)},${spot(edited, "risky(4)", 8)}]`,
      "the hints after the edit",
    );
    exited(r, 0);
    removed(dir);
  },
  { timeout: 60_000 },
);

test(
  "the call hierarchy lists a generic function's callers and a function's callees, each call once across instances",
  () => {
    const dir = scratch("fishc-lsp-");
    const src =
      'function same<T>(x: T): T {\n  return x;\n}\nfunction both(): i64 {\n  const s = same("a");\n  print(s);\n  return same(1) + same(2);\n}\nfunction main() {\n  print(both());\n}\n';
    file(dir, "calls.fsh", src);
    const r = run(
      dir,
      `const uri = uriOf(join(dir, "calls.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, ${JSON.stringify(src)});
const _first = await s.next(published(uri));
const prepared = await asked(s, "textDocument/prepareCallHierarchy", uri, ${JSON.stringify(spot(src, 'same("a', 1))});
const found = items(prepared);
const item: Json = found[0]!.clone();
facts.set("item", shown(at(item, "name")) + " " + canon(at(item, "kind")) + " " + canon(at(at(item, "selectionRange"), "start")));
const into = await s.request("callHierarchy/incomingCalls", "{\\"item\\":" + canon(item) + "}");
const intoGot = await s.next(answering(into));
const incoming = at(intoGot, "result");
let callers: string[] = [];
const calling = items(incoming);
for (const c of calling) {
  let places: string[] = [];
  const ranges = items(at(c, "fromRanges"));
  for (const r of ranges) places.push(canon(at(r, "start")));
  const from = at(c, "from");
  callers.push(shown(at(from, "name")) + " [" + places.join(",") + "]");
}
facts.set("incoming", callers.join(" | "));
const preparedBoth = await asked(s, "textDocument/prepareCallHierarchy", uri, ${JSON.stringify(spot(src, "function both", 10))});
const bothFound = items(preparedBoth);
const bothItem: Json = bothFound[0]!.clone();
const out = await s.request("callHierarchy/outgoingCalls", "{\\"item\\":" + canon(bothItem) + "}");
const outGot = await s.next(answering(out));
const outgoing = at(outGot, "result");
let callees: string[] = [];
const called = items(outgoing);
for (const c of called) {
  const to = at(c, "to");
  callees.push(shown(at(to, "name")) + " " + String(items(at(c, "fromRanges")).length));
}
facts.set("outgoing", callees.join(" | "));
const code = await finish(s);
facts.set("exit", code);`,
    );
    same(
      fact(r, "item"),
      `same 12 ${spot(src, "same<T>")}`,
      "the prepared item",
    );
    same(
      fact(r, "incoming"),
      `both [${spot(src, 'same("a')},${spot(src, "same(1")},${spot(src, "same(2")}]`,
      "same's callers",
    );
    same(fact(r, "outgoing"), "same 3", "both's callees");
    exited(r, 0);
    removed(dir);
  },
  { timeout: 60_000 },
);

test(
  "go to implementation goes from an interface and its method to the classes satisfying it, those used as it first, and back",
  () => {
    const dir = scratch("fishc-lsp-");
    const src =
      "interface Shape {\n  area(): i64;\n}\nclass Square {\n  side: i64;\n  constructor(side: i64) {\n    this.side = side;\n  }\n  area(): i64 {\n    return this.side * this.side;\n  }\n}\nclass Circle {\n  r: i64;\n  constructor(r: i64) {\n    this.r = r;\n  }\n  area(): i64 {\n    return 3 * this.r * this.r;\n  }\n}\nclass Point {\n  x: i64 = 0;\n}\nfunction show(s: Shape): i64 {\n  return s.area();\n}\nfunction main() {\n  print(show(new Circle(2)));\n  print(new Square(3).area());\n  print(new Point().x);\n}\n";
    file(dir, "shapes.fsh", src);
    const r = run(
      dir,
      `const uri = uriOf(join(dir, "shapes.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, ${JSON.stringify(src)});
const _first = await s.next(published(uri));
facts.set("interface", starts(await asked(s, "textDocument/implementation", uri, ${JSON.stringify(spot(src, "Shape {", 1))})));
facts.set("method", starts(await asked(s, "textDocument/implementation", uri, ${JSON.stringify(spot(src, "area(): i64;", 1))})));
facts.set("use", starts(await asked(s, "textDocument/implementation", uri, ${JSON.stringify(spot(src, "Shape)", 1))})));
facts.set("back", starts(await asked(s, "textDocument/implementation", uri, ${JSON.stringify(spot(src, "Square {", 1))})));
facts.set("none", starts(await asked(s, "textDocument/implementation", uri, ${JSON.stringify(spot(src, "Point {", 1))})));
const code = await finish(s);
facts.set("exit", code);`,
    );
    same(
      fact(r, "interface"),
      `[${spot(src, "Circle {")},${spot(src, "Square {")}]`,
      "the classes satisfying Shape, the one used as it first",
    );
    same(
      fact(r, "method"),
      `[${spot(src, "area(): i64 {\n    return 3")},${spot(src, "area(): i64 {")}]`,
      "the methods standing for Shape's area",
    );
    same(fact(r, "use"), fact(r, "interface"), "from a use of Shape's name");
    same(
      fact(r, "back"),
      `[${spot(src, "Shape {")}]`,
      "the interface Square satisfies",
    );
    same(fact(r, "none"), "[]", "a class satisfying nothing");
    exited(r, 0);
    removed(dir);
  },
  { timeout: 60_000 },
);

test(
  "go to type definition goes from a value to its class, interface or alias, and offers nothing for a type written in place",
  () => {
    const dir = scratch("fishc-lsp-");
    const src =
      'type Point = { x: i64; y: i64 };\ninterface Named {\n  name(): string;\n}\nclass Dog {\n  name(): string {\n    return "rex";\n  }\n}\nfunction greet(n: Named): string {\n  return n.name();\n}\nfunction origin(): Point {\n  return { x: 0, y: 0 };\n}\nfunction main() {\n  const d = new Dog();\n  const p = origin();\n  const q = { z: 1 };\n  const k: Dog | undefined = new Dog();\n  print(greet(d), p.x, q.z, k !== undefined);\n}\n';
    file(dir, "types.fsh", src);
    const r = run(
      dir,
      `const uri = uriOf(join(dir, "types.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, ${JSON.stringify(src)});
const _first = await s.next(published(uri));
const dog = await asked(s, "textDocument/typeDefinition", uri, ${JSON.stringify(spot(src, "d), p.x", 0))});
facts.set("class", canon(at(at(dog, "range"), "start")));
const named = await asked(s, "textDocument/typeDefinition", uri, ${JSON.stringify(spot(src, "n.name()", 0))});
facts.set("interface", canon(at(at(named, "range"), "start")));
const point = await asked(s, "textDocument/typeDefinition", uri, ${JSON.stringify(spot(src, "p.x,", 0))});
facts.set("alias", canon(at(at(point, "range"), "start")));
const maybe = await asked(s, "textDocument/typeDefinition", uri, ${JSON.stringify(spot(src, "k !==", 0))});
facts.set("optional", canon(at(at(maybe, "range"), "start")));
const inPlace = await asked(s, "textDocument/typeDefinition", uri, ${JSON.stringify(spot(src, "q.z", 0))});
facts.set("in place", canon(inPlace));
const code = await finish(s);
facts.set("exit", code);`,
    );
    same(fact(r, "class"), spot(src, "Dog {"), "a class instance's class");
    same(
      fact(r, "interface"),
      spot(src, "Named {"),
      "an interface parameter's interface",
    );
    same(fact(r, "alias"), spot(src, "Point ="), "an object type's alias");
    same(fact(r, "optional"), spot(src, "Dog {"), "an optional value's class");
    same(fact(r, "in place"), "null", "a type written in place");
    exited(r, 0);
    removed(dir);
  },
  { timeout: 60_000 },
);

test(
  "completion after a '.' offers the value's members, and again as the member's name is typed",
  () => {
    const dir = scratch("fishc-lsp-");
    const src =
      "class Point {\n  x: i64;\n  private secret: i64 = 0;\n  constructor(x: i64) {\n    this.x = x;\n  }\n  norm(): i64 {\n    return this.x * this.x;\n  }\n}\nfunction main() {\n  const p = new Point(3);\n  print(p.);\n}\n";
    const typed = src.replace("print(p.)", "print(p.n)");
    file(dir, "complete.fsh", src);
    const r = run(
      dir,
      `const uri = uriOf(join(dir, "complete.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, ${JSON.stringify(src)});
const first = await asked(s, "textDocument/completion", uri, ${JSON.stringify(spot(src, "p.)", 2))});
facts.set("members", canon(first));
await changed(s, uri, 2, ${JSON.stringify(typed)});
const again = await asked(s, "textDocument/completion", uri, ${JSON.stringify(spot(typed, "p.n)", 3))});
facts.set("typed", canon(again));
const outside = await asked(s, "textDocument/completion", uri, ${JSON.stringify(spot(typed, "print(", 3))});
facts.set("outside", canon(outside));
const code = await finish(s);
facts.set("exit", code);`,
    );
    const want = `{"isIncomplete":false,"items":[{"detail":"i64","kind":5,"label":"x"},{"kind":2,"label":"norm"}]}`;
    same(fact(r, "members"), want, "the members after the '.'");
    same(fact(r, "typed"), want, "the members as the name is typed");
    // Away from a '.', a name being typed completes to the names in scope, not to members.
    const outside = fact(r, "outside");
    same(
      String(
        outside.includes(`"label":"main"`) &&
          !outside.includes(`"label":"x"`) &&
          !outside.includes(`"label":"norm"`),
      ),
      "true",
      `completion away from a '.': ${outside}`,
    );
    exited(r, 0);
    removed(dir);
  },
  { timeout: 60_000 },
);

test(
  "a name being typed completes to the names in scope and to another file's export, with its import",
  () => {
    const dir = scratch("fishc-lsp-");
    const src = "function main() {\n  const size = 3;\n  print(sc);\n}\n";
    file(
      dir,
      "lib.fsh",
      "export function scale(x: i64): i64 {\n  return x * 2;\n}\n",
    );
    file(dir, "main.fsh", src);
    const r = run(
      dir,
      `const uri = uriOf(join(dir, "main.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, ${JSON.stringify(src)});
const typed = await asked(s, "textDocument/completion", uri, ${JSON.stringify(spot(src, "sc)", 2))});
facts.set("typed", canon(typed));
const code = await finish(s);
facts.set("exit", code);`,
    );
    const got = fact(r, "typed");
    const edit = JSON.stringify('import { scale } from "./lib.fsh";\n');
    const scale = `{"additionalTextEdits":[{"newText":${edit},"range":{"end":{"character":0,"line":0},"start":{"character":0,"line":0}}}],"detail":${JSON.stringify('import from "./lib.fsh"')},"kind":3,"label":"scale","sortText":"~scale"}`;
    same(
      String(got.includes(`{"kind":3,"label":"main"}`)),
      "true",
      `main in scope in ${got}`,
    );
    same(
      String(got.includes(`{"kind":6,"label":"size"}`)),
      "true",
      `size in scope in ${got}`,
    );
    same(
      String(got.includes(scale)),
      "true",
      `scale with its import in ${got}`,
    );
    exited(r, 0);
    removed(dir);
  },
  { timeout: 60_000 },
);

test(
  "an enum's members and a class's static fields are completed, defined and referenced",
  () => {
    const dir = scratch("fishc-lsp-");
    const src =
      "enum Color {\n  Red,\n  Green,\n}\nclass Counter {\n  static readonly limit: i64 = 10;\n}\nfunction main() {\n  const c = Color.Green;\n  console.log(c === Color.Red, Counter.limit, Color.Green);\n}\n";
    file(dir, "statics.fsh", src);
    const refs = ',"context":{"includeDeclaration":true}';
    const r = run(
      dir,
      `const uri = uriOf(join(dir, "statics.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, ${JSON.stringify(src)});
const _first = await s.next(published(uri));
const members = await asked(s, "textDocument/completion", uri, ${JSON.stringify(spot(src, "Color.Green;", 11))});
facts.set("members", canon(members));
const statics = await asked(s, "textDocument/completion", uri, ${JSON.stringify(spot(src, "Counter.limit,", 13))});
facts.set("statics", canon(statics));
const member = await asked(s, "textDocument/definition", uri, ${JSON.stringify(spot(src, "Color.Red,", 7))});
facts.set("member", canon(at(at(member, "range"), "start")));
const field = await asked(s, "textDocument/definition", uri, ${JSON.stringify(spot(src, "Counter.limit,", 9))});
facts.set("field", canon(at(at(field, "range"), "start")));
const green = await asked(s, "textDocument/references", uri, ${JSON.stringify(spot(src, "Green,", 1))}, ${JSON.stringify(refs)});
facts.set("green", starts(green));
const code = await finish(s);
facts.set("exit", code);`,
    );
    same(
      fact(r, "members"),
      `{"isIncomplete":false,"items":[{"kind":20,"label":"Red"},{"kind":20,"label":"Green"}]}`,
      "the enum's members",
    );
    same(
      fact(r, "statics"),
      `{"isIncomplete":false,"items":[{"kind":5,"label":"limit"}]}`,
      "the class's static fields",
    );
    same(fact(r, "member"), spot(src, "Red,"), "Color.Red's definition");
    same(fact(r, "field"), spot(src, "limit:"), "Counter.limit's definition");
    same(
      fact(r, "green"),
      `[${spot(src, "Green,")},${spot(src, "Green;")},${spot(src, "Green);")}]`,
      "Color.Green's references",
    );
    exited(r, 0);
    removed(dir);
  },
  { timeout: 60_000 },
);

test(
  "completion after a string's, an array's, a Map's or a Set's '.' offers what the checker accepts on it",
  () => {
    const dir = scratch("fishc-lsp-");
    const holders = [
      'const v = "hi";',
      "const v: i64[] = [1, 2];",
      "const v = new Map<string, i64>();",
      "const v = new Set<i64>();",
    ];
    let driver = "let s = await started(fishc, dir, 0);\n";
    for (let i: usize = 0; i < holders.length; i++) {
      const src = `function main() {\n  ${holders[i]!}\n  const _u = v.;\n}\n`;
      file(dir, `b${i}.fsh`, src);
      driver += `await opened(s, uriOf(join(dir, "b${i}.fsh")), ${JSON.stringify(src)});\n`;
      driver += `const r${i} = await asked(s, "textDocument/completion", uriOf(join(dir, "b${i}.fsh")), ${JSON.stringify(spot(src, "v.;", 2))});\n`;
      driver += `let n${i}: string[] = [];\nfor (const x of items(at(r${i}, "items"))) n${i}.push(shown(at(x, "label")) + ":" + shown(at(x, "kind")));\nfacts.set("b${i}", n${i}.join(" "));\n`;
    }
    driver += 'const code = await finish(s);\nfacts.set("exit", code);';
    const r = run(dir, driver);
    const methods = (names: string) =>
      names
        .split(" ")
        .map((n) => `${n}:2`)
        .join(" ");
    same(
      fact(r, "b0"),
      `length:10 ${methods("at charAt charCodeAt codePointAt concat endsWith graphemes includes indexOf isWellFormed lastIndexOf localeCompare match matchAll normalize padEnd padStart repeat replace replaceAll search slice split startsWith substring toLowerCase toUpperCase toWellFormed trim trimEnd trimStart")}`,
      "a string's members",
    );
    const array = fact(r, "b1");
    assert(
      array.startsWith("length:10 capacity:10 ") &&
        array.includes(" push:2") &&
        array.includes(" toSorted:2") &&
        !array.includes("toHex"),
      `an i64[]'s members: ${array}`,
    );
    same(
      fact(r, "b2"),
      `size:10 ${methods("clear delete entries forEach get getOrInsert getOrInsertComputed has keys set update values")}`,
      "a Map's members",
    );
    same(
      fact(r, "b3"),
      `size:10 ${methods("add clear delete difference entries forEach has intersection isDisjointFrom isSubsetOf isSupersetOf keys symmetricDifference union values")}`,
      "a Set's members",
    );
    exited(r, 0);
    removed(dir);
  },
  { timeout: 60_000 },
);

test(
  "signature help shows every overload's signature, a method's by its receiver and a class's constructor",
  () => {
    const dir = scratch("fishc-lsp-");
    const src =
      'class Point {\n  x: i64;\n  constructor(x: i64) {\n    this.x = x;\n  }\n  scaled(this: Ref<this>, by: i64, plus: i64): i64 {\n    return this.x * by + plus;\n  }\n}\nfunction pad(s: string): string;\nfunction pad(s: string, width: i64): string;\nfunction pad(s: string, width?: i64): string {\n  return width === undefined ? s : " " + s;\n}\nfunction main() {\n  const p = new Point(3);\n  console.log(p.scaled(2, 1), pad("ab", 6));\n}\n';
    const line = 'console.log(p.scaled(2, 1), pad("ab", 6));';
    const padding = src.replace(line, 'const _a = pad("ab", );');
    const scaling = src.replace(line, "const _b = p.scaled(2, );");
    const making = src.replace(line, "const _c = new Point();");
    file(dir, "signatures.fsh", src);
    const r = run(
      dir,
      `const uri = uriOf(join(dir, "signatures.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, ${JSON.stringify(src)});
await changed(s, uri, 2, ${JSON.stringify(padding)});
const overloads = await asked(s, "textDocument/signatureHelp", uri, ${JSON.stringify(spot(padding, '"ab", )', 6))});
facts.set("overloads", canon(overloads));
await changed(s, uri, 3, ${JSON.stringify(scaling)});
const method = await asked(s, "textDocument/signatureHelp", uri, ${JSON.stringify(spot(scaling, "(2, )", 4))});
facts.set("method", canon(method));
await changed(s, uri, 4, ${JSON.stringify(making)});
const made = await asked(s, "textDocument/signatureHelp", uri, ${JSON.stringify(spot(making, "Point()", 6))});
facts.set("new", canon(made));
const outside = await asked(s, "textDocument/signatureHelp", uri, ${JSON.stringify(spot(making, "main()", 5))});
facts.set("outside", canon(outside));
const code = await finish(s);
facts.set("exit", code);`,
    );
    same(
      fact(r, "overloads"),
      `{"activeParameter":1,"activeSignature":1,"signatures":[{"label":"pad(s: string): string","parameters":[{"label":[4,13]}]},{"label":"pad(s: string, width: i64): string","parameters":[{"label":[4,13]},{"label":[15,25]}]}]}`,
      "both overloads, the second active",
    );
    same(
      fact(r, "method"),
      `{"activeParameter":1,"activeSignature":0,"signatures":[{"label":"scaled(by: i64, plus: i64): i64","parameters":[{"label":[7,14]},{"label":[16,25]}]}]}`,
      "the method's signature, without 'this'",
    );
    same(
      fact(r, "new"),
      `{"activeParameter":0,"activeSignature":0,"signatures":[{"label":"new Point(x: i64)","parameters":[{"label":[10,16]}]}]}`,
      "the constructor's signature",
    );
    same(fact(r, "outside"), "null", "no help in a declaration's parameters");
    exited(r, 0);
    removed(dir);
  },
  { timeout: 60_000 },
);

type At = { line: i64; character: i64 };
type Outlined = {
  name: string;
  detail: string;
  kind: i64;
  range: { start: At; end: At };
  selectionRange: { start: At; end: At };
  children?: Outlined[];
};

// Each entry as `name kind [detail] firstLine-lastLine nameLine:nameColumn`, its children indented under it.
function outlined(
  entries: Ref<Outlined[]>,
  indent: string,
  out: Mut<string[]>,
): void {
  for (const e of entries) {
    out.push(
      `${indent}${e.name} ${e.kind} [${e.detail}] ${e.range.start.line}-${e.range.end.line} ${e.selectionRange.start.line}:${e.selectionRange.start.character}`,
    );
    if (e.children !== undefined) outlined(e.children!, indent + "  ", out);
  }
}

test("the outline lists functions, classes with their members and statics, and enums, with overloads folded", () => {
  const src = [
    "export function add(a: i64, b: i64): i64 {",
    "  return a + b;",
    "}",
    "function pick(n: i64): i64;",
    "function pick(s: string): i64;",
    "function pick(x: i64 | string): i64 {",
    "  return 0;",
    "}",
    "class Point {",
    "  x: i64;",
    "  static origin: i64 = 0;",
    "  constructor(x: i64) {",
    "    this.x = x;",
    "  }",
    "  get size(): i64 {",
    "    return this.x;",
    "  }",
    "  static make(): Point {",
    "    return new Point(0);",
    "  }",
    "}",
    "enum Color {",
    "  Red,",
    "  Green,",
    "}",
    "",
  ].join("\n");
  let lines: string[] = [];
  try {
    outlined(JSON.parse<Outlined[]>(outline(src)), "", lines);
  } catch (e) {
    assert(false, e.message);
  }
  same(
    lines.join("\n"),
    [
      "add 12 [(a: i64, b: i64): i64] 0-2 0:16",
      "pick 12 [(n: i64): i64 (+1 overload)] 3-7 3:9",
      "Point 5 [] 8-20 8:6",
      "  x 8 [i64] 9-9 9:2",
      "  origin 8 [static i64] 10-10 10:9",
      "  constructor 9 [(x: i64)] 11-13 11:2",
      "  size 7 [get] 14-16 14:6",
      "  make 6 [static (): Point] 17-19 17:9",
      "Color 10 [] 21-24 21:5",
      "  Red 22 [] 22-22 22:2",
      "  Green 22 [] 23-23 23:2",
    ].join("\n"),
    "the outline",
  );
  same(outline("function ("), "[]", "the outline of text that doesn't parse");
});

test("the outline lists interfaces and type aliases", () => {
  let lines: string[] = [];
  try {
    outlined(
      JSON.parse<Outlined[]>(
        outline("interface Shape {\n  area(): i64;\n}\ntype Id = i64;\n"),
      ),
      "",
      lines,
    );
  } catch (e) {
    assert(false, e.message);
  }
  same(
    lines.join("\n"),
    ["Shape 11 [] 0-2 0:10", "Id 5 [] 3-3 3:5"].join("\n"),
    "the outline",
  );
});

type Found = {
  name: string;
  kind: i64;
  location: { uri: string; range: { start: At; end: At } };
  containerName?: string;
};

// Each symbol as `name kind file:line container`.
function found(json: string): string {
  let out: string[] = [];
  try {
    for (const f of JSON.parse<Found[]>(json))
      out.push(
        `${f.name} ${f.kind} ${f.location.uri.slice(f.location.uri.lastIndexOf("/") + 1)}:${f.location.range.start.line} ${f.containerName ?? "-"}`,
      );
  } catch (e) {
    assert(false, e.message);
  }
  return out.join("\n");
}

test("workspace symbols are every file's declarations whose names hold the query's letters in order, in path order", () => {
  let files = new Map<string, string>();
  files.set(
    "/p/b.fsh",
    "export class UserStore {\n  findUser(): i64 {\n    return 0;\n  }\n}\nenum Role {\n  Admin,\n}\n",
  );
  files.set(
    "/p/a.fsh",
    "function parseUser(): i64 {\n  return 0;\n}\ninterface User {\n  name(): string;\n}\ntype UserId = i64;\nfunction other(): void {}\n",
  );
  files.set("/p/broken.fsh", "function (");
  same(
    found(workspaceSymbols(files, "user")),
    [
      "parseUser 12 a.fsh:0 -",
      "User 11 a.fsh:3 -",
      "UserId 5 a.fsh:6 -",
      "UserStore 5 b.fsh:0 -",
      "findUser 6 b.fsh:1 UserStore",
    ].join("\n"),
    "symbols matching 'user'",
  );
  same(
    found(workspaceSymbols(files, "pu")),
    "parseUser 12 a.fsh:0 -",
    "letters in order, not together",
  );
  same(
    found(workspaceSymbols(files, "ADM")),
    "Admin 22 b.fsh:6 Role",
    "case is ignored",
  );
  same(
    String(found(workspaceSymbols(files, "")).split("\n").length),
    "8",
    "an empty query finds everything",
  );
});

test(
  "formatting replaces the whole document with its formatted text, and gives no edit once formatted",
  () => {
    const dir = scratch("fishc-lsp-");
    const src = "function main(){\nprint( 1 )\n}\n";
    const formatted = "function main() {\n  print(1);\n}\n";
    file(dir, "format.fsh", src);
    const r = run(
      dir,
      `const uri = uriOf(join(dir, "format.fsh"));
const doc = "{\\"textDocument\\":{\\"uri\\":" + JSON.stringify(uri) + "},\\"options\\":{\\"tabSize\\":2,\\"insertSpaces\\":true}}";
let s = await started(fishc, dir, 0);
await opened(s, uri, ${JSON.stringify(src)});
const first = await s.request("textDocument/formatting", doc);
const edits = await s.next(answering(first));
facts.set("edits", canon(at(edits, "result")));
await changed(s, uri, 2, ${JSON.stringify(formatted)});
const second = await s.request("textDocument/formatting", doc);
const none = await s.next(answering(second));
facts.set("formatted", canon(at(none, "result")));
const code = await finish(s);
facts.set("exit", code);`,
    );
    same(
      fact(r, "edits"),
      `[{"newText":${JSON.stringify(formatted)},"range":{"end":{"character":0,"line":3},"start":{"character":0,"line":0}}}]`,
      "the formatting edit",
    );
    same(fact(r, "formatted"), "[]", "the edits once formatted");
    exited(r, 0);
    removed(dir);
  },
  { timeout: 60_000 },
);

test(
  "range formatting formats just the statements the selection touches",
  () => {
    const dir = scratch("fishc-lsp-");
    const src = "function main(){\nprint( 1 )\nprint( 2 )\n}\n";
    const formatted = "function main(){\n  print(1);\nprint( 2 )\n}\n";
    file(dir, "range.fsh", src);
    const r = run(
      dir,
      `const uri = uriOf(join(dir, "range.fsh"));
const doc = "{\\"textDocument\\":{\\"uri\\":" + JSON.stringify(uri) + "},\\"range\\":{\\"start\\":{\\"line\\":1,\\"character\\":0},\\"end\\":{\\"line\\":2,\\"character\\":0}},\\"options\\":{\\"tabSize\\":2,\\"insertSpaces\\":true}}";
let s = await started(fishc, dir, 0);
await opened(s, uri, ${JSON.stringify(src)});
const first = await s.request("textDocument/rangeFormatting", doc);
const edits = await s.next(answering(first));
facts.set("edits", canon(at(edits, "result")));
const code = await finish(s);
facts.set("exit", code);`,
    );
    same(
      fact(r, "edits"),
      `[{"newText":${JSON.stringify(formatted)},"range":{"end":{"character":0,"line":4},"start":{"character":0,"line":0}}}]`,
      "the range formatting edit",
    );
    exited(r, 0);
    removed(dir);
  },
  { timeout: 60_000 },
);

test(
  "code lenses run and debug main and each test",
  () => {
    const dir = scratch("fishc-lsp-");
    const src =
      'function main() {\n  print(1);\n}\n\ntest("adds", () => {\n  assert(1 + 1 === 2);\n});\n';
    file(dir, "lens.fsh", src);
    const r = run(
      dir,
      `const uri = uriOf(join(dir, "lens.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, ${JSON.stringify(src)});
const id = await s.request("textDocument/codeLens", "{\\"textDocument\\":{\\"uri\\":" + JSON.stringify(uri) + "}}");
let lenses: string[] = [];
const answered = await s.next(answering(id));
for (const l of items(at(answered, "result"))) lenses.push(canon(at(at(at(l, "range"), "start"), "line")) + " " + shown(at(at(l, "command"), "title")) + " " + shown(at(at(l, "command"), "command")) + " " + canon(item(at(at(l, "command"), "arguments"), 1)));
facts.set("lenses", lenses.join("; "));
const code = await finish(s);
facts.set("exit", code);`,
    );
    same(
      fact(r, "lenses"),
      `0 Run fsh.run null; 0 Debug fsh.debug null; 4 Run test fsh.runTest "adds"; 4 Debug test fsh.debugTest "adds"; 0 Explain borrows fsh.explainBorrows "main"`,
      "the lenses",
    );
    exited(r, 0);
    removed(dir);
  },
  { timeout: 60_000 },
);

test(
  "fish/explainBorrows explains a document's unsaved text, or one function in it, and gives another error as fishc check writes it",
  () => {
    const dir = scratch("fishc-lsp-");
    const src =
      "class P { n: i64; constructor(n: i64) { this.n = n; } }\nexport function take(p: P): void { console.log(p.n); }\nfunction moved(): void {\n  const a = new P(1);\n  take(a);\n  console.log(a.n);\n}\nfunction main() {\n  moved();\n}\n";
    const bad = 'function main() { const x: i64 = "no"; }\n';
    file(dir, "explain.fsh", "function main() {}\n");
    file(dir, "bad.fsh", bad);
    const r = run(
      dir,
      `const uri = uriOf(join(dir, "explain.fsh"));
const badUri = uriOf(join(dir, "bad.fsh"));
const doc = (u: string, name: string) => "{\\"textDocument\\":{\\"uri\\":" + JSON.stringify(u) + "}" + (name === "" ? "" : ",\\"name\\":" + JSON.stringify(name)) + "}";
let s = await started(fishc, dir, 0);
await opened(s, uri, ${JSON.stringify(src)});
await opened(s, badUri, ${JSON.stringify(bad)});
const one = await s.request("fish/explainBorrows", doc(uri, "moved"));
const oneReply = await s.next(answering(one));
facts.set("moved", shown(at(at(oneReply, "result"), "text")));
const all = await s.request("fish/explainBorrows", doc(uri, ""));
const allReply = await s.next(answering(all));
facts.set("whole", shown(at(at(allReply, "result"), "text")));
const gone = await s.request("fish/explainBorrows", doc(uri, "gone"));
const goneReply = await s.next(answering(gone));
facts.set("gone", canon(at(at(goneReply, "error"), "code")));
const other = await s.request("fish/explainBorrows", doc(badUri, ""));
const otherReply = await s.next(answering(other));
facts.set("other", shown(at(at(otherReply, "result"), "text")));
const code = await finish(s);
facts.set("exit", code);`,
    );
    const note =
      "'a' moved here: passing it to 'take' hands it over, as if 'take' kept it; pass 'a.clone()' to keep a copy";
    const moved = ` 3 | function moved(): void {
 4 |   const a = new P(1);
 5 |   take(a);
   |        ^ ${note}
 6 |   console.log(a.n);
   |               ^^^ error[E0201]: 'a.n' can't be used here because 'a' was moved
   |                   line 5: ${note}
   |                   the rest of this function isn't analysed past this error
 7 | }`;
    same(fact(r, "moved"), moved, "one function, from the unsaved text");
    assert(
      fact(r, "whole").includes(" 1 | class P") &&
        fact(r, "whole").includes("error[E0201]") &&
        fact(r, "whole").includes("10 | }"),
      `the whole document: ${fact(r, "whole")}`,
    );
    same(fact(r, "gone"), "-32602", "a function the document lacks");
    assert(
      fact(r, "other").includes("error[E0101]") &&
        fact(r, "other").includes("bad.fsh:1:34:"),
      `another error: ${fact(r, "other")}`,
    );
    exited(r, 0);
    removed(dir);
  },
  { timeout: 60_000 },
);

test(
  "hovering an error shows its explanation, and its quick fix and fish/explain give the whole of it",
  () => {
    const dir = scratch("fishc-lsp-");
    const bad = 'function main() { const x: i64 = "no"; }\n';
    file(dir, "bad.fsh", bad);
    const r = run(
      dir,
      `const uri = uriOf(join(dir, "bad.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, ${JSON.stringify(bad)});
const hovered = await asked(s, "textDocument/hover", uri, "{\\"line\\":0,\\"character\\":35}");
facts.set("hover", shown(at(at(hovered, "contents"), "value")));
const away = await asked(s, "textDocument/hover", uri, "{\\"line\\":0,\\"character\\":2}");
facts.set("away", canon(away));
const acting = await s.request("textDocument/codeAction", "{\\"textDocument\\":{\\"uri\\":" + JSON.stringify(uri) + "},\\"range\\":{\\"start\\":{\\"line\\":0,\\"character\\":35},\\"end\\":{\\"line\\":0,\\"character\\":35}},\\"context\\":{\\"diagnostics\\":[]}}");
const action = item(at(await s.next(answering(acting)), "result"), 0);
facts.set("action", shown(at(action, "title")) + " " + shown(at(action, "kind")) + " " + shown(at(at(action, "command"), "command")) + " " + canon(at(at(action, "command"), "arguments")) + " " + shown(at(item(at(action, "diagnostics"), 0), "code")));
const whole = await s.request("fish/explain", "{\\"code\\":\\"E0101\\"}");
facts.set("whole", shown(at(at(await s.next(answering(whole)), "result"), "text")));
const unknown = await s.request("fish/explain", "{\\"code\\":\\"E9999\\"}");
facts.set("unknown", canon(at(at(await s.next(answering(unknown)), "error"), "code")));
const code = await finish(s);
facts.set("exit", code);`,
    );
    const hover = fact(r, "hover");
    assert(
      hover.startsWith("**E0101**: mismatched types\n\n") &&
        !hover.includes("For example"),
      `the hover: ${hover}`,
    );
    same(fact(r, "away"), "null", "a hover off the error");
    same(
      fact(r, "action"),
      `Explain E0101: mismatched types quickfix fsh.explain ["E0101"] E0101`,
      "the quick fix",
    );
    const whole = fact(r, "whole");
    assert(
      whole.startsWith("E0101: mismatched types\n\n") &&
        whole.includes("For example, this fails:"),
      `the whole explanation: ${whole}`,
    );
    same(fact(r, "unknown"), "-32602", "a code fishc doesn't explain");
    exited(r, 0);
    removed(dir);
  },
  { timeout: 60_000 },
);

// `count` locals, each its own line, which an edit adds to a body.
function spares(count: usize): string {
  let out = "";
  for (let i: usize = 0; i < count; i++) out += `  const _spare${i} = v;\n`;
  return out;
}

test(
  "hover adds the layout of a binding's type, a union's tag and words, and a type's name in an annotation",
  () => {
    const dir = scratch("fishc-lsp-");
    const src =
      "class Pair {\n  a: i64 = 1;\n  b: boolean = true;\n}\nfunction main() {\n  const pair: Pair = new Pair();\n  const either: i64 | boolean = 2;\n  print(pair.a);\n  print(either);\n}\n";
    file(dir, "laid.fsh", src);
    const r = run(
      dir,
      `const uri = uriOf(join(dir, "laid.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, ${JSON.stringify(src)});
const _first = await s.next(published(uri));
const pair = await asked(s, "textDocument/hover", uri, ${JSON.stringify(spot(src, "print(pair", 7))});
facts.set("pair", shown(at(at(pair, "contents"), "value")));
const either = await asked(s, "textDocument/hover", uri, ${JSON.stringify(spot(src, "print(either", 7))});
facts.set("either", shown(at(at(either, "contents"), "value")));
const annotation = await asked(s, "textDocument/hover", uri, ${JSON.stringify(spot(src, ": Pair", 3))});
facts.set("annotation", shown(at(at(annotation, "contents"), "value")));
const code = await finish(s);
facts.set("exit", code);`,
    );
    const p = fact(r, "pair");
    assert(
      p.startsWith("```fsh\npair: Pair\n```") &&
        p.includes("```text\nPair\n") &&
        p.includes("  size   16 bytes, align 8\n") &&
        p.includes("  parts  2 parts, 7 bytes of padding\n"),
      `the binding's hover: ${p}`,
    );
    const e = fact(r, "either");
    assert(
      e.includes(
        "  union  an i32 tag at offset 0, then 1 i64 word at offset 8, for 2 members\n",
      ),
      `the union's hover: ${e}`,
    );
    const a = fact(r, "annotation");
    assert(
      a.startsWith("```fsh\ntype Pair\n```") &&
        a.includes("  size   16 bytes, align 8\n"),
      `the type name's hover: ${a}`,
    );
    exited(r, 0);
    removed(dir);
  },
  { timeout: 120_000 },
);

test("a declaration's doc comment is found before the words leading to its name, and only there", () => {
  const src =
    "/**\n * Adds one.\n * @param v the value\n */\nexport async function* inc(v: i64) {}\n/** A point. */ class P {\n  /** Its x. */\n  static readonly x: i64 = 1;\n}\n/* plain */ const a = 1;\n/** two */ const b = 1, c = 2;\n/**/ let d = 0;\n";
  same(
    docAt(src, src.indexOf("inc") as usize) ?? "none",
    "Adds one.\n@param v the value",
    "a function's doc behind export async function*",
  );
  same(
    docAt(src, src.indexOf("P {") as usize) ?? "none",
    "A point.",
    "a class's doc on its line",
  );
  same(
    docAt(src, src.indexOf("x:") as usize) ?? "none",
    "Its x.",
    "a static field's doc",
  );
  same(
    docAt(src, src.indexOf("a =") as usize) ?? "none",
    "none",
    "a plain comment",
  );
  same(
    docAt(src, src.indexOf("b =") as usize) ?? "none",
    "two",
    "the first declarator's doc",
  );
  same(
    docAt(src, src.indexOf("c =") as usize) ?? "none",
    "none",
    "a later declarator, past a comma",
  );
  same(
    docAt(src, src.indexOf("d =") as usize) ?? "none",
    "none",
    "an empty comment",
  );
});

test(
  "hover shows the doc comment of the declaration named there beneath its type",
  () => {
    const dir = scratch("fishc-lsp-");
    const src =
      "/** How many to add. */\nconst STEP: i64 = 2;\n/**\n * Adds the step.\n */\nfunction bump(v: i64): i64 {\n  return v + STEP;\n}\nfunction main() {\n  print(bump(1));\n}\n";
    file(dir, "doc.fsh", src);
    const r = run(
      dir,
      `const uri = uriOf(join(dir, "doc.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, ${JSON.stringify(src)});
const _first = await s.next(published(uri));
const step = await asked(s, "textDocument/hover", uri, ${JSON.stringify(spot(src, "STEP;", 1))});
facts.set("step", shown(at(at(step, "contents"), "value")));
const bump = await asked(s, "textDocument/hover", uri, ${JSON.stringify(spot(src, "bump(1)", 1))});
facts.set("bump", shown(at(at(bump, "contents"), "value")));
const code = await finish(s);
facts.set("exit", code);`,
    );
    const st = fact(r, "step");
    assert(
      st.includes("```\n\nHow many to add.\n\nDeclared in `doc.fsh:2`"),
      `the constant's hover: ${st}`,
    );
    const b = fact(r, "bump");
    assert(
      b.includes("```\n\nAdds the step.\n\nDeclared in `doc.fsh:6`"),
      `the function's hover: ${b}`,
    );
    exited(r, 0);
    removed(dir);
  },
  { timeout: 120_000 },
);

test(
  "each of several open documents, more than the server holds checks of, answers hover after edits to the others",
  () => {
    const dir = scratch("fishc-lsp-");
    const names = ["one", "two", "three", "four", "five", "six"];
    let driver = "let s = await started(fishc, dir, 0);\n";
    for (const n of names) {
      const src = `function ${n}(v: i64): i64 {\n  return v + 1;\n}\nfunction main() {\n  const ${n}Total = ${n}(1);\n  print(${n}Total);\n}\n`;
      file(dir, `${n}.fsh`, src);
      driver += `await opened(s, uriOf(join(dir, "${n}.fsh")), ${JSON.stringify(src)});\nconst _${n} = await s.next(published(uriOf(join(dir, "${n}.fsh"))));\n`;
    }
    for (let round: usize = 0; round < 2; round++) {
      for (const n of names) {
        const edited = `function ${n}(v: i64): i64 {\n${spares(round + 1)}  return v + 1;\n}\nfunction main() {\n  const ${n}Total = ${n}(1);\n  print(${n}Total);\n}\n`;
        driver += `await changed(s, uriOf(join(dir, "${n}.fsh")), ${round + 2}, ${JSON.stringify(edited)});\n`;
        driver += `const h${n}${round} = await asked(s, "textDocument/hover", uriOf(join(dir, "${n}.fsh")), ${JSON.stringify(spot(edited, `print(${n}`, 6))});\n`;
        driver += `facts.set("${n} ${round}", shown(at(at(h${n}${round}, "contents"), "value")));\n`;
      }
    }
    driver += 'const code = await finish(s);\nfacts.set("exit", code);';
    const r = run(dir, driver);
    for (let round: usize = 0; round < 2; round++) {
      for (const n of names)
        same(
          fact(r, `${n} ${round}`),
          `\`\`\`fsh\n${n}Total: i64\n\`\`\`\n\nDeclared in \`${n}.fsh:${6 + round}\`\n\n\`\`\`text\ni64\n  llvm   i64\n  size   8 bytes, align 8\n  value  Copy\n  drop   no drop\n\`\`\``,
          `the hover in ${n} after edit ${round + 1}`,
        );
    }
    exited(r, 0);
    removed(dir);
  },
  { timeout: 120_000 },
);

test(
  "a completion is checked again once a file it imports changes on disk",
  () => {
    const dir = scratch("fishc-lsp-");
    const lib =
      "export class Point {\n  x: i64;\n  constructor(x: i64) {\n    this.x = x;\n  }\n}\n";
    const grown = lib.replace("  x: i64;\n", "  x: i64;\n  z: i64 = 0;\n");
    const src =
      'import { Point } from "./lib.fsh";\nfunction main() {\n  const p = new Point(3);\n  print(p.);\n}\n';
    file(dir, "lib.fsh", lib);
    file(dir, "main.fsh", src);
    const r = run(
      dir,
      `const uri = uriOf(join(dir, "main.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, ${JSON.stringify(src)});
const first = await asked(s, "textDocument/completion", uri, ${JSON.stringify(spot(src, "p.)", 2))});
facts.set("before", canon(first));
const disk = await open(join(dir, "lib.fsh"), "w");
await disk.write(new TextEncoder().encode(${JSON.stringify(grown)}));
await disk.close();
await s.notify("textDocument/didSave", "{\\"textDocument\\":{\\"uri\\":" + JSON.stringify(uri) + "}}");
const after = await asked(s, "textDocument/completion", uri, ${JSON.stringify(spot(src, "p.)", 2))});
facts.set("after", canon(after));
const code = await finish(s);
facts.set("exit", code);`,
    );
    same(
      fact(r, "before"),
      `{"isIncomplete":false,"items":[{"detail":"i64","kind":5,"label":"x"}]}`,
      "the members before",
    );
    same(
      fact(r, "after"),
      `{"isIncomplete":false,"items":[{"detail":"i64","kind":5,"label":"x"},{"detail":"i64","kind":5,"label":"z"}]}`,
      "the members once lib.fsh changed on disk",
    );
    exited(r, 0);
    removed(dir);
  },
  { timeout: 60_000 },
);

function readOr(path: string): string {
  try {
    return readFileSync(path, "utf8");
  } catch (_e) {
    return "";
  }
}

test(
  "the client's options and settings turn hints and lenses off and on, and --log records the traffic",
  () => {
    const dir = scratch("fishc-lsp-");
    const src = "function main() {\n  print(1);\n}\n";
    file(dir, "toggle.fsh", src);
    const log = join(dir, "lsp.log");
    const r = run(
      dir,
      `const uri = uriOf(join(dir, "toggle.fsh"));
let s = await server(fishc, dir, 0, ${JSON.stringify(log)});
const init = await s.request("initialize", "{\\"capabilities\\":{\\"workspace\\":{\\"codeLens\\":{\\"refreshSupport\\":true}}},\\"initializationOptions\\":{\\"inlayHints\\":false,\\"codeLens\\":false}}");
const _init = await s.next(answering(init));
await s.notify("initialized");
await opened(s, uri, ${JSON.stringify(src)});
const doc = "{\\"textDocument\\":{\\"uri\\":" + JSON.stringify(uri) + "}";
const hints = await s.request("textDocument/inlayHint", doc + ",\\"range\\":{\\"start\\":{\\"line\\":0,\\"character\\":0},\\"end\\":{\\"line\\":3,\\"character\\":0}}}");
const hinted = await s.next(answering(hints));
facts.set("hints", canon(at(hinted, "result")));
const off = await s.request("textDocument/codeLens", doc + "}");
const offReply = await s.next(answering(off));
facts.set("off", canon(at(offReply, "result")));
await s.notify("workspace/didChangeConfiguration", "{\\"settings\\":{\\"fsh\\":{\\"codeLens\\":{\\"enabled\\":true}}}}");
const refresh = await s.next((m) => at(m, "method") === "workspace/codeLens/refresh");
facts.set("refresh", canon(at(refresh, "id")));
const on = await s.request("textDocument/codeLens", doc + "}");
const onReply = await s.next(answering(on));
facts.set("on", String(items(at(onReply, "result")).length));
const code = await finish(s);
facts.set("exit", code);`,
    );
    same(fact(r, "hints"), "[]", "the hints while turned off");
    same(fact(r, "off"), "[]", "the lenses while turned off");
    same(fact(r, "refresh"), `"fishc-1"`, "the refresh request's id");
    same(fact(r, "on"), "3", "the lenses once turned on");
    exited(r, 0);
    const lines = readOr(log)
      .split("\n")
      .filter((l) => l !== "");
    assert(
      lines.length > 0 &&
        lines.every((l) =>
          /^\[\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z\] (<-|->|!!) /.test(l),
        ),
      `the log's lines:\n${lines.join("\n")}`,
    );
    assert(
      lines.some((l) =>
        l.includes(`] <- {"jsonrpc":"2.0","id":1,"method":"initialize"`),
      ),
      `no initialize received in:\n${lines.join("\n")}`,
    );
    assert(
      lines.some((l) => l.includes(`] -> {"jsonrpc":"2.0","id":1,"result":`)),
      `no initialize result sent in:\n${lines.join("\n")}`,
    );
    removed(dir);
  },
  { timeout: 60_000 },
);

test("fishc lsp --log refuses a log it can't open", () => {
  const dir = scratch("fishc-lsp-");
  const ran = spawnSync(fishcPath(), [
    "lsp",
    "--log",
    join(dir, "missing", "lsp.log"),
  ]);
  same(String(ran.status ?? -1), "2", "the exit code");
  assert(
    text(ran.stderr).includes("fishc can't write the log"),
    text(ran.stderr),
  );
  removed(dir);
});

// The semantic tokens `wants` gives, each a name found by the text before it and `by` past it, its
// length, type and modifiers' bits, encoded as LSP encodes them, relative to the token before.
function tokens(
  src: string,
  wants: [string, usize, usize, usize, usize][],
): string {
  let out: string[] = [];
  let line: usize = 0;
  let character: usize = 0;
  for (const [needle, by, length, kind, bits] of wants) {
    const found = src.indexOf(needle);
    assert(found >= 0, `no '${needle}' in the source`);
    const lines = src.slice(0, found + (by as i64)).split("\n");
    const l = (lines.length - 1) as usize;
    const c = lines[lines.length - 1]!.length;
    out.push(
      `${l - line},${l === line ? c - character : c},${length},${kind},${bits}`,
    );
    line = l;
    character = c;
  }
  return `[${out.join(",")}]`;
}

test(
  "semantic tokens mark constant and mutable bindings, parameters and Mut borrows",
  () => {
    const dir = scratch("fishc-lsp-");
    const src =
      "type P = { x: i64 };\nfunction poke(m: Mut<P>, by: i64): i64 {\n  m.x = m.x + by;\n  return m.x;\n}\nfunction main() {\n  const fixed = 1;\n  let p: P = { x: 0 };\n  let total = poke(p, fixed);\n  total = total + 1;\n  print(total);\n}\n";
    file(dir, "tokens.fsh", src);
    const r = run(
      dir,
      `const uri = uriOf(join(dir, "tokens.fsh"));
let s = await started(fishc, dir, 0);
await opened(s, uri, ${JSON.stringify(src)});
const id = await s.request("textDocument/semanticTokens/full", "{\\"textDocument\\":{\\"uri\\":" + JSON.stringify(uri) + "}}");
const answered = await s.next(answering(id));
facts.set("tokens", canon(at(at(answered, "result"), "data")));
const code = await finish(s);
facts.set("exit", code);`,
    );
    const want = tokens(src, [
      ["poke(m", 5, 1, 1, 11],
      ["by: i64)", 0, 2, 1, 5],
      ["m.x = m", 0, 1, 1, 10],
      ["m.x = m", 6, 1, 1, 10],
      ["by;", 0, 2, 1, 4],
      ["return m", 7, 1, 1, 10],
      ["fixed = 1", 0, 5, 0, 3],
      ["p: P =", 0, 1, 0, 5],
      ["total = poke", 0, 5, 0, 5],
      ["p, fixed", 0, 1, 0, 4],
      ["fixed)", 0, 5, 0, 2],
      ["total = total", 0, 5, 0, 4],
      ["total = total", 8, 5, 0, 4],
      ["total);", 0, 5, 0, 4],
    ]);
    same(fact(r, "tokens"), want, "the tokens");
    exited(r, 0);
    removed(dir);
  },
  { timeout: 60_000 },
);
