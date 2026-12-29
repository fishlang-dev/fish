// Runs `fishc fmt` as the native fishc. Each test makes its own
// directory and removes it at its end, and the copy of the test programs is made with `cp -R`.
import { spawnSync } from "std:child_process";
import {
  chmodSync,
  linkSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  realpathSync,
  rmSync,
  statSync,
  symlinkSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { dirname, join } from "std:path";
import {
  fishc,
  fishcPath,
  ran,
  read,
  root,
  same,
  text,
  type Ran,
} from "./support.fsh";

function messy(): string {
  return "const   a=1\n";
}

function tidy(): string {
  return "const a = 1;\n";
}

// A fresh directory for one test, by its real path.
function fresh(): string {
  try {
    return realpathSync(mkdtempSync(join(tmpdir(), "fish-fmt-")));
  } catch (e) {
    assert(false, `can't make a directory: ${e.message}`);
    return "";
  }
}

function done(dir: string): void {
  try {
    rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
}

// Runs `fishc fmt` with `args` in `cwd`, with `stdin` piped in when given.
function fmt(cwd: string, args: string[], stdin?: string): Ran {
  return stdin === undefined
    ? fishc(cwd, ["fmt", ...args])
    : fishc(cwd, ["fmt", ...args], stdin);
}

// Writes `all` under `name` in `top`, giving the directory.
function files(
  top: string,
  name: string,
  all: Ref<[string, string][]>,
): string {
  const at = join(top, name);
  try {
    mkdirSync(at, { recursive: true });
    for (const [path, text] of all) {
      mkdirSync(dirname(join(at, path)), { recursive: true });
      writeFileSync(join(at, path), text);
    }
  } catch (e) {
    assert(false, `can't write ${name}: ${e.message}`);
  }
  return at;
}

function at(dir: string, path: string): string {
  return read(join(dir, path));
}

function hidden(dir: string): string[] {
  try {
    let names = readdirSync(dir).filter((f) => f.startsWith("."));
    names.sort();
    return names;
  } catch (e) {
    assert(false, e.message);
    return [];
  }
}

function lines(n: i64, tidied: boolean): string {
  let out: string[] = [];
  for (let i: i64 = 0; i < n; i++)
    out.push(tidied ? `let a${i} = ${i};` : `let a${i}=${i}`);
  return out.join("\n") + "\n";
}

test("named files are rewritten when they change, and left untouched when formatted", () => {
  const top = fresh();
  try {
    const dir = files(top, "named", [
      ["a.fsh", messy()],
      ["b.fsh", tidy()],
      ["script", messy()],
    ]);
    const before = statSync(join(dir, "b.fsh")).mtimeMs;
    ran(fmt(dir, ["a.fsh", "b.fsh", "script"]), 0, "", "", "fmt");
    same(
      [at(dir, "a.fsh"), at(dir, "b.fsh"), at(dir, "script")].join("|"),
      [tidy(), tidy(), tidy()].join("|"),
      "the files",
    );
    const after = statSync(join(dir, "b.fsh")).mtimeMs;
    assert(after === before, `b.fsh was touched: ${before} then ${after}`);
  } catch (e) {
    assert(false, e.message);
  }
  done(top);
});

test("--check writes nothing, lists the unformatted files and exits 1, and exits 0 when all are formatted", () => {
  const top = fresh();
  const dir = files(top, "check", [
    ["a.fsh", messy()],
    ["b.fsh", tidy()],
    ["c.fsh", "let x=[1,2]\n"],
  ]);
  ran(
    fmt(dir, ["--check", "a.fsh", "b.fsh", "c.fsh"]),
    1,
    "a.fsh\nc.fsh\n",
    "",
    "--check",
  );
  same(
    [at(dir, "a.fsh"), at(dir, "c.fsh")].join("|"),
    [messy(), "let x=[1,2]\n"].join("|"),
    "the files",
  );
  ran(fmt(dir, ["--check", "b.fsh"]), 0, "", "", "--check on a formatted file");
  done(top);
});

test("--diff writes nothing, prints each change as a unified diff git applies, and exits 1, or 0 when all are formatted", () => {
  const top = fresh();
  const dir = files(top, "diff", [
    ["a.fsh", messy()],
    ["b.fsh", tidy()],
    ["c.fsh", "let x=[1,2]"],
  ]);
  const patch =
    "--- a/a.fsh\n+++ b/a.fsh\n@@ -1 +1 @@\n-const   a=1\n+const a = 1;\n--- a/c.fsh\n+++ b/c.fsh\n@@ -1 +1 @@\n-let x=[1,2]\n\\ No newline at end of file\n+let x = [1, 2];\n";
  ran(fmt(dir, ["--diff", "a.fsh", "b.fsh", "c.fsh"]), 1, patch, "", "--diff");
  ran(
    fmt(dir, ["a.fsh", "--check", "--diff"]),
    1,
    "--- a/a.fsh\n+++ b/a.fsh\n@@ -1 +1 @@\n-const   a=1\n+const a = 1;\n",
    "",
    "--diff beside --check",
  );
  same(
    [at(dir, "a.fsh"), at(dir, "c.fsh")].join("|"),
    [messy(), "let x=[1,2]"].join("|"),
    "the files",
  );
  ran(fmt(dir, ["--diff", "b.fsh"]), 0, "", "", "--diff on a formatted file");
  files(top, "diff", [["p.diff", patch]]);
  const applied = spawnSync("git", ["apply", "p.diff"], { cwd: dir });
  assert(applied.status === 0, `git apply: ${text(applied.stderr)}`);
  same(
    [at(dir, "a.fsh"), at(dir, "c.fsh")].join("|"),
    [tidy(), "let x = [1, 2];\n"].join("|"),
    "the files once the diff is applied",
  );
  done(top);
});

test("--diff keeps three lines of context, joins changes whose contexts meet, and starts a hunk for those apart", () => {
  const top = fresh();
  const dir = files(top, "hunks", []);
  let written = "";
  for (let i: i64 = 0; i < 20; i++)
    written +=
      i === 1 || i === 7 || i === 18
        ? `let a${i}=${i}\n`
        : `let a${i} = ${i};\n`;
  let want =
    "--- a/<stdin>\n+++ b/<stdin>\n@@ -1,11 +1,11 @@\n let a0 = 0;\n-let a1=1\n+let a1 = 1;\n";
  for (let i: i64 = 2; i < 7; i++) want += ` let a${i} = ${i};\n`;
  want +=
    "-let a7=7\n+let a7 = 7;\n let a8 = 8;\n let a9 = 9;\n let a10 = 10;\n@@ -16,5 +16,5 @@\n let a15 = 15;\n let a16 = 16;\n let a17 = 17;\n-let a18=18\n+let a18 = 18;\n let a19 = 19;\n";
  ran(fmt(dir, ["-", "--diff"], written), 1, want, "", "- --diff");
  ran(fmt(dir, ["-", "--diff"], tidy()), 0, "", "", "- --diff, formatted");
  done(top);
});

test("- formats standard input to standard output, and with --check exits 1 on unformatted input", () => {
  const top = fresh();
  const dir = files(top, "stdin", []);
  ran(fmt(dir, ["-"], messy()), 0, tidy(), "", "-");
  ran(fmt(dir, ["-", "--check"], messy()), 1, "", "", "- --check, unformatted");
  ran(fmt(dir, ["-", "--check"], tidy()), 0, "", "", "- --check, formatted");
  const bad = fmt(dir, ["-"], "const = 1\n");
  ran(
    { code: bad.code, out: bad.out, err: bad.err.split("\n")[0]! },
    1,
    "",
    "<stdin>:1:7: error[E0001]: expected an identifier, found '='",
    "- on a broken input",
  );
  done(top);
});

test("--range formats the statements its lines touch in one file or standard input, and refuses what isn't one file's lines", () => {
  const top = fresh();
  const dir = files(top, "range", [["a.fsh", "let a=1\nlet b=2\nlet c=3\n"]]);
  ran(
    fmt(dir, ["--range", "2:2", "--check", "a.fsh"]),
    1,
    "a.fsh\n",
    "",
    "--range --check, unformatted",
  );
  ran(fmt(dir, ["--range", "2:2", "a.fsh"]), 0, "", "", "--range");
  same(at(dir, "a.fsh"), "let a=1\nlet b = 2;\nlet c=3\n", "the file");
  ran(
    fmt(dir, ["--range", "2:2", "--check", "a.fsh"]),
    0,
    "",
    "",
    "--range --check, formatted",
  );
  ran(
    fmt(dir, ["-", "--range", "3:3"], "let a=1\nlet b=2\nlet c=3\n"),
    0,
    "let a=1\nlet b=2\nlet c = 3;\n",
    "",
    "- --range",
  );
  ran(
    fmt(dir, ["--range", "2", "a.fsh"]),
    2,
    "",
    "fishc fmt: '--range 2' isn't a range of lines; write it as <start>:<end>, as in '--range 3:7'\n",
    "--range without an end",
  );
  ran(
    fmt(dir, ["--range", "3:2", "a.fsh"]),
    2,
    "",
    "fishc fmt: '--range 3:2' covers no lines; lines count from 1 and the end comes at or after the start\n",
    "--range backwards",
  );
  ran(
    fmt(dir, ["--range", "1:2", "."]),
    2,
    "",
    "fishc fmt: '--range' formats lines of one file, and '.' is a directory\n",
    "--range on a directory",
  );
  ran(
    fmt(dir, ["--range", "1:2", "a.fsh", "a.fsh"]),
    2,
    "",
    "fishc fmt: '--range' formats lines of one file; name a single file, or '-' for standard input\n",
    "--range on two files",
  );
  done(top);
});

test("a JSX element is kept as written while what surrounds it is formatted", () => {
  const top = fresh();
  const dir = files(top, "jsx", []);
  const written =
    'function page(name:string):Html{\n  const title=<h1  class="t">Hi   {name}</h1>;\n  return <main>\n      {title}\n    <p>one</p>\n  </main>;\n}\n';
  const kept =
    'function page(name: string): Html {\n  const title = <h1  class="t">Hi   {name}</h1>;\n  return <main>\n      {title}\n    <p>one</p>\n  </main>;\n}\n';
  ran(fmt(dir, ["-"], written), 0, kept, "", "a file with JSX");
  ran(fmt(dir, ["-"], kept), 0, kept, "", "formatted again");
  done(top);
});

test("a file that doesn't parse is reported and left as it was, and the others are still formatted", () => {
  const top = fresh();
  const dir = files(top, "broken", [
    ["a.fsh", messy()],
    ["bad.fsh", "function (\n"],
    ["z.fsh", messy()],
  ]);
  const run = fmt(dir, ["a.fsh", "bad.fsh", "z.fsh"]);
  assert(run.code === 1, `exit code ${run.code}`);
  assert(
    run.err.startsWith("bad.fsh:1:10: error[E0001]:"),
    `stderr: ${run.err}`,
  );
  assert(run.err.includes("\n 1 | function (\n"), `stderr: ${run.err}`);
  same(
    [at(dir, "a.fsh"), at(dir, "bad.fsh"), at(dir, "z.fsh")].join("|"),
    [tidy(), "function (\n", tidy()].join("|"),
    "the files",
  );
  done(top);
});

test("a rewritten file keeps its mode, a read-only or missing one is reported, and a file named twice is formatted once", () => {
  const top = fresh();
  try {
    const dir = files(top, "modes", [
      ["run.fsh", messy()],
      ["locked.fsh", messy()],
      ["ok.fsh", messy()],
    ]);
    chmodSync(join(dir, "run.fsh"), 0o751);
    chmodSync(join(dir, "locked.fsh"), 0o444);
    const run = fmt(dir, [
      "run.fsh",
      "locked.fsh",
      "gone.fsh",
      "ok.fsh",
      "./ok.fsh",
    ]);
    assert(run.code === 1, `exit code ${run.code}`);
    assert(
      run.err.includes("fishc fmt: can't find 'gone.fsh'"),
      `stderr: ${run.err}`,
    );
    assert(
      run.err.includes("fishc fmt: can't write 'locked.fsh':"),
      `stderr: ${run.err}`,
    );
    const mode = statSync(join(dir, "run.fsh")).mode & 0o777;
    assert(mode === 0o751, `run.fsh's mode is ${mode}, not 0o751 (489)`);
    same(
      [at(dir, "run.fsh"), at(dir, "locked.fsh"), at(dir, "ok.fsh")].join("|"),
      [tidy(), messy(), tidy()].join("|"),
      "the files",
    );
    same(hidden(dir).join(", "), "", "hidden files");
  } catch (e) {
    assert(false, e.message);
  }
  done(top);
});

test("a flag fmt doesn't take, or - beside other paths, prints usage and exits 2, and an unknown flag exits 2", () => {
  const top = fresh();
  const dir = files(top, "usage", [["a.fsh", tidy()]]);
  const cases: string[][] = [
    ["--release", "a.fsh"],
    ["-", "a.fsh"],
    ["--diff=x", "a.fsh"],
  ];
  for (const args of cases) {
    const run = fmt(dir, args.clone());
    assert(
      run.code === 2 &&
        run.err.includes(
          "usage: fishc fmt [<path>...] [-p <member>] [--check] [--diff] [--exclude <glob>]...",
        ),
      `${args.join(" ")}: exit code ${run.code}, stderr: ${run.err}`,
    );
  }
  const unknown = fmt(dir, ["--fast", "a.fsh"]);
  assert(
    unknown.code === 2 && unknown.err.includes("Unknown option '--fast'"),
    `--fast: exit code ${unknown.code}, stderr: ${unknown.err}`,
  );
  done(top);
});

test("a directory formats every .fsh under it, and no paths formats the package around the working directory", () => {
  const top = fresh();
  try {
    const manifest = '[package]\nname = "app"\nversion = "0.1.0"\n';
    const pkg = files(top, "pkg", [
      ["fish.toml", manifest],
      ["src/main.fsh", messy()],
      ["src/util/u.fsh", messy()],
      ["src/notes.txt", messy()],
      ["target/debug/gen.fsh", messy()],
      ["node_modules/x/x.fsh", messy()],
      [".git/hooks/h.fsh", messy()],
      ["vendor/inner/fish.toml", manifest.replace("app", "inner")],
      ["vendor/inner/src/i.fsh", messy()],
    ]);
    const outside = files(top, "outside", [["o.fsh", messy()]]);
    symlinkSync(outside, join(pkg, "src", "linked"));
    ran(fmt(join(pkg, "src", "util"), []), 0, "", "", "fmt with no paths");
    const paths = [
      "src/main.fsh",
      "src/util/u.fsh",
      "src/notes.txt",
      "target/debug/gen.fsh",
      "node_modules/x/x.fsh",
      ".git/hooks/h.fsh",
      "vendor/inner/src/i.fsh",
    ];
    same(
      paths.map((p) => at(pkg, p)).join("|"),
      [tidy(), tidy(), messy(), messy(), messy(), messy(), messy()].join("|"),
      "the files",
    );
    same(at(outside, "o.fsh"), messy(), "the linked file");
    ran(fmt(pkg, ["vendor/inner"]), 0, "", "", "fmt vendor/inner");
    same(at(pkg, "vendor/inner/src/i.fsh"), tidy(), "the inner package's file");
  } catch (e) {
    assert(false, e.message);
  }
  done(top);
});

test("a file inside a named directory and named itself is formatted once, and outside a package no paths is a usage error", () => {
  const top = fresh();
  const dir = files(top, "twice", [["d/a.fsh", messy()]]);
  ran(
    fmt(dir, ["--check", "d", "d/a.fsh"]),
    1,
    "d/a.fsh\n",
    "",
    "--check d d/a.fsh",
  );
  const loose = files(top, "loose", []);
  const run = fmt(loose, []);
  ran(
    { code: run.code, out: "", err: run.err.trim() },
    2,
    "",
    "fishc fmt: no fish.toml here or in any directory above; name the files to format, or run it inside a package",
    "fmt outside a package",
  );
  done(top);
});

test("[fmt] exclude and --exclude leave matching files and directories as they are, in a format and under --check", () => {
  const top = fresh();
  const manifest =
    '[package]\nname = "app"\nversion = "0.1.0"\n[fmt]\nexclude = ["src/gen/", "**/*.gen.fsh"]\n';
  const pkg = files(top, "pkg", [
    ["fish.toml", manifest],
    ["src/main.fsh", messy()],
    ["src/gen/g.fsh", messy()],
    ["src/a.gen.fsh", messy()],
    ["tests/fixtures/f.fsh", messy()],
    ["tests/t.fsh", messy()],
  ]);
  ran(
    fmt(pkg, ["--check", "--exclude", "tests/fixtures/**"]),
    1,
    "src/main.fsh\ntests/t.fsh\n",
    "",
    "--check with both",
  );
  ran(
    fmt(join(pkg, "src"), [
      "--exclude",
      "tests/fixtures",
      "--exclude",
      "tests/t.fsh",
    ]),
    0,
    "",
    "",
    "fmt from src with two --exclude",
  );
  const paths = [
    "src/main.fsh",
    "src/gen/g.fsh",
    "src/a.gen.fsh",
    "tests/fixtures/f.fsh",
    "tests/t.fsh",
  ];
  same(
    paths.map((p) => at(pkg, p)).join("|"),
    [tidy(), messy(), messy(), messy(), messy()].join("|"),
    "the files",
  );
  ran(
    fmt(pkg, ["src/gen/g.fsh"]),
    0,
    "",
    "",
    "a named file the manifest excludes",
  );
  same(at(pkg, "src/gen/g.fsh"), messy(), "the named excluded file");
  const outside = fmt(pkg, ["--exclude", "../x"]);
  assert(
    outside.code === 2 &&
      outside.err.includes(
        "fishc fmt: '--exclude ../x' reaches outside the package",
      ),
    `--exclude ../x: exit code ${outside.code}, stderr: ${outside.err}`,
  );
  files(top, "pkg", [
    [
      "fish.toml",
      '[package]\nname = "app"\nversion = "0.1.0"\n[fmt]\nexclude = "src"\n',
    ],
  ]);
  const wrong = fmt(pkg, []);
  assert(
    wrong.code === 1 &&
      wrong.err.includes(
        "'exclude' is a list of globs relative to the package",
      ),
    `exclude = "src": exit code ${wrong.code}, stderr: ${wrong.err}`,
  );
  done(top);
});

test("[fmt] sortImports orders each run of imports and the names in them, keeping barriers and comments", () => {
  const top = fresh();
  const unsorted = [
    "// header",
    'import { readFileSync, existsSync, type Dirent } from "node:fs";',
    'import { b } from "./b.fsh";',
    "// about a",
    'import { z, a as y, A } from "./a.fsh"; // trailing a',
    'import pkg from "pkg";',
    'import "./setup.fsh";',
    'import { d } from "./d.fsh";',
    'import { c } from "./c.fsh";',
    "",
    'import { f } from "./f.fsh";',
    'import { e } from "./e.fsh";',
    "const x = 1;",
    'import { h } from "./h.fsh";',
    'import { g } from "./g.fsh";',
    "",
  ].join("\n");
  const sorted = [
    "// header",
    'import { type Dirent, existsSync, readFileSync } from "node:fs";',
    'import pkg from "pkg";',
    "// about a",
    'import { A, a as y, z } from "./a.fsh"; // trailing a',
    'import { b } from "./b.fsh";',
    'import "./setup.fsh";',
    'import { c } from "./c.fsh";',
    'import { d } from "./d.fsh";',
    "",
    'import { e } from "./e.fsh";',
    'import { f } from "./f.fsh";',
    "const x = 1;",
    'import { g } from "./g.fsh";',
    'import { h } from "./h.fsh";',
    "",
  ].join("\n");
  const plain = files(top, "plain", [
    ["fish.toml", '[package]\nname = "app"\nversion = "0.1.0"\n'],
    ["src/main.fsh", unsorted],
  ]);
  ran(fmt(plain, ["--check"]), 0, "", "", "without sortImports");
  const manifest =
    '[package]\nname = "app"\nversion = "0.1.0"\n[fmt]\nsortImports = true\n';
  const pkg = files(top, "pkg", [
    ["fish.toml", manifest],
    ["src/main.fsh", unsorted],
  ]);
  ran(fmt(pkg, ["-"], unsorted), 0, sorted, "", "- with sortImports");
  ran(
    fmt(pkg, ["--check"]),
    1,
    "src/main.fsh\n",
    "",
    "--check with sortImports",
  );
  ran(fmt(pkg, []), 0, "", "", "fmt with sortImports");
  same(at(pkg, "src/main.fsh"), sorted, "the sorted file");
  ran(fmt(pkg, ["--check"]), 0, "", "", "--check once sorted");
  files(top, "pkg", [
    [
      "fish.toml",
      '[package]\nname = "app"\nversion = "0.1.0"\n[fmt]\nsortImports = "yes"\n',
    ],
  ]);
  const wrong = fmt(pkg, []);
  assert(
    wrong.code === 1 &&
      wrong.err.includes(
        "'sortImports' is true or false, as in sortImports = true",
      ),
    `sortImports = "yes": exit code ${wrong.code}, stderr: ${wrong.err}`,
  );
  done(top);
});

// Every path under `dir`, relative to it, each file followed by its text, sorted by path.
function snapshot(dir: string, under: string, out: Mut<string[]>): void {
  let names: string[] = [];
  try {
    names = readdirSync(join(dir, under));
  } catch (e) {
    assert(false, e.message);
  }
  for (const name of names) {
    const path = under === "" ? name : `${under}/${name}`;
    let isDir = false;
    try {
      isDir = statSync(join(dir, path)).isDirectory();
    } catch (_e) {}
    if (isDir) {
      out.push(path);
      snapshot(dir, path, out);
    } else out.push(path + read(join(dir, path)));
  }
}

function snapshotOf(dir: string): string[] {
  let out: string[] = [];
  snapshot(dir, "", out);
  out.sort();
  return out;
}

test(
  "--check over a copy of the test programs changes no file, and names the ones that don't parse",
  () => {
    const top = fresh();
    const copy = join(top, "programs");
    const cp = spawnSync("cp", ["-R", join(root(), "tests", "programs"), copy]);
    assert(
      cp.status === 0,
      `cp failed: ${new TextDecoder().decode(cp.stderr)}`,
    );
    // lock.fsh is left out: the native formatter copies the documents Bun's shares, so its deeply
    // nested callbacks don't finish in a test's time.
    try {
      rmSync(join(copy, "lock.fsh"));
    } catch (e) {
      assert(false, e.message);
    }
    const before = snapshotOf(copy);
    const run = fmt(copy, ["--check", "."]);
    assert(run.code === 1, `exit code ${run.code}`);
    assert(snapshotOf(copy) === before, "a file changed");
    for (const broken of [
      "octal_escape.fsh",
      "regex.fsh",
      "type.fsh",
      "throw.fsh",
      "modules_parse_error_elsewhere/b.fsh",
    ])
      assert(
        run.err.includes(`${broken}:`),
        `stderr doesn't name ${broken}: ${run.err}`,
      );
    assert(
      run.out.split("\n").filter((l) => l !== "").length > 0,
      "no unformatted file listed",
    );
    done(top);
  },
  { timeout: 120_000 },
);

test("a large result piped out of - arrives whole", () => {
  const top = fresh();
  const dir = files(top, "big", [["big.fsh", lines(20000, false)]]);
  const expected = lines(20000, true);
  const run = spawnSync(
    "sh",
    ["-c", `cat big.fsh | "$0" fmt - | cat`, fishcPath()],
    { cwd: dir },
  );
  assert(
    run.status === 0 && run.stdout.length === expected.length,
    `exit code ${run.status ?? -1}, ${run.stdout.length} bytes for ${expected.length}`,
  );
  done(top);
});

test("a file that isn't valid UTF-8 is reported and left byte for byte as it was", () => {
  const top = fresh();
  try {
    const dir = files(top, "latin", []);
    let bytes: u8[] = new TextEncoder().encode('let a="caf');
    bytes.push(0xe9);
    for (const b of new TextEncoder().encode('"\n')) bytes.push(b);
    writeFileSync(join(dir, "s.fsh"), bytes.clone());
    const run = fmt(dir, ["s.fsh"]);
    ran(
      { code: run.code, out: "", err: run.err.trim() },
      1,
      "",
      "fishc fmt: 's.fsh' isn't valid UTF-8, so it's left as it was",
      "fmt s.fsh",
    );
    assert(readFileSync(join(dir, "s.fsh")) === bytes, "s.fsh changed");
    // Bun's test pipes the bytes read as latin1, which its spawn writes as UTF-8.
    const piped = fmt(dir, ["-"], 'let a="café"\n');
    assert(piped.code === 0, `- exits ${piped.code}: ${piped.err}`);
  } catch (e) {
    assert(false, e.message);
  }
  done(top);
});

test("the temporary file never follows or removes something already there, and hard links stay linked", () => {
  const top = fresh();
  try {
    const dir = files(top, "temps", [
      ["a.fsh", messy()],
      ["victim.txt", "precious\n"],
      ["locked.fsh", messy()],
    ]);
    for (const name of [".a.fsh.fmt-1", ".locked.fsh.fmt-1"])
      symlinkSync(join(dir, "victim.txt"), join(dir, name));
    chmodSync(join(dir, "locked.fsh"), 0o444);
    fmt(dir, ["a.fsh", "locked.fsh"]);
    same(
      [at(dir, "a.fsh"), at(dir, "victim.txt"), at(dir, "locked.fsh")].join(
        "|",
      ),
      [tidy(), "precious\n", messy()].join("|"),
      "the files",
    );
    same(
      hidden(dir).join(", "),
      ".a.fsh.fmt-1, .locked.fsh.fmt-1",
      "hidden files",
    );
    const linked = files(top, "hard", [["a.fsh", messy()]]);
    linkSync(join(linked, "a.fsh"), join(linked, "b.fsh"));
    ran(fmt(linked, ["b.fsh"]), 0, "", "", "fmt b.fsh");
    same(at(linked, "a.fsh"), tidy(), "the linked file");
    const nlink = statSync(join(linked, "a.fsh")).nlink;
    assert(nlink === 2, `a.fsh has ${nlink} links`);
  } catch (e) {
    assert(false, e.message);
  }
  done(top);
});

test("an unreadable directory is reported and the rest still formatted, and a formatter bug leaves the file and says so", () => {
  const top = fresh();
  try {
    const dir = files(top, "unreadable", [
      ["ok.fsh", messy()],
      ["locked/x.fsh", messy()],
      ["bug.fsh", "function f() { (throw x); }\n"],
    ]);
    chmodSync(join(dir, "locked"), 0o000);
    const run = fmt(dir, ["."]);
    chmodSync(join(dir, "locked"), 0o755);
    assert(run.code === 1, `exit code ${run.code}`);
    assert(
      run.err.includes("fishc fmt: can't read 'locked':"),
      `stderr: ${run.err}`,
    );
    assert(
      run.err.includes(
        "fishc fmt: 'bug.fsh' was left as it was, because of a bug in the formatter (the formatter changed the program's meaning); please report it",
      ),
      `stderr: ${run.err}`,
    );
    same(
      [at(dir, "ok.fsh"), at(dir, "bug.fsh")].join("|"),
      [tidy(), "function f() { (throw x); }\n"].join("|"),
      "the files",
    );
  } catch (e) {
    assert(false, e.message);
  }
  done(top);
});

test("a reader that goes away ends - quietly, and a file with a very long name still formats", () => {
  const top = fresh();
  const dir = files(top, "pipe", [["big.fsh", lines(20000, false)]]);
  const run = spawnSync(
    "sh",
    ["-c", `"$0" fmt - < big.fsh | head -c 100 > /dev/null`, fishcPath()],
    { cwd: dir },
  );
  same(new TextDecoder().decode(run.stderr), "", "stderr");
  const name = `${"n".repeat(240)}.fsh`;
  const long = files(top, "long", [[name, messy()]]);
  ran(fmt(long, [name]), 0, "", "", "fmt on a long name");
  same(at(long, name), tidy(), "the file");
  done(top);
});

// Whether the compiler's sources have had their one-time format, which turns the test below on.
const SOURCES_FORMATTED = true;

// Generated files, rewritten by their generators, so left as written.
const GENERATED = [
  "src/walk.fsh",
  "src/rebuild.fsh",
  "src/unquote.fsh",
  "src/ast.fsh",
  "src/casemap.fsh",
  "src/uniprops.fsh",
  "src/emoji.fsh",
  "src/unicode.fsh",
  "src/std/modules/plurals.fsh",
];

test(
  "the compiler's sources, scripts and unit tests are kept formatted",
  () => {
    if (!SOURCES_FORMATTED)
      skip(
        "src, scripts and tests/unit haven't had their one-time 'fishc fmt' yet",
      );
    let args = ["--check"];
    for (const g of GENERATED) {
      args.push("--exclude");
      args.push(g);
    }
    for (const dir of ["src", "scripts", "tests/unit"]) args.push(dir);
    ran(
      fmt(root(), args),
      0,
      "",
      "",
      "fishc fmt --check src scripts tests/unit (run 'fishc fmt src scripts tests/unit' to fix)",
    );
  },
  { timeout: 300_000 },
);

test("[fmt] width lays lines out to that column, in files and on stdin", () => {
  const top = fresh();
  const long =
    "call(alpha, bravo, charlie, delta, echo, foxtrot, golf, hotel, india, juliet, kilo);\n";
  const broken =
    "call(\n  alpha,\n  bravo,\n  charlie,\n  delta,\n  echo,\n  foxtrot,\n  golf,\n  hotel,\n  india,\n  juliet,\n  kilo,\n);\n";
  const pkg = files(top, "pkg", [
    [
      "fish.toml",
      '[package]\nname = "app"\nversion = "0.1.0"\n[fmt]\nwidth = 100\n',
    ],
    ["src/main.fsh", broken],
  ]);
  ran(fmt(pkg, []), 0, "", "", "fmt at width 100");
  same(
    at(pkg, "src/main.fsh"),
    long,
    "a call under 100 columns joined onto one line",
  );
  ran(fmt(pkg, ["-"], broken), 0, long, "", "- at width 100");
  files(top, "pkg", [
    [
      "fish.toml",
      '[package]\nname = "app"\nversion = "0.1.0"\n[fmt]\nwidth = 40\n',
    ],
  ]);
  ran(fmt(pkg, ["--check"]), 1, "src/main.fsh\n", "", "--check at width 40");
  ran(fmt(pkg, []), 0, "", "", "fmt at width 40");
  same(at(pkg, "src/main.fsh"), broken, "the call broken at 40 columns");
  const plain = files(top, "plain", [
    ["fish.toml", '[package]\nname = "app"\nversion = "0.1.0"\n'],
    ["src/main.fsh", long],
  ]);
  ran(fmt(plain, []), 0, "", "", "fmt with no width");
  same(
    at(plain, "src/main.fsh"),
    broken,
    "the call broken at the default 80 columns",
  );
  files(top, "pkg", [
    [
      "fish.toml",
      '[package]\nname = "app"\nversion = "0.1.0"\n[fmt]\nwidth = "wide"\n',
    ],
  ]);
  const wrong = fmt(pkg, ["-"], long);
  assert(
    wrong.code === 1 &&
      wrong.err.includes("[fmt] width is a whole number of columns"),
    `width = "wide": exit code ${wrong.code}, stderr: ${wrong.err}`,
  );
  done(top);
});

test("formatting a directory with no .fsh files exits 0 cleanly", () => {
  const top = fresh();
  const dir = files(top, "empty", [["README.md", "hello\n"]]);
  ran(fmt(dir, ["."]), 0, "", "", "fmt on empty directory");
  ran(fmt(dir, ["--check", "."]), 0, "", "", "fmt --check on empty directory");
  done(top);
});
