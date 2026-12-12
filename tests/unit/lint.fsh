// Runs `fishc lint` as the native fishc. Each test makes its own
// directory and removes it at its end.
import { spawnSync } from "node:child_process";
import {
  chmodSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  realpathSync,
  rmSync,
  statSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { dirname, join } from "std:path";
import { explainRule, LINT_RULES } from "../../src/lintrules.fsh";
import { message } from "../../src/messages.fsh";
import { RULES } from "../../src/suppress.fsh";
import { fishc, ran, read, same, text, type Ran } from "./support.fsh";

// A fresh directory for one test, by its real path.
function fresh(): string {
  try {
    return realpathSync(mkdtempSync(join(tmpdir(), "fish-lint-")));
  } catch (e) {
    assert(false, `can't make a directory: ${e.message}`);
    return "";
  }
}

function done(top: string): void {
  try {
    rmSync(top, { recursive: true, force: true });
  } catch (_e) {}
}

// Runs `fishc lint` with `args` in the directory `cwd`.
function lint(cwd: string, args: string[]): Ran {
  return fishc(cwd, ["lint", ...args]);
}

// A directory under `top` holding `files`.
function dir(
  top: string,
  name: string,
  files: Ref<[string, string][]>,
): string {
  const at = join(top, name);
  try {
    for (const [path, text] of files) {
      mkdirSync(dirname(join(at, path)), { recursive: true });
      writeFileSync(join(at, path), text);
    }
  } catch (e) {
    assert(false, `can't write ${name}: ${e.message}`);
  }
  return at;
}

function reject(rule: string): string {
  return message(`migrate.reject${rule}`, []);
}

function usage(): string {
  return "usage: fishc lint [<path>...] [--fix [--diff]] [--rule <id>]... [--json]\n       fishc lint --list\n       fishc lint --explain <rule>\n";
}

function compat(): string {
  return '[package]\nname = "ported"\nversion = "0.1.0"\nedition = "ts-compat"\n';
}

// The lines of `out` that `keep` holds to.
function linesOf(out: string, keep: (l: string) => boolean): string {
  return out
    .split("\n")
    .filter((l) => keep(l))
    .join("\n");
}

test("a TS-compat package's hits are reported in file and position order, then counted", () => {
  const top = fresh();
  const pkg = dir(top, "ported", [
    ["fish.toml", compat()],
    [
      "src/main.fsh",
      'function f() {\n  delete o.k;\n  return arguments[0];\n}\nconst x = eval("1");\n',
    ],
    ["src/a.fsh", "interface I { a: number }\ninterface I { b: number }\n"],
    ["src/clean.fsh", "export function g(): i64 {\n  return 1;\n}\n"],
  ]);
  const out = [
    `src/a.fsh:2:1: reject R7: ${reject("R7")}`,
    " 2 | interface I { b: number }",
    "   | ^^^^^^^^^^^^^^^^^^^^^^^^^",
    `src/main.fsh:2:3: reject R3: ${reject("R3")}`,
    " 2 |   delete o.k;",
    "   |   ^^^^^^^^^^",
    `src/main.fsh:3:10: reject R5: ${reject("R5")}`,
    " 3 |   return arguments[0];",
    "   |          ^^^^^^^^^",
    `src/main.fsh:5:11: reject R1: ${reject("R1")}`,
    ' 5 | const x = eval("1");',
    "   |           ^^^^",
    "4 to change in 2 files",
    "",
  ].join("\n");
  ran(lint(pkg, []), 1, out, "", "lint");
  done(top);
});

test("a comment or '@allow' turns a rule off where it points, and one turning nothing off is reported", () => {
  const top = fresh();
  const pkg = dir(top, "ported", [
    ["fish.toml", compat()],
    [
      "src/main.fsh",
      'function f() {\n  // fish-ignore-next-line R3\n  delete o.k;\n  // fish-ignore-next-line R1\n  return arguments[0];\n}\n@allow("R1")\nfunction g() {\n  return eval("1");\n}\n',
    ],
  ]);
  const out = [
    "src/main.fsh:4:3: guided W0009: nothing here gives 'R1', so this doesn't need to turn it off; remove it",
    " 4 |   // fish-ignore-next-line R1",
    `   |   ${"^".repeat(27)}`,
    `src/main.fsh:5:10: reject R5: ${reject("R5")}`,
    " 5 |   return arguments[0];",
    "   |          ^^^^^^^^^",
    "2 to change in 1 file",
    "",
  ].join("\n");
  ran(lint(pkg, []), 1, out, "", "lint");
  done(top);
});

test("a clean TS-compat file exits 0, as does a native one owning nothing needlessly, and an rc one named is said to have nothing to lint", () => {
  const top = fresh();
  const files = dir(top, "clean", [
    ["done.fsh", "// @fish-edition ts-compat\nconst n = 1;\n"],
    ["native.fsh", "function main() {\n  console.log(1);\n}\n"],
    ["counted.fsh", "// @fish-edition rc\nconst s = Symbol();\n"],
  ]);
  ran(
    lint(files, ["done.fsh"]),
    0,
    "0 to change in 0 files\n",
    "",
    "lint done.fsh",
  );
  ran(
    lint(files, ["native.fsh"]),
    0,
    "0 to change in 0 files\n",
    "",
    "lint native.fsh",
  );
  ran(
    lint(files, ["counted.fsh"]),
    0,
    "fishc lint: 'counted.fsh' is in the rc edition, so there's nothing to lint\n0 to change in 0 files\n",
    "",
    "lint counted.fsh",
  );
  done(top);
});

test("directories and the package are searched as fishc fmt searches them, native files found there linted for ownership", () => {
  const top = fresh();
  const pkg = dir(top, "searched", [
    ["fish.toml", compat()],
    ["src/deep/one.fsh", 'eval("1");\n'],
    [
      "src/native.fsh",
      "// @fish-edition native\nexport function n(): i64 {\n  return 1;\n}\n",
    ],
    ["target/out.fsh", 'eval("2");\n'],
    ["node_modules/dep/x.fsh", 'eval("3");\n'],
    [".hidden/x.fsh", 'eval("4");\n'],
    ["nested/fish.toml", compat().replace("ported", "nested")],
    ["nested/src/x.fsh", 'eval("5");\n'],
  ]);
  // With no paths, the package around the working directory, from wherever in it.
  const all = lint(join(pkg, "src", "deep"), []);
  assert(all.code === 1, `exit code ${all.code}`);
  same(
    linesOf(all.out, (l) => l.includes("reject")),
    `one.fsh:1:1: reject R1: ${reject("R1")}`,
    "the rejects",
  );
  assert(all.out.endsWith("1 to change in 1 file\n"), `stdout: ${all.out}`);
  const named = lint(top, ["searched/src"]);
  same(
    linesOf(named.out, (l) => l.includes("reject")),
    `searched/src/deep/one.fsh:1:1: reject R1: ${reject("R1")}`,
    "the rejects, named",
  );
  done(top);
});

test("a file that doesn't parse is reported as a build reports it, and the rest are still linted", () => {
  const top = fresh();
  const pkg = dir(top, "unparsed", [
    ["fish.toml", compat()],
    ["src/a.fsh", "const = ;\n"],
    ["src/b.fsh", "delete o.k;\n"],
  ]);
  ran(
    lint(pkg, []),
    1,
    `src/b.fsh:1:1: reject R3: ${reject("R3")}\n 1 | delete o.k;\n   | ^^^^^^^^^^\n1 to change in 1 file\n`,
    "src/a.fsh:1:7: error[E0001]: expected an identifier, found '='\n 1 | const = ;\n   |       ^\n",
    "lint",
  );
  done(top);
});

test("unknown flags, a missing path and no package are refused", () => {
  const top = fresh();
  const pkg = dir(top, "flags", [
    ["fish.toml", compat()],
    ["src/a.fsh", "const n = 1;\n"],
  ]);
  for (const flag of ["--fixes", "--release"]) {
    const run = lint(pkg, [flag]);
    assert(run.code === 2, `${flag}: exit code ${run.code}`);
  }
  ran(lint(pkg, ["--panic=abort"]), 2, "", usage(), "--panic=abort");
  const missing = lint(pkg, ["nope.fsh"]);
  assert(missing.code === 1, `nope.fsh: exit code ${missing.code}`);
  same(missing.err, "fishc lint: can't find 'nope.fsh'\n", "nope.fsh's stderr");
  const loose = dir(top, "loose", [["x.txt", ""]]);
  const outside = lint(loose, []);
  assert(outside.code === 2, `outside a package: exit code ${outside.code}`);
  done(top);
});

test("a broken manifest is reported once, and its package's files are skipped", () => {
  const top = fresh();
  const pkg = dir(top, "broken-manifest", [
    ["fish.toml", '[package]\nname = "a"\nversion = "1.0.0"\nedition = "ts"\n'],
    ["src/a.fsh", 'eval("1");\n'],
    ["src/b.fsh", 'eval("2");\n'],
  ]);
  ran(
    lint(pkg, []),
    1,
    "0 to change in 0 files\n",
    `fish.toml:4:11: error[E0905]: 'ts' isn't an edition; it is "native", the default, "rc" for reference-counted objects, or "ts-compat" for TypeScript not yet migrated\n 4 | edition = "ts"\n   |           ^^^^\n`,
    "lint",
  );
  done(top);
});

test('[lint] turns a rule off in its package, and one at "warn" is reported without failing the lint', () => {
  const top = fresh();
  const src = "function f() {\n  delete o.k;\n  return arguments[0];\n}\n";
  const pkg = dir(top, "levels", [
    ["fish.toml", `${compat()}[lint]\nR3 = "off"\nR5 = "warn"\n`],
    ["src/main.fsh", src],
  ]);
  const warned = [
    `src/main.fsh:3:10: reject R5 (warning): ${reject("R5")}`,
    " 3 |   return arguments[0];",
    "   |          ^^^^^^^^^",
    "1 to change in 1 file",
    "",
  ].join("\n");
  ran(lint(pkg, []), 0, warned, "", "lint with R3 off and R5 at warn");
  const json = lint(pkg, ["--json"]);
  assert(
    json.code === 0 &&
      json.out.includes('"level": "warn"') &&
      !json.out.includes('"rule": "R3"'),
    `--json: exit code ${json.code}, stdout ${json.out}`,
  );
  const raised = dir(top, "raised", [
    ["fish.toml", `${compat()}[lint]\nR5 = "error"\n`],
    ["src/main.fsh", src],
  ]);
  const run = lint(raised, []);
  assert(
    run.code === 1 &&
      run.out.includes("reject R3: ") &&
      run.out.includes("reject R5: "),
    `R5 at error: exit code ${run.code}, stdout ${run.out}`,
  );
  done(top);
});

function ported(): string {
  return `var total = 0;
const name = "a";
const same = name == "b";
const loose = a == b;
const user = JSON.parse(text) as User;
const twice = function (n: number): number {
  return n * 2;
};
function show(p: Point) {
  return p.x;
}
delete user.age;
`;
}

test("the auto rules are reported with the change each would make", () => {
  const top = fresh();
  const pkg = dir(top, "auto-report", [
    ["fish.toml", compat()],
    ["src/main.fsh", ported()],
  ]);
  const run = lint(pkg, []);
  assert(run.code === 1, `exit code ${run.code}`);
  same(
    linesOf(run.out, (l) => l.startsWith("src/")),
    [
      "src/main.fsh:1:1: auto A1: 'var' becomes 'const', as nothing assigns it again",
      "src/main.fsh:3:14: auto A3: '==' becomes '===', as both sides are strings",
      "src/main.fsh:4:15: guided A3: '==' converts between types, which Fish doesn't; compare with '===' once both sides have the same type",
      "src/main.fsh:5:14: auto A8: 'JSON.parse(s) as T' becomes 'JSON.parse<T>(s)', which checks the value as it parses it",
      "src/main.fsh:6:15: auto A9: the function expression becomes an arrow function, as it doesn't use its own 'this'",
      "src/main.fsh:9:18: auto A5: 'p' is only read here, so it is borrowed as 'Ref<Point>'; the marker asks you to confirm it",
      `src/main.fsh:12:1: reject R3: ${reject("R3")}`,
    ].join("\n"),
    "the hits",
  );
  assert(
    run.out.includes(" 1 | var total = 0;\n   | ^^^\n"),
    `stdout: ${run.out}`,
  );
  assert(run.out.endsWith("7 to change in 1 file\n"), `stdout: ${run.out}`);
  done(top);
});

test("--fix writes every fix, keeps the rest as written, and reports what is left", () => {
  const top = fresh();
  const pkg = dir(top, "auto-fix", [
    ["fish.toml", compat()],
    ["src/main.fsh", ported()],
  ]);
  const run = lint(pkg, ["--fix"]);
  same(
    read(join(pkg, "src/main.fsh")),
    `const total = 0;
const name = "a";
const same = name === "b";
const loose = a == b;
const user = JSON.parse<User>(text);
const twice = (n: number): number => {
  return n * 2;
};
function show(p: Ref<Point> /* fish: review */) {
  return p.x;
}
delete user.age;
`,
    "the fixed file",
  );
  assert(run.code === 1, `exit code ${run.code}`);
  same(
    linesOf(run.out, (l) => l.startsWith("src") || l.startsWith("fixed")),
    [
      "fixed 5 in src/main.fsh",
      "src/main.fsh:4:15: guided A3: '==' converts between types, which Fish doesn't; compare with '===' once both sides have the same type",
      "src/main.fsh:9:29: guided A5: an ownership type the lint inserted: check it, then remove the marker",
      `src/main.fsh:12:1: reject R3: ${reject("R3")}`,
    ].join("\n"),
    "what is left",
  );
  assert(run.out.endsWith("3 to change in 1 file\n"), `stdout: ${run.out}`);
  done(top);
});

test("fixes that overlap are settled over rounds", () => {
  const top = fresh();
  const file = join(
    dir(top, "rounds", [
      [
        "x.fsh",
        "// @fish-edition ts-compat\nlet a: Array<string | null> | null;\nconst b = JSON.parse(c == 1 ? d : e) as T;\nconst f = 1 == 2;\n",
      ],
    ]),
    "x.fsh",
  );
  const run = lint(join(top, "rounds"), ["x.fsh", "--fix"]);
  same(
    read(file),
    "// @fish-edition ts-compat\nlet a: Option<Array<Option<string>>>;\nconst b = JSON.parse<T>(c == 1 ? d : e);\nconst f = 1 === 2;\n",
    "the fixed file",
  );
  same(run.out.split("\n")[0]!, "fixed 4 in x.fsh", "the first line");
  assert(run.code === 1, `exit code ${run.code}`);
  done(top);
});

test("a named .ts file is renamed to .fsh under --fix, and refused when the .fsh exists", () => {
  const top = fresh();
  const at = dir(top, "typescript", [
    [
      "util.ts",
      'import { a } from "./a.ts";\nimport { b } from "./b.ts";\nvar n = 1;\n',
    ],
    ["a.fsh", "export const a = 1;\n"],
    ["clash.ts", "var n = 1;\n"],
    ["clash.fsh", "kept\n"],
  ]);
  const plain = lint(at, ["util.ts"]);
  same(
    plain.out.split("\n")[0]!,
    "util.ts:1:1: auto A10: the file becomes 'util.fsh', its Fish name; 'fishc lint --fix' renames it",
    "the first line",
  );
  ran(
    lint(at, ["util.ts", "--fix"]),
    0,
    "fixed 2 in util.ts\nrenamed util.ts to util.fsh\n0 to change in 0 files\n",
    "",
    "lint util.ts --fix",
  );
  assert(!existsSync(join(at, "util.ts")), "util.ts is still there");
  // An import whose .fsh file isn't there, and isn't being made, keeps its name.
  same(
    read(join(at, "util.fsh")),
    'import { a } from "./a.fsh";\nimport { b } from "./b.ts";\nconst n = 1;\n',
    "util.fsh",
  );
  const refused = lint(at, ["clash.ts", "--fix"]);
  assert(refused.code === 1, `clash.ts: exit code ${refused.code}`);
  same(
    refused.err,
    "fishc lint: 'clash.ts' isn't fixed, since 'clash.fsh', its Fish name, already exists\n",
    "clash.ts's stderr",
  );
  same(read(join(at, "clash.ts")), "var n = 1;\n", "clash.ts");
  same(read(join(at, "clash.fsh")), "kept\n", "clash.fsh");
  done(top);
});

test("--fix leaves a file with nothing to fix, and one that doesn't parse, untouched", () => {
  const top = fresh();
  try {
    const pkg = dir(top, "untouched", [
      ["fish.toml", compat()],
      ["src/clean.fsh", "export function g(): i64 {\n  return 1;\n}\n"],
      ["src/broken.fsh", "var a = ;\n"],
    ]);
    const before = statSync(join(pkg, "src/clean.fsh"));
    const run = lint(pkg, ["--fix"]);
    const after = statSync(join(pkg, "src/clean.fsh"));
    assert(
      after.ino === before.ino && after.mtimeMs === before.mtimeMs,
      `clean.fsh changed: inode ${before.ino} then ${after.ino}, mtime ${before.mtimeMs} then ${after.mtimeMs}`,
    );
    same(read(join(pkg, "src/broken.fsh")), "var a = ;\n", "broken.fsh");
    ran(
      run,
      1,
      "0 to change in 0 files\n",
      "src/broken.fsh:1:9: error[E0001]: expected an expression, found ';'\n 1 | var a = ;\n   |         ^\n",
      "lint --fix",
    );
  } catch (e) {
    assert(false, e.message);
  }
  done(top);
});

test("a named .d.ts file isn't linted or renamed", () => {
  const top = fresh();
  const at = dir(top, "declarations", [
    ["types.d.ts", "declare var x: number;\n"],
  ]);
  ran(
    lint(at, ["types.d.ts", "--fix"]),
    0,
    "fishc lint: 'types.d.ts' is a declaration file, which describes JavaScript rather than holding code to port, so it isn't linted\n0 to change in 0 files\n",
    "",
    "lint types.d.ts --fix",
  );
  same(read(join(at, "types.d.ts")), "declare var x: number;\n", "types.d.ts");
  assert(!existsSync(join(at, "types.d.fsh")), "types.d.fsh was made");
  done(top);
});

test("an import of a .ts file renamed in the same run becomes .fsh", () => {
  const top = fresh();
  const at = dir(top, "together", [
    ["a.ts", 'import { b } from "./b.ts";\nexport const a = b;\n'],
    ["b.ts", "export const b = 1;\n"],
  ]);
  const run = lint(at, ["a.ts", "b.ts", "--fix"]);
  assert(run.code === 0, `exit code ${run.code}: ${run.err}`);
  same(
    read(join(at, "a.fsh")),
    'import { b } from "./b.fsh";\nexport const a = b;\n',
    "a.fsh",
  );
  assert(existsSync(join(at, "b.fsh")), "b.fsh wasn't made");
  done(top);
});

test("an import is renamed only to a .ts file whose rename is settled, and both names there is left to you", () => {
  const top = fresh();
  const broken = dir(top, "settled-broken", [
    ["a.ts", 'import { b } from "./b.ts";\nconsole.log(b);\n'],
    ["b.ts", "export const b = = 1;\n"],
  ]);
  const first = lint(broken, ["a.ts", "b.ts", "--fix"]);
  assert(first.code === 1, `exit code ${first.code}`);
  same(
    read(join(broken, "a.fsh")),
    'import { b } from "./b.ts";\nconsole.log(b);\n',
    "a.fsh",
  );
  same(read(join(broken, "b.ts")), "export const b = = 1;\n", "b.ts");
  const both = dir(top, "settled-both", [
    ["a.ts", 'import { b } from "./b.ts";\nconsole.log(b);\n'],
    ["b.ts", "export const b = 1;\n"],
    ["b.fsh", "export const x = 1;\n"],
  ]);
  const run = lint(both, ["a.ts", "b.ts", "--fix"]);
  assert(run.code === 1, `exit code ${run.code}`);
  same(
    run.err,
    "fishc lint: 'b.ts' isn't fixed, since 'b.fsh', its Fish name, already exists\n",
    "stderr",
  );
  same(
    read(join(both, "a.fsh")),
    'import { b } from "./b.ts";\nconsole.log(b);\n',
    "a.fsh, beside both",
  );
  assert(
    run.out.includes(
      "a.fsh:1:19: guided A10: both './b.ts' and './b.fsh' are there, so which this imports is yours to choose\n",
    ),
    `stdout: ${run.out}`,
  );
  done(top);
});

test("a settled rename that fails when written says which files already import its new name", () => {
  const top = fresh();
  try {
    const at = dir(top, "settled-fails", [
      ["a.ts", 'import { b } from "./b.ts";\nconsole.log(b);\n'],
      ["b.ts", "export const b = 1;\n"],
    ]);
    chmodSync(join(at, "b.ts"), 0o444);
    const run = lint(at, ["a.ts", "b.ts", "--fix"]);
    chmodSync(join(at, "b.ts"), 0o644);
    assert(run.code === 1, `exit code ${run.code}`);
    same(
      read(join(at, "a.fsh")),
      'import { b } from "./b.fsh";\nconsole.log(b);\n',
      "a.fsh",
    );
    assert(
      /^fishc lint: can't write 'b\.ts': .*; 'a\.fsh' already imports its '\.fsh' name, which isn't there\n$/.test(
        run.err,
      ),
      `stderr: ${run.err}`,
    );
  } catch (e) {
    assert(false, e.message);
  }
  done(top);
});

function guidedSrc(): string {
  return `async function save(): Promise<void> {}
function main(s: string, at: number) {
  const o = { n: 1 };
  const p = o;
  p.n = 2;
  save();
  return s[at] + o.n;
}
`;
}

test("guided hits print with their suggestion, and --fix leaves them as written and still reports them", () => {
  const top = fresh();
  const pkg = dir(top, "guided", [
    ["fish.toml", compat()],
    ["src/main.fsh", guidedSrc()],
  ]);
  const expected = [
    "src/main.fsh:2:26: guided G3: this 'number' counts or indexes, and a Fish 'number' is a float; make it 'i64', or 'usize' for an index",
    " 2 | function main(s: string, at: number) {",
    "   |                          ^^",
    "src/main.fsh:4:9: guided G11: 'p' and 'o' hold one value, changed through one while the other is still used, which Fish's ownership refuses; share it as 'shared<T>', give one its own '.clone()', or restructure so one name is used at a time",
    " 4 |   const p = o;",
    "   |         ^^^^^",
    "src/main.fsh:6:3: guided G2: the promise this call gives is dropped, and a Fish future runs only when it is awaited; add 'await', or wrap the call in 'spawn()' to run it on its own",
    " 6 |   save();",
    "   |   ^^^^^^",
    "3 to change in 1 file",
    "",
  ].join("\n");
  ran(lint(pkg, []), 1, expected, "", "lint");
  ran(lint(pkg, ["--fix"]), 1, expected, "", "lint --fix");
  same(read(join(pkg, "src/main.fsh")), guidedSrc(), "the file");
  done(top);
});

test("--rule reports and fixes only the rules named, and refuses an id that isn't a rule", () => {
  const top = fresh();
  const pkg = dir(top, "rules", [
    ["fish.toml", compat()],
    ["src/main.fsh", ported()],
  ]);
  const run = lint(pkg, ["--rule", "A1", "--rule", "A3"]);
  assert(run.code === 1, `exit code ${run.code}`);
  same(
    linesOf(run.out, (l) => l.startsWith("src/")),
    [
      "src/main.fsh:1:1: auto A1: 'var' becomes 'const', as nothing assigns it again",
      "src/main.fsh:3:14: auto A3: '==' becomes '===', as both sides are strings",
      "src/main.fsh:4:15: guided A3: '==' converts between types, which Fish doesn't; compare with '===' once both sides have the same type",
    ].join("\n"),
    "the hits",
  );
  assert(run.out.endsWith("3 to change in 1 file\n"), `stdout: ${run.out}`);
  ran(
    lint(pkg, ["--rule", "A1", "--fix"]),
    0,
    "fixed 1 in src/main.fsh\n0 to change in 0 files\n",
    "",
    "lint --rule A1 --fix",
  );
  same(
    read(join(pkg, "src/main.fsh")),
    ported().replace("var total", "const total"),
    "the file, fixed by A1 alone",
  );
  const unknown = lint(pkg, ["--rule", "R9"]);
  assert(unknown.code === 2, `--rule R9: exit code ${unknown.code}`);
  assert(
    unknown.err.startsWith(
      "fishc lint: 'R9' isn't a rule; the rules are A1, A2,",
    ),
    `--rule R9: stderr ${unknown.err}`,
  );
  done(top);
});

test("--fix with --rule moves a .ts file to its .fsh name only when A10 is named", () => {
  const top = fresh();
  const at = dir(top, "rules-ts", [["util.ts", "var n = 1;\n"]]);
  ran(
    lint(at, ["util.ts", "--fix", "--rule", "A1"]),
    0,
    "fixed 1 in util.ts\n0 to change in 0 files\n",
    "",
    "lint util.ts --fix --rule A1",
  );
  same(read(join(at, "util.ts")), "const n = 1;\n", "util.ts");
  assert(!existsSync(join(at, "util.fsh")), "util.fsh was made");
  ran(
    lint(at, ["util.ts", "--fix", "--rule", "A10"]),
    0,
    "renamed util.ts to util.fsh\n0 to change in 0 files\n",
    "",
    "lint util.ts --fix --rule A10",
  );
  assert(existsSync(join(at, "util.fsh")), "util.fsh wasn't made");
  done(top);
});

type JsonHit = {
  file: string;
  rule: string;
  action: string;
  message: string;
  start: usize;
  end: usize;
  line: usize;
  column: usize;
  endLine: usize;
  endColumn: usize;
};

test("--json prints the hits as one JSON object, and every other line on stderr", () => {
  const top = fresh();
  const pkg = dir(top, "json", [
    ["fish.toml", compat()],
    ["src/main.fsh", "function f() {\n  delete o.k;\n}\n"],
  ]);
  const run = lint(pkg, ["--json"]);
  assert(run.code === 1, `exit code ${run.code}`);
  same(run.err, "", "stderr");
  try {
    const got = JSON.parse<{ hits: JsonHit[]; files: usize }>(run.out);
    assert(got.files === 1 && got.hits.length === 1, `stdout: ${run.out}`);
    const h = got.hits[0]!.clone();
    same(
      `${h.file} ${h.rule} ${h.action} ${h.start}-${h.end} ${h.line}:${h.column}-${h.endLine}:${h.endColumn}`,
      "src/main.fsh R3 reject 17-27 2:3-2:13",
      "the hit",
    );
    same(h.message, reject("R3"), "the message");
  } catch (e) {
    assert(false, `stdout isn't the JSON expected: ${e.message}: ${run.out}`);
  }
  const fixing = dir(top, "json-fix", [
    ["fish.toml", compat()],
    ["src/main.fsh", ported()],
  ]);
  const fixed = lint(fixing, ["--json", "--fix", "--rule", "A1"]);
  assert(fixed.code === 0, `--json --fix: exit code ${fixed.code}`);
  same(fixed.err, "fixed 1 in src/main.fsh\n", "--json --fix's stderr");
  assert(
    fixed.out.includes('"hits": []') && fixed.out.includes('"files": 0'),
    `--json --fix's stdout: ${fixed.out}`,
  );
  done(top);
});

test("--fix --diff writes nothing, prints the fixes as a unified diff git applies, and every other line on stderr", () => {
  const top = fresh();
  const pkg = dir(top, "diff", [
    ["fish.toml", compat()],
    ["src/main.fsh", ported()],
  ]);
  const patch =
    '--- a/src/main.fsh\n+++ b/src/main.fsh\n@@ -1,4 +1,4 @@\n-var total = 0;\n+const total = 0;\n const name = "a";\n const same = name == "b";\n const loose = a == b;\n';
  ran(
    lint(pkg, ["--fix", "--diff", "--rule", "A1"]),
    1,
    patch,
    "0 to change in 0 files\n",
    "lint --fix --diff",
  );
  same(read(join(pkg, "src/main.fsh")), ported(), "the file");
  dir(top, "diff", [["p.diff", patch]]);
  const applied = spawnSync("git", ["apply", "p.diff"], { cwd: pkg });
  assert(applied.status === 0, `git apply: ${text(applied.stderr)}`);
  same(
    read(join(pkg, "src/main.fsh")).split("\n")[0]!,
    "const total = 0;",
    "the first line once the diff is applied",
  );
  ran(
    lint(pkg, ["--fix", "--diff", "--rule", "A1"]),
    0,
    "",
    "0 to change in 0 files\n",
    "lint --fix --diff with nothing to fix",
  );
  done(top);
});

test("--fix --diff shows a .ts file's move to its .fsh name as a rename git applies", () => {
  const top = fresh();
  const at = dir(top, "diff-rename", [["util.ts", "var n = 1;\n"]]);
  const patch =
    "diff --git a/util.ts b/util.fsh\nrename from util.ts\nrename to util.fsh\n--- a/util.ts\n+++ b/util.fsh\n@@ -1 +1 @@\n-var n = 1;\n+const n = 1;\n";
  ran(
    lint(at, ["util.ts", "--fix", "--diff"]),
    1,
    patch,
    "0 to change in 0 files\n",
    "lint util.ts --fix --diff",
  );
  assert(
    existsSync(join(at, "util.ts")) && !existsSync(join(at, "util.fsh")),
    "the file moved",
  );
  dir(top, "diff-rename", [["p.diff", patch]]);
  const applied = spawnSync("git", ["apply", "p.diff"], { cwd: at });
  assert(applied.status === 0, `git apply: ${text(applied.stderr)}`);
  assert(
    !existsSync(join(at, "util.ts")),
    "util.ts is still there once the diff is applied",
  );
  same(
    read(join(at, "util.fsh")),
    "const n = 1;\n",
    "util.fsh once the diff is applied",
  );
  done(top);
});

test("--diff is refused without --fix, beside --json, or given a value", () => {
  const top = fresh();
  const pkg = dir(top, "diff-flags", [
    ["fish.toml", compat()],
    ["src/a.fsh", "var n = 1;\n"],
  ]);
  ran(lint(pkg, ["--diff"]), 2, "", usage(), "--diff");
  ran(
    lint(pkg, ["--fix", "--diff", "--json"]),
    2,
    "",
    usage(),
    "--fix --diff --json",
  );
  ran(lint(pkg, ["--fix", "--diff=x"]), 2, "", usage(), "--diff=x");
  same(read(join(pkg, "src/a.fsh")), "var n = 1;\n", "the file");
  done(top);
});

// A native program with one clone moved where its original isn't used again, one moved where it
// is, one only read, a 'Mut' parameter nothing changes through beside one something does, and a
// loop over a clone of an array it only reads.
function owning(): string {
  return [
    "function take(s: i64[]): usize {",
    "  return s.length;",
    "}",
    "",
    "function count(s: Ref<i64[]>): usize {",
    "  return s.length;",
    "}",
    "",
    "function total(xs: Mut<i64[]>): usize {",
    "  return xs.length;",
    "}",
    "",
    "function grow(xs: Mut<i64[]>): void {",
    "  xs.push(1);",
    "}",
    "",
    "function main() {",
    "  const a = [1, 2];",
    "  console.log(take(a.clone()));",
    "  const b = [3];",
    "  console.log(take(b.clone()));",
    "  console.log(b.length);",
    "  const c = [4];",
    "  console.log(count(c.clone()));",
    "  console.log(c.length);",
    "  let d = [5];",
    "  grow(d);",
    "  console.log(total(d));",
    "  const names = [6, 7];",
    "  for (const n of names.clone()) console.log(n);",
    "  console.log(names.length);",
    "}",
    "",
  ].join("\n");
}

test("native files are linted for needless clones and mutable borrows, each checked to still compile without them", () => {
  const top = fresh();
  const at = dir(top, "owning", [["main.fsh", owning()]]);
  const run = lint(at, ["main.fsh"]);
  assert(run.code === 1, `exit code ${run.code}: ${run.err}`);
  same(run.err, "", "stderr");
  same(
    linesOf(run.out, (l) => l.startsWith("main.fsh:")),
    [
      "main.fsh:9:20: auto O2: nothing changes through this parameter, so it needn't be a mutable borrow; take it as a 'Ref', as 'fishc lint --fix' does",
      "main.fsh:19:20: auto O1: 'a' isn't needed after this, or the copy is only read, so the clone is needless; use 'a' itself, as 'fishc lint --fix' does",
      "main.fsh:21:20: auto O1: 'b' isn't needed after this, or the copy is only read, so the clone is needless; use 'b' itself, as 'fishc lint --fix' does",
      "main.fsh:24:21: auto O1: 'c' isn't needed after this, or the copy is only read, so the clone is needless; use 'c' itself, as 'fishc lint --fix' does",
      "main.fsh:30:19: auto O3: the loop only reads 'names', so it needn't loop over a clone; loop over 'names' itself, as 'fishc lint --fix' does",
    ].join("\n"),
    "the hits",
  );
  assert(
    run.out.includes(
      " 19 |   console.log(take(a.clone()));\n    |                    ^^^^^^^^^\n",
    ),
    `the O1 underline: ${run.out}`,
  );
  assert(run.out.endsWith("5 to change in 1 file\n"), `stdout: ${run.out}`);
  ran(
    lint(at, ["main.fsh", "--fix"]),
    0,
    "fixed 5 in main.fsh\n0 to change in 0 files\n",
    "",
    "lint main.fsh --fix",
  );
  const fixed = owning()
    .replace("total(xs: Mut", "total(xs: Ref")
    .replace("take(a.clone())", "take(a)")
    .replace("take(b.clone())", "take(b)")
    .replace("count(c.clone())", "count(c)")
    .replace("of names.clone()", "of names");
  same(read(join(at, "main.fsh")), fixed, "main.fsh, fixed");
  ran(
    lint(at, ["main.fsh"]),
    0,
    "0 to change in 0 files\n",
    "",
    "lint main.fsh after --fix",
  );
  done(top);
});

test("--rule picks among the ownership rules, and --json carries their hits", () => {
  const top = fresh();
  const at = dir(top, "owning-rules", [["main.fsh", owning()]]);
  const run = lint(at, ["main.fsh", "--rule", "O2"]);
  assert(run.code === 1, `exit code ${run.code}: ${run.err}`);
  same(
    linesOf(run.out, (l) => l.startsWith("main.fsh:")),
    "main.fsh:9:20: auto O2: nothing changes through this parameter, so it needn't be a mutable borrow; take it as a 'Ref', as 'fishc lint --fix' does",
    "--rule O2's hits",
  );
  ran(
    lint(at, ["main.fsh", "--rule", "A1"]),
    0,
    "0 to change in 0 files\n",
    "",
    "lint --rule A1 on a native file",
  );
  const json = lint(at, ["main.fsh", "--json", "--rule", "O3"]);
  assert(json.code === 1, `--json: exit code ${json.code}`);
  try {
    const got = JSON.parse<{ hits: JsonHit[]; files: usize }>(json.out);
    assert(got.files === 1 && got.hits.length === 1, `stdout: ${json.out}`);
    const h = got.hits[0]!.clone();
    same(
      `${h.file} ${h.rule} ${h.action} ${h.line}:${h.column}-${h.endLine}:${h.endColumn}`,
      "main.fsh O3 auto 30:19-30:32",
      "the hit",
    );
  } catch (e) {
    assert(false, `stdout isn't the JSON expected: ${e.message}: ${json.out}`);
  }
  done(top);
});

// Awaits in a row: an independent pair, one reading a name the pair binds, a bare await, a pair
// a comment suppresses, and a pair whose calls can't hold their borrows at once.
function awaiting(): string {
  return [
    "async function user(id: i64): Promise<i64> {",
    "  return id + 1;",
    "}",
    "",
    "async function posts(id: i64): Promise<i64> {",
    "  return id * 2;",
    "}",
    "",
    "async function note(n: i64): Promise<void> {",
    "  console.log(n);",
    "}",
    "",
    "async function bump(xs: Mut<i64[]>): Promise<i64> {",
    "  xs.push(1);",
    "  return xs.length as i64;",
    "}",
    "",
    "async function both(id: i64): Promise<i64> {",
    "  const u = await user(id);",
    "  const p = await posts(id);",
    "  const q = await posts(u);",
    "  await note(q);",
    "  await note(p);",
    "  return u + p + q;",
    "}",
    "",
    "async function ordered(): Promise<i64> {",
    "  // fish-ignore-next-line C1",
    "  const a = await user(1);",
    "  const b = await posts(2);",
    "  return a + b;",
    "}",
    "",
    "async function growing(): Promise<i64> {",
    "  let xs: i64[] = [];",
    "  const m = await bump(xs);",
    "  const n = await bump(xs);",
    "  return m + n;",
    "}",
    "",
    "async function main() {",
    "  console.log(await both(1));",
    "  console.log(await ordered());",
    "  console.log(await growing());",
    "}",
    "",
  ].join("\n");
}

test("awaits in a row that don't depend on one another get a guided hint toward Promise.all, which --fix leaves", () => {
  const top = fresh();
  const at = dir(top, "awaiting", [["main.fsh", awaiting()]]);
  const hint =
    "main.fsh:19:3: guided C1: " +
    message("needless.concurrentAwaits", [
      "2",
      "const [u, p] = await Promise.all([...])",
    ]);
  const run = lint(at, ["main.fsh"]);
  assert(run.code === 1, `exit code ${run.code}: ${run.err}`);
  same(run.err, "", "stderr");
  same(
    linesOf(run.out, (l) => l.startsWith("main.fsh:")),
    hint,
    "the hits",
  );
  assert(run.out.endsWith("1 to change in 1 file\n"), `stdout: ${run.out}`);
  ran(
    lint(at, ["main.fsh", "--rule", "O1"]),
    0,
    "0 to change in 0 files\n",
    "",
    "lint --rule O1",
  );
  const fixing = lint(at, ["main.fsh", "--fix"]);
  assert(fixing.code === 1, `--fix: exit code ${fixing.code}`);
  same(
    linesOf(fixing.out, (l) => l.startsWith("main.fsh:")),
    hint,
    "the hits after --fix",
  );
  same(read(join(at, "main.fsh")), awaiting(), "main.fsh after --fix");
  done(top);
});

test("a native file that doesn't check is reported as a build reports it, and nothing is fixed", () => {
  const top = fresh();
  const text =
    "function main() {\n  const a = [1];\n  const b = a;\n  console.log(a.length);\n}\n";
  const at = dir(top, "owning-broken", [["main.fsh", text]]);
  const run = lint(at, ["main.fsh", "--fix"]);
  assert(run.code === 1, `exit code ${run.code}`);
  assert(run.err.includes("main.fsh:4:15: error[E0201]"), `stderr: ${run.err}`);
  same(read(join(at, "main.fsh")), text, "main.fsh");
  done(top);
});

test("--list names every rule with its kind and title, and --explain gives one rule's explanation", () => {
  const top = fresh();
  const list = lint(top, ["--list"]);
  assert(list.code === 0, `--list: exit code ${list.code}`);
  const lines = list.out.trimEnd().split("\n");
  same(`${lines.length}`, `${RULES.length}`, "one line per rule");
  same(lines[0]!, "A1   auto   var becomes const or let", "the first line");
  assert(
    lines.some((l) => l.startsWith("R1   reject eval and new Function")),
    `--list: ${list.out}`,
  );
  assert(
    lines.some((l) => l.startsWith("O3   auto   ")),
    `--list: ${list.out}`,
  );
  const a3 = lint(top, ["--explain", "a3"]);
  assert(a3.code === 0, `--explain a3: exit code ${a3.code}`);
  assert(
    a3.out.startsWith("A3 (auto): == and != become === and !==\n\n"),
    `--explain a3: ${a3.out}`,
  );
  assert(
    a3.out.includes(
      "For example, the lint finds this:\n\n    if (a == b) {}\n\nand 'fishc lint --fix' makes it:\n\n    if (a === b) {}\n",
    ),
    `--explain a3: ${a3.out}`,
  );
  const g1 = lint(top, ["--explain=G1"]);
  assert(
    g1.out.includes("and Fish takes, for one:\n"),
    `--explain G1: ${g1.out}`,
  );
  const unknown = lint(top, ["--explain", "R9"]);
  assert(unknown.code === 2, `--explain R9: exit code ${unknown.code}`);
  assert(
    unknown.err.startsWith(
      "fishc lint: 'R9' isn't a rule; the rules are A1, A2,",
    ),
    `--explain R9: stderr ${unknown.err}`,
  );
  for (const args of [
    ["--list", "src"],
    ["--list", "--json"],
    ["--list", "--explain", "A1"],
    ["--explain", "A1", "--fix"],
  ]) {
    ran(lint(top, args.clone()), 2, "", usage(), args.join(" "));
  }
  done(top);
});

test("every rule has an explanation with an example", () => {
  for (const r of LINT_RULES) {
    assert(
      r.title !== "" && r.text !== "" && r.example !== "" && r.fixed !== "",
      `${r.id} is missing a part`,
    );
    assert(explainRule(r.id) !== undefined, `${r.id} has no explanation`);
  }
  same(
    LINT_RULES.map((r) => r.id).join(" "),
    RULES.join(" "),
    "the suppressible rule ids are the catalog's",
  );
});

test("a TS-compat file reads the tsconfig.json over it: aliases, expected '!' and untyped parameters", () => {
  const top = fresh();
  const main =
    'import { db } from "@/db";\ntype Scores = { [name: string]: number };\nexport function score(k: string, scale): number {\n  let s: Scores = {};\n  return s[k];\n}\n';
  const at = dir(top, "configured", [
    [
      "tsconfig.json",
      '{\n  // not strict\n  "compilerOptions": { "paths": { "@/*": ["./src/*"] }, },\n}\n',
    ],
    ["src/db.ts", "export const db = 1;\n"],
    ["src/main.ts", main],
  ]);
  const run = lint(at, ["src/main.ts"]);
  assert(run.code === 1, `exit code ${run.code}`);
  assert(
    run.out.includes(
      "src/main.ts:1:20: auto A12: '@/db' becomes './db', the path it names through 'tsconfig.json', which Fish doesn't read",
    ),
    `stdout: ${run.out}`,
  );
  assert(
    run.out.includes(
      "src/main.ts:3:34: guided G13: this parameter has no type, and with 'noImplicitAny' off in 'tsconfig.json' TypeScript gives it 'any'",
    ),
    `stdout: ${run.out}`,
  );
  assert(
    run.out.includes("src/main.ts:5:10: auto A11: 's[k]' becomes 's[k]!'"),
    `stdout: ${run.out}`,
  );
  const fixing = lint(at, [
    "src/main.ts",
    "--fix",
    "--rule",
    "A11",
    "--rule",
    "A12",
  ]);
  assert(
    fixing.out.startsWith("fixed 2 in src/main.ts\n"),
    `stdout: ${fixing.out}`,
  );
  same(
    read(join(at, "src/main.ts")),
    main.replace('"@/db"', '"./db"').replace("s[k];", "s[k]!;"),
    "the fixed file",
  );
  // Without a tsconfig.json, none of them is reported.
  const bare = dir(top, "bare", [["src/main.ts", main]]);
  const plain = lint(bare, ["src/main.ts"]);
  assert(
    !plain.out.includes("A11") &&
      !plain.out.includes("A12") &&
      !plain.out.includes("G13"),
    `stdout: ${plain.out}`,
  );
  done(top);
});
