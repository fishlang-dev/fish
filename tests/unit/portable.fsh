// `fishc check --portable`: the forms only Fish has, refused so a package runs under Bun as it
// compiles natively. Nothing here runs Bun.
import { mkdirSync } from "std:fs";
import { join } from "std:path";
import { portableIn } from "../../src/portable.fsh";
import { fishc, removed, same, scratch, write } from "./support.fsh";

const NATIVE = "// @fish-edition native\n";

// Each refusal of `src` as `key@offset`, in source order.
function refused(
  src: string,
  ts: boolean = true,
  packages: string[] = [],
): string {
  try {
    const found = portableIn(src, ts, new Set(packages));
    return found.errors.map((e) => `${e.key}@${e.start}`).join(" ");
  } catch (e) {
    assert(false, `portableIn throws ${e.message}`);
    return "";
  }
}

function keys(src: string, packages: string[] = []): string {
  const got = refused(src, true, packages);
  return got === ""
    ? ""
    : got
        .split(" ")
        .map((k) => k.split("@")[0]!)
        .join(" ");
}

test("TypeScript with Fish's types passes", () => {
  const src = `${NATIVE}import { readFileSync } from "node:fs";\nimport { add } from "./math.ts";\nfunction sum(xs: Ref<i64[]>): i64 {\n  let total: i64 = 0;\n  for (const x of xs) total += x;\n  return total;\n}\nclass Point { constructor(public x: f64, public y: f64) {} }\nexport function main() {\n  console.log(sum([1, 2, 3]), add(1, 2), new Point(1, 2).x, readFileSync);\n}\n`;
  same(refused(src), "", "a portable file");
});

test("a file Bun can't load, or fishc wouldn't compile, is refused at its first line", () => {
  same(
    refused("export function main() {}\n", false),
    "portable.file@0",
    "a .fsh file",
  );
  same(
    refused("export function main() {}\n"),
    "portable.edition@0",
    "a .ts file in the TS-compat edition",
  );
  same(
    refused("// @fish-edition ts-compat\nexport function main() {}\n"),
    "portable.edition@0",
    "a .ts file marked TS-compat",
  );
  same(
    refused("// @fish-edition rc\nexport function main() {}\n"),
    "",
    "the reference-counted edition compiles natively",
  );
});

test("Fish's own syntax is refused", () => {
  same(keys(`${NATIVE}const a = 1 |> % + 1;\n`), "portable.pipe", "a pipe");
  same(
    keys(
      `${NATIVE}function f(x: i64) { return match (x) { case 1 => "one", case _ => "many" }; }\n`,
    ),
    "portable.match",
    "a match",
  );
  same(
    keys(`${NATIVE}const n = comptime 1 + 2;\n`),
    "portable.comptime",
    "a comptime expression",
  );
  same(
    keys(`${NATIVE}function f(): i64 throws IoError { return 1; }\n`),
    "portable.throws",
    "a throws clause",
  );
  same(
    keys(
      `${NATIVE}function f(xs: Mut<i64[]>) { for (let x of mut xs) x += 1; }\n`,
    ),
    "portable.mutOf",
    "a mutable loop",
  );
  same(
    keys(`${NATIVE}enum Shape { Circle(f64), Square(f64) }\n`),
    "portable.payload portable.payload",
    "enum payloads",
  );
  same(
    keys(`${NATIVE}const f = move () => 1;\n`),
    "portable.move",
    "a move closure",
  );
});

test("Fish's decorators are refused, and the file's own pass", () => {
  same(
    keys(`${NATIVE}@derive(Json)\nclass A { x: i64 = 0; }\n`),
    "portable.decorator",
    "Fish's class decorator",
  );
  same(
    keys(
      `${NATIVE}function logged(c: unknown) { return c; }\n@logged\nclass A { x: i64 = 0; }\n`,
    ),
    "",
    "a decorator the file declares",
  );
  same(
    keys(`${NATIVE}@blocking\nfunction f() {}\n`),
    "portable.decoratorPlace",
    "a decorator on a function",
  );
  same(
    keys(`${NATIVE}@mustUse\nfunction f(): i64 { return 1; }\n`),
    "portable.decoratorPlace",
    "a mark the checker reads on a function",
  );
});

