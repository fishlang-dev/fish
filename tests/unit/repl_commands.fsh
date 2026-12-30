// Unit and CLI tests for `fishc repl` commands: `.load`, `.save`, and `.type`.
import { mkdirSync } from "std:fs";
import { dirname, join, resolve } from "std:path";
import {
  COMMANDS,
  entries,
  isMain,
  loadEntries,
  mergeTop,
  orderedState,
  program,
  rewriteRelativeImport,
  savedProgram,
  typeExpression,
  type Entry,
  type ReplState,
} from "../../src/repl.fsh";
import { fishc, removed, same, scratch, write } from "./support.fsh";

function replRun(lines: string[]): { out: string; err: string; code: i64 } {
  const dir = scratch("repl-cmd");
  const got = fishc(dir, ["repl"], lines.join("\n") + "\n");
  removed(dir);
  return {
    out: got.out.replaceAll("fish> ", "").replaceAll("....> ", ""),
    err: got.err,
    code: got.code,
  };
}

test("repl .help lists .load, .save, and .type", () => {
  const usages = COMMANDS.map((c) => c.usage);
  assert(usages.includes(".load <file>"), "COMMANDS includes .load <file>");
  assert(usages.includes(".save <file>"), "COMMANDS includes .save <file>");
  assert(usages.includes(".type <expr>"), "COMMANDS includes .type <expr>");
});

test("entries extracts declared names for exports and imports so reloads replace cleanly", () => {
  let shown: string[] = [];
  try {
    for (const e of entries(
      [
        'import { join, basename as base } from "std:path";',
        'import * as fs from "std:fs";',
        "export type Point = { x: i64; y: i64 };",
        "export interface Named { name: string }",
        "export enum Color { Red, Blue }",
        "export class Box { value: i64 = 0; }",
        "export function make(): i64 { return 1; }",
        "export const LIMIT = 10;",
      ].join("\n"),
    ))
      shown.push(`${e.kind} [${e.names.join(",")}]`);
  } catch (e) {
    assert(false, `failed to parse declarations: ${e.message}`);
  }
  same(
    shown.join("\n"),
    [
      "declaration [join,base]",
      "declaration [fs]",
      "declaration [Point]",
      "declaration [Named]",
      "declaration [Color]",
      "declaration [Box]",
      "declaration [make]",
      "declaration [LIMIT]",
    ].join("\n"),
    "extracted names for imports and exports",
  );
});

test("savedProgram orders imports, types, functions, constants, and main so fishc check passes", () => {
  const state: ReplState = {
    top: [
      "const SCALE = 2;",
      "function label(p: Point): string { return join(p.name, `${p.x * SCALE}`); }",
      "type Point = { name: string; x: i64 };",
      'import { join } from "std:path";',
    ],
    bindings: ['let msg = label({ name: "pt", x: 3 });', "console.log(msg);"],
    awaits: false,
    throws: [],
  };
  const ordered = orderedState(state);
  same(
    ordered.top.join("\n"),
    [
      'import { join } from "std:path";',
      "type Point = { name: string; x: i64 };",
      "function label(p: Point): string { return join(p.name, `${p.x * SCALE}`); }",
      "const SCALE = 2;",
    ].join("\n"),
    "top-level ordering",
  );
  const dir = scratch("repl-save-order");
  const saved = join(dir, "session.fsh");
  write(saved, savedProgram(state));
  const checked = fishc(dir, ["check", saved]);
  removed(dir);
  assert(
    checked.code === 0,
    `saved session passes fishc check:\n${checked.out}\n${checked.err}`,
  );
});

test("mergeTop merges forward-referenced declarations without mutating state and deduplicates reloads", () => {
  const initial: ReplState = {
    top: [
      'import { join } from "std:path";',
      "export function greet(a: string, b: string): string { return join(a, b); }",
    ],
    bindings: [],
    awaits: false,
    throws: [],
  };
  const fileText = [
    'import { join } from "std:path";',
    "export function origin(): Point { return { x: 0, y: 0 }; }",
    "export type Point = { x: i64; y: i64 };",
    "export function greet(a: string, b: string): string { return join(b, a); }",
    "function main(): void { console.log(origin().x); }",
  ].join("\n");
  let loaded: Entry[] = [];
  try {
    loaded = entries(fileText).filter((e) => !isMain(e));
  } catch (e) {
    assert(false, `failed to parse file: ${e.message}`);
  }
  const merged = mergeTop(initial, loaded);
  // Original state was not mutated.
  same(String(initial.top.length), "2", "initial state unchanged");
  // Reloaded import and greet replaced previous definitions instead of duplicating.
  same(String(merged.top.length), "4", "merged declaration count");
  const dir = scratch("repl-merge-top");
  const file = join(dir, "merged.fsh");
  write(file, program(merged, "", "console.log(origin().x, greet('a', 'b'));", true, false).source);
  const checked = fishc(dir, ["check", file]);
  removed(dir);
  assert(
    checked.code === 0,
    `merged declarations pass fishc check:\n${checked.out}\n${checked.err}`,
  );
});

