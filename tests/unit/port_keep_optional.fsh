// Optional parameters and fields stay optional (`b?: T`) when porting or running lint fixes,
// while explicit `T | null` and `T | undefined` unions still become `Option<T>`.
import { readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { explainRule } from "../../src/lintrules.fsh";
import { fix, migrations, type Hit, type Parsed } from "../../src/migrate.fsh";
import { parseWithComments } from "../../src/parser.fsh";
import { formatPort, skeleton } from "../../src/port.fsh";
import { fishc, removed, root, same, scratch } from "./support.fsh";

function parsedOf(src: string): Parsed {
  try {
    return parseWithComments(src, { last: 0 });
  } catch (e) {
    assert(false, `failed to parse: ${e.message}`);
    return { program: [], comments: [], tokens: [] };
  }
}

function fixed(src: string): string {
  try {
    return fix(src).text;
  } catch (e) {
    assert(false, `fix failed: ${e.message}`);
    return "";
  }
}

function a2Hits(src: string): Hit[] {
  return migrations(parsedOf(src), src).filter((h) => h.rule === "A2");
}

test("lint --fix preserves optional '?' on parameters, fields, interfaces, and object types", () => {
  const src = [
    "interface Config {",
    "  a: number;",
    "  b?: string;",
    "  c?: string | null;",
    "  x: string | null;",
    "  y: string | undefined;",
    "}",
    "",
    "type Opts = { a: number; b?: string; z: number | null | undefined };",
    "",
    "class Box {",
    "  a: number;",
    "  b?: string;",
    "  c?: string | undefined;",
    "  constructor(a: number, b?: string, c?: string | null) {",
    "    this.a = a;",
    "    this.b = b;",
    "    this.c = c;",
    "  }",
    "  greet(prefix?: string, suffix?: string | null): string {",
    '    return (prefix ?? "") + (this.b ?? "") + (this.c ?? "") + (suffix ?? "");',
    "  }",
    "}",
    "",
    "function fn(a: number, b?: string, c?: string | null): string {",
    '  return String(a) + (b ?? "") + (c ?? "");',
    "}",
    "",
    'const arrow = (a: number, b?: string, c?: string | undefined): string => String(a) + (b ?? "") + (c ?? "");',
    "",
  ].join("\n");

  const expected = [
    "interface Config {",
    "  a: number;",
    "  b?: string;",
    "  c?: Option<string>;",
    "  x: Option<string>;",
    "  y: Option<string>;",
    "}",
    "",
    "type Opts = { a: number; b?: string; z: Option<number> };",
    "",
    "class Box {",
    "  a: number;",
    "  b?: string;",
    "  c?: Option<string>;",
    "  constructor(a: number, b?: string, c?: Option<string>) {",
    "    this.a = a;",
    "    this.b = b;",
    "    this.c = c;",
    "  }",
    "  greet(prefix?: string, suffix?: Option<string>): string {",
    '    return (prefix ?? "") + (this.b ?? "") + (this.c ?? "") + (suffix ?? "");',
    "  }",
    "}",
    "",
    "function fn(a: number, b?: string, c?: Option<string>): string {",
    '  return String(a) + (b ?? "") + (c ?? "");',
    "}",
    "",
    'const arrow = (a: number, b?: string, c?: Option<string>): string => String(a) + (b ?? "") + (c ?? "");',
    "",
  ].join("\n");

  const out = fixed(src);
  same(out, expected, "lint --fix output");
  same(String(a2Hits(out).length), "0", "no remaining A2 hits after fix");
  same(fixed(out), out, "idempotent second fix pass");
});

test("optional-only declarations emit no A2 hits", () => {
  const src = [
    "interface I { b?: string; }",
    "type T = { b?: number };",
    "class C {",
    "  b?: string;",
    "  constructor(b?: string) { this.b = b; }",
    "  m(b?: string): string { return b ?? \"\"; }",
    "}",
    "function f(b?: string): string { return b ?? \"\"; }",
    "const g = (b?: string): string => b ?? \"\";",
    "",
  ].join("\n");
  same(String(a2Hits(src).length), "0", "no A2 hits for plain optional syntax");
  same(fixed(src), src, "unchanged by fix");
});

test("fishc port keeps optional params and fields so callers that omit them check cleanly", () => {
  const dir = scratch("port-keep-optional-");
  try {
    const tsSrc = [
      "export interface Config {",
      "  a: number;",
      "  b?: string;",
      "  c?: string | null;",
      "}",
      "",
      "export type Opts = { a: number; b?: string };",
      "",
      "export class Box {",
      "  a: number;",
      "  b?: string;",
      "  constructor(a: number, b?: string) {",
      "    this.a = a;",
      "    this.b = b;",
      "  }",
      "  greet(prefix?: string): string {",
      '    return (prefix ?? "") + (this.b ?? "");',
      "  }",
      "}",
      "",
      "export function fn(a: number, b?: string, c?: string | null): string {",
      '  return String(a) + (b ?? "") + (c ?? "");',
      "}",
      "",
      "export function useAll(): string {",
      '  const arrow = (a: number, b?: string): string => String(a) + (b ?? "");',
      "  const cfg: Config = { a: 1 };",
      "  const opts: Opts = { a: 1 };",
      "  const box = new Box(1);",
      "  const x: string | null = null;",
      "  const y: string | undefined = undefined;",
      '  return fn(1) + arrow(1) + box.greet() + String(cfg.a) + String(opts.a) + (x ?? "") + (y ?? "");',
      "}",
      "",
    ].join("\n");

    writeFileSync(join(dir, "app.ts"), tsSrc);
    const p = skeleton(dir, undefined);
    const report = formatPort(p);
    assert(p.unparsed.length === 0 && p.skeletons.length === 1, report);
    for (const s of p.skeletons)
      assert(s.unchecked === undefined, `${s.file}: ${s.unchecked ?? ""}`);

    const ported = readFileSync(join(dir, "app.fsh"), "utf8");
    assert(ported.includes("b?: string;"), ported);
    assert(ported.includes("c?: Option<string>;"), ported);
    assert(ported.includes("b?: string }"), ported);
    assert(ported.includes("constructor(a: number, b?: string)"), ported);
    assert(ported.includes("greet(prefix?: string): string"), ported);
    assert(
      ported.includes("function fn(a: number, b?: string, c?: Option<string>)"),
      ported,
    );
    assert(
      ported.includes("const arrow = (a: number, b?: string): string =>"),
      ported,
    );
    assert(ported.includes("const x: Option<string> = null;"), ported);
    assert(ported.includes("const y: Option<string> = undefined;"), ported);
    assert(!ported.includes("b: Option<string>"), ported);
    assert(!ported.includes("prefix: Option<string>"), ported);

    const mainPath = join(dir, "app_main.fsh");
    writeFileSync(
      mainPath,
      `${ported}\nfunction main() {\n  console.log(useAll());\n}\n`,
    );
    const checked = fishc(root(), ["check", mainPath]);
    assert(checked.code === 0, `fishc check failed:\n${checked.err}`);
  } catch (e) {
    assert(false, `port_keep_optional threw: ${e.message}`);
  } finally {
    removed(dir);
  }
});

test("lint --explain A2 documents keeping optional '?'", () => {
  const explained = explainRule("A2") ?? "";
  assert(explained.includes("Option<string>"), explained);
  assert(explained.includes("name?: string"), explained);
});
