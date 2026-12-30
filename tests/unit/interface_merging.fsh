import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build, checkProgram } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { same } from "./support.fsh";

function text(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

function runProgram(name: string, src: string, expectedStdout: string): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-iface-merge-"));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    const out = join(dir, name);
    let warnings: string[] = [];
    try {
      for (const w of build(cachedSession(), program, out))
        warnings.push(formatError(w, program, src, "warning"));
    } catch (e) {
      if (e instanceof CompileError)
        assert(false, formatError(e, program, src));
      else assert(false, e.message);
    }
    same(warnings.join("\n"), "", `${name}: warnings`);
    const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
    same(text(ran.stderr), "", `${name}: stderr`);
    same(text(ran.stdout), expectedStdout, `${name}: stdout`);
  } catch (e) {
    assert(false, `${name}: ${e.message}`);
  }
  try {
    if (dir !== "") rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
}

function expectCheckError(
  name: string,
  src: string,
  substrings: string[],
): void {
  let dir = "";
  let caught = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-iface-merge-err-"));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    try {
      checkProgram(cachedSession(), program);
    } catch (e) {
      if (e instanceof CompileError) caught = e.message;
      else caught = e.message;
    }
  } catch (e) {
    assert(false, `${name}: setup failed: ${e.message}`);
  }
  try {
    if (dir !== "") rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
  assert(caught !== "", `${name}: expected compile error, but check succeeded`);
  for (const sub of substrings) {
    assert(
      caught.includes(sub),
      `${name}: expected error containing '${sub}', got: ${caught}`,
    );
  }
}

test("merges two and three interface declarations with properties, methods, extends, generics, and implements", () => {
  runProgram(
    "merged_runtime",
    `
interface Base {
  id: i64;
}

interface Extra {
  tag: string;
}

// Two declarations with properties, methods, and extends
interface Widget extends Base {
  width: i64;
  area(): i64;
}

interface Widget extends Extra {
  height: i64;
  label(): string;
}

// Three declarations with optional, readonly, and identical duplicate members
interface Config {
  readonly host: string;
  port: i64;
}

interface Config {
  port: i64;
  debug?: boolean;
}

interface Config {
  readonly host: string;
  describe(): string;
}

// Generic interface merged across two declarations
interface Pair<T> {
  first: T;
  getFirst(): T;
}

interface Pair<T> {
  second: T;
  getSecond(): T;
}

// Identical member via type alias and identical base extends
type Num = i64;
interface Metric extends Base {
  value: i64;
}
interface Metric extends Base {
  value: Num;
  name: string;
}

class Panel implements Widget {
  id: i64;
  tag: string;
  width: i64;
  height: i64;
  constructor(id: i64, tag: string, width: i64, height: i64) {
    this.id = id;
    this.tag = tag;
    this.width = width;
    this.height = height;
  }
  area(): i64 {
    return this.width * this.height;
  }
  label(): string {
    return this.tag;
  }
}

class AppConfig implements Config {
  readonly host: string;
  port: i64;
  debug?: boolean;
  constructor(host: string, port: i64) {
    this.host = host;
    this.port = port;
  }
  describe(): string {
    return this.host;
  }
}

class NumPair implements Pair<i64> {
  first: i64;
  second: i64;
  constructor(first: i64, second: i64) {
    this.first = first;
    this.second = second;
  }
  getFirst(): i64 {
    return this.first;
  }
  getSecond(): i64 {
    return this.second;
  }
}

function showWidget(w: Widget): void {
  print(w.id, w.label(), w.area());
}

function showConfig(c: Config): void {
  print(c.describe(), c.port);
}

function sumPair(p: Pair<i64>): i64 {
  return p.getFirst() + p.getSecond();
}

function showMetric(m: Metric): void {
  print(m.id, m.name, m.value);
}

// Namespace interface merging across two namespace blocks
namespace Geometry {
  export interface Rect {
    w: i64;
  }
}
namespace Geometry {
  export interface Rect {
    h: i64;
  }
}

function rectArea(r: Geometry.Rect): i64 {
  return r.w * r.h;
}

// Local interface merging inside a function scope, including generic capture
function localMerged<T>(a: T, b: T): T {
  interface LocalBox {
    x: T;
  }
  interface LocalBox {
    y: T;
  }
  const box: LocalBox = { x: a, y: b };
  return box.y;
}

function main(): void {
  const p = new Panel(7, "hero", 3, 4);
  showWidget(p);
  const cfg = new AppConfig("localhost", 8080);
  showConfig(cfg);
  const np = new NumPair(10, 32);
  print(sumPair(np));
  const m: Metric = { id: 1, name: "cpu", value: 99 };
  showMetric(m);
  const r: Geometry.Rect = { w: 5, h: 6 };
  print(rectArea(r));
  print(localMerged("first", "second"));
}
`,
    "7 hero 12\nlocalhost 8080\n42\n1 cpu 99\n30\nsecond\n",
  );
});

