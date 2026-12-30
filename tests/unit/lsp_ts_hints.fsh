// LSP ownership hints on open TypeScript files: parameter borrow/mut/move hints,
// clone-needed hints, checker refusal hints and diagnostics, hover, and caching.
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
type HoverResult = {
  contents: { kind: string; value: string };
  range: Range;
};
type PublishedNotice = {
  uri: string;
  diagnostics: {
    range: Range;
    severity: i64;
    code: string;
    source: string;
    message: string;
  }[];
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

function openDoc(
  server: Mut<Server>,
  uri: string,
  text: string,
  version: i64 = 1,
): void {
  const params: Params = { textDocument: { uri, text, version } };
  try {
    server.notified("textDocument/didOpen", params);
  } catch (e) {
    assert(false, `didOpen failed: ${e.message}`);
  }
}

function changeDoc(
  server: Mut<Server>,
  uri: string,
  text: string,
  version: i64,
): void {
  const params: Params = {
    textDocument: { uri, version },
    contentChanges: [{ text }],
  };
  try {
    server.notified("textDocument/didChange", params);
  } catch (e) {
    assert(false, `didChange failed: ${e.message}`);
  }
}

function closeDoc(server: Mut<Server>, uri: string): void {
  const params: Params = { textDocument: { uri } };
  try {
    server.notified("textDocument/didClose", params);
  } catch (e) {
    assert(false, `didClose failed: ${e.message}`);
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

function hoverAt(
  server: Mut<Server>,
  uri: string,
  position: Pos,
): HoverResult | undefined {
  const params: Params = { textDocument: { uri }, position };
  const reply = server.request("textDocument/hover", params);
  assert("result" in reply, "textDocument/hover request failed");
  if (!("result" in reply) || reply.result === "null") return undefined;
  try {
    return JSON.parse<HoverResult>(reply.result);
  } catch (e) {
    assert(false, `invalid hover JSON: ${e.message}`);
    return undefined;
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
  "TS ownership hints: Ref, Mut, move, clone, and refused functions via sketch and per-function trials",
  () => {
    const dir = scratch("fishc-lsp-ts-hints-");
    const tsSrc = [
      "export function readSum(xs: number[]): number {",
      "  let total: number = 0;",
      "  for (const x of xs) total += x;",
      "  return total;",
      "}",
      "",
      "export function appendOne(arr: number[]): void {",
      "  arr.push(1);",
      "}",
      "",
      "export function take(buf: number[]): number[] {",
      "  return buf;",
      "}",
      "",
      "export function forward(items: number[]): number[] {",
      "  return take(items);",
      "}",
      "",
      "export function doubleUse(): number[] {",
      "  const data: number[] = [1, 2];",
      "  const a = take(data);",
      "  const b = take(data);",
      "  return b;",
      "}",
      "",
      "export function dynamicCode(code: string): void {",
      "  eval(code);",
      "}",
      "",
    ].join("\n");
    const tsPath = writeDoc(dir, "sample.ts", tsSrc);
    const tsUri = pathToFileURL(tsPath).href;

    let server = new Server();
    server.notifications = [];
    openDoc(server, tsUri, tsSrc, 1);

    // Lazy / idle: didOpen alone does not run the per-function checker trials.
    same(String(server.tsAnalysisRuns), "0", "didOpen does not eagerly analyze");

    const hints = hintsIn(server, tsUri, allRange());
    same(String(server.tsAnalysisRuns), "1", "first inlayHint runs analysis once");

    const readPos = spot(tsSrc, "xs: number[]");
    const mutPos = spot(tsSrc, "arr: number[]");
    const movePos = spot(tsSrc, "buf: number[]");
    const fwdPos = spot(tsSrc, "items: number[]");
    const clonePos = spot(tsSrc, "take(data)", 9);
    const refusedLine = spot(tsSrc, "dynamicCode").line;

    assert(
      hints.some(
        (h) =>
          h.label === "Ref" &&
          h.position.line === readPos.line &&
          h.position.character === readPos.character,
      ),
      `expected Ref hint at readLen(xs), got: ${JSON.stringify(hints)}`,
    );
    assert(
      hints.some(
        (h) =>
          h.label === "Mut" &&
          h.position.line === mutPos.line &&
          h.position.character === mutPos.character,
      ),
      `expected Mut hint at appendOne(arr), got: ${JSON.stringify(hints)}`,
    );
    assert(
      hints.some(
        (h) =>
          h.label === "move" &&
          h.position.line === movePos.line &&
          h.position.character === movePos.character,
      ),
      `expected move hint at take(buf), got: ${JSON.stringify(hints)}`,
    );
    assert(
      hints.some(
        (h) =>
          h.label === "move" &&
          h.position.line === fwdPos.line &&
          h.position.character === fwdPos.character,
      ),
      `expected per-function trial to refine forward(items) to move, got: ${JSON.stringify(hints)}`,
    );
    assert(
      hints.some(
        (h) =>
          h.label === "clone" &&
          h.position.line === clonePos.line &&
          h.position.character === clonePos.character,
      ),
      `expected clone hint at take(data), got: ${JSON.stringify(hints)}`,
    );
    assert(
      hints.some(
        (h) =>
          h.label.startsWith("fish: refused:") &&
          h.position.line === refusedLine,
      ),
      `expected refused hint on dynamicCode, got: ${JSON.stringify(hints)}`,
    );
    // Functions that converged (including doubleUse with clone) are not marked refused.
    assert(
      !hints.some(
        (h) =>
          h.label.startsWith("fish: refused:") &&
          h.position.line !== refusedLine,
      ),
      `unexpected refused hint on clean function: ${JSON.stringify(hints)}`,
    );

    // Refused function is also published as an informational diagnostic under source "fish-port".
    const notices = publishedFor(server, tsUri);
    assert(notices.length > 0, "expected publishDiagnostics for sample.ts");
    const lastDiags = notices[notices.length - 1]!.diagnostics.clone();
    assert(
      lastDiags.some(
        (d) =>
          d.source === "fish-port" &&
          d.code === "fish-refused" &&
          d.severity === 3 &&
          d.range.start.line === refusedLine &&
          d.message.includes("dynamicCode"),
      ),
      `expected fish-port refusal diagnostic on dynamicCode, got: ${JSON.stringify(lastDiags)}`,
    );

    // Hover on parameter, clone site, and refused function uses the cached analysis (0 recomputation).
    const readHover = hoverAt(server, tsUri, readPos);
    assert(
      readHover !== undefined &&
        readHover!.contents.value.includes("Ref") &&
        readHover!.contents.value.includes("xs"),
      `unexpected hover on xs: ${JSON.stringify(readHover)}`,
    );
    const refusedHover = hoverAt(server, tsUri, spot(tsSrc, "dynamicCode"));
    assert(
      refusedHover !== undefined &&
        refusedHover!.contents.value.includes("dynamicCode"),
      `unexpected hover on dynamicCode: ${JSON.stringify(refusedHover)}`,
    );
    same(
      String(server.tsAnalysisRuns),
      "1",
      "hover reuses cached analysis without recomputing",
    );

    removed(dir);
  },
  { timeout: 120_000 },
);

test(
  "TS ownership hints: caching, didChange invalidation, didClose eviction, and .d.ts skip",
  () => {
    const dir = scratch("fishc-lsp-ts-cache-");
    const v1 = [
      "export function inspect(xs: number[]): number {",
      "  return xs.length;",
      "}",
      "",
    ].join("\n");
    const v2 = [
      "export function inspect(xs: number[]): number {",
      "  xs.push(42);",
      "  return xs.length;",
      "}",
      "",
    ].join("\n");
    const tsPath = writeDoc(dir, "cache.ts", v1);
    const tsUri = pathToFileURL(tsPath).href;

    let server = new Server();
    server.notifications = [];
    openDoc(server, tsUri, v1, 1);

    const first = hintsIn(server, tsUri, allRange());
    same(String(server.tsAnalysisRuns), "1", "first request runs analysis");
    assert(
      first.some((h) => h.label === "Ref"),
      `expected Ref in v1: ${JSON.stringify(first)}`,
    );

    // Second request on same version returns cached result with 0 recomputation.
    const second = hintsIn(server, tsUri, allRange());
    same(String(server.tsAnalysisRuns), "1", "second request hits cache");
    same(JSON.stringify(second), JSON.stringify(first), "cached hints match");

    // didChange invalidates cache without eagerly recomputing.
    changeDoc(server, tsUri, v2, 2);
    assert(!server.tsHints.has(tsUri), "didChange invalidates cache entry");
    same(
      String(server.tsAnalysisRuns),
      "1",
      "didChange does not synchronously recompute",
    );

    // Next inlayHint recomputes and reflects Mut instead of Ref.
    const updated = hintsIn(server, tsUri, allRange());
    same(String(server.tsAnalysisRuns), "2", "request after edit recomputes");
    assert(
      updated.some((h) => h.label === "Mut"),
      `expected Mut in v2: ${JSON.stringify(updated)}`,
    );
    assert(
      !updated.some((h) => h.label === "Ref"),
      `expected Ref gone in v2: ${JSON.stringify(updated)}`,
    );

    // didClose evicts cache and version entries.
    closeDoc(server, tsUri);
    assert(!server.tsHints.has(tsUri), "didClose evicts tsHints cache");
    assert(!server.tsVersions.has(tsUri), "didClose evicts tsVersions entry");

    // Declaration files (.d.ts) emit no ownership hints and do not run analysis.
    const dtsPath = writeDoc(
      dir,
      "types.d.ts",
      "export declare function f(xs: number[]): void;\n",
    );
    const dtsUri = pathToFileURL(dtsPath).href;
    openDoc(server, dtsUri, "export declare function f(xs: number[]): void;\n", 1);
    const dtsHints = hintsIn(server, dtsUri, allRange());
    same(String(dtsHints.length), "0", "no hints on .d.ts");
    same(String(server.tsAnalysisRuns), "2", ".d.ts does not trigger analysis");

    removed(dir);
  },
  { timeout: 120_000 },
);
