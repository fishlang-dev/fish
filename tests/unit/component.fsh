// `fishc build --target wasm32-wasip2`: the WIT, entry and C glue generated for a file's component
// exports and imports, in process, and a component built by the native fishc, composed with a
// provider of its import and run by wasmtime when wasm-tools, wasmtime and a WASI sysroot are here.
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { componentOf, importSource, witName, type Component } from "../../src/component.fsh";
import { parse } from "../../src/parser.fsh";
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
    return { fish: "", glue: "", wit: "", world: "" };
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
  assert(witName("a_2b") === undefined, "a word starting with a digit has no WIT spelling");
});

test("a component's WIT names its package, interfaces and world", () => {
  same(made(CALC).wit, `package fish:calc;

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
`, "the WIT");
  same(made(CALC).world, "calc-app", "the world");
});

test("the entry calls each exported function on a class made for the call", () => {
  const fish = made(CALC).fish;
  assert(fish.startsWith('import { CalcImpl } from "./calc.fsh";'), fish);
  assert(fish.includes("export function fishwit_export_0_0(a0: i32, a1: i32): i32 {\n  return new CalcImpl().add(a0, a1);\n}"), fish);
  assert(fish.includes("export function fishwit_export_0_1(p0: Ptr<u8>, n0: i32, ret: Ptr<u8>): void {\n  fishwit_lower(new CalcImpl().greet(fishwit_lift(p0, n0)), ret);\n}"), fish);
  assert(fish.includes("export function fishwit_export_0_2(a0: u8): boolean {"), fish);
});

test("the glue exports each function under its component name and imports the host's", () => {
  const glue = made(CALC).glue;
  assert(glue.includes('__attribute__((export_name("fish:calc/calc#add"))) int32_t fishwit_x_0_0(int32_t a0, int32_t a1)'), glue);
  assert(glue.includes('__attribute__((export_name("cabi_post_fish:calc/calc#greet")))'), glue);
  assert(glue.includes('__attribute__((export_name("fish:calc/calc#is-even"))) int32_t fishwit_x_0_2(uint8_t a0)'), glue);
  assert(glue.includes('__attribute__((import_module("fish:calc/host"), import_name("scale"))) int32_t fishwit_raw_Host_scale(int32_t a0);'), glue);
  assert(glue.includes('__attribute__((import_module("fish:calc/host"), import_name("echo"))) void fishwit_raw_Host_echo(uint8_t *p0, int32_t n0, int32_t *ret);'), glue);
  assert(glue.includes("void fishwit_import_Host_echo_result(uint8_t *to)"), glue);
  assert(glue.includes('__attribute__((export_name("cabi_realloc")))'), glue);
});

test("an imported interface becomes a class of static methods over the imports", () => {
  const program = parse("@component.import declare interface Host { scale(n: i32): i32; ping(): void; echo(s: string): string }", { last: 0 });
  const s = program[0]!;
  assert(s.kind === "declare", "a declare statement");
  if (s.kind !== "declare") return;
  let source = "";
  try {
    source = importSource(s.body);
  } catch (e) {
    assert(false, e.message);
  }
  assert(source.includes("declare function fishwit_import_Host_scale(a0: i32): i32;"), source);
  assert(source.includes("declare function fishwit_import_Host_ping(): void;"), source);
  assert(source.includes("declare function fishwit_import_Host_echo(p0: Ptr<u8>, n0: i32): i32;"), source);
  assert(source.includes("class Host {\n  static scale(a0: i32): i32 {\n    return unsafe { fishwit_import_Host_scale(a0) };\n  }"), source);
});

test("a component refuses what it can't pass or name", () => {
  const head = "interface Calc { add(a: i32): i32 }\n@component.export class CalcImpl implements Calc { add(a: i32): i32 { return a; } }\n";
  assert(refusal("function f(): void {}\n").includes("this file has none"), "no exports");
  assert(refusal(`${head}function main() {}\n`).includes("nothing runs main"), "main");
  assert(refusal(head, "calc").includes("as is the world"), "an interface named as the world is");
  assert(refusal("interface Calc { add(a: i64[]): i32 }\n@component.export class C implements Calc { add(a: i64[]): i32 { return 0; } }\n").includes("can't pass this type yet"), "an array");
  assert(refusal("interface Calc { add(a: isize): i32 }\n@component.export class C implements Calc { add(a: isize): i32 { return 0; } }\n").includes("can't pass 'isize' yet"), "isize");
  assert(refusal("interface Calc { add: (a: i32) => i32 }\n@component.export class C implements Calc { add = (a: i32): i32 => a; }\n").includes("members are methods"), "a function-typed field");
  assert(refusal("interface Calc { add(a: i32): i32 }\n@component.export class C implements Calc { constructor(n: i32) {} add(a: i32): i32 { return a; } }\n").includes("constructor takes no parameters"), "a constructor with parameters");
  assert(refusal("interface Calc { add(a: i32): i32 }\n@component.export class C { add(a: i32): i32 { return a; } }\n").includes("implements none this file declares"), "no interface");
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
  if (Bun.which("wasmtime") === null) return false;
  try {
    const _t = resolveTarget("wasm32-wasip2", process.env.FISH_SYSROOT);
    return true;
  } catch (_e) {
    return false;
  }
}

function invoked(dir: string, call: string): string {
  const run = Bun.spawnSync(["wasmtime", "run", "--invoke", call, "composed.wasm"], { cwd: dir });
  return `${run.exitCode} ${new TextDecoder().decode(run.stdout).trim()}`;
}

test("a component built from Fish runs composed with a Fish provider of its import", () => {
  if (!ready()) return;
  const dir = scratch("fish-component-");
  try {
    // Both are in the package calc, so the one's host is the interface the other exports.
    writeFileSync(join(dir, "fish.toml"), '[package]\nname = "calc"\nversion = "0.1.0"\n');
    writeFileSync(join(dir, "app.fsh"), CALC);
    writeFileSync(join(dir, "provider.fsh"), PROVIDER);
    const built = fishc(dir, ["build", "app.fsh", "--target", "wasm32-wasip2"]);
    same(`${built.code} ${built.err}`, "0 ", "the app build");
    same(readFileSync(join(dir, "app.wit"), "utf8"), made(CALC, "app").wit, "the WIT beside it");
    const provided = fishc(dir, ["build", "provider.fsh", "--target", "wasm32-wasip2"]);
    same(`${provided.code} ${provided.err}`, "0 ", "the provider build");
    same(fishc(dir, ["wit", "app.fsh"]).out, made(CALC, "app").wit, "fishc wit");
    const composed = Bun.spawnSync(["wasm-tools", "compose", "app.wasm", "-d", "provider.wasm", "-o", "composed.wasm"], { cwd: dir });
    same(`${composed.exitCode}`, "0", new TextDecoder().decode(composed.stderr));
    same(invoked(dir, "add(2, 3)"), "0 50", "add");
    same(invoked(dir, 'greet("héllo")'), '0 "hello, héllo!"', "greet");
    same(invoked(dir, 'greet("")'), '0 "hello, !"', "an empty string");
    same(invoked(dir, "is-even(4)"), "0 true", "is-even");
  } catch (e) {
    assert(false, e.message);
  } finally {
    removed(dir);
  }
}, { timeout: 300_000 });