test("class implements merged interface rejects missing member from second declaration", () => {
  expectCheckError(
    "implements_missing",
    `
interface A {
  x: i64;
}
interface A {
  y: string;
}
class Bad implements A {
  x: i64;
  constructor(x: i64) {
    this.x = x;
  }
}
function main(): void {}
`,
    ["Bad", "A", "y"],
  );
});

test("refuses conflicting member types across merged interface declarations naming both", () => {
  expectCheckError(
    "conflict_prop_type",
    `
interface A {
  x: i64;
}
interface A {
  x: string;
}
function main(): void {}
`,
    ["x", "A", "i64", "string"],
  );

  expectCheckError(
    "conflict_prop_readonly",
    `
interface A {
  readonly x: i64;
}
interface A {
  x: i64;
}
function main(): void {}
`,
    ["x", "A", "readonly i64", "i64"],
  );

  expectCheckError(
    "conflict_prop_optional",
    `
interface A {
  x?: i64;
}
interface A {
  x: i64;
}
function main(): void {}
`,
    ["x", "A", "optional", "i64"],
  );

  expectCheckError(
    "conflict_method_sig",
    `
interface A {
  run(n: i64): string;
}
interface A {
  run(s: string): i64;
}
function main(): void {}
`,
    ["run", "A", "(i64) => string", "(string) => i64"],
  );

  expectCheckError(
    "conflict_prop_vs_method",
    `
interface A {
  item: i64;
}
interface A {
  item(): i64;
}
function main(): void {}
`,
    ["item", "A", "i64", "() => i64"],
  );

  expectCheckError(
    "conflict_static_method",
    `
interface Factory {
  static make(x: i64): this;
}
interface Factory {
  static make(x: string): this;
}
function main(): void {}
`,
    ["make", "Factory", "i64", "string"],
  );
});

test("refuses mismatched generic type parameters across merged declarations", () => {
  expectCheckError(
    "mismatch_arity",
    `
interface Box<T> {
  a: T;
}
interface Box<T, U> {
  b: U;
}
function main(): void {}
`,
    ["Box", "1", "2"],
  );

  expectCheckError(
    "mismatch_name",
    `
interface Box<T> {
  a: T;
}
interface Box<U> {
  b: U;
}
function main(): void {}
`,
    ["Box", "T", "U"],
  );

  expectCheckError(
    "mismatch_constraint",
    `
interface HasA { a: i64 }
interface HasB { b: string }
interface Box<T extends HasA> {
  x: T;
}
interface Box<T extends HasB> {
  y: T;
}
function main(): void {}
`,
    ["Box", "T", "HasA", "HasB"],
  );

  expectCheckError(
    "mismatch_default",
    `
interface Box<T = i64> {
  x: T;
}
interface Box<T = string> {
  y: T;
}
function main(): void {}
`,
    ["Box", "T", "i64", "string"],
  );
});