test("typeExpression accepts primitives, closures, generics, and bare object literals, and rejects statements", () => {
  try {
    const prim = typeExpression("42");
    assert(prim !== undefined && prim!.text === "42", "primitive int");
    const closure = typeExpression("(x: i64) => x + 1");
    assert(
      closure !== undefined && closure!.text === "(x: i64) => x + 1",
      "closure expression",
    );
    const obj = typeExpression("{ x: 1, y: 2 }");
    assert(
      obj !== undefined && obj!.text === "({ x: 1, y: 2 })",
      "bare object literal wrapped in parens",
    );
    const emptyObj = typeExpression("{}");
    assert(
      emptyObj !== undefined && emptyObj!.text === "({})",
      "empty object literal wrapped in parens",
    );
    assert(
      typeExpression("let x = 1") === undefined,
      "binding rejected as non-expression",
    );
    assert(
      typeExpression("{ let x = 1; }") === undefined,
      "block statement rejected",
    );
    assert(typeExpression("   ") === undefined, "blank input rejected");
  } catch (e) {
    assert(false, `unexpected parse error: ${e.message}`);
  }
});

test(
  "repl .load brings imports, types, and functions into the session and recovers from missing or invalid files",
  () => {
    const dir = scratch("repl-load");
    const lib = join(dir, "lib.fsh");
    const bad = join(dir, "bad.fsh");
    const missing = join(dir, "does-not-exist.fsh");
    write(
      lib,
      [
        'import { join } from "std:path";',
        "type Pair = { left: string; right: string };",
        "function combine(p: Pair): string { return join(p.left, p.right); }",
        "function main(): void { console.log(combine({ left: 'x', right: 'y' })); }",
      ].join("\n") + "\n",
    );
    write(bad, "function broken(): i64 { return 'not-a-number'; }\n");
    const got = replRun([
      "const kept = 41",
      `.load ${lib}`,
      'combine({ left: "a", right: "b" })',
      `.load ${missing}`,
      `.load ${bad}`,
      "kept + 1",
      ".exit",
    ]);
    removed(dir);
    same(got.out, "a/b\n42\n", "loaded function and preserved session state");
    assert(
      got.err.includes("does-not-exist.fsh") || got.err.includes("ENOENT") || got.err.includes("No such file"),
      `missing file error reported:\n${got.err}`,
    );
    assert(
      got.err.includes("not assignable") || got.err.includes("broken"),
      `invalid file error reported:\n${got.err}`,
    );
  },
  { timeout: 120_000 },
);

test(
  "repl .save writes session declarations in an order that passes fishc check",
  () => {
    const dir = scratch("repl-save-cli");
    const saved = join(dir, "out.fsh");
    const got = replRun([
      'import { join } from "std:path"',
      "type Entry2 = { dir: string; name: string }",
      "function fullPath(e: Entry2): string { return join(e.dir, e.name); }",
      'let p = fullPath({ dir: "src", name: "main.fsh" })',
      `.save ${saved}`,
      ".exit",
    ]);
    same(got.err, "", "no errors during session");
    const checked = fishc(dir, ["check", saved]);
    removed(dir);
    assert(
      checked.code === 0,
      `saved file passes fishc check:\n${checked.out}\n${checked.err}`,
    );
  },
  { timeout: 120_000 },
);

