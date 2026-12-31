// Unit tests for user-created symbols: Symbol(), Symbol(desc), Symbol.for(), Symbol.keyFor(),
// .description, .toString(), .valueOf(), typeof narrowing, Map/Set keying, compile-time-known
// symbol computed property keys, and compile-time rejection of invalid/dynamic symbol usages.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { check } from "../../src/check.fsh";
import { codegenChecked } from "../../src/codegen.fsh";
import { newCompilation } from "../../src/compilation.fsh";
import { CompileError } from "../../src/diag.fsh";
import { jsModule, memberText } from "../../src/jsgen.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { NATIVE } from "../../src/native.fsh";
import { parse } from "../../src/parser.fsh";

function checkError(src: string): CompileError | undefined {
  try {
    let compilation = newCompilation(cachedSession());
    const program = parse(src, compilation.ids);
    check(compilation, program, false);
  } catch (e) {
    if (e instanceof CompileError) return e;
    return new CompileError("internal", e.message, 0, 0);
  }
  return undefined;
}

function compileAndRun(src: string): string {
  let ir = "";
  try {
    let compilation = newCompilation(cachedSession());
    const program = parse(src, compilation.ids);
    const checked = check(compilation, program, false);
    const done = codegenChecked(checked, {
      src,
      file: "symbols_test.fsh",
      release: false,
      panic: "unwind",
      keep: false,
    });
    ir = done.ir.join("\n");
  } catch (e) {
    assert(false, `compile failed: ${e.message}`);
  }
  let out = "";
  try {
    const dir = mkdtempSync(join(tmpdir(), "fish-symbols-"));
    try {
      const llPath = join(dir, "prog.ll");
      const cPath = join(dir, "rt.c");
      const binPath = join(dir, "prog");
      writeFileSync(llPath, ir);
      writeFileSync(cPath, NATIVE);
      const cc = spawnSync("clang", [
        "-O0",
        "-DFSH_LOCK_ORDER",
        "-Wno-override-module",
        llPath,
        cPath,
        "-o",
        binPath,
        "-lm",
        "-lpthread",
      ]);
      assert(
        cc.status === 0,
        `clang failed:\n${new TextDecoder().decode(cc.stderr)}`,
      );
      const run = spawnSync("env", ["FISH_LEAKS=1", binPath]);
      const errOut = new TextDecoder().decode(run.stderr);
      assert(
        run.status === 0,
        `program exited with ${run.status ?? -1}:\n${errOut}`,
      );
      assert(errOut === "", `unexpected stderr / leak report:\n${errOut}`);
      out = new TextDecoder().decode(run.stdout);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, `compile/run io error: ${e.message}`);
  }
  return out;
}

test("Symbol() uniqueness, description, toString, valueOf, typeof, and global registry", () => {
  const src = [
    "function classify(x: symbol | string | i64): string {",
    '  if (typeof x === "symbol") return `sym:${x.description ?? "none"}`;',
    '  if (typeof x === "string") return `str:${x}`;',
    "  return `num:${x}`;",
    "}",
    "function typeofGeneric<T>(x: T): string {",
    "  return typeof x;",
    "}",
    "function main() {",
    '  const a = Symbol("a");',
    '  const b = Symbol("a");',
    "  const empty = Symbol();",
    "  const emptyUndef = Symbol(undefined);",
    '  const emptyStr = Symbol("");',
    "  const numSym = Symbol(42);",
    '  const optSome: string | undefined = "opt";',
    "  const optNone: string | undefined = undefined;",
    "  const sOptSome = Symbol(optSome);",
    "  const sOptNone = Symbol(optNone);",
    "",
    "  assert(a === a);",
    "  assert(a !== b);",
    '  assert(a.description === "a");',
    "  assert(empty.description === undefined);",
    "  assert(emptyUndef.description === undefined);",
    '  assert(emptyStr.description === "");',
    '  assert(numSym.description === "42");',
    '  assert(sOptSome.description === "opt");',
    "  assert(sOptNone.description === undefined);",
    "",
    '  assert(a.toString() === "Symbol(a)");',
    '  assert(empty.toString() === "Symbol()");',
    '  assert(emptyStr.toString() === "Symbol()");',
    '  assert(String(a) === "Symbol(a)");',
    "  assert(a.valueOf() === a);",
    '  assert(typeof a === "symbol");',
    '  const unk: unknown = Symbol("u");',
    '  assert(typeof unk === "symbol");',
    '  assert(typeofGeneric(a) === "symbol");',
    '  assert(typeofGeneric(empty) === "symbol");',
    '  assert(classify(a) === "sym:a");',
    '  assert(classify(empty) === "sym:none");',
    '  assert(classify("hi") === "str:hi");',
    '  assert(classify(7) === "num:7");',
    "",
    '  const g1 = Symbol.for("k");',
    '  const g2 = Symbol.for("k");',
    '  const g3 = Symbol.for("other");',
    '  const localK = Symbol("k");',
    "  assert(g1 === g2);",
    "  assert(g1 !== g3);",
    "  assert(g1 !== localK);",
    '  assert(g1.description === "k");',
    '  assert(g1.toString() === "Symbol(k)");',
    '  assert(Symbol.keyFor(g1) === "k");',
    '  assert(Symbol.keyFor(g2) === "k");',
    "  assert(Symbol.keyFor(localK) === undefined);",
    "  assert(Symbol.keyFor(empty) === undefined);",
    "",
    "  console.log(a, empty);",
    "}",
  ].join("\n");
  const out = compileAndRun(src);
  assert(
    out.trim() === "Symbol(a) Symbol()",
    `unexpected stdout: ${JSON.stringify(out)}`,
  );
});

