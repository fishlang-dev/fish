// `fishc build --target wasm32-wasip2`: the WIT, entry and C glue generated for a file's component
// exports and imports, in process, and a component built by the native fishc, composed with a
// provider of its import and run by wasmtime when wasm-tools, wasmtime and a WASI sysroot are here.
import { mkdirSync, readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { spawnSync, which } from "std:child_process";
import {
  componentOf,
  importSource,
  witName,
  type Component,
} from "../../src/component.fsh";
import { parse, type Stmt } from "../../src/parser.fsh";
import { resolveTarget } from "../../src/target.fsh";
import { fishc, removed, same, scratch } from "./support.fsh";

const CALC = `interface Calc {
  add(a: i32, b: i32): i32;
  greet(name: string): string;
  isEven(n: u8): boolean;
}

@component.import declare interface Host {
  scale(n: i32): i32;
  echo(s: string): string;
}

@component.export class CalcImpl implements Calc {
  add(a: i32, b: i32): i32 {
    return Host.scale(a + b);
  }
  greet(name: string): string {
    return Host.echo(\`hello, \${name}\`);
  }
  isEven(n: u8): boolean {
    return n % 2 === 0;
  }
}
`;

function made(src: string, world = "calc-app"): Component {
  try {
    return componentOf(src, "./calc.fsh", "calc", world);
  } catch (e) {
    assert(false, `the component: ${e.message}`);
    return { fish: "", glue: "", shim: "", wit: "", world: "" };
  }
}

// The message componentOf throws for `src`, or "" when it throws nothing.
function refusal(src: string, world = "calc-app"): string {
  try {
    const _c = componentOf(src, "./calc.fsh", "calc", world);
    return "";
  } catch (e) {
    return e.message;
  }
}

test("Fish names are spelled as WIT spells them", () => {
  same(witName("isEven") ?? "", "is-even", "camelCase");
  same(witName("Calc") ?? "", "calc", "PascalCase");
  same(witName("HTTPServer") ?? "", "httpserver", "capitals together");
  same(witName("my_app") ?? "", "my-app", "underscores");
  same(witName("v2Api") ?? "", "v2-api", "a digit inside a word");
  assert(
    witName("a_2b") === undefined,
    "a word starting with a digit has no WIT spelling",
  );
});

test("a component's WIT names its package, interfaces and world", () => {
  same(
    made(CALC).wit,
    `package fish:calc;

interface host {
  scale: func(n: s32) -> s32;
  echo: func(s: string) -> string;
}

interface calc {
  add: func(a: s32, b: s32) -> s32;
  greet: func(name: string) -> string;
  is-even: func(n: u8) -> bool;
}

world calc-app {
  import host;
  export calc;
}
`,
    "the WIT",
  );
  same(made(CALC).world, "calc-app", "the world");
});

test("the entry calls each exported function on a class made for the call", () => {
  const fish = made(CALC).fish;
  assert(fish.startsWith('import { CalcImpl } from "./calc.fsh";'), fish);
  assert(
    fish.includes(
      "export function fishwit_export_0_0(at: u32): u32 {\n  const a = at as usize;",
    ),
    fish,
  );
  assert(fish.includes("const r = new CalcImpl().add(p0, p1);"), fish);
  assert(fish.includes("const r = new CalcImpl().greet(p0);"), fish);
  assert(
    fish.includes("export function fishwit_export_0_2(at: u32): u32 {"),
    fish,
  );
  assert(fish.includes("return new TextDecoder().decode(bytes);"), fish);
});

test("the glue exports each function under its component name and imports the host's", () => {
  const c = made(CALC);
  const glue = c.glue;
  const shim = c.shim;
  assert(
    glue.includes("export function fishwit_x_0_0(a0: i32, a1: i32): i32") &&
      shim.includes('__attribute__((export_name("fish:calc/calc#add")))'),
    `${glue}\n${shim}`,
  );
  assert(
    glue.includes("export function fishwit_x_0_1(a0: i32, a1: i32): i32") &&
      shim.includes('__attribute__((export_name("fish:calc/calc#greet")))'),
    `${glue}\n${shim}`,
  );
  assert(
    glue.includes("export function fishwit_post_0_1(_r: i32): void") &&
      shim.includes(
        '__attribute__((export_name("cabi_post_fish:calc/calc#greet")))',
      ),
    `${glue}\n${shim}`,
  );
  assert(
    glue.includes("export function fishwit_x_0_2(a0: i32): i32") &&
      shim.includes('__attribute__((export_name("fish:calc/calc#is-even")))'),
    `${glue}\n${shim}`,
  );
  assert(
    glue.includes("declare function fishwit_raw_Host_scale(p0: i32): i32;") &&
      shim.includes(
        '__attribute__((import_module("fish:calc/host"), import_name("scale"))) int32_t fishwit_raw_Host_scale(int32_t);',
      ),
    `${glue}\n${shim}`,
  );
  assert(
    glue.includes(
      "declare function fishwit_raw_Host_echo(p0: i32, p1: i32, p2: i32): void;",
    ) &&
      shim.includes(
        '__attribute__((import_module("fish:calc/host"), import_name("echo"))) void fishwit_raw_Host_echo(int32_t, int32_t, int32_t);',
      ),
    `${glue}\n${shim}`,
  );
  assert(
    glue.includes("export function fishwit_import_Host_echo(at: u32): u32 {"),
    glue,
  );
  assert(
    glue.includes("export function fishwit_cabi_realloc(") &&
      shim.includes('__attribute__((export_name("cabi_realloc")))'),
    `${glue}\n${shim}`,
  );
});

test("an imported interface becomes a class of static methods over the imports", () => {
  let program: Stmt[] = [];
  try {
    program = parse(
      "type P = { x: i32 };\n@component.import declare interface Host { scale(n: i32): i32; ping(): void; echo(s: string): string; moved(p: P): P throws string }",
      { last: 0 },
    );
  } catch (e) {
    assert(false, e.message);
  }
  const s: Ref<Stmt> = program[1]!;
  assert(s.kind === "declare", "a declare statement");
  if (s.kind !== "declare") return;
  let source = "";
  try {
    source = importSource(s.body, program);
  } catch (e) {
    assert(false, e.message);
  }
  assert(
    source.includes(
      "declare function fishwit_import_Host_scale(at: u32): u32;",
    ),
    source,
  );
  assert(
    source.includes(
      "declare function fishwit_alloc(size: u32, align: u32): u32;",
    ),
    source,
  );
  assert(
    source.includes(
      "class Host {\n  static scale(a0: i32): i32 {\n    const m = unsafe { fishwit_mark() };",
    ),
    source,
  );
  assert(source.includes("  static ping(): void {"), source);
  assert(source.includes("  static moved(a0: P): P throws string {"), source);
  assert(source.includes("      throw e;"), source);
});

const TYPES = `export type Point = { x: i32; label: string };
export type Role = "admin" | "user";
export enum Shape { Circle(f64), Empty }

export interface Calc {
  moved(p: Point, by: i32[]): Point | undefined;
  pick(r: Role): Shape throws string;
}

@component.import("wasi:demo@0.1.0") declare interface Logger {
  log(lines: string[]): void;
}

@component.export class CalcImpl implements Calc {
  moved(p: Point, by: i32[]): Point | undefined {
    return p;
  }
  pick(r: Role): Shape throws string {
    return Shape.Empty;
  }
}
`;

test("records, lists, options, enums, variants and results are written as WIT, and another package's import nested", () => {
  same(
    made(TYPES).wit,
    `package fish:calc;

interface calc {
  record point {
    x: s32,
    label: string,
  }
  enum role {
    admin,
    user,
  }
  variant shape {
    circle(f64),
    empty,
  }
  moved: func(p: point, by: list<s32>) -> option<point>;
  pick: func(r: role) -> result<shape, string>;
}

world calc-app {
  import wasi:demo/logger@0.1.0;
  export calc;
}

package wasi:demo@0.1.0 {
  interface logger {
    log: func(lines: list<string>);
  }
}
`,
    "the WIT",
  );
});

test("the canonical ABI's layout and flat values decide the glue's signatures and memory", () => {
  const c = made(TYPES);
  // moved's parameters are a 12-byte record and a list, 20 bytes and five flat values; its option
  // of a record is four, so it comes back through memory.
  assert(
    c.glue.includes(
      "export function fishwit_x_0_0(a0: i32, a1: i32, a2: i32, a3: i32, a4: i32): i32",
    ) &&
      c.shim.includes('__attribute__((export_name("fish:calc/calc#moved")))'),
    `${c.glue}\n${c.shim}`,
  );
  assert(
    c.glue.includes("const at: MutPtr<u8> = unsafe { malloc(20) };"),
    c.glue,
  );
  assert(
    c.shim.includes(
      '__attribute__((export_name("cabi_post_fish:calc/calc#moved")))',
    ),
    c.shim,
  );
  // result<shape, string>: shape's f64 aligns its case to 8, and the result's to 8 again.
  assert(
    c.fish.includes(
      "  const out = unsafe { fishwit_alloc(24, 8) } as usize;\n  try {",
    ),
    c.fish,
  );
  assert(c.fish.includes("  } catch (e) {"), c.fish);
  assert(
    c.fish.includes(
      'import { CalcImpl, Point, Role, Shape } from "./calc.fsh";',
    ),
    c.fish,
  );
  assert(
    c.shim.includes(
      '__attribute__((import_module("wasi:demo/logger@0.1.0"), import_name("log"))) void fishwit_raw_Logger_log(int32_t, int32_t);',
    ),
    c.shim,
  );
});

test("a variant's cases join their flat values, and more than 16 parameters go through memory", () => {
  const src = `export enum Num { F(f32), I(i64) }

export interface Calc {
  num(n: Num): i32;
  wide(a: i32, b: i32, c: i32, d: i32, e: i32, f: i32, g: i32, h: i32, i: i32, j: i32, k: i32, l: i32, m: i32, n: i32, o: i32, p: i32, q: i32): i32;
}

@component.import declare interface Host {
  wide(a: i32, b: i32, c: i32, d: i32, e: i32, f: i32, g: i32, h: i32, i: i32, j: i32, k: i32, l: i32, m: i32, n: i32, o: i32, p: i32, q: i32): i32;
}

@component.export class C implements Calc {
  num(n: Num): i32 {
    return 0;
  }
  wide(a: i32, b: i32, c: i32, d: i32, e: i32, f: i32, g: i32, h: i32, i: i32, j: i32, k: i32, l: i32, m: i32, n: i32, o: i32, p: i32, q: i32): i32 {
    return a;
  }
}
`;
  const c = made(src);
  assert(
    c.glue.includes("export function fishwit_x_0_0(a0: i32, a1: i64): i32"),
    c.glue,
  );
  assert(
    c.glue.includes(
      "unsafe { (unsafe { at.offset(8) } as MutPtr<f32>).write(fishwit_f32(s[1]! as u32)) };",
    ),
    c.glue,
  );
  assert(c.glue.includes("export function fishwit_x_0_1(a0: i32): i32"), c.glue);
  assert(c.glue.includes("fishwit_free(a0 as u32);"), c.glue);
  assert(
    c.glue.includes("declare function fishwit_raw_Host_wide(p0: i32): i32;"),
    c.glue,
  );
});

test("a component refuses what it can't pass or name", () => {
  const head =
    "interface Calc { add(a: i32): i32 }\n@component.export class CalcImpl implements Calc { add(a: i32): i32 { return a; } }\n";
  assert(
    refusal("function f(): void {}\n").includes("this file has none"),
    "no exports",
  );
  assert(
    refusal(`${head}function main() {}\n`).includes("nothing runs main"),
    "main",
  );
  assert(
    refusal(head, "calc").includes("as is the world"),
    "an interface named as the world is",
  );
  assert(
    refusal(
      "interface Calc { add(a: Map<string, i32>): i32 }\n@component.export class C implements Calc { add(a: Map<string, i32>): i32 { return 0; } }\n",
    ).includes("can't pass 'Map'"),
    "a map",
  );
  assert(
    refusal(
      "interface Calc { add(a: isize): i32 }\n@component.export class C implements Calc { add(a: isize): i32 { return 0; } }\n",
    ).includes("can't pass 'isize'"),
    "isize",
  );
  assert(
    refusal(
      "type P = { x: i32 };\ninterface Calc { add(a: P): i32 }\n@component.export class C implements Calc { add(a: P): i32 { return 0; } }\n",
    ).includes("'P' crosses the component's boundary"),
    "a type the entry can't import",
  );
  assert(
    refusal(
      "export type P = { x: i32; next: P | undefined };\nexport interface Calc { add(a: P): i32 }\n@component.export class C implements Calc { add(a: P): i32 { return 0; } }\n",
    ).includes("'P' holds itself"),
    "a type holding itself",
  );
  assert(
    refusal(
      "export type P = { x?: i32 };\nexport interface Calc { add(a: P): i32 }\n@component.export class C implements Calc { add(a: P): i32 { return 0; } }\n",
    ).includes("an optional one is written"),
    "an optional field",
  );
  assert(
    refusal(
      "interface Calc { add: (a: i32) => i32 }\n@component.export class C implements Calc { add = (a: i32): i32 => a; }\n",
    ).includes("members are methods"),
    "a function-typed field",
  );
  assert(
    refusal(
      "interface Calc { add(a: i32): i32 }\n@component.export class C implements Calc { constructor(n: i32) {} add(a: i32): i32 { return a; } }\n",
    ).includes("constructor takes no parameters"),
    "a constructor with parameters",
  );
  assert(
    refusal(
      "interface Calc { add(a: i32): i32 }\n@component.export class C { add(a: i32): i32 { return a; } }\n",
    ).includes("implements none this file declares"),
    "no interface",
  );
});

const PROVIDER = `interface Host {
  scale(n: i32): i32;
  echo(s: string): string;
}

@component.export class HostImpl implements Host {
  scale(n: i32): i32 {
    return n * 10;
  }
  echo(s: string): string {
    return \`\${s}!\`;
  }
}
`;

// Whether a wasm32-wasip2 build, and wasmtime to run one, are both here.
function ready(): boolean {
  if (which("wasmtime") === null) return false;
  try {
    const _t = resolveTarget("wasm32-wasip2", process.env.FISH_SYSROOT);
    return true;
  } catch (_e) {
    return false;
  }
}

function invoked(dir: string, call: string): string {
  const run = spawnSync(
    "wasmtime",
    ["run", "--invoke", call, "composed.wasm"],
    { cwd: dir },
  );
  assert(run.error === null, `can't run wasmtime: ${run.error?.message ?? ""}`);
  return `${run.status ?? -1} ${new TextDecoder().decode(run.stdout).trim()}`;
}

test(
  "a component built from Fish runs composed with a Fish provider of its import",
  () => {
    if (!ready()) return;
    const dir = scratch("fish-component-");
    try {
      // Both are in the package calc, so the one's host is the interface the other exports.
      writeFileSync(
        join(dir, "fish.toml"),
        '[package]\nname = "calc"\nversion = "0.1.0"\n',
      );
      writeFileSync(join(dir, "app.fsh"), CALC);
      writeFileSync(join(dir, "provider.fsh"), PROVIDER);
      const built = fishc(dir, [
        "build",
        "app.fsh",
        "--target",
        "wasm32-wasip2",
      ]);
      same(`${built.code} ${built.err}`, "0 ", "the app build");
      same(
        readFileSync(join(dir, "app.wit"), "utf8"),
        made(CALC, "app").wit,
        "the WIT beside it",
      );
      const provided = fishc(dir, [
        "build",
        "provider.fsh",
        "--target",
        "wasm32-wasip2",
      ]);
      same(`${provided.code} ${provided.err}`, "0 ", "the provider build");
      same(
        fishc(dir, ["wit", "app.fsh"]).out,
        made(CALC, "app").wit,
        "fishc wit",
      );
      const composed = spawnSync(
        "wasm-tools",
        ["compose", "app.wasm", "-d", "provider.wasm", "-o", "composed.wasm"],
        { cwd: dir },
      );
      same(
        `${composed.status ?? -1}`,
        "0",
        new TextDecoder().decode(composed.stderr),
      );
      same(invoked(dir, "add(2, 3)"), "0 50", "add");
      same(invoked(dir, 'greet("héllo")'), '0 "hello, héllo!"', "greet");
      same(invoked(dir, 'greet("")'), '0 "hello, !"', "an empty string");
      same(invoked(dir, "is-even(4)"), "0 true", "is-even");
    } catch (e) {
      assert(false, e.message);
    } finally {
      removed(dir);
    }
  },
  { timeout: 300_000 },
);

const SHAPES = `export type Point = { x: i32; y: f64; label: string };
export type Role = "admin" | "user" | "guest";
export enum Shape { Circle(f64), Square(i64), Named(string), Empty }

export interface Calc {
  move(p: Point, dx: i32): Point;
  names(ps: Point[]): string[];
  find(xs: string[], s: string): u32 | undefined;
  divide(a: i32, b: i32): i32 throws string;
  check(n: i32): void throws Role;
  area(s: Shape): f64;
  next(r: Role): Shape;
  many(a: i32, b: i32, c: i32, d: i32, e: i32, f: i32, g: i32, h: i32, i: i32, j: i32, k: i32, l: i32, m: i32, n: i32, o: i32, p: i32, q: string): i64;
  scaled(p: Point): Point;
  opts(xs: (f32 | undefined)[]): f32;
}

@component.import("fish:other") declare interface Host {
  scale(p: Point, by: f64): Point;
  tags(n: u8): string[];
  fail(n: i32): i32 throws string;
}

@component.export class CalcImpl implements Calc {
  move(p: Point, dx: i32): Point {
    return { x: p.x + dx, y: p.y * 2.0, label: \`\${p.label}!\` };
  }
  names(ps: Point[]): string[] {
    let out: string[] = [];
    for (const p of ps) out.push(p.label);
    return out;
  }
  find(xs: string[], s: string): u32 | undefined {
    for (let i: usize = 0; i < xs.length; i++) if (xs[i]! === s) return i as u32;
    return undefined;
  }
  divide(a: i32, b: i32): i32 throws string {
    if (b === 0) throw "division by zero";
    return a / b;
  }
  check(n: i32): void throws Role {
    if (n < 0) throw "guest";
  }
  area(s: Shape): f64 {
    return match (s) {
      case Circle(r) => r * r * 3.0,
      case Square(n) => (n * n) as f64,
      case Named(_) => 1.0,
      case Empty => 0.0,
    };
  }
  next(r: Role): Shape {
    if (r === "admin") return Shape.Named("boss");
    if (r === "user") return Shape.Square(7);
    return Shape.Empty;
  }
  many(a: i32, b: i32, c: i32, d: i32, e: i32, f: i32, g: i32, h: i32, i: i32, j: i32, k: i32, l: i32, m: i32, n: i32, o: i32, p: i32, q: string): i64 {
    return (a + b + c + d + e + f + g + h + i + j + k + l + m + n + o + p) as i64 + (q.length as i64);
  }
  scaled(p: Point): Point {
    const t = Host.tags(2);
    let r = Host.scale(p, 3.0);
    r.label = \`\${r.label}:\${t.join(",")}\`;
    try {
      Host.fail(1);
    } catch (e) {
      r.label = \`\${r.label}:\${e}\`;
    }
    return r;
  }
  opts(xs: (f32 | undefined)[]): f32 {
    let t: f32 = 0.0;
    for (const x of xs) if (x !== undefined) t += x;
    return t;
  }
}
`;

const OTHER = `export type Point = { x: i32; y: f64; label: string };

export interface Host {
  scale(p: Point, by: f64): Point;
  tags(n: u8): string[];
  fail(n: i32): i32 throws string;
}

@component.export class HostImpl implements Host {
  scale(p: Point, by: f64): Point {
    return { x: p.x * 3, y: p.y * by, label: \`[\${p.label}]\` };
  }
  tags(n: u8): string[] {
    let out: string[] = [];
    for (let i: u8 = 0; i < n; i++) out.push(\`t\${i}\`);
    return out;
  }
  fail(n: i32): i32 throws string {
    if (n > 0) throw \`no \${n}\`;
    return n;
  }
}
`;

test(
  "records, lists, options, results, enums and variants cross a composition, an import from another package included",
  () => {
    if (!ready()) return;
    const dir = scratch("fish-component-");
    try {
      mkdirSync(join(dir, "other"));
      writeFileSync(
        join(dir, "fish.toml"),
        '[package]\nname = "calc"\nversion = "0.1.0"\n',
      );
      writeFileSync(
        join(dir, "other", "fish.toml"),
        '[package]\nname = "other"\nversion = "0.1.0"\n',
      );
      writeFileSync(join(dir, "app.fsh"), SHAPES);
      writeFileSync(join(dir, "other", "provider.fsh"), OTHER);
      const built = fishc(dir, [
        "build",
        "app.fsh",
        "--target",
        "wasm32-wasip2",
      ]);
      same(`${built.code} ${built.err}`, "0 ", "the app build");
      const provided = fishc(join(dir, "other"), [
        "build",
        "provider.fsh",
        "--target",
        "wasm32-wasip2",
      ]);
      same(`${provided.code} ${provided.err}`, "0 ", "the provider build");
      const composed = spawnSync(
        "wasm-tools",
        [
          "compose",
          "app.wasm",
          "-d",
          "other/provider.wasm",
          "-o",
          "composed.wasm",
        ],
        { cwd: dir },
      );
      same(
        `${composed.status ?? -1}`,
        "0",
        new TextDecoder().decode(composed.stderr),
      );
      same(
        invoked(dir, 'move({x: 1, y: 2.5, label: "a"}, 3)'),
        '0 {x: 4, y: 5, label: "a!"}',
        "a record",
      );
      same(
        invoked(
          dir,
          'names([{x: 1, y: 0.0, label: "p"}, {x: 2, y: 0.0, label: "q"}])',
        ),
        '0 ["p", "q"]',
        "lists",
      );
      same(invoked(dir, 'find(["a", "b"], "b")'), "0 some(1)", "an option");
      same(invoked(dir, 'find([], "z")'), "0 none", "an empty option");
      same(invoked(dir, "divide(7, 2)"), "0 ok(3)", "a result");
      same(
        invoked(dir, "divide(1, 0)"),
        '0 err("division by zero")',
        "a thrown error",
      );
      same(invoked(dir, "check(-1)"), "0 err(guest)", "an enum thrown");
      same(invoked(dir, "area(circle(2.0))"), "0 12", "a variant");
      same(invoked(dir, "area(empty)"), "0 0", "a variant's bare case");
      same(
        invoked(dir, "next(admin)"),
        '0 named("boss")',
        "a variant given back",
      );
      same(
        invoked(dir, 'many(1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,"abc")'),
        "0 139",
        "parameters through memory",
      );
      same(
        invoked(dir, 'scaled({x: 1, y: 1.0, label: "s"})'),
        '0 {x: 3, y: 3, label: "[s]:t0,t1:no 1"}',
        "imports from another package",
      );
      same(
        invoked(dir, "opts([1.5, none, 2.0])"),
        "0 3.5",
        "options of f32 in a list",
      );
    } catch (e) {
      assert(false, e.message);
    } finally {
      removed(dir);
    }
  },
  { timeout: 300_000 },
);
