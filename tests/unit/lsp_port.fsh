// LSP "Port this function to Fish" code action tests: porting a TypeScript function into a
// sibling `.fsh` file and publishing the Fish checker's remaining diagnostics for it.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { pathToFileURL } from "std:url";
import { Server, type Params } from "../../src/lsp.fsh";
import { removed, same, scratch } from "./support.fsh";

type PublishedNotice = {
  uri: string;
  diagnostics: { code: string; message: string; severity: i64 }[];
};

type DocChange = {
  kind?: string;
  uri?: string;
  textDocument?: { uri: string; version: i64 | null };
  edits?: {
    range: {
      start: { line: usize; character: usize };
      end: { line: usize; character: usize };
    };
    newText: string;
  }[];
};

type ActionItem = {
  title: string;
  kind: string;
  edit?: { documentChanges?: DocChange[] };
  data?: {
    action?: string;
    uri: string;
    range: {
      start: { line: usize; character: usize };
      end: { line: usize; character: usize };
    };
  };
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
  const params: Params = { textDocument: { uri, text } };
  try {
    server.notified("textDocument/didOpen", params);
  } catch (e) {
    assert(false, `didOpen failed: ${e.message}`);
  }
}

function codeActionAt(
  server: Mut<Server>,
  uri: string,
  line: usize,
  character: usize,
): ActionItem[] {
  const params: Params = {
    textDocument: { uri },
    range: {
      start: { line, character },
      end: { line, character },
    },
    context: { diagnostics: [] },
  };
  const reply = server.request("textDocument/codeAction", params);
  assert("result" in reply, "codeAction request failed");
  if (!("result" in reply)) return [];
  try {
    return JSON.parse<ActionItem[]>(reply.result);
  } catch (e) {
    assert(false, `invalid codeAction JSON: ${e.message}`);
    return [];
  }
}

function publishedFor(server: Ref<Server>, uri: string): PublishedNotice[] {
  let out: PublishedNotice[] = [];
  if (server.notifications === undefined) return out;
  for (const n of server.notifications!) {
    if (n.method !== "textDocument/publishDiagnostics") continue;
    try {
      const parsed = JSON.parse<PublishedNotice>(n.params);
      if (parsed.uri === uri) out.push(parsed);
    } catch (_e) {}
  }
  return out;
}

test(
  "LSP port function: creates the sibling .fsh file with needed local types and checks it",
  () => {
    const dir = scratch("fishc-lsp-port-");
    const tsSrc = [
      "export type User = { name: string; nick?: string };",
      "",
      "export function rename(user: User, name: string): void {",
      "  user.name = name;",
      "}",
      "",
      "export function unrelated(n: number): number {",
      "  return n + 1;",
      "}",
      "",
    ].join("\n");
    const tsPath = writeDoc(dir, "users.ts", tsSrc);
    const tsUri = pathToFileURL(tsPath).href;
    const fshUri = pathToFileURL(join(dir, "users.fsh")).href;

    let server = new Server();
    server.notifications = [];
    openDoc(server, tsUri, tsSrc);

    // Cursor inside `rename` (line 3: `  user.name = name;`).
    const actions = codeActionAt(server, tsUri, 3, 4);
    same(String(actions.length), "1", "one port code action");
    const act: Ref<ActionItem> = actions[0]!;
    same(act.title, "Port this function to Fish", "action title");
    same(act.kind, "refactor.rewrite", "action kind");
    assert(act.edit !== undefined, "action has WorkspaceEdit");
    const changes: DocChange[] =
      act.edit!.documentChanges !== undefined
        ? act.edit!.documentChanges!.clone()
        : [];
    same(String(changes.length), "2", "CreateFile + TextDocumentEdit");
    same(changes[0]!.kind ?? "", "create", "first change creates sibling .fsh");
    same(changes[0]!.uri ?? "", fshUri, "created URI is sibling .fsh");
    same(
      changes[1]!.textDocument?.uri ?? "",
      fshUri,
      "edit targets sibling .fsh",
    );
    const newText = changes[1]!.edits![0]!.newText;
    assert(
      newText.includes("nick: Option<string>"),
      `ported type missing Option<string>:\n${newText}`,
    );
    assert(
      newText.includes("user: Mut<User> /* fish: review */"),
      `ported function missing Mut<User> borrow:\n${newText}`,
    );
    assert(
      !newText.includes("unrelated"),
      `ported snippet should not include unrelated function:\n${newText}`,
    );
    // Diagnostics were published for the sibling `.fsh` URI with zero errors.
    const fshNotices = publishedFor(server, fshUri);
    assert(
      fshNotices.length > 0,
      "expected publishDiagnostics for sibling .fsh",
    );
    const last: Ref<PublishedNotice> = fshNotices[fshNotices.length - 1]!;
    same(
      String(last.diagnostics.length),
      "0",
      "clean ported function diagnostics",
    );

    // Cursor on the type alias (outside any function) offers no port action.
    const none = codeActionAt(server, tsUri, 0, 5);
    same(String(none.length), "0", "no port action outside a function");
    removed(dir);
  },
  { timeout: 120_000 },
);

