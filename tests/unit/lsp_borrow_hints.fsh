// LSP borrow inlay hint tests: `textDocument/inlayHint` call-site borrow markers beside move markers.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { pathToFileURL } from "std:url";
import { Server, type Params } from "../../src/lsp.fsh";
import { removed, same, scratch } from "./support.fsh";

type Pos = { line: usize; character: usize };
type Range = { start: Pos; end: Pos };
type Hint = {
  position: Pos;
  label: string;
  paddingLeft?: boolean;
  paddingRight?: boolean;
  tooltip?: string;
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

function spot(src: string, needle: string, shift: usize = 0): Pos {
  const at = src.indexOf(needle);
  assert(at >= 0, `needle not found: ${needle}`);
  const target = (at as usize) + shift;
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

function allRange(): Range {
  return {
    start: { line: 0, character: 0 },
    end: { line: 999, character: 0 },
  };
}

function hintsIn(server: Mut<Server>, uri: string, range: Range): Hint[] {
  const params: Params = { textDocument: { uri }, range };
  const reply = server.request("textDocument/inlayHint", params);
  assert("result" in reply, "textDocument/inlayHint request failed");
  if (!("result" in reply)) return [];
  try {
    return JSON.parse<Hint[]>(reply.result);
  } catch (e) {
    assert(false, `invalid inlayHint JSON: ${e.message}`);
    return [];
  }
}

function borrowAndMoveHintsOf(hints: Ref<Hint[]>): Hint[] {
  let out: Hint[] = [];
  for (const h of hints)
    if (h.label === "ref" || h.label === "mut" || h.label === "move")
      out.push({ ...h });
  return out;
}

function summary(hints: Ref<Hint[]>): string {
  let parts: string[] = [];
  for (const h of hints) {
    const tip = h.tooltip !== undefined ? ` (${h.tooltip!})` : "";
    parts.push(`${h.position.line}:${h.position.character} ${h.label}${tip}`);
  }
  return parts.join(" | ");
}

test("read-only loan, mutable loan, and move call arguments emit borrow markers", () => {
  const dir = scratch("fishc-borrow-hints-");
  const src = [
    "class Holder {",
    "  count: usize;",
    "  constructor(xs: Ref<i64[]>) {",
    "    this.count = xs.length;",
    "  }",
    "  inspect(xs: Ref<i64[]>): usize {",
    "    return this.count + xs.length;",
    "  }",
    "  grow(xs: Mut<i64[]>, v: i64): void {",
    "    xs.push(v);",
    "  }",
    "}",
    "function readLen(xs: Ref<i64[]>): usize {",
    "  return xs.length;",
    "}",
    "function appendOne(xs: Mut<i64[]>): void {",
    "  xs.push(1);",
    "}",
    "function consume(xs: i64[]): usize {",
    "  let kept: i64[][] = [];",
    "  kept.push(xs);",
    "  return kept.length;",
    "}",
    "function main() {",
    "  let data: i64[] = [1, 2];",
    "  const h: Holder = new Holder(data);",
    "  print(readLen(data));",
    "  appendOne(data);",
    "  print(h.inspect(data));",
    "  h.grow(data, 3);",
    "  print(consume(data));",
    "}",
    "",
  ].join("\n");
  const path = writeDoc(dir, "modes.fsh", src);
  const uri = pathToFileURL(path).href;
  let server = new Server();
  openDoc(server, uri, src);

  const got = borrowAndMoveHintsOf(hintsIn(server, uri, allRange()));
  const pushArg = spot(src, "kept.push(xs)", 10);
  const ctorArg = spot(src, "new Holder(data)", 11);
  const readArg = spot(src, "readLen(data)", 8);
  const mutArg = spot(src, "appendOne(data)", 10);
  const methodReadArg = spot(src, "h.inspect(data)", 10);
  const methodMutArg = spot(src, "h.grow(data, 3)", 7);
  const moveArg = spot(src, "consume(data)", 8);
  same(
    summary(got),
    [
      `${pushArg.line}:${pushArg.character} move`,
      `${moveArg.line}:${moveArg.character} move`,
      `${ctorArg.line}:${ctorArg.character} ref (lent read-only (Ref))`,
      `${readArg.line}:${readArg.character} ref (lent read-only (Ref))`,
      `${mutArg.line}:${mutArg.character} mut (lent mutably (Mut))`,
      `${methodReadArg.line}:${methodReadArg.character} ref (lent read-only (Ref))`,
      `${methodMutArg.line}:${methodMutArg.character} mut (lent mutably (Mut))`,
    ].join(" | "),
    "constructor, function, and method arguments show ref, mut, and a single move hint",
  );
  for (const h of got) assert(h.paddingRight === true, "hint has paddingRight");
  removed(dir);
});

test("Copy arguments emit no borrow or move hints", () => {
  const dir = scratch("fishc-borrow-hints-");
  const src = [
    "function readNum(n: Ref<i64>): i64 {",
    "  return n;",
    "}",
    "function bumpNum(n: Mut<i64>): void {",
    "  n = n + 1;",
    "}",
    "function takeAll(n: i64, flag: boolean, label: string, pair: [i64, string]): i64 {",
    "  return flag ? n + (label.length as i64) + pair[0] : n;",
    "}",
    "function main() {",
    "  let n: i64 = 10;",
    "  const flag: boolean = true;",
    '  const label: string = "hi";',
    '  const pair: [i64, string] = [1, "a"];',
    "  print(readNum(n));",
    "  bumpNum(n);",
    "  print(takeAll(n, flag, label, pair));",
    "}",
    "",
  ].join("\n");
  const path = writeDoc(dir, "copy.fsh", src);
  const uri = pathToFileURL(path).href;
  let server = new Server();
  openDoc(server, uri, src);

  const got = borrowAndMoveHintsOf(hintsIn(server, uri, allRange()));
  same(summary(got), "", "no borrow or move hints for Copy arguments");
  removed(dir);
});

test("mutAndMove and off settings filter read-only borrow hints via initializationOptions and didChangeConfiguration", () => {
  const dir = scratch("fishc-borrow-hints-");
  const src = [
    "function readLen(xs: Ref<i64[]>): usize {",
    "  return xs.length;",
    "}",
    "function appendOne(xs: Mut<i64[]>): void {",
    "  xs.push(1);",
    "}",
    "function consume(xs: i64[]): usize {",
    "  let kept: i64[][] = [];",
    "  kept.push(xs);",
    "  return kept.length;",
    "}",
    "function main() {",
    "  let data: i64[] = [1, 2];",
    "  print(readLen(data));",
    "  appendOne(data);",
    "  print(consume(data));",
    "}",
    "",
  ].join("\n");
  const path = writeDoc(dir, "settings.fsh", src);
  const uri = pathToFileURL(path).href;

  const pushArg = spot(src, "kept.push(xs)", 10);
  const readArg = spot(src, "readLen(data)", 8);
  const mutArg = spot(src, "appendOne(data)", 10);
  const moveArg = spot(src, "consume(data)", 8);

  // Initialize directly in mutAndMove mode via initializationOptions.
  let server = new Server();
  const initParams: Params = {
    initializationOptions: { borrowHints: "mutAndMove" },
  };
  const initReply = server.request("initialize", initParams);
  assert("result" in initReply, "initialize succeeded");
  openDoc(server, uri, src);

  const mutAndMove = borrowAndMoveHintsOf(hintsIn(server, uri, allRange()));
  same(
    summary(mutAndMove),
    [
      `${pushArg.line}:${pushArg.character} move`,
      `${moveArg.line}:${moveArg.character} move`,
      `${mutArg.line}:${mutArg.character} mut (lent mutably (Mut))`,
    ].join(" | "),
    "mutAndMove suppresses read-only ref hints while keeping mut and move",
  );

  // Switch to "off" via workspace/didChangeConfiguration: borrow hints disappear, move hint stays.
  try {
    const offParams: Params = {
      settings: { fsh: { inlayHints: { borrows: "off" } } },
    };
    server.notified("workspace/didChangeConfiguration", offParams);
  } catch (e) {
    assert(false, `didChangeConfiguration failed: ${e.message}`);
  }
  const off = borrowAndMoveHintsOf(hintsIn(server, uri, allRange()));
  same(
    summary(off),
    [
      `${pushArg.line}:${pushArg.character} move`,
      `${moveArg.line}:${moveArg.character} move`,
    ].join(" | "),
    "off suppresses ref and mut borrow hints while preserving move hints",
  );

  // Switch back to "all" via workspace/didChangeConfiguration.
  try {
    const allParams: Params = {
      settings: { fsh: { inlayHints: { borrows: "all" } } },
    };
    server.notified("workspace/didChangeConfiguration", allParams);
  } catch (e) {
    assert(false, `didChangeConfiguration failed: ${e.message}`);
  }
  const all = borrowAndMoveHintsOf(hintsIn(server, uri, allRange()));
  same(
    summary(all),
    [
      `${pushArg.line}:${pushArg.character} move`,
      `${moveArg.line}:${moveArg.character} move`,
      `${readArg.line}:${readArg.character} ref (lent read-only (Ref))`,
      `${mutArg.line}:${mutArg.character} mut (lent mutably (Mut))`,
    ].join(" | "),
    "all shows ref, mut, and move hints",
  );
  removed(dir);
});

test("range filtering and generic deduplication for borrow hints", () => {
  const dir = scratch("fishc-borrow-hints-");
  const src = [
    "function readGeneric<T>(xs: Ref<T[]>): usize {",
    "  return xs.length;",
    "}",
    "function forward<T>(xs: Ref<T[]>): usize {",
    "  return readGeneric(xs);",
    "}",
    "function first() {",
    "  const a: i64[] = [1];",
    "  print(forward(a));",
    "}",
    "function second() {",
    '  const b: string[] = ["x"];',
    "  print(forward(b));",
    "}",
    "function main() {",
    "  first();",
    "  second();",
    "}",
    "",
  ].join("\n");
  const path = writeDoc(dir, "range_generic.fsh", src);
  const uri = pathToFileURL(path).href;
  let server = new Server();
  openDoc(server, uri, src);

  // `forward` is instantiated for both i64 and string, but `readGeneric(xs)` is hinted only once.
  const inForward = borrowAndMoveHintsOf(
    hintsIn(server, uri, {
      start: { line: 3, character: 0 },
      end: { line: 6, character: 0 },
    }),
  );
  const fwdArg = spot(src, "readGeneric(xs)", 12);
  same(
    summary(inForward),
    `${fwdArg.line}:${fwdArg.character} ref (lent read-only (Ref))`,
    "generic body call argument is deduplicated to one hint",
  );

  const onlyFirst = borrowAndMoveHintsOf(
    hintsIn(server, uri, {
      start: { line: 6, character: 0 },
      end: { line: 10, character: 0 },
    }),
  );
  const firstArg = spot(src, "forward(a)", 8);
  same(
    summary(onlyFirst),
    `${firstArg.line}:${firstArg.character} ref (lent read-only (Ref))`,
    "range filtering returns only first()'s borrow hint",
  );

  const onlySecond = borrowAndMoveHintsOf(
    hintsIn(server, uri, {
      start: { line: 10, character: 0 },
      end: { line: 14, character: 0 },
    }),
  );
  const secondArg = spot(src, "forward(b)", 8);
  same(
    summary(onlySecond),
    `${secondArg.line}:${secondArg.character} ref (lent read-only (Ref))`,
    "range filtering returns only second()'s borrow hint",
  );
  removed(dir);
});

test("invalid borrowHints wire strings are ignored without parse error and valid changes trigger refresh", () => {
  let server = new Server();
  // Initialize with an unrecognized borrowHints value alongside codeLens=false and refreshSupport=true.
  server.receive(
    JSON.stringify({
      jsonrpc: "2.0",
      id: 1,
      method: "initialize",
      params: {
        capabilities: { workspace: { inlayHint: { refreshSupport: true } } },
        initializationOptions: { borrowHints: "bogus", codeLens: false },
      },
    }),
  );
  assert(server.refreshHints === true, "initialize succeeded with refreshSupport");
  same(server.borrowHints, "all", "invalid initializationOptions.borrowHints keeps default");
  assert(server.codeLens === false, "other initializationOptions still apply");
  assert(server.refreshes === 0, "no refresh sent during initialize");

  // Valid change via workspace/didChangeConfiguration triggers workspace/inlayHint/refresh.
  server.receive(
    JSON.stringify({
      jsonrpc: "2.0",
      method: "workspace/didChangeConfiguration",
      params: {
        settings: { fsh: { inlayHints: { borrows: "mutAndMove" } } },
      },
    }),
  );
  same(server.borrowHints, "mutAndMove", "valid borrows setting applied");
  assert(server.refreshes === 1, "changing borrows triggers workspace/inlayHint/refresh");

  // Invalid borrows string via workspace/didChangeConfiguration does not fail or clobber state.
  server.receive(
    JSON.stringify({
      jsonrpc: "2.0",
      method: "workspace/didChangeConfiguration",
      params: {
        settings: {
          fsh: {
            inlayHints: { borrows: "invalid-mode" },
            codeLens: { enabled: true },
          },
        },
      },
    }),
  );
  same(server.borrowHints, "mutAndMove", "invalid borrows string preserves existing mode");
  assert(server.codeLens === true, "other settings in the same notification still apply");
  assert(server.refreshes === 1, "unchanged borrows does not trigger another refresh");
});
