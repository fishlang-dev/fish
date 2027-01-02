// Unit tests for `@soa` struct-of-arrays class layout:
// decorator validation, columnar LLVM/size layout, push/pop/length/reserve/reverse/at,
// indexing and field mutation, direct column access (`arr.x` and `arr.col("x")`),
// `for...of` iteration, drop-requiring fields under `FISH_LEAKS=1`, and borrow diagnostics.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { analyze } from "../../src/analysis.fsh";
import { codegenChecked } from "../../src/codegen.fsh";
import { CompileError, formatError } from "../../src/diag.fsh";
import { llvmOf } from "../../src/layout.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { sizeOf } from "../../src/sizes.fsh";
import { hostTarget } from "../../src/target.fsh";
import { Typing } from "../../src/typing.fsh";
import { removed, same, scratch } from "./support.fsh";

function text(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

function checkError(src: string): CompileError | undefined {
  const dir = scratch("fish-soa-check-");
  try {
    const file = join(dir, "prog.fsh");
    try {
      writeFileSync(file, src);
      analyze(cachedSession(), src, file);
    } catch (e) {
      if (e instanceof CompileError) return e;
      return new CompileError("internal", e.message, 0, 0);
    }
    return undefined;
  } finally {
    removed(dir);
  }
}

function emitIr(src: string): string {
  const dir = scratch("fish-soa-ir-");
  try {
    const file = join(dir, "prog.fsh");
    try {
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
        assert(false, `compile failed:\n${formatError(e, file, src)}`);
      else assert(false, `compile failed: ${e.message}`);
      return "";
    }
  } finally {
    removed(dir);
  }
}

function runs(name: string, src: string, expected: string): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), `fish-soa-${name}-`));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    const out = join(dir, name);
    let warnings: string[] = [];
    try {
      for (const w of build(
        cachedSession(),
        program,
        out,
        false,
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
    assert(
      ran.status === 0,
      `${name} exited ${ran.status ?? -1}:\nstdout: ${text(ran.stdout)}\nstderr: ${text(ran.stderr)}`,
    );
    same(text(ran.stdout).trim(), expected, `${name} stdout`);
    same(text(ran.stderr).trim(), "", `${name} stderr (leak check)`);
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

test("@soa decorator validation rejects invalid targets and combinations with E1104", () => {
  const cases: { name: string; src: string }[] = [
    {
      name: "function target",
      src: "@soa\nfunction f(): i64 { return 1; }\n",
    },
    {
      name: "argument to @soa",
      src: "@soa(1)\nclass P { x: f64 = 0.0; }\n",
    },
    {
      name: "duplicate @soa",
      src: "@soa\n@soa\nclass P { x: f64 = 0.0; }\n",
    },
    {
      name: "@soa on @c class",
      src: "@c\n@soa\nclass P { x: f64 = 0.0; }\n",
    },
    {
      name: "@soa on @c union",
      src: "@c\n@soa\nunion U { a: i64; b: f64; }\n",
    },
    {
      name: "@soa on subclass",
      src: "class Base { a: i64 = 1; }\n@soa\nclass Sub extends Base { b: i64 = 2; }\n",
    },
    {
      name: "@soa on abstract class",
      src: "@soa\nabstract class Abs { a: i64 = 1; }\n",
    },
    {
      name: "@soa on empty class",
      src: "@soa\nclass Empty {}\n",
    },
    {
      name: "@soa on class field",
      src: "class C { @soa x: i64 = 1; }\n",
    },
  ];
  for (const tc of cases) {
    const err = checkError(tc.src);
    assert(err !== undefined, `expected E1104 for ${tc.name}`);
    same(err!.code, "E1104", `error code for ${tc.name}: ${err!.message}`);
  }
});

test("@soa array layout stores one { ptr, i64, i64 } column per stored field", () => {
  let typing = new Typing();
  const cls = typing.classType("Particle");
  let rec = typing.rec(cls);
  rec.soa = true;
  rec.fields = [
    { name: "x", type: "f64" },
    { name: "y", type: "f64" },
    { name: "z", type: "f64" },
  ];
  typing.setRec(cls, rec);
  const arr = typing.arrayType(cls);
  const [sz, al] = sizeOf(typing, arr);
  assert(sz === 72 && al === 8, `expected 72/8 for 3-field SOA array, got ${sz}/${al}`);
  same(
    llvmOf(typing, arr),
    "{ { ptr, i64, i64 }, { ptr, i64, i64 }, { ptr, i64, i64 } }",
    "LLVM IR type of 3-field SOA array",
  );

  const ir = emitIr([
    "@soa",
    "class Particle {",
    "  x: f64;",
    "  y: f64;",
    "  z: f64;",
    "  constructor(x: f64, y: f64, z: f64) { this.x = x; this.y = y; this.z = z; }",
    "}",
    "function main(): void {",
    "  let ps: Particle[] = [];",
    "  ps.push(new Particle(1.0, 2.0, 3.0));",
    "  console.log(ps.length);",
    "}",
    "main();",
  ].join("\n"));
  assert(
    ir.includes("{ { ptr, i64, i64 }, { ptr, i64, i64 }, { ptr, i64, i64 } }"),
    "emitted IR should represent Particle[] as three separate column arrays",
  );
});

test("@soa arrays support push, pop, length, indexing, field mutation, column access, and for...of", () => {
  const src = [
    "@soa",
    "@derive(Copy)",
    "class Particle {",
    "  x: f64;",
    "  y: f64;",
    "  id: i64;",
    "  constructor(x: f64, y: f64, id: i64) {",
    "    this.x = x;",
    "    this.y = y;",
    "    this.id = id;",
    "  }",
    "}",
    "function main(): void {",
    "  let ps: Particle[] = [new Particle(1.0, 10.0, 100)];",
    "  ps.reserve(4);",
    "  ps.push(new Particle(2.0, 20.0, 200));",
    "  ps.push(new Particle(3.0, 30.0, 300));",
    "  const len0 = ps.length;",
    "  ps[1].x = 25.0;",
    "  ps[1].y += 5.0;",
    "  ps[2] = new Particle(4.0, 40.0, 400);",
    "  let sumX = 0.0;",
    "  for (const x of ps.x) sumX += x;",
    "  let sumY = 0.0;",
    '  for (const y of ps.col("y")) sumY += y;',
    "  let sumId: i64 = 0;",
    "  for (const p of ps) sumId += p.id;",
    "  const first = ps[0];",
    "  const popped = ps.pop();",
    "  const poppedId: i64 = popped !== undefined ? popped.id : -1;",
    "  ps.reverse();",
    "  const rx: Ref<f64> = ps[1].x;",
    "  const afterRevFirstId = ps[0].id;",
    "  const atLast = ps.at(-1);",
    "  const atLastId: i64 = atLast !== undefined ? atLast.id : -1;",
    "  console.log(`${len0},${sumX},${sumY},${sumId},${first.x},${rx},${poppedId},${ps.length},${afterRevFirstId},${atLastId}`);",
    "}",
    "main();",
  ].join("\n");
  runs("basic", src, "3,30,75,700,1,1,400,2,200,100");
});

test("@soa arrays with drop-requiring fields (string) have zero leaks under FISH_LEAKS=1", () => {
  const src = [
    "@soa",
    "class Entry {",
    "  key: string;",
    "  value: i64;",
    "  tag: string;",
    "  constructor(key: string, value: i64, tag: string) {",
    "    this.key = key;",
    "    this.value = value;",
    "    this.tag = tag;",
    "  }",
    "}",
    "function main(): void {",
    "  let rows: Entry[] = [",
    '    new Entry("alpha", 1, "a"),',
    '    new Entry("beta", 2, "b"),',
    "  ];",
    '  rows.push(new Entry("gamma", 3, "c"));',
    '  rows[1].key = "BETA";',
    '  rows[2] = new Entry("delta", 4, "d");',
    '  let keys = "";',
    "  for (const r of rows) {",
    '    if (keys.length > 0) keys += ",";',
    "    keys += `${r.key}:${r.value}`;",
    "  }",
    '  let colTags = "";',
    '  for (const t of rows.col("tag")) {',
    '    if (colTags.length > 0) colTags += "|";',
    "    colTags += t;",
    "  }",
    "  const last = rows.pop();",
    '  const lastKey = last !== undefined ? last.key : "none";',
    "  const rk: Ref<string> = rows[0].key;",
    "  console.log(`${keys};${colTags};${lastKey};${rk};${rows.length}`);",
    "}",
    "main();",
  ].join("\n");
  runs("drop-strings", src, "alpha:1,BETA:2,delta:4;a|b|d;delta;alpha;2");
});

test("@soa rejects borrowing an element as Ref<T>, Mut<T>, mutable for...of, ptrOf, and dataPtr", () => {
  const wrap = (body: string): string =>
    [
      "@soa",
      "class Particle {",
      "  x: f64;",
      "  y: f64;",
      "  constructor(x: f64, y: f64) { this.x = x; this.y = y; }",
      "}",
      "function main(): void {",
      "  let ps: Particle[] = [new Particle(1.0, 2.0)];",
      body,
      "}",
      "main();",
    ].join("\n");

  const refErr = checkError(
    wrap("  function readP(p: Ref<Particle>): f64 { return p.x; }\n  readP(ps[0]);"),
  );
  assert(refErr !== undefined, "expected error for Ref<Particle> borrow of ps[0]");
  same(refErr!.code, "E0206", `Ref borrow error code: ${refErr!.message}`);

  const mutErr = checkError(
    wrap("  function modP(p: Mut<Particle>): void { p.x = 3.0; }\n  modP(ps[0]);"),
  );
  assert(mutErr !== undefined, "expected error for Mut<Particle> borrow of ps[0]");
  same(mutErr!.code, "E0206", `Mut borrow error code: ${mutErr!.message}`);

  const forMutErr = checkError(
    wrap("  for (const p of mut ps) { p.x = 5.0; }"),
  );
  assert(forMutErr !== undefined, "expected error for mutable for...of on SOA array");
  same(forMutErr!.code, "E0206", `mut for...of error code: ${forMutErr!.message}`);

  const ptrErr = checkError(
    wrap("  const p = unsafe { ptrOf(ps[0]) };\n  console.log(p);"),
  );
  assert(ptrErr !== undefined, "expected error for ptrOf(ps[0])");
  same(ptrErr!.code, "E0206", `ptrOf error code: ${ptrErr!.message}`);

  const dataPtrErr = checkError(
    wrap("  const dp = unsafe { dataPtr(ps) };\n  console.log(dp);"),
  );
  assert(dataPtrErr !== undefined, "expected error for dataPtr(ps)");
  same(dataPtrErr!.code, "E1006", `dataPtr error code: ${dataPtrErr!.message}`);
});

test("@soa enforces column borrow lifetimes and rejects element method/getter/setter calls", () => {
  const header = [
    "@soa",
    "class Particle {",
    "  x: f64;",
    "  y: f64;",
    "  constructor(x: f64, y: f64) { this.x = x; this.y = y; }",
    "  norm(): f64 { return this.x + this.y; }",
    "  get sum(): f64 { return this.x + this.y; }",
    "  set sum(v: f64) { this.x = v; }",
    "}",
  ].join("\n");

  const colMutateErr = checkError(
    [
      header,
      "function main(): void {",
      "  let ps: Particle[] = [new Particle(1.0, 2.0)];",
      '  const xs = ps.col("x");',
      "  ps.push(new Particle(3.0, 4.0));",
      "  console.log(xs.length);",
      "}",
      "main();",
    ].join("\n"),
  );
  assert(colMutateErr !== undefined, "expected borrow error on mutating ps while ps.col() is live");
  same(colMutateErr!.code, "E0203", `col mutate error: ${colMutateErr!.message}`);

  const fieldMutateErr = checkError(
    [
      header,
      "function main(): void {",
      "  let ps: Particle[] = [new Particle(1.0, 2.0)];",
      "  const xs = ps.x;",
      "  ps.push(new Particle(3.0, 4.0));",
      "  console.log(xs.length);",
      "}",
      "main();",
    ].join("\n"),
  );
  assert(fieldMutateErr !== undefined, "expected borrow error on mutating ps while ps.x is live");
  same(fieldMutateErr!.code, "E0203", `field col mutate error: ${fieldMutateErr!.message}`);

  const escapeErr = checkError(
    [
      header,
      "function leak(): Ref<f64[]> {",
      "  let ps: Particle[] = [new Particle(1.0, 2.0)];",
      '  return ps.col("x");',
      "}",
      "console.log(leak().length);",
    ].join("\n"),
  );
  assert(escapeErr !== undefined, "expected error returning borrow of local @soa array column");

  const methodErr = checkError(
    [
      header,
      "function main(): void {",
      "  let ps: Particle[] = [new Particle(1.0, 2.0)];",
      "  console.log(ps[0].norm());",
      "}",
      "main();",
    ].join("\n"),
  );
  assert(methodErr !== undefined, "expected E0206 for method call on @soa element");
  same(methodErr!.code, "E0206", `element method error: ${methodErr!.message}`);

  const getterErr = checkError(
    [
      header,
      "function main(): void {",
      "  let ps: Particle[] = [new Particle(1.0, 2.0)];",
      "  console.log(ps[0].sum);",
      "}",
      "main();",
    ].join("\n"),
  );
  assert(getterErr !== undefined, "expected E0206 for getter on @soa element");
  same(getterErr!.code, "E0206", `element getter error: ${getterErr!.message}`);

  const setterErr = checkError(
    [
      header,
      "function main(): void {",
      "  let ps: Particle[] = [new Particle(1.0, 2.0)];",
      "  ps[0].sum = 9.0;",
      "}",
      "main();",
    ].join("\n"),
  );
  assert(setterErr !== undefined, "expected E0206 for setter on @soa element");
  same(setterErr!.code, "E0206", `element setter error: ${setterErr!.message}`);
});

test("@soa rejects spread, rvalue reverse, disposers, array match, equality, and JSON", () => {
  const wrap = (body: string): string =>
    [
      "@soa",
      "@derive(Eq, Json)",
      "class Particle {",
      "  x: f64;",
      "  y: f64;",
      "  constructor(x: f64, y: f64) { this.x = x; this.y = y; }",
      "}",
      "function main(): void {",
      "  let ps: Particle[] = [new Particle(1.0, 2.0)];",
      "  let other: Particle[] = [new Particle(3.0, 4.0)];",
      body,
      "}",
      "main();",
    ].join("\n");

  const spreadLitErr = checkError(
    wrap("  const copy: Particle[] = [...ps];\n  console.log(copy.length);"),
  );
  assert(spreadLitErr !== undefined, "expected error for [...ps]");
  same(spreadLitErr!.code, "E0801", `spread literal error: ${spreadLitErr!.message}`);

  const spreadMixedErr = checkError(
    wrap("  const xs: (Particle | null)[] = [...ps, null];\n  console.log(xs.length);"),
  );
  assert(spreadMixedErr !== undefined, "expected error for [...ps, null]");
  same(spreadMixedErr!.code, "E0801", `spread mixed literal error: ${spreadMixedErr!.message}`);

  const spreadPushErr = checkError(
    wrap("  ps.push(...other);\n  console.log(ps.length);"),
  );
  assert(spreadPushErr !== undefined, "expected error for ps.push(...other)");
  same(spreadPushErr!.code, "E0801", `spread push error: ${spreadPushErr!.message}`);

  const rvalueRevErr = checkError(
    wrap("  const rev = [new Particle(1.0, 2.0)].reverse();\n  console.log(rev.length);"),
  );
  assert(rvalueRevErr !== undefined, "expected error for rvalue reverse()");
  same(rvalueRevErr!.code, "E0212", `rvalue reverse error: ${rvalueRevErr!.message}`);

  const disposeErr = checkError(
    [
      "@soa",
      "class Res {",
      "  id: i64 = 1;",
      "  [Symbol.dispose](): void {}",
      "}",
    ].join("\n"),
  );
  assert(disposeErr !== undefined, "expected E1104 for @soa class with [Symbol.dispose]");
  same(disposeErr!.code, "E1104", `dispose error: ${disposeErr!.message}`);

  const matchErr = checkError(
    wrap("  match (ps) { case [a] => console.log(a.x), case _ => {} }"),
  );
  assert(matchErr !== undefined, "expected error for array pattern match on @soa array");
  same(matchErr!.code, "E0801", `match error: ${matchErr!.message}`);

  const eqErr = checkError(
    wrap("  console.log(ps === other);"),
  );
  assert(eqErr !== undefined, "expected error for equality on @soa arrays");
  same(eqErr!.code, "E0112", `equality error: ${eqErr!.message}`);

  const jsonErr = checkError(
    wrap("  console.log(JSON.stringify(ps));"),
  );
  assert(jsonErr !== undefined, "expected error for JSON.stringify on @soa array");
  same(jsonErr!.code, "E0509", `json error: ${jsonErr!.message}`);
});

test("@soa array field inside struct uses columnar size in layout and supports generator for...of and console.log", () => {
  let typing = new Typing();
  const cls = typing.classType("Vec3");
  let rec = typing.rec(cls);
  rec.soa = true;
  rec.fields = [
    { name: "x", type: "f64" },
    { name: "y", type: "f64" },
    { name: "z", type: "f64" },
  ];
  typing.setRec(cls, rec);
  const soaArr = typing.arrayType(cls);
  const holder = typing.objectType([
    { name: "flag", type: "u8" },
    { name: "items", type: soaArr },
    { name: "count", type: "i64" },
  ]);
  const stored = typing.storedFields(holder).map((f) => f.name);
  same(stored.join(","), "items,count,flag", "72B SOA array field orders before 8B i64 and 1B u8");
  const [sz, al] = sizeOf(typing, holder);
  assert(sz === 88 && al === 8, `expected 88/8 for struct with 72B SOA array + i64 + u8, got ${sz}/${al}`);

  const genSrc = [
    "@soa",
    "class Item {",
    "  name: string;",
    "  score: i64;",
    "  constructor(name: string, score: i64) { this.name = name; this.score = score; }",
    "}",
    "function* iterScores(items: Ref<Item[]>): Generator<i64> {",
    "  for (const it of items) {",
    "    yield it.score;",
    "  }",
    "}",
    "function main(): void {",
    '  let items: Item[] = [new Item("a", 10), new Item("b", 20)];',
    "  let total: i64 = 0;",
    "  for (const s of iterScores(items)) total += s;",
    "  console.log(items);",
    "  console.log({ a: { b: { c: items } } });",
    "  console.log(total);",
    "}",
    "main();",
  ].join("\n");
  runs(
    "gen-for-of",
    genSrc,
    "[ Item { name: 'a', score: 10 }, Item { name: 'b', score: 20 } ]\n{ a: { b: { c: [Array] } } }\n30",
  );
});
