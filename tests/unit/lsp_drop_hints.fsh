// LSP drop inlay hint tests: `textDocument/inlayHint` drop markers beside move markers.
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

function dropHintsOf(hints: Ref<Hint[]>): Hint[] {
  let out: Hint[] = [];
  for (const h of hints)
    if (h.label.startsWith("drop ")) out.push({ ...h });
  return out;
}

function moveHintsOf(hints: Ref<Hint[]>): Hint[] {
  let out: Hint[] = [];
  for (const h of hints)
    if (h.label === "move") out.push({ ...h });
  return out;
}

function summary(hints: Ref<Hint[]>): string {
  let parts: string[] = [];
  for (const h of hints)
    parts.push(
      `${h.position.line}:${h.position.character} ${h.label} (${h.tooltip ?? ""})`,
    );
  return parts.join(" | ");
}

test("owned locals drop at block and function closing braces in LIFO order", () => {
  const dir = scratch("fishc-drop-hints-");
  const src = [
    "function main() {",
    "  const a: i64[] = [1, 2];",
    "  {",
    "    const inner: i64[] = [3];",
    "    print(inner.length);",
    "  }",
    "  const b: i64[] = [4];",
    "  print(a.length, b.length);",
    "}",
    "",
  ].join("\n");
  const path = writeDoc(dir, "scopes.fsh", src);
  const uri = pathToFileURL(path).href;
  let server = new Server();
  openDoc(server, uri, src);

  const drops = dropHintsOf(hintsIn(server, uri, allRange()));
  const innerBrace = spot(src, "  }\n", 3);
  const fnBrace = spot(src, "b.length);\n}\n", 12);
  same(
    summary(drops),
    `${innerBrace.line}:${innerBrace.character} drop inner (inner: dropped at end of scope) | ${fnBrace.line}:${fnBrace.character} drop b, a (b, a: dropped at end of scope)`,
    "block and function scope drops in reverse declaration order",
  );
  assert(drops[0]!.paddingLeft === true, "drop hint has paddingLeft");
  removed(dir);
});

test("Copy values and no-drop structs emit no drop hints", () => {
  const dir = scratch("fishc-drop-hints-");
  const src = [
    "class Point {",
    "  x: i64 = 0;",
    "}",
    "function main() {",
    "  const n: i64 = 42;",
    "  const flag: boolean = true;",
    '  const label: string = "hi";',
    "  const pt: Point = new Point();",
    "  print(n, flag, label, pt.x);",
    "}",
    "",
  ].join("\n");
  const path = writeDoc(dir, "copy.fsh", src);
  const uri = pathToFileURL(path).href;
  let server = new Server();
  openDoc(server, uri, src);

  const drops = dropHintsOf(hintsIn(server, uri, allRange()));
  same(summary(drops), "", "no drop hints for Copy or no-drop values");
  removed(dir);
});

test("moved and returned values emit no drop hint for the moved binding", () => {
  const dir = scratch("fishc-drop-hints-");
  const src = [
    "type Box = { items: string[] };",
    "function take(b: Box): usize {",
    "  let kept: Box[] = [];",
    "  kept.push(b);",
    "  return kept.length;",
    "}",
    "function give(): Box {",
    '  const out: Box = { items: ["ok"] };',
    "  return out;",
    "}",
    "function main() {",
    "  const first: Box = give();",
    "  const second: Box = first;",
    "  print(take(second));",
    "}",
    "",
  ].join("\n");
  const path = writeDoc(dir, "moved.fsh", src);
  const uri = pathToFileURL(path).href;
  let server = new Server();
  openDoc(server, uri, src);

  const all = hintsIn(server, uri, allRange());
  const moves = moveHintsOf(all);
  const drops = dropHintsOf(all);
  assert(moves.length >= 3, "move hints emitted for moved bindings");
  const takeRet = spot(src, "return kept.length", 18);
  same(
    summary(drops),
    `${takeRet.line}:${takeRet.character} drop kept (kept: dropped on return)`,
    "only unmoved kept drops; out, first, second, and b were all moved",
  );
  removed(dir);
});

test("early return drops live owned locals in scope", () => {
  const dir = scratch("fishc-drop-hints-");
  const src = [
    "function check(cond: boolean): usize {",
    "  const xs: i64[] = [1, 2];",
    "  if (cond) {",
    "    const ys: i64[] = [3];",
    "    return ys.length;",
    "  }",
    "  return xs.length;",
    "}",
    "function main() {",
    "  print(check(true));",
    "}",
    "",
  ].join("\n");
  const path = writeDoc(dir, "early_return.fsh", src);
  const uri = pathToFileURL(path).href;
  let server = new Server();
  openDoc(server, uri, src);

  const drops = dropHintsOf(hintsIn(server, uri, allRange()));
  const earlyRet = spot(src, "return ys.length", 16);
  const lateRet = spot(src, "return xs.length", 16);
  same(
    summary(drops),
    `${earlyRet.line}:${earlyRet.character} drop ys, xs (ys, xs: dropped on return) | ${lateRet.line}:${lateRet.character} drop xs (xs: dropped on return)`,
    "early return drops both ys and xs; final return drops xs; closing brace has no duplicate",
  );
  removed(dir);
});

