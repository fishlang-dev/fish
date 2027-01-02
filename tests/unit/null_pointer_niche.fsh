// Null-pointer niche representation for 2-member unions of null with a Fish-managed
// non-null pointer type (string, Map, Set, Ref, Mut, bigint, RegExp, recursive, etc.),
// excluding Pointer<T> (Ptr/MutPtr), @c types, and FFI handles.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { analyze } from "../../src/analysis.fsh";
import { codegenChecked } from "../../src/codegen.fsh";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { hostTarget } from "../../src/target.fsh";
import { same } from "./support.fsh";

function text(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

function emitIr(name: string, src: string): string {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), `fish-niche-ir-${name}-`));
    const file = join(dir, `${name}.fsh`);
    writeFileSync(file, src);
    const { checked } = analyze(cachedSession(), src, file);
    const done = codegenChecked(checked, {
      src,
      file,
      release: false,
      panic: "unwind",
      keep: false,
    });
    return done.ir.join("\n");
  } catch (e) {
    if (e instanceof CompileError)
      assert(false, formatError(e, `${name}.fsh`, src));
    else assert(false, e.message);
    return "";
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch {}
    }
  }
}

function runs(
  name: string,
  src: string,
  expected: string,
  release: boolean,
): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), `fish-niche-run-${name}-`));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    const out = join(dir, name);
    let warnings: string[] = [];
    try {
      for (const w of build(
        cachedSession(),
        program,
        out,
        release,
        "unwind",
        [],
        hostTarget(),
        true,
      ))
        warnings.push(formatError(w, program, src, "warning"));
    } catch (e) {
      if (e instanceof CompileError)
        assert(false, formatError(e, program, src));
      else assert(false, e.message);
    }
    same(warnings.join("\n"), "", `${name} build warnings`);
    const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
    same(text(ran.stderr), "", `${name} stderr (FISH_LEAKS=1)`);
    assert(
      ran.status === 0,
      `${name} exited with status ${ran.status ?? -1}`,
    );
    same(text(ran.stdout), expected, `${name} stdout`);
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch {}
    }
  }
}

test("emitted LLVM IR uses plain ptr for eligible null-pointer unions and tagged struct for Ptr<u8> | null", () => {
  const src = [
    "function checkStr(x: string | null): boolean {",
    "  return x === null;",
    "}",
    "function checkMap(m: Map<string, i64> | null): boolean {",
    "  return m !== null;",
    "}",
    "function checkRawPtr(p: Ptr<u8> | null): boolean {",
    "  return p === null;",
    "}",
    "console.log(checkStr(null), checkMap(null), checkRawPtr(null));",
    "",
  ].join("\n");
  const ir = emitIr("ir-check", src);
  const strSig = ir.match(/define[^\n]*checkStr[^\n]*/);
  assert(strSig !== null, "expected checkStr definition in IR");
  assert(
    strSig[0]!.includes("(ptr "),
    `expected checkStr to take plain ptr, got: ${strSig[0]!}`,
  );
  assert(
    !strSig[0]!.includes('%"<u.'),
    `expected checkStr not to use tagged union struct, got: ${strSig[0]!}`,
  );

  const mapSig = ir.match(/define[^\n]*checkMap[^\n]*/);
  assert(mapSig !== null, "expected checkMap definition in IR");
  assert(
    mapSig[0]!.includes("(ptr "),
    `expected checkMap to take plain ptr, got: ${mapSig[0]!}`,
  );

  const rawSig = ir.match(/define[^\n]*checkRawPtr[^\n]*/);
  assert(rawSig !== null, "expected checkRawPtr definition in IR");
  assert(
    rawSig[0]!.includes('%"<u.'),
    `expected checkRawPtr (Ptr<u8> | null) to keep tagged union struct, got: ${rawSig[0]!}`,
  );
});

