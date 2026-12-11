// `fishc survey --node-std`: Node's modules read from a made-up `@types/node` and compared with std.
import { mkdirSync, writeFileSync } from "std:fs";
import { dirname, join } from "std:path";
import {
  arityText,
  covers,
  formatNodeCoverage,
  nodeCoverage,
  type NodeModuleCoverage,
} from "../../src/nodestd.fsh";
import { fishc, removed, same, scratch } from "./support.fsh";

function project(files: Ref<[string, string][]>): string {
  const dir = scratch("fish-nodestd-");
  for (const [path, contents] of files) {
    try {
      mkdirSync(dirname(join(dir, path)), { recursive: true });
      writeFileSync(join(dir, path), contents);
    } catch (e) {
      assert(false, `can't write ${path}: ${e.message}`);
    }
  }
  return dir;
}

// Newer `@types/node` declares `node:fs`, in two blocks, and re-exports it as `fs`; older declares
// `path` and re-exports it as `node:path`.
const TYPES: [string, string][] = [
  ["node_modules/@types/node/package.json", `{"types":"index.d.ts"}`],
  ["node_modules/@types/node/index.d.ts", `/// <reference path="fs.d.ts" />`],
  [
    "node_modules/@types/node/fs.d.ts",
    `declare module "node:fs" {
    export function existsSync(path: string): boolean;
    export function readFileSync(path: string, options?: string): string;
    export function notInFish(a: number): void;
    export class Stats {}
    export interface Options {}
    export type Mode = number;
}
declare module "node:fs" {
    export * as promises from "node:fs/promises";
}
declare module "fs" {
    export * from "node:fs";
}`,
  ],
  [
    "node_modules/@types/node/path.d.ts",
    `declare module "path" {
    function join(...paths: string[]): string;
    function basename(path: string, suffix?: string): string;
    function dirname(path: string, extra: string, more: string): string;
    const sep: "/";
}
declare module "node:path" {
    export * from "path";
}`,
  ],
  [
    "node_modules/@types/node/ts5.6/path.d.ts",
    `declare module "path" { function old(): void; }`,
  ],
];

function moduleOf(dir: string, name: string): NodeModuleCoverage {
  const c = nodeCoverage(dir, [name]);
  if (typeof c === "string") {
    assert(false, c);
    return {
      module: name,
      present: 0,
      differing: 0,
      missing: 0,
      names: [],
      problems: [],
    };
  }
  same(`${c.modules.length}`, "1", "modules read");
  return c.modules[0]!.clone();
}

function listed(m: Ref<NodeModuleCoverage>): string {
  return m.names
    .map(
      (n) =>
        `${n.name} ${n.kind} ${n.coverage}${n.note !== undefined ? ` (${n.note})` : ""}`,
    )
    .join("\n");
}

test("an argument count range covers another's", () => {
  assert(
    covers({ min: 1, max: 2, rest: false }, { min: 1, max: 1, rest: false }),
    "1 to 2 covers 1",
  );
  assert(
    !covers({ min: 1, max: 1, rest: false }, { min: 1, max: 2, rest: false }),
    "1 doesn't cover 1 to 2",
  );
  assert(
    covers({ min: 0, max: 0, rest: true }, { min: 2, max: 3, rest: false }),
    "a rest covers any count",
  );
  assert(
    !covers({ min: 0, max: 5, rest: false }, { min: 0, max: 0, rest: true }),
    "only a rest covers a rest",
  );
  same(arityText({ min: 1, max: 3, rest: false }), "1 to 3", "range");
  same(arityText({ min: 1, max: 1, rest: true }), "1 or more", "rest");
});

test("a module declared in blocks and re-exported under node: is compared by function", () => {
  const dir = project(TYPES);
  const fs = moduleOf(dir, "node:fs");
  same(fs.std ?? "", "fs", "std module");
  same(
    listed(fs),
    [
      "Stats class present",
      "existsSync function present",
      "notInFish function missing",
      "promises namespace missing",
      "readFileSync function differing (arguments: Fish 1, Node 1 to 2)",
    ].join("\n"),
    "fs",
  );
  const path = moduleOf(dir, "path");
  same(
    listed(path),
    [
      "basename function present",
      "dirname function differing (arguments: Fish 1, Node 3)",
      "join function present",
      "sep value present",
    ].join("\n"),
    "path, not ts5.6's",
  );
  same(`${path.present} ${path.differing} ${path.missing}`, "3 1 0", "counts");
  removed(dir);
});

test("the text names what isn't present, and every module @types/node declares", () => {
  const dir = project(TYPES);
  const c = nodeCoverage(dir, []);
  if (typeof c === "string") assert(false, c);
  else {
    same(
      c.modules.map((m) => m.module).join(" "),
      "fs path",
      "modules declared",
    );
    const text = formatNodeCoverage(c, false);
    assert(
      text.includes("node:fs (std:fs): 2 of 5 present, 1 differing, 2 missing"),
      text,
    );
    assert(text.includes("  missing    notInFish (function)"), text);
    assert(!text.includes("existsSync"), text);
    assert(
      formatNodeCoverage(c, true).includes(
        "  present    existsSync (function)",
      ),
      "--all lists the present",
    );
  }
  removed(dir);
});

test("fishc survey --node-std says why it has nothing to read", () => {
  const dir = scratch("fish-nodestd-");
  const run = fishc(dir, ["survey", "--node-std", "--module", "fs"]);
  same(`${run.code}`, "2", "exit code");
  assert(run.err.includes("@types/node"), run.err);
  const named = fishc(dir, ["survey", "--node-std", "--module", "nope"]);
  assert(named.code !== 0, "an unknown module is refused");
  removed(dir);
});