test(
  "LSP port function: remaining Fish errors publish checker diagnostics for the sibling .fsh",
  () => {
    const dir = scratch("fishc-lsp-port-err-");
    const tsSrc = [
      "export function broken(n: number): number {",
      '  return "not a number";',
      "}",
      "",
    ].join("\n");
    const tsPath = writeDoc(dir, "broken.ts", tsSrc);
    const tsUri = pathToFileURL(tsPath).href;
    const fshUri = pathToFileURL(join(dir, "broken.fsh")).href;

    let server = new Server();
    server.notifications = [];
    openDoc(server, tsUri, tsSrc);

    const actions = codeActionAt(server, tsUri, 1, 4);
    same(String(actions.length), "1", "one port code action");
    const newText = actions[0]!.edit!.documentChanges![1]!.edits![0]!.newText;
    assert(
      newText.includes('return "not a number"'),
      `ported body kept intact:\n${newText}`,
    );
    assert(
      !newText.includes("todo("),
      `editor port action should keep body instead of stubbing todo():\n${newText}`,
    );

    const fshNotices = publishedFor(server, fshUri);
    assert(
      fshNotices.length > 0,
      "expected publishDiagnostics for sibling .fsh",
    );
    const diags = fshNotices[fshNotices.length - 1]!.diagnostics.clone();
    assert(
      diags.length > 0,
      "expected remaining checker diagnostics on ported function",
    );
    assert(
      diags.some((d) => d.severity === 1 && d.message.includes("not assignable")),
      `expected type mismatch error, got: ${JSON.stringify(diags)}`,
    );
    removed(dir);
  },
  { timeout: 120_000 },
);

test(
  "LSP port function: appends to existing sibling .fsh without duplicating already-declared types",
  () => {
    const dir = scratch("fishc-lsp-port-append-");
    const existingFsh = [
      "export type User = { name: string; nick: Option<string> };",
      "",
      "export function rename(user: Mut<User>, name: string): void {",
      "  user.name = name;",
      "}",
      "",
    ].join("\n");
    writeDoc(dir, "users.fsh", existingFsh);
    const tsSrc = [
      "export type User = { name: string; nick?: string };",
      "",
      "export function greet(user: User): string {",
      "  return user.name;",
      "}",
      "",
    ].join("\n");
    const tsPath = writeDoc(dir, "users.ts", tsSrc);
    const tsUri = pathToFileURL(tsPath).href;
    const fshUri = pathToFileURL(join(dir, "users.fsh")).href;

    let server = new Server();
    server.notifications = [];
    openDoc(server, tsUri, tsSrc);

    const actions = codeActionAt(server, tsUri, 3, 4);
    same(String(actions.length), "1", "one port code action");
    const changes: DocChange[] =
      actions[0]!.edit!.documentChanges !== undefined
        ? actions[0]!.edit!.documentChanges!.clone()
        : [];
    same(String(changes.length), "1", "only TextDocumentEdit when .fsh exists");
    same(
      changes[0]!.textDocument?.uri ?? "",
      fshUri,
      "edit targets existing sibling .fsh",
    );
    const edit = changes[0]!.edits![0]!.clone();
    same(String(edit.range.start.line), "5", "appends at end of existing .fsh");
    assert(
      !edit.newText.includes("export type User"),
      `should not duplicate existing User type:\n${edit.newText}`,
    );
    assert(
      edit.newText.includes("export function greet"),
      `should append greet:\n${edit.newText}`,
    );
    removed(dir);
  },
  { timeout: 120_000 },
);