const E2E_SRC = [
  "@derive(Hash, Eq)",
  "class OptKey {",
  "  label: string | null;",
  "  constructor(label: string | null) {",
  "    this.label = label;",
  "  }",
  "}",
  "",
  "type Node = { val: i64; next: Node | null };",
  "type Holder = { label: string | null; data: Map<string, i64> | null };",
  "",
  "function describe(s: string | null): string {",
  "  const fallback = s ?? \"NONE\";",
  "  const len = s?.length ?? 999;",
  "  const tag = match (s) {",
  "    case null => \"is-null\",",
  "    case x: string => `str(${x})`,",
  "  };",
  "  return `${fallback}|${len}|${tag}`;",
  "}",
  "",
  "function pickRef(flag: boolean, s: Ref<string>): Ref<string> | null {",
  "  return flag ? s : null;",
  "}",
  "",
  "function castBigOpt(b: bigint | null): i64 {",
  "  return b! as i64;",
  "}",
  "",
  "function sumList(n: Ref<Node | null>): i64 {",
  "  if (n === null) return 0;",
  "  return n.val + sumList(n.next);",
  "}",
  "",
  "function main(): void {",
  "  // 1. sizeOf checks",
  "  console.log(",
  "    sizeOf<string | null>(),",
  "    sizeOf<string | undefined>(),",
  "    sizeOf<Map<string, i64> | null>(),",
  "    sizeOf<Set<string> | null>(),",
  "    sizeOf<Ref<string> | null>(),",
  "    sizeOf<Mut<string> | null>(),",
  "    sizeOf<bigint | null>(),",
  "    sizeOf<Ptr<u8> | null>(),",
  "    sizeOf<MutPtr<u8> | null>(),",
  "    sizeOf<i64 | null>(),",
  "    sizeOf<Holder>(),",
  "  );",
  "",
  "  // 2. Empty string vs null, heap string copy/drop, ??, ?., narrowing, match",
  "  const emptyStr: string | null = \"\";",
  "  const nullStr: string | null = null;",
  "  const heapStr: string | null = \"a-heap-allocated-string-longer-than-seven-bytes\";",
  "  console.log(emptyStr === null, nullStr === null, heapStr !== null);",
  "  console.log(describe(emptyStr));",
  "  console.log(describe(nullStr));",
  "  console.log(describe(heapStr));",
  "",
  "  // 3. Struct fields and arrays of (string | null)",
  "  let m = new Map<string, i64>();",
  "  m.set(\"k\", 42);",
  "  const h1: Holder = { label: \"hello-world-heap\", data: m };",
  "  const h2: Holder = { label: null, data: null };",
  "  console.log(h1.label ?? \"x\", h1.data !== null ? h1.data.get(\"k\") ?? 0 : -1);",
  "  console.log(h2.label ?? \"x\", h2.data === null);",
  "",
  "  let arr: (string | null)[] = [\"alpha-long-str\", null, \"\", \"beta-long-str\"];",
  "  let joined: string[] = [];",
  "  for (const item of arr) {",
  "    joined.push(item === null ? \"<null>\" : `[${item}]`);",
  "  }",
  "  console.log(joined.join(\",\"));",
  "",
  "  // 4. Ref<string> | null and bigint | null (including 0n)",
  "  const target = \"borrowed-heap-string\";",
  "  const r1 = pickRef(true, target);",
  "  const r2 = pickRef(false, target);",
  "  console.log(r1 !== null ? r1 : \"no\", r2 === null);",
  "  const b0: bigint | null = 0n;",
  "  const bn: bigint | null = null;",
  "  console.log(b0 === null, b0 !== null ? b0 : -1n, bn === null);",
  "",
  "  // 5. Recursive linked list with Node | null",
  "  let head: Node | null = null;",
  "  for (let i: i64 = 0; i < 5; i++) {",
  "    head = { val: i, next: head };",
  "  }",
  "  console.log(sumList(head));",
  "",
  "  // 6. Regex exec() and split() with optional captures",
  "  const reExec = /(foo)(bar)?/;",
  "  const m1 = reExec.exec(\"foo\");",
  "  console.log(m1 !== null ? `${m1[1]}|${m1[2] ?? \"NONE\"}` : \"no-match\");",
  "  const m2 = reExec.exec(\"foobar\");",
  "  console.log(m2 !== null ? `${m2[1]}|${m2[2] ?? \"NONE\"}` : \"no-match\");",
  "  const parts = \"a1b2c\".split(/(\\d)|(z)/);",
  "  let partOut: string[] = [];",
  "  for (const p of parts) {",
  "    partOut.push(p ?? \"-\");",
  "  }",
  "  console.log(partOut.join(\",\"));",
  "",
  "  // 7. Ptr<u8> | null MUST distinguish nullPtr() from null",
  "  const rawNull: Ptr<u8> | null = unsafe { nullPtr<u8>() };",
  "  const unionNull: Ptr<u8> | null = null;",
  "  console.log(rawNull === null, unionNull === null);",
  "  if (rawNull !== null) {",
  "    console.log(unsafe { rawNull.isNull() });",
  "  }",
  "",
  "  // 8. JSON.stringify on null-pointer unions",
  "  console.log(JSON.stringify(h1.label), JSON.stringify(h2.label));",
  "",
  "  // 9. Map<OptKey, i64> and Set<OptKey> hashing a string | null field",
  "  let km = new Map<OptKey, i64>();",
  "  km.set(new OptKey(null), 10);",
  "  km.set(new OptKey(\"\"), 20);",
  "  km.set(new OptKey(\"heap-key-longer-than-seven-bytes\"), 30);",
  "  console.log(",
  "    km.get(new OptKey(null)) ?? -1,",
  "    km.get(new OptKey(\"\")) ?? -1,",
  "    km.get(new OptKey(\"heap-key-longer-than-seven-bytes\")) ?? -1,",
  "    km.size,",
  "  );",
  "  let ks = new Set<OptKey>();",
  "  ks.add(new OptKey(null));",
  "  ks.add(new OptKey(\"\"));",
  "  ks.add(new OptKey(\"heap-key-longer-than-seven-bytes\"));",
  "  ks.add(new OptKey(null));",
  "  console.log(",
  "    ks.has(new OptKey(null)),",
  "    ks.has(new OptKey(\"\")),",
  "    ks.has(new OptKey(\"missing\")),",
  "    ks.size,",
  "  );",
  "",
  "  // 10. Non-null assertion and numeric cast on bigint | null",
  "  console.log(castBigOpt(123n));",
  "}",
  "main();",
  "",
].join("\n");

const E2E_EXPECTED = [
  "8 8 8 8 8 8 8 16 16 16 16",
  "false true true",
  "|0|str()",
  "NONE|999|is-null",
  "a-heap-allocated-string-longer-than-seven-bytes|47|str(a-heap-allocated-string-longer-than-seven-bytes)",
  "hello-world-heap 42",
  "x true",
  "[alpha-long-str],<null>,[],[beta-long-str]",
  "borrowed-heap-string true",
  "false 0n true",
  "10",
  "foo|NONE",
  "foo|bar",
  "a,1,-,b,2,-,c",
  "false true",
  "true",
  '"hello-world-heap" null',
  "10 20 30 3",
  "true true false 3",
  "123",
  "",
].join("\n");

test("null-pointer niche end-to-end (debug, FISH_LEAKS=1)", () => {
  runs("e2e-debug", E2E_SRC, E2E_EXPECTED, false);
});

test("null-pointer niche end-to-end (release, FISH_LEAKS=1)", () => {
  runs("e2e-release", E2E_SRC, E2E_EXPECTED, true);
});