test("non-interface duplicate declarations remain rejected", () => {
  expectCheckError(
    "iface_and_type",
    `
interface A { x: i64 }
type A = string;
function main(): void {}
`,
    ["duplicate type name", "A"],
  );

  expectCheckError(
    "type_and_iface",
    `
type A = string;
interface A { x: i64 }
function main(): void {}
`,
    ["duplicate type name", "A"],
  );

  expectCheckError(
    "trait_alias_and_iface",
    `
type A = { greet(): string };
interface A { x: i64 }
function main(): void {}
`,
    ["duplicate type name", "A"],
  );

  expectCheckError(
    "iface_and_class",
    `
interface A { x: i64 }
class A {}
function main(): void {}
`,
    ["duplicate type name", "A"],
  );
});

test("rejects duplicate member within a single later merged declaration", () => {
  expectCheckError(
    "dup_in_second_decl",
    `
interface A {
  x: i64;
}
interface A {
  x: i64;
  x: i64;
}
function main(): void {}
`,
    ["duplicate member", "x", "A"],
  );
});

test("refuses conflicting generic method constraints across merged declarations", () => {
  expectCheckError(
    "generic_method_bound_conflict",
    `
interface HasA { a: i64 }
interface HasB { b: string }
interface Runner {
  run<T extends HasA>(x: T): T;
}
interface Runner {
  run<T extends HasB>(x: T): T;
}
function main(): void {}
`,
    ["run", "Runner", "HasA", "HasB"],
  );

  expectCheckError(
    "generic_method_bound_vs_unconstrained",
    `
interface HasA { a: i64 }
interface Runner {
  run<T extends HasA>(x: T): T;
}
interface Runner {
  run<T>(x: T): T;
}
function main(): void {}
`,
    ["run", "Runner", "HasA", "<T>(T) => T"],
  );

  expectCheckError(
    "generic_method_value_bound_conflict",
    `
interface Runner {
  run<T extends string>(x: T): T;
}
interface Runner {
  run<T extends i64>(x: T): T;
}
function main(): void {}
`,
    ["run", "Runner", "T extends string", "T extends i64"],
  );

  expectCheckError(
    "generic_method_value_bound_vs_unconstrained",
    `
interface Runner {
  run<T extends string>(x: T): T;
}
interface Runner {
  run<T>(x: T): T;
}
function main(): void {}
`,
    ["run", "Runner", "T extends string", "<T>(T) => T"],
  );
});

test("cross-module exported merged interface imports all merged members", () => {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-iface-merge-mod-"));
    const modPath = join(dir, "shapes.fsh");
    const mainPath = join(dir, "main.fsh");
    writeFileSync(
      modPath,
      `
export interface ShapeInfo {
  id: i64;
}
export interface ShapeInfo {
  name: string;
  tag(): string;
}
`,
    );
    const mainSrc = `
import type { ShapeInfo } from "./shapes.fsh";

class Item implements ShapeInfo {
  id: i64;
  name: string;
  constructor(id: i64, name: string) {
    this.id = id;
    this.name = name;
  }
  tag(): string {
    return this.name;
  }
}

function show(r: ShapeInfo): void {
  print(r.id, r.tag());
}

function main(): void {
  show(new Item(9, "alpha"));
}
`;
    writeFileSync(mainPath, mainSrc);
    const out = join(dir, "main");
    let warnings: string[] = [];
    try {
      for (const w of build(cachedSession(), mainPath, out))
        warnings.push(formatError(w, mainPath, mainSrc, "warning"));
    } catch (e) {
      if (e instanceof CompileError)
        assert(false, formatError(e, mainPath, mainSrc));
      else assert(false, e.message);
    }
    same(warnings.join("\n"), "", "cross-module warnings");
    const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
    same(text(ran.stderr), "", "cross-module stderr");
    same(text(ran.stdout), "9 alpha\n", "cross-module stdout");
  } catch (e) {
    assert(false, `cross-module: ${e.message}`);
  }
  try {
    if (dir !== "") rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
});