test(
  "LSP port function: deferred codeAction/resolve builds edit and publishes diagnostics only when picked",
  () => {
    const dir = scratch("fishc-lsp-port-resolve-");
    const tsSrc = [
      "export const double = (n: number): number => {",
      "  var out = n * 2;",
      "  return out;",
      "};",
      "",
    ].join("\n");
    const tsPath = writeDoc(dir, "math.tsx", tsSrc);
    const tsUri = pathToFileURL(tsPath).href;
    const fshUri = pathToFileURL(join(dir, "math.fsh")).href;

    let server = new Server();
    server.notifications = [];
    const initParams: Params = {
      capabilities: {
        textDocument: {
          codeAction: { resolveSupport: { properties: ["edit"] } },
        },
      },
    };
    const _init = server.request("initialize", initParams);
    openDoc(server, tsUri, tsSrc);

    const actions = codeActionAt(server, tsUri, 1, 4);
    same(String(actions.length), "1", "one unresolved port action");
    const unresolved: Ref<ActionItem> = actions[0]!;
    same(unresolved.title, "Port this function to Fish", "title");
    assert(unresolved.edit === undefined, "no edit before resolve");
    assert(unresolved.data !== undefined, "data carried for resolve");
    same(unresolved.data!.action ?? "", "port", "resolve action tag");
    same(
      String(publishedFor(server, fshUri).length),
      "0",
      "no diagnostics published before resolve",
    );

    const resolveParams: Params = {
      data: unresolved.data!.clone(),
    };
    const resolved = server.request("codeAction/resolve", resolveParams);
    assert("result" in resolved, "codeAction/resolve succeeded");
    if ("result" in resolved) {
      let item: ActionItem | undefined = undefined;
      try {
        item = JSON.parse<ActionItem>(resolved.result);
      } catch (e) {
        assert(false, `invalid resolve JSON: ${e.message}`);
      }
      const newText = item!.edit!.documentChanges![1]!.edits![0]!.newText;
      assert(
        newText.includes("const out = n * 2") && !newText.includes("var out"),
        `var should be rewritten to const:\n${newText}`,
      );
    }
    assert(
      publishedFor(server, fshUri).length > 0,
      "diagnostics published on resolve",
    );

    // Class methods are offered and ported as exported Fish functions.
    const clsSrc = [
      "export class Calc {",
      "  public inc(n: number): number {",
      "    return n + 1;",
      "  }",
      "}",
      "",
    ].join("\n");
    const clsPath = writeDoc(dir, "calc.ts", clsSrc);
    const clsUri = pathToFileURL(clsPath).href;
    openDoc(server, clsUri, clsSrc);
    const clsActions = codeActionAt(server, clsUri, 2, 6);
    same(String(clsActions.length), "1", "one port action on class method");
    const clsResolveParams: Params = { data: clsActions[0]!.data!.clone() };
    const clsResolved = server.request("codeAction/resolve", clsResolveParams);
    assert("result" in clsResolved, "class method resolve succeeded");
    if ("result" in clsResolved) {
      let clsItem: ActionItem | undefined = undefined;
      try {
        clsItem = JSON.parse<ActionItem>(clsResolved.result);
      } catch (e) {
        assert(false, `invalid class resolve JSON: ${e.message}`);
      }
      const clsText = clsItem!.edit!.documentChanges![1]!.edits![0]!.newText;
      assert(
        clsText.includes("export function inc("),
        `class method should port to exported function:\n${clsText}`,
      );
    }

    // Declaration files (.d.ts and .d.mts) never offer port actions.
    const dtsPath = writeDoc(dir, "types.d.ts", "export function f(): void;\n");
    const dtsUri = pathToFileURL(dtsPath).href;
    openDoc(server, dtsUri, "export function f(): void;\n");
    same(
      String(codeActionAt(server, dtsUri, 0, 5).length),
      "0",
      "no port action on .d.ts",
    );
    const dmtsPath = writeDoc(
      dir,
      "types.d.mts",
      "export function g(): void;\n",
    );
    const dmtsUri = pathToFileURL(dmtsPath).href;
    openDoc(server, dmtsUri, "export function g(): void;\n");
    same(
      String(codeActionAt(server, dmtsUri, 0, 5).length),
      "0",
      "no port action on .d.mts",
    );
    removed(dir);
  },
  { timeout: 120_000 },
);

