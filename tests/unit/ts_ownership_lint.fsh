import { mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { dirname, join } from "std:path";
import { explain } from "../../src/codes.fsh";
import { usageOf } from "../../src/commands.fsh";
import {
  analyzeTsOwnership,
  analyzeTsOwnershipFile,
  collectTsOwnershipFiles,
  formatOwnershipHuman,
  formatOwnershipJson,
  type OwnershipHit,
} from "../../src/ts_ownership.fsh";
import { same } from "./support.fsh";

function codesOf(hits: Ref<OwnershipHit[]>): string {
  return hits.map((h) => h.code).join(",");
}

function freshDir(): string {
  try {
    return realpathSync(mkdtempSync(join(tmpdir(), "fish-ts-own-")));
  } catch (e) {
    assert(false, `can't create temp dir: ${e.message}`);
    return "";
  }
}

function cleanup(dir: string): void {
  try {
    rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
}

function writeFiles(root: string, files: Ref<[string, string][]>): void {
  try {
    for (const [rel, content] of files) {
      const full = join(root, rel);
      mkdirSync(dirname(full), { recursive: true });
      writeFileSync(full, content);
    }
  } catch (e) {
    assert(false, `can't write test files: ${e.message}`);
  }
}

test("W0029, W0030, W0031 are registered in codes.fsh and --ownership is in lint usage", () => {
  for (const code of ["W0029", "W0030", "W0031"]) {
    const exp = explain(code);
    assert(exp !== undefined, `${code} should be explained`);
    assert(exp!.startsWith(`${code}:`), `explain(${code}) should start with ${code}:`);
  }
  const usage = usageOf("lint");
  assert(
    usage.includes("fishc lint --ownership"),
    `lint usage should include --ownership:\n${usage}`,
  );
});

test("W0029 detects aliased mutation through push, property assignment, and index assignment", () => {
  const src = `
function pushAlias(a: number[]): number {
  const b = a;
  b.push(1);
  return a.length;
}
function propAlias(a: { x: number }): number {
  const b = a;
  b.x = 42;
  return a.x;
}
function indexAlias(a: number[]): number {
  const b = a;
  b[0] = 99;
  return a[0];
}
function reverseOrder(a: number[]): number {
  const b = a;
  a.push(1);
  return b.length;
}
function bothMutate(a: number[]) {
  const b = a;
  b.push(1);
  a.push(2);
}
`;
  const hits = analyzeTsOwnership(src);
  same(codesOf(hits), "W0029,W0029,W0029,W0029,W0029", "expected 5 W0029 hits");
  for (const h of hits) {
    same(h.kind, "aliased-mutation", "kind should be aliased-mutation");
    assert(h.note !== undefined, "aliased-mutation hit should carry a note");
  }
});

test("W0029 detects aliased mutation through mutating helper calls and stored closures", () => {
  const src = `
function appendOne(xs: number[]) {
  xs.push(1);
}
function mergeInto(dst: number[], src: number[]) {
  dst.push(src[0]);
}
function viaHelper(a: number[]): number {
  const b = a;
  appendOne(b);
  return a.length;
}
function sameArgTwice(a: number[]) {
  mergeInto(a, a);
}
function viaClosure(items: number[]) {
  const add = () => {
    items.push(1);
  };
  add();
  items.push(2);
}
`;
  const hits = analyzeTsOwnership(src);
  same(codesOf(hits), "W0029,W0029,W0029", "expected 3 W0029 hits");
});

test("W0030 detects use after close, dispose, destroy, release, transfer, postMessage, and send", () => {
  const src = `
function afterClose(conn: any) {
  conn.close();
  conn.read();
}
function afterDispose(res: any) {
  res.dispose();
  res.write("x");
}
function afterPostMessage(worker: any, buf: ArrayBuffer): number {
  worker.postMessage(buf, [buf]);
  return buf.byteLength;
}
function afterPostMessageOpts(port: any, buf: ArrayBuffer): number {
  port.postMessage(buf, { transfer: [buf] });
  return buf.byteLength;
}
function afterTransferMethod(buf: ArrayBuffer): number {
  const moved = buf.transfer();
  return moved.byteLength + buf.byteLength;
}
function afterSend(ch: any, payload: number[]) {
  ch.send(payload);
  payload.push(1);
}
function afterStandaloneHandoff(handle: any, sock: any) {
  release(handle);
  handle.ping();
  destroy(sock);
  sock.write("hi");
}
`;
  const hits = analyzeTsOwnership(src);
  same(
    codesOf(hits),
    "W0030,W0030,W0030,W0030,W0030,W0030,W0030,W0030",
    "expected 8 W0030 hits",
  );
  for (const h of hits) {
    same(h.kind, "use-after-handoff", "kind should be use-after-handoff");
    assert(h.note !== undefined, "use-after-handoff hit should carry a note");
  }
});

test("W0030 detects mutating a value after storing it in a container or returning it before finally", () => {
  const src = `
function mutateAfterPush(list: any[], item: { name: string }) {
  list.push(item);
  item.name = "changed";
}
function mutateAfterMapSet(cache: Map<string, { count: number }>, entry: { count: number }) {
  cache.set("k", entry);
  entry.count += 1;
}
function mutateInFinally(obj: { x: number }) {
  try {
    return obj;
  } finally {
    obj.x = 99;
  }
}
`;
  const hits = analyzeTsOwnership(src);
  same(codesOf(hits), "W0030,W0030,W0030", "expected 3 W0030 hits");
});

test("W0031 detects mutating a collection while iterating via for-of, for-in, map keys, forEach, or alias", () => {
  const src = `
function pushInForOf(arr: number[]) {
  for (const x of arr) {
    arr.push(x);
  }
}
function deleteInForIn(obj: Record<string, number>) {
  for (const k in obj) {
    delete obj[k];
  }
}
function deleteInMapKeys(m: Map<string, number>) {
  for (const k of m.keys()) {
    m.delete(k);
  }
}
function pushInForEach(arr: number[]) {
  arr.forEach((x) => {
    arr.push(x);
  });
}
function pushAliasInForOf(arr: number[]) {
  const alias = arr;
  for (const x of arr) {
    alias.push(x);
  }
}
`;
  const hits = analyzeTsOwnership(src);
  same(codesOf(hits), "W0031,W0031,W0031,W0031,W0031", "expected 5 W0031 hits");
  for (const h of hits) {
    same(
      h.kind,
      "mutate-during-iteration",
      "kind should be mutate-during-iteration",
    );
    assert(h.note !== undefined, "mutate-during-iteration should carry a note");
  }
});

test("clean TypeScript produces zero false positives for primitives, read-only aliases, copies, and idioms", () => {
  const src = `
enum Status { Open, Closed }
type UserId = string;

function primitives(n: number, id: UserId, st: Status): number {
  let copy = n;
  copy += 1;
  let s = id;
  s += "!";
  const flag = true;
  const other = flag;
  return n + copy + s.length + (other ? 1 : 0);
}

function readOnlyAlias(a: number[]): number {
  const b = a;
  return a.length + b.length;
}

function ownershipTransfer(a: number[]): number {
  const b = a;
  b.push(1);
  return b.length;
}

function independentCopies(a: number[], obj: { x: number }): number {
  const c1 = [...a];
  c1.push(1);
  const c2 = a.slice();
  c2.push(2);
  const c3 = Array.from(a);
  c3.push(3);
  const c4 = structuredClone(a);
  c4.push(4);
  const c5 = a.concat([5]);
  c5.push(6);
  const o1 = { ...obj };
  o1.x = 10;
  const o2 = Object.assign({}, obj);
  o2.x = 20;
  return a.length + obj.x + c1.length + c2.length + c3.length + c4.length + c5.length + o1.x + o2.x;
}

function safeReassignment(list: any[], open: () => any) {
  let item = { x: 1 };
  list.push(item);
  item = { x: 2 };
  item.x = 3;

  let conn = open();
  conn.close();
  conn = open();
  conn.read();
}

function earlyReturnAfterClose(conn: any, bad: boolean) {
  if (bad) {
    conn.close();
    return;
  }
  conn.read();
}

function iterateOverCopy(arr: number[]) {
  for (const x of arr.slice()) {
    arr.push(x);
  }
  for (const x of [...arr]) {
    arr.push(x);
  }
}

function accumulatorCallback(items: number[]): number[] {
  const out: number[] = [];
  items.forEach((x) => {
    out.push(x * 2);
  });
  return out;
}

function readAfterStore(list: any[], item: { id: number }): number {
  list.push(item);
  return item.id;
}

function localHelperClosure(): number[] {
  const out: number[] = [];
  const add = (n: number) => {
    out.push(n);
  };
  add(1);
  const x = 10;
  add(x);
  return out;
}

function reassignInBranch(open: () => any, stale: boolean) {
  let conn = open();
  if (stale) {
    conn.close();
    conn = open();
  }
  conn.read();
}

function mutuallyExclusiveAliases(a: number[], cond: boolean) {
  const b = a;
  if (cond) {
    b.push(1);
  } else {
    a.push(2);
  }
}

function earlyReturnAfterAliasMutation(a: number[], cond: boolean): number {
  const b = a;
  if (cond) {
    b.push(1);
    return b.length;
  }
  return a.length;
}

function loopEarlyReturnNoLeak(conn: any, cond: boolean) {
  while (cond) {
    conn.close();
    return;
  }
  conn.read();
}

function closureLocalShadowing(items: number[]) {
  const fn = () => {
    const items: number[] = [];
    items.push(1);
  };
  fn();
  items.push(2);
}

function helperParamShadowing(xs: number[]) {
  {
    const xs: number[] = [];
    xs.push(1);
  }
}
function callShadowedHelper(a: number[]) {
  helperParamShadowing(a);
  const b = a;
  helperParamShadowing(b);
  return a.length;
}
`;
  const hits = analyzeTsOwnership(src);
  same(
    `${hits.length}`,
    "0",
    `expected 0 false positives, got:\n${hits.map((h) => `${h.code}: ${h.message}`).join("\n")}`,
  );
});

test("W0030 propagates handoffs from finally, switch, and loop break", () => {
  const src = `
function closeInFinally(conn: any, work: () => void) {
  try {
    work();
  } finally {
    conn.close();
  }
  conn.read();
}
function closeOnLoopBreak(conn: any, cond: boolean) {
  while (cond) {
    conn.close();
    break;
  }
  conn.read();
}
function closeInSwitch(conn: any, mode: number) {
  switch (mode) {
    case 1:
      conn.close();
      break;
    default:
      break;
  }
  conn.read();
}
`;
  const hits = analyzeTsOwnership(src);
  same(codesOf(hits), "W0030,W0030,W0030", "expected 3 W0030 hits");
});

test("gracefully handles TS-only constructs and syntax recovery without losing ownership hits", () => {
  const src = `
const cfg = { mode: "fast" } as const;
type Mapped<T> = { readonly [K in keyof T]?: T[K] };
const checked = { a: 1 } satisfies Record<string, number>;

function realBugBesideTsSyntax(xs: number[]): number {
  const alias = xs;
  alias.push(cfg.mode.length + checked.a);
  return xs.length;
}
`;
  const hits = analyzeTsOwnership(src);
  same(codesOf(hits), "W0029", "expected W0029 alongside TS-only syntax");
});

test("collectTsOwnershipFiles, analyzeTsOwnershipFile, human and JSON formatting work on directories", () => {
  const root = freshDir();
  writeFiles(root, [
    [
      "src/bad.ts",
      `export function f(a: number[]): number {\n  const b = a;\n  b.push(1);\n  return a.length;\n}\n`,
    ],
    [
      "src/clean.ts",
      `export function g(a: number[]): number {\n  const b = a.slice();\n  b.push(1);\n  return a.length + b.length;\n}\n`,
    ],
    [
      "src/types.d.ts",
      `export declare function f(a: number[]): number;\n`,
    ],
    [
      "node_modules/pkg/index.ts",
      `const a = [1]; const b = a; b.push(2); console.log(a);\n`,
    ],
  ]);

  const collected = collectTsOwnershipFiles([root]);
  same(`${collected.problems.length}`, "0", "no collection problems");
  same(`${collected.files.length}`, "2", "should find only src/bad.ts and src/clean.ts");

  let entries: { file: string; src: string; hits: OwnershipHit[] }[] = [];
  let badHits: OwnershipHit[] = [];
  let badSrc = "";
  for (const f of collected.files) {
    try {
      const rep = analyzeTsOwnershipFile(f);
      entries.push({ file: rep.file, src: rep.src, hits: rep.hits.clone() });
      if (f.endsWith("bad.ts")) {
        badHits = rep.hits;
        badSrc = rep.src;
      }
    } catch (e) {
      assert(false, `unexpected read error: ${e.message}`);
    }
  }
  same(codesOf(badHits), "W0029", "bad.ts should report W0029");

  const human = formatOwnershipHuman("src/bad.ts", badSrc, badHits);
  assert(human.includes("W0029"), `human output should include W0029:\n${human}`);
  assert(human.includes("src/bad.ts:3:"), `human output should include line 3:\n${human}`);
  assert(human.includes("note:"), `human output should include alias note:\n${human}`);

  const jsonText = formatOwnershipJson(entries);
  assert(jsonText.includes('"code": "W0029"'), `JSON should include W0029:\n${jsonText}`);
  assert(jsonText.includes('"kind": "aliased-mutation"'), `JSON should include kind:\n${jsonText}`);
  assert(jsonText.includes('"files": 1'), `JSON should report 1 file with hits:\n${jsonText}`);

  cleanup(root);
});