test("Map and Set keyed by user symbols and composite symbol tuples", () => {
  const src = [
    "function main() {",
    '  const s1 = Symbol("x");',
    '  const s2 = Symbol("x");',
    '  const g1 = Symbol.for("shared");',
    '  const g2 = Symbol.for("shared");',
    "",
    "  let m = new Map<symbol, i64>();",
    "  m.set(s1, 10);",
    "  m.set(s2, 20);",
    "  m.set(g1, 30);",
    "  assert(m.size === 3);",
    "  assert(m.get(s1) === 10);",
    "  assert(m.get(s2) === 20);",
    "  assert(m.get(g2) === 30);",
    "  m.set(g2, 35);",
    "  assert(m.size === 3);",
    "  assert(m.get(g1) === 35);",
    "  assert(m.delete(s1) === true);",
    "  assert(m.has(s1) === false);",
    "  assert(m.size === 2);",
    "",
    "  let set = new Set<symbol>();",
    "  set.add(s1);",
    "  set.add(s2);",
    "  set.add(g1);",
    "  set.add(g2);",
    "  assert(set.size === 3);",
    "  assert(set.has(s1) && set.has(s2) && set.has(g1));",
    "",
    "  let pairs = new Map<[symbol, i64], string>();",
    '  pairs.set([s1, 1], "one");',
    '  pairs.set([s2, 1], "two");',
    '  assert(pairs.get([s1, 1]) === "one");',
    '  assert(pairs.get([s2, 1]) === "two");',
    '  console.log("ok");',
    "}",
  ].join("\n");
  const out = compileAndRun(src);
  assert(out.trim() === "ok", `unexpected stdout: ${JSON.stringify(out)}`);
});

test("compile-time-known symbol computed property keys on objects, interfaces, and classes", () => {
  const src = [
    'const K1: unique symbol = Symbol("k1");',
    'const K2 = Symbol("k1");',
    'const G1 = Symbol.for("shared");',
    'const G2 = Symbol.for("shared");',
    'const M = Symbol("method");',
    "",
    "interface Tagged {",
    "  [K1]: i64;",
    "  [K2]: string;",
    "  [G1]: boolean;",
    "}",
    "",
    "class Box {",
    "  [K1]: i64;",
    "  constructor(v: i64) {",
    "    this[K1] = v;",
    "  }",
    "  [M](): i64 {",
    "    return this[K1] * 2;",
    "  }",
    "}",
    "",
    "function main() {",
    '  const o: Tagged = { [K1]: 42, [K2]: "two", [G2]: true };',
    "  assert(o[K1] === 42);",
    '  assert(o[K2] === "two");',
    "  assert(o[G1] === true);",
    "  assert(o[G2] === true);",
    "",
    "  const { [K1]: a, [G1]: b } = o;",
    "  assert(a === 42 && b === true);",
    "",
    "  const box = new Box(21);",
    "  assert(box[K1] === 21);",
    "  assert(box[M]() === 42);",
    "",
    '  const L = Symbol("local");',
    "  const L2 = L;",
    "  const lo = { [L]: 99 };",
    "  assert(lo[L] === 99);",
    "  assert(lo[L2] === 99);",
    '  console.log("ok");',
    "}",
  ].join("\n");
  const out = compileAndRun(src);
  assert(out.trim() === "ok", `unexpected stdout: ${JSON.stringify(out)}`);
});