test(
  "repl .type prints inferred types for primitives, generics, structs, functions, and closures without running side effects",
  () => {
    const got = replRun([
      "type Point = { x: i64; y: i64 }",
      "function makePoint(x: i64, y: i64): Point { return { x, y }; }",
      "function id<T>(x: T): T { return x; }",
      'function noisy(): i64 { console.log("SIDE_EFFECT_RAN"); return 7; }',
      ".type 42",
      '.type "hello"',
      ".type true",
      ".type [1, 2, 3]",
      ".type id(42)",
      '.type id("hello")',
      ".type makePoint(1, 2)",
      ".type makePoint",
      ".type (x: i64) => x + 1",
      ".type noisy()",
      ".exit",
    ]);
    same(got.err, "", "no errors from .type");
    same(
      got.out,
      [
        "i64",
        "string",
        "boolean",
        "i64[]",
        "i64",
        "string",
        "{ x: i64; y: i64 }",
        "(x: i64, y: i64) => { x: i64; y: i64 }",
        "(x: i64) => i64",
        "i64",
      ].join("\n") + "\n",
      "inferred types without running side effects",
    );
    assert(
      !got.out.includes("SIDE_EFFECT_RAN"),
      `side effect must not run during .type:\n${got.out}`,
    );
  },
  { timeout: 120_000 },
);

test(
  "loadEntries rewrites relative imports from a subdirectory so loaded files compile and run from the repl directory",
  () => {
    const dir = scratch("repl-rel-import");
    const sub = join(dir, "sub");
    try {
      mkdirSync(sub, { recursive: true });
    } catch (e) {
      assert(false, `can't create subdirectory: ${e.message}`);
    }
    const helper = join(sub, "helper.fsh");
    const entry = join(sub, "entry.fsh");
    write(
      helper,
      "export function addTen(x: i64): i64 { return x + 10; }\n",
    );
    const entrySrc = [
      'import { addTen } from "./helper.fsh";',
      'export { addTen as plusTen } from "./helper.fsh";',
      "export function answer(x: i64): i64 { return addTen(x) * 2; }",
      "function main(): void { console.log(answer(1)); }",
    ].join("\n");
    write(entry, entrySrc);

    same(
      rewriteRelativeImport(
        'import { addTen } from "./helper.fsh";',
        resolve(sub),
        resolve(dir),
      ),
      'import { addTen } from "./sub/helper.fsh";',
      "rewritten import from subdirectory",
    );
    same(
      rewriteRelativeImport(
        'import { join } from "std:path";',
        resolve(sub),
        resolve(dir),
      ),
      'import { join } from "std:path";',
      "non-relative std import unchanged",
    );

    let loaded: Entry[] = [];
    try {
      loaded = loadEntries(entrySrc, dirname(resolve(entry)), resolve(dir));
    } catch (e) {
      assert(false, `loadEntries failed: ${e.message}`);
    }
    const empty: ReplState = { top: [], bindings: [], awaits: false, throws: [] };
    const merged = mergeTop(empty, loaded);
    const replFile = join(dir, "session.fsh");
    write(
      replFile,
      program(merged, "", "console.log(answer(11));", true, false).source,
    );
    const ran = fishc(dir, ["run", replFile]);
    removed(dir);
    assert(
      ran.code === 0 && ran.out === "42\n",
      `loaded file with relative import compiles and runs:\n${ran.out}\n${ran.err}`,
    );
  },
  { timeout: 120_000 },
);

test(
  "loadEntries and repl runtime panic preserve session state when a loaded file fails at runtime",
  () => {
    const dir = scratch("repl-panic-atomic");
    const panicking = join(dir, "panic.fsh");
    const src = [
      "function wouldLeak(): i64 { return 99; }",
      'assert(false, "boom");',
    ].join("\n");
    write(panicking, src);

    const before: ReplState = {
      top: ["const safe = 7;"],
      bindings: [],
      awaits: false,
      throws: [],
    };
    let loaded: Entry[] = [];
    try {
      loaded = loadEntries(src, dirname(resolve(panicking)), resolve(dir));
    } catch (e) {
      assert(false, `loadEntries failed: ${e.message}`);
    }
    // Applying loaded declarations to a trial copy leaves `before` untouched, and running the
    // panicking statement exits non-zero so the session rolls back the trial.
    let decls: Entry[] = [];
    let stmt = "";
    for (const e of loaded) {
      if (e.kind === "declaration") decls.push(e.clone());
      else stmt = e.text;
    }
    const trial = mergeTop(before, decls);
    const runner = join(dir, "trial.fsh");
    write(runner, program(trial, "", stmt, true, false).source);
    const ran = fishc(dir, ["run", runner]);
    removed(dir);
    assert(ran.code !== 0, `panicking statement exits non-zero (got ${ran.code})`);
    same(
      before.top.join("\n"),
      "const safe = 7;",
      "original session state remains unchanged on rollback",
    );
  },
  { timeout: 120_000 },
);
