// Build scripts: the entry package's build.fsh, whose build() runs while compiling and gives the
// source of the module "build:", reading files only as [comptime] reads lets it.
import { spawnSync } from "std:child_process";
import { mkdirSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { built, fishc, removed, same, scratch, text } from "./support.fsh";

function write(path: string, contents: string): void {
  try {
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function folder(path: string): void {
  try {
    mkdirSync(path, { recursive: true });
  } catch (e) {
    assert(false, `can't make ${path}: ${e.message}`);
  }
}

const MANIFEST = `[package]
name = "scripted"
version = "0.1.0"
entry = "main.fsh"

[comptime]
reads = ["VERSION", "data/*.txt"]
`;

const SCRIPT = `import { readText } from "std:comptime";

function quoted(s: string): string {
  return \`"\${s.trim()}"\`;
}

export function build(): string {
  const version = readText("VERSION");
  let names = "";
  for (const name of readText("data/names.txt").trim().split("\\n")) names += names === "" ? quoted(name) : \`, \${quoted(name)}\`;
  return \`export const VERSION = \${quoted(version)};
export const NAMES: string[] = [\${names}];
export function greet(name: string): string {
  return "hello " + name;
}
\`;
}
`;

const MAIN = `import { greet, NAMES, VERSION } from "build:";

function main() {
  console.log(VERSION, NAMES.length, greet(NAMES[0]!));
}
`;

// A package in a fresh directory with its manifest, build script and the files the script reads.
function pkg(script: string = SCRIPT): string {
  const dir = scratch("fish-build-script-");
  write(join(dir, "fish.toml"), MANIFEST);
  write(join(dir, "build.fsh"), script);
  write(join(dir, "VERSION"), "1.2.3\n");
  folder(join(dir, "data"));
  write(join(dir, "data", "names.txt"), "ada\ngrace\n");
  return dir;
}

test("a build script's source is imported from build:, made from the files it reads", () => {
  const dir = pkg();
  const binary = built(dir, "main", MAIN, true);
  const run = spawnSync(binary, []);
  same(text(run.stdout), "1.2.3 2 hello ada\n", "the program's output");
  removed(dir);
});

test("a changed file the script reads changes what build: gives on the next build", () => {
  const dir = pkg();
  write(join(dir, "main.fsh"), MAIN);
  const first = fishc(dir, ["run", "main.fsh"]);
  same(
    first.out,
    "1.2.3 2 hello ada\n",
    `the first run, stderr:\n${first.err}`,
  );
  write(join(dir, "VERSION"), "2.0.0\n");
  write(join(dir, "data", "names.txt"), "linus\n");
  const second = fishc(dir, ["run", "main.fsh"]);
  same(
    second.out,
    "2.0.0 1 hello linus\n",
    `the second run, stderr:\n${second.err}`,
  );
  write(
    join(dir, "build.fsh"),
    SCRIPT.replace('return "hello " + name;', 'return "hi " + name;'),
  );
  const third = fishc(dir, ["run", "main.fsh"]);
  same(
    third.out,
    "2.0.0 1 hi linus\n",
    `the run after the script changed, stderr:\n${third.err}`,
  );
  removed(dir);
});

test("a script reading a file [comptime] reads doesn't list fails at the import", () => {
  const dir = pkg(`import { readText } from "std:comptime";

export function build(): string {
  return readText("secret.txt");
}
`);
  write(join(dir, "secret.txt"), "export const X = 1;\n");
  write(join(dir, "main.fsh"), MAIN);
  const run = fishc(dir, ["build", "main.fsh"]);
  assert(
    run.code === 1 &&
      run.err.includes("error[E0913]") &&
      run.err.includes("failed") &&
      run.err.includes("'secret.txt' isn't listed under [comptime] reads"),
    `stderr:\n${run.err}`,
  );
  removed(dir);
});

test("a script without build(): string, or one that doesn't compile, is refused at the import", () => {
  const cases: [string, string][] = [
    [
      'export function make(): string {\n  return "";\n}\n',
      "exports no 'function build(): string'",
    ],
    [
      "export function build(): i64 {\n  return 1;\n}\n",
      "must export 'function build(): string'",
    ],
    [
      'export function build(n: i64): string {\n  return "";\n}\n',
      "must export 'function build(): string'",
    ],
    ["export function build(): string {\n  return 1;\n}\n", "failed"],
    [
      'import { X } from "build:";\n\nexport function build(): string {\n  return "";\n}\n',
      "can't import 'build:'",
    ],
  ];
  for (const [script, said] of cases) {
    const dir = pkg(script);
    write(join(dir, "main.fsh"), MAIN);
    const run = fishc(dir, ["build", "main.fsh"]);
    assert(
      run.code === 1 &&
        run.err.includes("main.fsh:1:") &&
        run.err.includes(said),
      `${said}, stderr:\n${run.err}`,
    );
    removed(dir);
  }
});

test("the code a script gives may import std's modules only", () => {
  const dir = pkg(`export function build(): string {
  return \`import { join } from "node:path";
import { x } from "./other.fsh";
export const VERSION = join("a", x);
export const NAMES: string[] = [];
export function greet(name: string): string {
  return name;
}
\`;
}
`);
  write(join(dir, "other.fsh"), 'export const x = "b";\n');
  write(join(dir, "main.fsh"), MAIN);
  const run = fishc(dir, ["build", "main.fsh"]);
  assert(
    run.code === 1 &&
      run.err.includes("may import std's modules, not './other.fsh'"),
    `stderr:\n${run.err}`,
  );
  removed(dir);
});

test("build: with no build.fsh beside fish.toml says to add one", () => {
  const dir = scratch("fish-build-script-");
  write(join(dir, "fish.toml"), MANIFEST);
  folder(join(dir, "scripts"));
  write(join(dir, "scripts", "build.fsh"), SCRIPT);
  write(join(dir, "main.fsh"), MAIN);
  const run = fishc(dir, ["build", "main.fsh"]);
  assert(
    run.code === 1 && run.err.includes("add a 'build.fsh' beside fish.toml"),
    `stderr:\n${run.err}`,
  );
  removed(dir);
});