test("break, continue, throw, and reassignment emit accurate drop hints", () => {
  const dir = scratch("fishc-drop-hints-");
  const src = [
    "class Fail {",
    "  code: i64 = 1;",
    "}",
    "function main() {",
    "  let buf: i64[] = [1];",
    "  buf = [2, 3];",
    "  let n: i64 = 0;",
    "  while (n < 2) {",
    "    const step: i64[] = [n];",
    "    n = n + 1;",
    "    if (n === 1) continue;",
    "    break;",
    "  }",
    "  try {",
    "    const inner: i64[] = [9];",
    "    if (inner.length > 0) throw new Fail();",
    "  } catch (e) {",
    "    print(e.code, buf.length);",
    "  }",
    "}",
    "",
  ].join("\n");
  const path = writeDoc(dir, "control.fsh", src);
  const uri = pathToFileURL(path).href;
  let server = new Server();
  openDoc(server, uri, src);

  const drops = dropHintsOf(hintsIn(server, uri, allRange()));
  const assignPos = spot(src, "buf = [2, 3]", 12);
  const contPos = spot(src, "continue", 8);
  const breakPos = spot(src, "break", 5);
  const throwPos = spot(src, "throw new Fail()", 16);
  const tryEnd = spot(src, "  } catch", 3);
  const mainEnd = spot(src, "  }\n}\n", 5);
  same(
    summary(drops),
    [
      `${assignPos.line}:${assignPos.character} drop buf (buf: previous value dropped before assignment)`,
      `${contPos.line}:${contPos.character} drop step (step: dropped on continue)`,
      `${breakPos.line}:${breakPos.character} drop step (step: dropped on break)`,
      `${throwPos.line}:${throwPos.character} drop inner (inner: dropped on throw)`,
      `${tryEnd.line}:${tryEnd.character} drop inner (inner: dropped at end of scope)`,
      `${mainEnd.line}:${mainEnd.character} drop buf (buf: dropped at end of scope)`,
    ].join(" | "),
    "overwrite, continue, break, throw inside try, and function exit drops",
  );
  removed(dir);
});

test("reinitializing a moved or unassigned variable emits no overwrite drop", () => {
  const dir = scratch("fishc-drop-hints-");
  const src = [
    "function sink(xs: i64[]): usize {",
    "  let kept: i64[][] = [];",
    "  kept.push(xs);",
    "  return kept.length;",
    "}",
    "function main() {",
    "  let a: i64[];",
    "  a = [1];",
    "  print(sink(a));",
    "  a = [2, 3];",
    "  print(a.length);",
    "}",
    "",
  ].join("\n");
  const path = writeDoc(dir, "reinit.fsh", src);
  const uri = pathToFileURL(path).href;
  let server = new Server();
  openDoc(server, uri, src);

  const drops = dropHintsOf(hintsIn(server, uri, allRange()));
  const sinkRet = spot(src, "return kept.length", 18);
  const mainEnd = spot(src, "  print(a.length);\n}\n", 20);
  same(
    summary(drops),
    `${sinkRet.line}:${sinkRet.character} drop kept (kept: dropped on return) | ${mainEnd.line}:${mainEnd.character} drop a (a: dropped at end of scope)`,
    "neither first init nor post-move reinit drops an old value",
  );
  removed(dir);
});

test("inlayHint range filtering includes only drop hints inside the requested range", () => {
  const dir = scratch("fishc-drop-hints-");
  const src = [
    "function first() {",
    "  const a: i64[] = [1];",
    "  print(a.length);",
    "}",
    "function second() {",
    "  const b: i64[] = [2];",
    "  print(b.length);",
    "}",
    "function main() {",
    "  first();",
    "  second();",
    "}",
    "",
  ].join("\n");
  const path = writeDoc(dir, "range.fsh", src);
  const uri = pathToFileURL(path).href;
  let server = new Server();
  openDoc(server, uri, src);

  const onlyFirst = dropHintsOf(
    hintsIn(server, uri, {
      start: { line: 0, character: 0 },
      end: { line: 4, character: 0 },
    }),
  );
  same(
    summary(onlyFirst),
    "3:1 drop a (a: dropped at end of scope)",
    "only first function's drop hint in lines 0..4",
  );

  const onlySecond = dropHintsOf(
    hintsIn(server, uri, {
      start: { line: 4, character: 0 },
      end: { line: 8, character: 0 },
    }),
  );
  same(
    summary(onlySecond),
    "7:1 drop b (b: dropped at end of scope)",
    "only second function's drop hint in lines 4..8",
  );
  removed(dir);
});