test("compile-time errors for invalid and dynamic symbol usages", () => {
  const cases: [string, string, string][] = [
    [
      "new Symbol() is rejected",
      "function main() { const s = new Symbol(); }",
      "not a constructor",
    ],
    [
      "let symbol variable as object literal key",
      'function main() { let d = Symbol("d"); const o = { [d]: 1 }; }',
      "known while compiling",
    ],
    [
      "parameter of type symbol as object literal key",
      "function f(s: symbol) { const o = { [s]: 1 }; return o; } function main() {}",
      "known while compiling",
    ],
    [
      "parameter of type symbol as index key",
      "function f(s: symbol, o: { a: i64 }) { return o[s]; } function main() {}",
      "known while compiling",
    ],
    [
      "inline Symbol() call as object literal key",
      'function main() { const o = { [Symbol("x")]: 1 }; }',
      "known while compiling",
    ],
    [
      "Symbol.for with dynamic string as object literal key",
      "function f(k: string) { const K = Symbol.for(k); const o = { [K]: 1 }; return o; } function main() {}",
      "known while compiling",
    ],
    [
      "writing to symbol.description",
      'function main() { const s = Symbol("a"); s.description = "b"; }',
      "read-only",
    ],
    [
      "ordering symbols with <",
      'function main() { const a = Symbol("a"); const b = Symbol("b"); const c = a < b; }',
      "symbol",
    ],
    [
      "Symbol.for with non-string",
      "function main() { const s = Symbol.for(123); }",
      "string",
    ],
    [
      "Symbol.keyFor with non-symbol",
      'function main() { const k = Symbol.keyFor("x"); }',
      "symbol",
    ],
    [
      "symbol key inside template literal property key",
      'function main() { const K = Symbol("k"); const o = { [`p_${K}`]: 1 }; }',
      "template",
    ],
  ];

  for (const [name, src, expected] of cases) {
    const err = checkError(src);
    assert(err !== undefined, `expected error for: ${name}`);
    assert(
      err!.message.includes(expected),
      `${name}: expected message containing ${JSON.stringify(expected)}, got: ${err!.message}`,
    );
  }
});

test("jsgen memberText and jsModule emit consistent Symbol.for keys across literals, reads, and updates", () => {
  assert(
    memberText("[Symbol.iterator]", false) === "[Symbol.iterator]",
    "well-known symbol",
  );
  assert(
    memberText('[Symbol.for:"k"]', false) === '[Symbol.for("k")]',
    "global registry symbol",
  );
  assert(
    memberText("[Symbol#42]", false) === '["[Symbol#42]"]',
    "internal symbol key quoted",
  );

  const src = [
    'const G = Symbol.for("shared");',
    "function main() {",
    "  let o = { [G]: 42 };",
    "  o[G] += 1;",
    "  console.log(o[G]);",
    "}",
  ].join("\n");
  let js = "";
  try {
    let compilation = newCompilation(cachedSession());
    const program = parse(src, compilation.ids);
    const checked = check(compilation, program, false);
    js = jsModule(checked, {
      src,
      file: "symbols_js.fsh",
      sources: [],
      release: false,
      library: false,
    }).js;
  } catch (e) {
    assert(false, `jsModule failed: ${e.message}`);
  }
  assert(
    !js.includes('[Symbol.for:"shared"]'),
    `emitted JS leaked internal key syntax:\n${js}`,
  );
  assert(
    js.includes('[Symbol.for("shared")]') || js.includes("Symbol.for(\"shared\")"),
    `emitted JS missing Symbol.for("shared"):\n${js}`,
  );
  assert(
    js.includes('$fsh.upd(o, Symbol.for("shared")'),
    `emitted JS missing Symbol.for("shared") in $fsh.upd:\n${js}`,
  );
});