test(
  "LSP port function: ports into a new sibling .fsh inside a fish.toml package with relative imports",
  () => {
    const dir = scratch("fishc-lsp-port-pkg-");
    writeDoc(
      dir,
      "fish.toml",
      '[package]\nname = "demo"\nversion = "0.1.0"\nentry = "main.fsh"\n',
    );
    writeDoc(
      dir,
      "util.fsh",
      "export function helper(n: f64): f64 {\n  return n * 2;\n}\n",
    );
    const tsSrc = [
      'import { helper } from "./util.ts";',
      "",
      "export function compute(n: number): number {",
      "  return helper(n) + 1;",
      "}",
      "",
      "export class Stream {",
      "  *items(): Generator<number> {",
      "    yield 1;",
      "  }",
      "}",
      "",
    ].join("\n");
    const tsPath = writeDoc(dir, "app.ts", tsSrc);
    const tsUri = pathToFileURL(tsPath).href;
    const fshUri = pathToFileURL(join(dir, "app.fsh")).href;

    let server = new Server();
    server.notifications = [];
    openDoc(server, tsUri, tsSrc);

    // Port `compute` into brand-new `app.fsh` inside a `fish.toml` package.
    const actions = codeActionAt(server, tsUri, 3, 6);
    same(String(actions.length), "1", "one port action in fish.toml package");
    assert(actions[0]!.edit !== undefined, "edit created without ENOENT");
    const changes: DocChange[] =
      actions[0]!.edit!.documentChanges !== undefined
        ? actions[0]!.edit!.documentChanges!.clone()
        : [];
    same(String(changes.length), "2", "CreateFile + TextDocumentEdit");
    const newText = changes[1]!.edits![0]!.newText;
    assert(
      newText.includes('from "./util.fsh"') ||
        newText.includes('from "./util.ts"'),
      `expected relative import in ported snippet:\n${newText}`,
    );
    assert(
      newText.includes("export function compute("),
      `expected compute in ported snippet:\n${newText}`,
    );
    const fshNotices = publishedFor(server, fshUri);
    assert(
      fshNotices.length > 0,
      "expected publishDiagnostics for new app.fsh",
    );
    same(
      String(fshNotices[fshNotices.length - 1]!.diagnostics.length),
      "0",
      "clean diagnostics for relative import inside fish.toml package",
    );

    // Generator method `*items()` does not emit a duplicate `*`.
    const genActions = codeActionAt(server, tsUri, 8, 6);
    same(String(genActions.length), "1", "one port action on generator method");
    assert(genActions[0]!.edit !== undefined, "generator method edit built");
    const genText =
      genActions[0]!.edit!.documentChanges![1]!.edits![0]!.newText;
    assert(
      genText.includes("export function* items(") &&
        !genText.includes("function* *items("),
      `generator method should not duplicate '*':\n${genText}`,
    );
    removed(dir);
  },
  { timeout: 120_000 },
);