test("Fish's built-in names are refused unless the file declares them", () => {
  same(
    keys(`${NATIVE}export function main() { print("hi"); }\n`),
    "portable.global",
    "print",
  );
  same(
    keys(
      `${NATIVE}export function main() { const t = spawn(work()); }\nasync function work() {}\n`,
    ),
    "portable.global",
    "spawn",
  );
  same(
    keys(
      `${NATIVE}function print(s: string) { console.log(s); }\nexport function main() { print("hi"); }\n`,
    ),
    "",
    "the file's own print",
  );
  same(
    keys(
      `${NATIVE}import { serve } from "./server.ts";\nexport function main() { serve(); }\n`,
    ),
    "",
    "an imported name",
  );
  same(
    keys(
      `${NATIVE}export function main() { console.log(Math.max(1, 2), new Map<string, i64>().size); }\n`,
    ),
    "",
    "JavaScript's globals",
  );
});

test("modules Bun can't load are refused, and type-only imports of them pass", () => {
  same(
    keys(`${NATIVE}import { withTimeout } from "std:async";\n`),
    "portable.module",
    "a std: module",
  );
  same(
    keys(`${NATIVE}import { f } from "rust:regex";\n`),
    "portable.module",
    "a Rust crate",
  );
  same(
    keys(`${NATIVE}import { f } from "./lib.fsh";\n`),
    "portable.fishFile",
    "a .fsh file",
  );
  same(
    keys(`${NATIVE}import { f } from "greet";\n`, ["greet"]),
    "portable.fishPackage",
    "a Fish package",
  );
  same(
    keys(
      `${NATIVE}import { f } from "zod";\nimport { join } from "node:path";\nimport { Database } from "bun:sqlite";\n`,
    ),
    "",
    "npm, node: and bun: modules",
  );
  same(
    keys(
      `${NATIVE}import type { Problem } from "std:problem";\nexport * from "./more.ts";\n`,
    ),
    "",
    "a type-only import",
  );
});

test("the relative .ts imports are the program's files", () => {
  try {
    const found = portableIn(
      `${NATIVE}import { a } from "./a.ts";\nexport { b } from "../b.ts";\nimport { c } from "zod";\n`,
      true,
      new Set<string>(),
    );
    same(found.imports.join(" "), "./a.ts ../b.ts", "the relative imports");
  } catch (e) {
    assert(false, e.message);
  }
});

test("fishc check --portable refuses a Fish-only form in an imported file, and passes a portable package", () => {
  const dir = scratch("fish-portable-");
  try {
    mkdirSync(join(dir, "src"));
  } catch (e) {
    assert(false, e.message);
  }
  write(
    join(dir, "src", "main.ts"),
    `${NATIVE}import { twice } from "./lib.ts";\n\nexport function main() {\n  console.log(twice(21));\n}\n`,
  );
  write(
    join(dir, "src", "lib.ts"),
    `${NATIVE}export function twice(x: i64): i64 {\n  return x * 2;\n}\n`,
  );
  const clean = fishc(dir, ["check", "--portable", "src/main.ts"]);
  same(`${clean.code} ${clean.err}`, "0 ", "a portable package");
  write(
    join(dir, "src", "lib.ts"),
    `${NATIVE}export function twice(x: i64): i64 {\n  return x |> % * 2;\n}\n`,
  );
  const piped = fishc(dir, ["check", "--portable", "src/main.ts"]);
  same(`${piped.code}`, "1", "a pipe in an imported file");
  assert(
    piped.err.includes("src/lib.ts:3:") &&
      piped.err.includes("'|>' is Fish's own syntax"),
    piped.err,
  );
  const plain = fishc(dir, ["check", "src/main.ts"]);
  same(`${plain.code}`, "0", "a check without --portable");
  const built = fishc(dir, ["build", "--portable", "src/main.ts"]);
  same(`${built.code}`, "2", "--portable on another command");
  removed(dir);
});
