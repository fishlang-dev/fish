// LSP hover ownership tests: copy and drop behavior beside type layout in `textDocument/hover`.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { pathToFileURL } from "std:url";
import { Server, type Params } from "../../src/lsp.fsh";
import { removed, scratch } from "./support.fsh";

type Pos = { line: usize; character: usize };
type HoverResult = {
  contents: { kind: string; value: string };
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

function hoverAt(server: Mut<Server>, uri: string, position: Pos): string {
  const params: Params = { textDocument: { uri }, position };
  const reply = server.request("textDocument/hover", params);
  assert("result" in reply, "textDocument/hover request failed");
  if (!("result" in reply)) return "";
  assert(reply.result !== "null", "expected non-null hover result");
  try {
    return JSON.parse<HoverResult>(reply.result).contents.value;
  } catch (e) {
    assert(false, `invalid hover JSON: ${e.message}`);
    return "";
  }
}

test("hover reports Copy and no drop on Copy primitives and Copy structs", () => {
  const dir = scratch("fishc-lsp-hover-copy-");
  const src = `@derive(Copy)
class Point {
  x: i64 = 1;
  y: i64 = 2;
}
function main() {
  const n: i64 = 42;
  const p: Point = new Point();
  console.log(n, p.x);
}
`;
  const path = writeDoc(dir, "copy.fsh", src);
  const uri = pathToFileURL(path).href;
  let server = new Server();
  openDoc(server, uri, src);

  const numHover = hoverAt(server, uri, spot(src, "console.log(n", 12));
  assert(
    numHover.includes("  size   8 bytes, align 8\n") &&
      numHover.includes("  value  Copy\n") &&
      numHover.includes("  drop   no drop\n"),
    `unexpected i64 hover:\n${numHover}`,
  );

  const pointBinding = hoverAt(server, uri, spot(src, "p.x"));
  assert(
    pointBinding.includes("  value  Copy\n") &&
      pointBinding.includes("  drop   no drop\n"),
    `unexpected Point binding hover:\n${pointBinding}`,
  );

  const pointDecl = hoverAt(server, uri, spot(src, "class Point", 6));
  assert(
    pointDecl.startsWith("```fsh\ntype Point\n```") &&
      pointDecl.includes("  value  Copy\n") &&
      pointDecl.includes("  drop   no drop\n"),
    `unexpected Point declaration hover:\n${pointDecl}`,
  );

  removed(dir);
});

test("hover reports move-only and frees memory on owned classes and arrays, and Copy with frees memory on string", () => {
  const dir = scratch("fishc-lsp-hover-owned-");
  const src = `class Holder {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
}
function main() {
  const s: string = "hi";
  const nums: i64[] = [1, 2, 3];
  const h: Holder = new Holder(s);
  console.log(s, nums.length, h.name);
}
`;
  const path = writeDoc(dir, "owned.fsh", src);
  const uri = pathToFileURL(path).href;
  let server = new Server();
  openDoc(server, uri, src);

  const strHover = hoverAt(server, uri, spot(src, "console.log(s", 12));
  assert(
    strHover.includes("  value  Copy\n") &&
      strHover.includes("  drop   frees memory\n"),
    `unexpected string hover:\n${strHover}`,
  );

  const arrHover = hoverAt(server, uri, spot(src, "nums.length"));
  assert(
    arrHover.includes("  value  move-only\n") &&
      arrHover.includes("  drop   frees memory\n"),
    `unexpected array hover:\n${arrHover}`,
  );

  const holderBinding = hoverAt(server, uri, spot(src, "h.name"));
  assert(
    holderBinding.includes("  value  move-only\n") &&
      holderBinding.includes("  drop   frees memory\n"),
    `unexpected Holder binding hover:\n${holderBinding}`,
  );

  const holderDecl = hoverAt(server, uri, spot(src, "class Holder", 6));
  assert(
    holderDecl.startsWith("```fsh\ntype Holder\n```") &&
      holderDecl.includes("  value  move-only\n") &&
      holderDecl.includes("  drop   frees memory\n"),
    `unexpected Holder declaration hover:\n${holderDecl}`,
  );

  removed(dir);
});

test("hover reports [Symbol.dispose] and [Symbol.asyncDispose] on disposable classes and wrappers", () => {
  const dir = scratch("fishc-lsp-hover-dispose-");
  const src = `class Guard {
  id: i64;
  constructor(id: i64) {
    this.id = id;
  }
  [Symbol.dispose](): void {
    console.log(this.id);
  }
}
class OwnedGuard {
  label: string;
  constructor(label: string) {
    this.label = label;
  }
  [Symbol.dispose](): void {
    console.log(this.label);
  }
}
class Wrapper {
  guard: Guard;
  constructor(guard: Guard) {
    this.guard = guard;
  }
}
class AsyncGuard {
  id: i64;
  constructor(id: i64) {
    this.id = id;
  }
  async [Symbol.asyncDispose](): Promise<void> {
    console.log(this.id);
  }
}
function main() {
  const g: Guard = new Guard(1);
  const og: OwnedGuard = new OwnedGuard("a");
  const w: Wrapper = new Wrapper(new Guard(2));
  const ag: AsyncGuard = new AsyncGuard(3);
  console.log(g.id, og.label, w.guard.id, ag.id);
}
`;
  const path = writeDoc(dir, "dispose.fsh", src);
  const uri = pathToFileURL(path).href;
  let server = new Server();
  openDoc(server, uri, src);

  const guardBinding = hoverAt(server, uri, spot(src, "g.id"));
  assert(
    guardBinding.includes("  value  move-only\n") &&
      guardBinding.includes("  drop   runs [Symbol.dispose]\n"),
    `unexpected Guard binding hover:\n${guardBinding}`,
  );

  const guardDecl = hoverAt(server, uri, spot(src, "class Guard", 6));
  assert(
    guardDecl.startsWith("```fsh\ntype Guard\n```") &&
      guardDecl.includes("  value  move-only\n") &&
      guardDecl.includes("  drop   runs [Symbol.dispose]\n"),
    `unexpected Guard declaration hover:\n${guardDecl}`,
  );

  const ownedGuardBinding = hoverAt(server, uri, spot(src, "og.label"));
  assert(
    ownedGuardBinding.includes("  value  move-only\n") &&
      ownedGuardBinding.includes(
        "  drop   runs [Symbol.dispose] and frees memory\n",
      ),
    `unexpected OwnedGuard binding hover:\n${ownedGuardBinding}`,
  );

  const wrapperBinding = hoverAt(server, uri, spot(src, "w.guard"));
  assert(
    wrapperBinding.includes("  value  move-only\n") &&
      wrapperBinding.includes("  drop   runs [Symbol.dispose]\n"),
    `unexpected Wrapper binding hover:\n${wrapperBinding}`,
  );

  const asyncGuardBinding = hoverAt(server, uri, spot(src, "ag.id"));
  assert(
    asyncGuardBinding.includes("  value  move-only\n") &&
      asyncGuardBinding.includes("  drop   runs [Symbol.asyncDispose]\n"),
    `unexpected AsyncGuard binding hover:\n${asyncGuardBinding}`,
  );

  removed(dir);
});

test("hover reports move-only and no drop on non-Copy structs with only Copy fields", () => {
  const dir = scratch("fishc-lsp-hover-nodrop-");
  const src = `class Pair {
  a: i64 = 1;
  b: boolean = true;
}
function main() {
  const pair: Pair = new Pair();
  console.log(pair.a, pair.b);
}
`;
  const path = writeDoc(dir, "nodrop.fsh", src);
  const uri = pathToFileURL(path).href;
  let server = new Server();
  openDoc(server, uri, src);

  const pairBinding = hoverAt(server, uri, spot(src, "pair.a"));
  assert(
    pairBinding.includes("  size   16 bytes, align 8\n") &&
      pairBinding.includes("  value  move-only\n") &&
      pairBinding.includes("  drop   no drop\n"),
    `unexpected Pair binding hover:\n${pairBinding}`,
  );

  const pairDecl = hoverAt(server, uri, spot(src, "class Pair", 6));
  assert(
    pairDecl.startsWith("```fsh\ntype Pair\n```") &&
      pairDecl.includes("  value  move-only\n") &&
      pairDecl.includes("  drop   no drop\n"),
    `unexpected Pair declaration hover:\n${pairDecl}`,
  );

  removed(dir);
});
