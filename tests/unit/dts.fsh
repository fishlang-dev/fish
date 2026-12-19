// `fishc dts`: the fish.d.ts of Fish's built-ins, the prelude and std that TypeScript tooling reads.
import { readFileSync } from "std:fs";
import { join } from "std:path";
import { fishDeclarations } from "../../src/dts.fsh";
import { stdModuleNames } from "../../src/std.fsh";
import { fishc, ran, removed, same, scratch } from "./support.fsh";

// The declarations, or a failed test when making them throws.
function declarations(): string {
  try {
    return fishDeclarations();
  } catch (e) {
    assert(false, `fishDeclarations throws ${e.message}`);
    return "";
  }
}

// The declaration of `std:<name>`, up to the line that closes it.
function moduleOf(text: string, name: string): string {
  const at = text.indexOf(`declare module "std:${name}" {`);
  assert(at >= 0, `no module std:${name}`);
  const end = text.indexOf("\n}\n", at);
  return text.slice(at, end < 0 ? (text.length as i64) : end);
}

test("the built-ins are their TypeScript equivalents", () => {
  const d = declarations();
  for (const line of [
    "type i64 = number;",
    "type u8 = number;",
    "type f64 = number;",
    "type Ref<T, L extends Lifetime = Lifetime> = T;",
    "type Mut<T, L extends Lifetime = Lifetime> = T;",
    "type Option<T> = T | null;",
    "declare function todo(message?: string): never;",
    "declare function print(...values: unknown[]): void;",
  ]) {
    assert(d.includes(line), `missing ${line}`);
  }
});

test("every std module is declared as its std: name", () => {
  const d = declarations();
  for (const name of stdModuleNames())
    assert(
      d.includes(`declare module "std:${name}" {`),
      `std:${name} isn't declared`,
    );
  assert(!d.includes('declare module "std:Bun"'), "Bun's module is Fish's own");
});

test("std's declarations keep their signatures and lose what a declaration file can't hold", () => {
  const d = declarations();
  const async = moduleOf(d, "async");
  assert(
    async.includes(
      "export function withTimeout<T>(future: Promise<T>, ms: i64): Promise<T>;",
    ),
    async,
  );
  assert(!async.includes("throws"), "a throws clause is TypeScript-invalid");
  for (const bad of [
    "async function",
    "function*",
    "@derive",
    "@blocking",
    "throws ",
  ]) {
    for (const line of d.split("\n"))
      if (line.includes(bad) && !line.trimStart().startsWith("//"))
        assert(false, `'${bad}' left in: ${line}`);
  }
});

test("imports inside a module name std: modules", () => {
  const d = declarations();
  for (const line of d.split("\n")) {
    const t = line.trim();
    if (!t.startsWith("import ") || !t.includes(" from ")) continue;
    assert(t.includes(' from "std:'), `an import outside std: ${t}`);
  }
});

test("the prelude's internal names and TypeScript's own stay out", () => {
  const d = declarations();
  assert(!d.includes("__arrayEntries"), "an internal helper leaked");
  assert(!d.includes("fsh_rt_"), "a runtime extern leaked");
  assert(!d.includes("declare class Error "), "Error is TypeScript's");
  assert(d.includes("declare class IoError"), "IoError is Fish's");
});

test(
  "fishc dts writes the declarations to -o",
  () => {
    const dir = scratch("fish-dts-");
    ran(fishc(dir, ["dts", "-o", "fish.d.ts"]), 0, "", "", "fishc dts -o");
    let written = "";
    try {
      written = readFileSync(join(dir, "fish.d.ts"), "utf8");
    } catch (e) {
      assert(false, `can't read fish.d.ts: ${e.message}`);
    }
    same(written, declarations(), "the written file");
    removed(dir);
  },
  { timeout: 120_000 },
);
