// `fishc test` run as the native fishc on small packages in a
// scratch directory. The two tests the Bun one makes in process are made through the command line:
// the test program `buildTests` writes is kept by a clang on PATH that copies what it links, and
// a test program that can't be started is one that clang removes once linked.
import {
  spawnSync,
  which,
  spawn as spawnChild,
  type ChildProcess,
} from "std:child_process";
import {
  chmodSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  writeFileSync,
} from "std:fs";
import { dirname, join } from "std:path";
import { usageOf } from "../../src/commands.fsh";
import { parseShard, shardOf, slowestFirst } from "../../src/testcache.fsh";
import { expectedErrorsIn, withoutExpected } from "../../src/tests.fsh";
import { fishcPath, read, removed, same, scratch, text } from "./support.fsh";

type Ran = { code: i64; out: string; err: string };

function shown(r: Ref<Ran>): string {
  return `code ${r.code}\nstdout:\n${r.out}\nstderr:\n${r.err}`;
}

function equal(got: Ref<Ran>, want: Ref<Ran>, what: string): void {
  assert(
    got === want,
    `${what}:\n--- expected\n${shown(want)}\n--- got\n${shown(got)}`,
  );
}

// Runs `fishc test` with `args` in the directory `cwd`, with `vars`, each `NAME=value`, set.
function fishcTest(cwd: string, args: string[], vars: string[] = []): Ran {
  const run = spawnSync("env", [...vars, fishcPath(), "test", ...args], {
    cwd,
  });
  return {
    code: run.status ?? -1,
    out: text(run.stdout),
    err: text(run.stderr),
  };
}

function write(path: string, contents: string): void {
  try {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

// A package `name` under `root` holding `files` beside its manifest.
function pkg(
  root: string,
  name: string,
  files: Ref<[string, string][]>,
): string {
  const at = join(root, name);
  write(
    join(at, "fish.toml"),
    `[package]\nname = "${name}"\nversion = "0.1.0"\n`,
  );
  for (const [path, contents] of files) write(join(at, path), contents);
  return at;
}

function mixed(): string {
  return `function main() {}
test("passes", () => {
  assert(1 + 1 === 2);
});
test("panics", () => {
  console.log("about to panic");
  const xs: i64[] = [];
  console.log(xs[3]);
});
test("asserts", () => {
  assert(2 > 3, "two isn't more than three");
});
test("throws", () => {
  throw new Error("thrown out");
});
test("awaits", async () => {
  await sleep(1);
  assert(true);
});
test("hangs", () => {
  while (true) {}
});
test("passes last", function () {
  console.log("never shown");
});
`;
}

test(
  "each test runs in its own process and is reported in order, a hung one failed after the limit",
  () => {
    const root = scratch("fish-test-");
    const got = fishcTest(pkg(root, "mixed", [["src/main.fsh", mixed()]]), []);
    same(
      got.out,
      [
        "ok src/main.fsh > passes",
        "FAIL src/main.fsh > panics",
        "about to panic",
        "panicked at src/main.fsh:8:15:",
        "index out of bounds: the len is 0 but the index is 3",
        "stack backtrace:",
        '   0: test "panics" at src/main.fsh:8:15',
        "FAIL src/main.fsh > asserts",
        "panicked at src/main.fsh:11:3:",
        "two isn't more than three",
        "stack backtrace:",
        '   0: test "asserts" at src/main.fsh:11:3',
        "FAIL src/main.fsh > throws",
        "Error: [Error: thrown out]",
        "ok src/main.fsh > awaits",
        "FAIL src/main.fsh > hangs",
        "timed out after 10s",
        "ok src/main.fsh > passes last",
        "3 passed, 4 failed",
        "",
      ].join("\n"),
      "the report",
    );
    assert(got.code === 1, `exited with ${got.code}`);
    removed(root);
  },
  { timeout: 60_000 },
);

function passing(): string {
  return `function main() {}
test("adds", () => {
  assert(1 + 1 === 2);
});
test("adds again", async () => {
  assert(2 + 2 === 4);
});
test("subtracts", () => {
  assert(2 - 1 === 1);
});
`;
}

test(
  "a package whose tests all pass exits 0",
  () => {
    const root = scratch("fish-test-");
    equal(
      fishcTest(pkg(root, "passing", [["src/main.fsh", passing()]]), []),
      {
        code: 0,
        out: "ok src/main.fsh > adds\nok src/main.fsh > adds again\nok src/main.fsh > subtracts\n3 passed, 0 failed\n",
        err: "",
      },
      "fishc test",
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "a filter runs only the tests whose name holds it, and one matching none exits 1",
  () => {
    const root = scratch("fish-test-");
    const dir = pkg(root, "filtered", [["src/main.fsh", passing()]]);
    equal(
      fishcTest(dir, ["adds"]),
      {
        code: 0,
        out: "ok src/main.fsh > adds\nok src/main.fsh > adds again\n2 passed, 0 failed\n",
        err: "",
      },
      "fishc test adds",
    );
    equal(
      fishcTest(dir, ["multiplies"]),
      {
        code: 1,
        out: "",
        err: "fishc test: no test's name contains 'multiplies'\n",
      },
      "fishc test multiplies",
    );
    const two = fishcTest(dir, ["a", "b"]);
    assert(two.code === 2, `fishc test a b exited with ${two.code}`);
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "a file runs only its own tests, a filter builds only the files it can match, and either matching nothing says so",
  () => {
    const root = scratch("fish-test-");
    const dir = pkg(root, "picked", [
      ["src/main.fsh", passing()],
      [
        "src/other.fsh",
        'export const n: i64 = 1;\ntest("other adds", () => {\n  assert(n + n === 2);\n});\n',
      ],
      [
        "src/broken.fsh",
        'test("never built", () => {\n  const n: i64 = "two";\n});\n',
      ],
      ["src/none.fsh", "export const m: i64 = 2;\n"],
    ]);
    equal(
      fishcTest(dir, ["src/other.fsh"]),
      {
        code: 0,
        out: "ok src/other.fsh > other adds\n1 passed, 0 failed\n",
        err: "",
      },
      "fishc test src/other.fsh",
    );
    equal(
      fishcTest(dir, ["subtracts"]),
      {
        code: 0,
        out: "ok src/main.fsh > subtracts\n1 passed, 0 failed\n",
        err: "",
      },
      "fishc test subtracts",
    );
    equal(
      fishcTest(dir, ["src/none.fsh"]),
      { code: 1, out: "", err: "fishc test: 'src/none.fsh' has no tests\n" },
      "fishc test src/none.fsh",
    );
    equal(
      fishcTest(dir, ["divides"]),
      {
        code: 1,
        out: "",
        err: "fishc test: no test's name contains 'divides'\n",
      },
      "fishc test divides",
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "--list names the tests a run would pick, in run order, without building them",
  () => {
    const root = scratch("fish-test-");
    const dir = pkg(root, "listing", [
      ["src/main.fsh", passing()],
      [
        "src/other.fsh",
        '/**\n * ```fsh\n * assert(1 === 1);\n * ```\n */\nexport const n: i64 = 1;\ntest.each([[1], [2]])("other %i", (k: i64) => {});\ntest.todo("other later");\n',
      ],
      [
        "src/broken.fsh",
        'test("never built", () => {\n  const n: i64 = "two";\n});\n',
      ],
    ]);
    equal(
      fishcTest(dir, ["--list"]),
      {
        code: 0,
        out: "src/broken.fsh > never built\nsrc/main.fsh > adds\nsrc/main.fsh > adds again\nsrc/main.fsh > subtracts\nsrc/other.fsh > other 1\nsrc/other.fsh > other 2\nsrc/other.fsh > other later\nsrc/other.fsh > doc example at src/other.fsh:2\n",
        err: "",
      },
      "fishc test --list",
    );
    equal(
      fishcTest(dir, ["adds", "--list"]),
      {
        code: 0,
        out: "src/main.fsh > adds\nsrc/main.fsh > adds again\n",
        err: "",
      },
      "fishc test adds --list",
    );
    equal(
      fishcTest(dir, ["src/other.fsh", "--list", "--no-doc"]),
      {
        code: 0,
        out: "src/other.fsh > other 1\nsrc/other.fsh > other 2\nsrc/other.fsh > other later\n",
        err: "",
      },
      "fishc test src/other.fsh --list --no-doc",
    );
    equal(
      fishcTest(dir, ["divides", "--list"]),
      {
        code: 1,
        out: "",
        err: "fishc test: no test's name contains 'divides'\n",
      },
      "fishc test divides --list",
    );
    const refused = fishcTest(dir, ["--list", "--release"]);
    assert(
      refused.code === 2 && refused.err.includes("--list names the tests"),
      `--list with --release is refused: ${shown(refused)}`,
    );
    write(join(dir, "src/bad.fsh"), "test(name, () => {});\n");
    const bad = fishcTest(dir, ["--list"]);
    assert(
      bad.code === 1 && bad.err.includes("src/bad.fsh:1:1"),
      `a malformed test is reported where it is: ${shown(bad)}`,
    );
    removed(root);
  },
  { timeout: 30_000 },
);

// A directory holding a clang that runs the real one, then does `then` with the path it linked,
// `$out`, when that is a test program.
function clangShim(root: string, then: string): string {
  const bin = join(root, "shim");
  try {
    mkdirSync(bin, { recursive: true });
    const clang = which("clang");
    assert(clang !== null, "no clang on PATH");
    writeFileSync(
      join(bin, "clang"),
      `#!/bin/sh\n${JSON.stringify(clang!)} "$@" || exit $?\nout=""; prev=""\nfor a in "$@"; do [ "$prev" = "-o" ] && out=$a; prev=$a; done\nif [ "$(basename "$out")" = tests ]; then ${then}; fi\n`,
    );
    chmodSync(join(bin, "clang"), 0o755);
  } catch (e) {
    assert(false, `can't make the clang shim: ${e.message}`);
  }
  return `PATH=${bin}:${process.env.PATH ?? ""}`;
}

test(
  "the test program lists its tests and runs one by its index",
  () => {
    const root = scratch("fish-test-");
    const out = join(root, "kept-tests");
    const path = clangShim(root, `cp "$out" ${JSON.stringify(out)}`);
    const ran = fishcTest(
      pkg(root, "listed", [["src/main.fsh", passing()]]),
      [],
      [path],
    );
    same(
      ran.out,
      "ok src/main.fsh > adds\nok src/main.fsh > adds again\nok src/main.fsh > subtracts\n3 passed, 0 failed\n",
      "the tests fishc test ran",
    );
    same(
      text(spawnSync(out, ["--list"]).stdout),
      "adds\nadds again\nsubtracts\n",
      "the test program's list",
    );
    const one = spawnSync(out, ["1"]).status ?? -1;
    assert(one === 0, `running test 1 exited with ${one}`);
    const nine = spawnSync(out, ["9"]).status ?? -1;
    assert(nine === 2, `running test 9 exited with ${nine}`);
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "-g -o builds the tests for a debugger and runs none, listing each picked test by the index it runs by",
  () => {
    const root = scratch("fish-test-");
    const dir = pkg(root, "debugged", [["src/main.fsh", passing()]]);
    const out = join(root, "debug-tests");
    equal(
      fishcTest(dir, ["adds", "-g", "-o", out]),
      { code: 0, out: "0 adds\n1 adds again\n", err: "" },
      "fishc test adds -g -o",
    );
    const one = spawnSync(out, ["1"]).status ?? -1;
    assert(one === 0, `running test 1 exited with ${one}`);
    const alone = fishcTest(dir, ["-g"]);
    assert(alone.code === 2, `fishc test -g exited with ${alone.code}`);
    const watched = fishcTest(dir, ["-g", "-o", out, "--watch"]);
    assert(
      watched.code === 2,
      `fishc test -g -o --watch exited with ${watched.code}`,
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "a package with no tests says so and exits 0",
  () => {
    const root = scratch("fish-test-");
    equal(
      fishcTest(
        pkg(root, "untested", [["src/main.fsh", "function main() {}\n"]]),
        [],
      ),
      { code: 0, out: "no tests found\n", err: "" },
      "fishc test",
    );
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "a compile error in a test is reported as a build reports it",
  () => {
    const root = scratch("fish-test-");
    const got = fishcTest(
      pkg(root, "broken", [
        [
          "src/main.fsh",
          'function main() {}\ntest("typed", () => {\n  const n: i64 = "two";\n});\n',
        ],
      ]),
      [],
    );
    equal(
      got,
      {
        code: 1,
        out: "",
        err: `src/main.fsh:3:18: error[E0101]: type '"two"' is not assignable to type 'i64'\n 3 |   const n: i64 = "two";\n   |                  ^^^^^\n\nhelp: run 'fishc explain E0101' to learn more about E0101\n`,
      },
      "fishc test",
    );
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "outside a package, fishc test says where it runs",
  () => {
    const root = scratch("fish-test-");
    const dir = join(root, "loose");
    try {
      mkdirSync(dir);
    } catch (e) {
      assert(false, e.message);
    }
    const got = fishcTest(dir, []);
    assert(got.code === 2, `exited with ${got.code}`);
    assert(
      got.err.includes("tests run inside a package"),
      `stderr:\n${got.err}`,
    );
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "tests in every file of the package are found and run, each reported with its file",
  () => {
    const root = scratch("fish-test-");
    const dir = pkg(root, "several", [
      [
        "src/main.fsh",
        'import { greet } from "./lib.fsh";\nfunction main() {\n  console.log(greet("you"));\n}\ntest("main greets", () => {\n  assert(greet("a") === "hello a");\n});\n',
      ],
      [
        "src/lib.fsh",
        'import { twice } from "./util/math.fsh";\nexport function greet(name: string): string {\n  return `hello ${name}`;\n}\nfunction shout(s: string): string {\n  return s.toUpperCase();\n}\ntest("lib calls its own function", () => {\n  assert(shout("a") === "A");\n});\ntest("lib calls an imported one", () => {\n  assert(twice(2) === 4);\n});\n',
      ],
      [
        "src/util/math.fsh",
        'export function twice(n: i64): i64 {\n  return n * 2;\n}\ntest("twice", () => {\n  assert(twice(3) === 6);\n});\n',
      ],
      [
        "tools/unused.fsh",
        'function main() {\n  console.log("a file nothing imports, with its own main");\n}\ntest("found anyway", () => {});\n',
      ],
      [
        "target/debug/stale.fsh",
        'test("build output", () => {\n  assert(false);\n});\n',
      ],
      [
        "node_modules/dep/index.fsh",
        'test("a dependency", () => {\n  assert(false);\n});\n',
      ],
      [".hidden/x.fsh", 'test("hidden", () => {\n  assert(false);\n});\n'],
      ["nested/fish.toml", '[package]\nname = "nested"\nversion = "0.1.0"\n'],
      [
        "nested/src/main.fsh",
        'function main() {}\ntest("a nested package", () => {\n  assert(false);\n});\n',
      ],
    ]);
    equal(
      fishcTest(dir, []),
      {
        code: 0,
        out: [
          "ok src/lib.fsh > lib calls its own function",
          "ok src/lib.fsh > lib calls an imported one",
          "ok src/main.fsh > main greets",
          "ok src/util/math.fsh > twice",
          "ok tools/unused.fsh > found anyway",
          "5 passed, 0 failed",
          "",
        ].join("\n"),
        err: "",
      },
      "fishc test",
    );
    // The package's own build still runs its main, and leaves its tests out.
    const built = spawnSync(fishcPath(), ["build"], { cwd: dir });
    assert(
      built.status === 0,
      `fishc build exited with ${built.status ?? -1}:\n${text(built.stderr)}`,
    );
    same(
      text(spawnSync(join(dir, "target", "debug", "several"), []).stdout),
      "hello you\n",
      "the package's program",
    );
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "a test name used twice in a package is refused at its second use",
  () => {
    const root = scratch("fish-test-");
    const dir = pkg(root, "twice", [
      ["src/a.fsh", 'test("same", () => {});\n'],
      ["src/b.fsh", 'function helper() {}\ntest("same", () => {});\n'],
    ]);
    const got = fishcTest(dir, []);
    assert(got.code === 1, `exited with ${got.code}`);
    same(
      got.err,
      `src/b.fsh:2:6: error[E1106]: there is already a test named 'same' in 'src/a.fsh'; give each test a name of its own\n 2 | test("same", () => {});\n   |      ^^^^^^\n\nhelp: run 'fishc explain E1106' to learn more about E1106\n`,
      "stderr",
    );
    removed(root);
  },
  { timeout: 30_000 },
);

function system(): string {
  return "declare function system(command: Ptr<u8>): i32;\nfunction main() {}\n";
}

test(
  "a child a test leaves running neither holds up its verdict nor outlives it",
  () => {
    const root = scratch("fish-test-");
    const dir = pkg(root, "children", [
      [
        "src/main.fsh",
        `${system()}test("leaves a child behind", () => {\n  unsafe { system(cString("sleep 37 &")); }\n});\ntest("waits on a child past the limit", () => {\n  unsafe { system(cString("sleep 26")); }\n});\n`,
      ],
    ]);
    const started = Date.now();
    const got = fishcTest(dir, []);
    const took = Date.now() - started;
    assert(took < 20000, `fishc test took ${took} ms`);
    same(
      got.out,
      "ok src/main.fsh > leaves a child behind\nFAIL src/main.fsh > waits on a child past the limit\ntimed out after 10s\n1 passed, 1 failed\n",
      "the report",
    );
    assert(got.code === 1, `exited with ${got.code}`);
    same(
      text(spawnSync("pgrep", ["-f", "sleep (37|26)$"]).stdout),
      "",
      "the children still running",
    );
    removed(root);
  },
  { timeout: 30_000 },
);

// Whether the test program built in `temp` is running its one test.
function spinning(temp: string): boolean {
  return (
    text(
      spawnSync("pgrep", ["-f", `${temp}/fishc-test-[^/]*/tests 0$`]).stdout,
    ).trim() !== ""
  );
}

test(
  "stopped by SIGTERM, fishc test ends its tests and removes its build",
  async () => {
    const root = scratch("fish-test-");
    const dir = pkg(root, "stopped", [
      [
        "src/main.fsh",
        'function main() {}\ntest("spins", () => {\n  while (true) {}\n});\n',
      ],
    ]);
    let temp = "";
    let child: ChildProcess | null = null;
    try {
      temp = mkdtempSync(join(root, "tmp-"));
      child = spawnChild("env", [`TMPDIR=${temp}`, fishcPath(), "test"], {
        cwd: dir,
        stdio: "ignore",
      });
    } catch (e) {
      assert(false, e.message);
    }
    for (let waited = 0; !spinning(temp) && waited < 8000; waited += 100)
      await sleep(100);
    const started = spinning(temp);
    let code: i64 = -1;
    if (child !== null) {
      child.kill("SIGTERM");
      code = await child.exited;
    }
    await sleep(100);
    const still = spinning(temp);
    if (still) spawnSync("pkill", ["-9", "-f", temp]);
    assert(started, "the test never started");
    assert(code === 143, `fishc test exited with ${code}`);
    assert(!still, "the test is still running");
    try {
      same(
        JSON.stringify(readdirSync(temp)),
        "[]",
        "what is left in the temporary directory",
      );
    } catch (e) {
      assert(false, e.message);
    }
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "a test calling its file's main reaches it",
  () => {
    const root = scratch("fish-test-");
    const dir = pkg(root, "callsmain", [
      [
        "src/main.fsh",
        'function main() {\n  console.log("hello");\n}\ntest("main runs", () => {\n  main();\n  assert(false);\n});\n',
      ],
    ]);
    same(
      fishcTest(dir, []).out,
      'FAIL src/main.fsh > main runs\nhello\npanicked at src/main.fsh:6:3:\nassertion failed: false\nstack backtrace:\n   0: test "main runs" at src/main.fsh:6:3\n0 passed, 1 failed\n',
      "the report",
    );
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "a test calling skip is reported as skipped with its reason, counted apart, and fails the run under --fail-on-skip",
  () => {
    const root = scratch("fish-test-");
    const dir = pkg(root, "skips", [
      [
        "src/main.fsh",
        'function main() {}\ntest("needs a tool", () => {\n  console.log("looking");\n  skip("no tool on PATH");\n});\ntest("runs", () => {});\ntest("prints a skip line", () => {\n  console.log("skip: not a skip");\n});\ntest("fails anyway", () => {\n  process.exit(2);\n});\n',
      ],
    ]);
    const want =
      "skip src/main.fsh > needs a tool: no tool on PATH\nok src/main.fsh > runs\nok src/main.fsh > prints a skip line\nFAIL src/main.fsh > fails anyway\nexited with 2\n2 passed, 1 failed, 1 skipped\n";
    equal(fishcTest(dir, []), { code: 1, out: want, err: "" }, "fishc test");
    const only = pkg(root, "skipsonly", [
      [
        "src/main.fsh",
        'function main() {}\ntest("needs a tool", () => {\n  skip("no tool on PATH");\n});\ntest("runs", () => {});\n',
      ],
    ]);
    equal(
      fishcTest(only, []),
      {
        code: 0,
        out: "skip src/main.fsh > needs a tool: no tool on PATH\nok src/main.fsh > runs\n1 passed, 0 failed, 1 skipped\n",
        err: "",
      },
      "a skip alone",
    );
    equal(
      fishcTest(only, ["--fail-on-skip"]),
      {
        code: 1,
        out: "skip src/main.fsh > needs a tool: no tool on PATH\nok src/main.fsh > runs\n1 passed, 0 failed, 1 skipped\n",
        err: "",
      },
      "--fail-on-skip",
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "test.skip and test.todo are reported and never run, and a test.only leaves its file's other tests skipped",
  () => {
    const root = scratch("fish-test-");
    const marked = pkg(root, "marked", [
      [
        "src/main.fsh",
        'function main() {}\ntest("runs", () => {});\ntest.skip("skipped", () => {\n  assert(false);\n});\ntest.todo("to write");\ntest("fails", () => {\n  assert(false);\n});\n',
      ],
    ]);
    const got = fishcTest(marked, ["--fail-on-skip"]);
    assert(
      got.code === 1,
      `only the failing test fails the run, a written skip not counting for --fail-on-skip: ${shown(got)}`,
    );
    assert(
      got.out.startsWith(
        "ok src/main.fsh > runs\nskip src/main.fsh > skipped\ntodo src/main.fsh > to write\nFAIL src/main.fsh > fails\n",
      ),
      `each test's line, in order:\n${shown(got)}`,
    );
    assert(
      got.out.endsWith("1 passed, 1 failed, 1 skipped, 1 todo\n"),
      `the counts:\n${shown(got)}`,
    );
    const repeated = fishcTest(marked, ["--repeat", "2"]);
    assert(
      repeated.out.includes(
        "skip src/main.fsh > skipped\ntodo src/main.fsh > to write\n",
      ),
      `a marked test is one line under --repeat:\n${shown(repeated)}`,
    );
    const focused = pkg(root, "focused", [
      [
        "src/a.fsh",
        'test("a runs", () => {});\ntest.only("a focused", () => {});\ntest.skip("a skipped", () => {});\n',
      ],
      ["src/b.fsh", 'test("b runs", () => {});\n'],
    ]);
    const ran = fishcTest(focused, []);
    assert(ran.code === 0, `the focused run passes: ${shown(ran)}`);
    for (const line of [
      "skip src/a.fsh > a runs\n",
      "ok src/a.fsh > a focused\n",
      "skip src/a.fsh > a skipped\n",
      "ok src/b.fsh > b runs\n",
      "2 passed, 0 failed, 2 skipped\n",
    ])
      assert(ran.out.includes(line), `'${line.trimEnd()}':\n${shown(ran)}`);
    removed(root);
  },
  { timeout: 60_000 },
);

// Tests that leave a block, a task and a file behind, each once checked and once marked.
function leaving(): string {
  return `import { openSync } from "std:fs";
declare function fsh_rt_alloc(size: i64): MutPtr<u8>;
function main() {}
async function forever(): Promise<void> {
  await sleep(100000);
}
async function nap(): Promise<void> {
  await sleep(1);
}
function opened() {
  try {
    openSync("fish.toml", "r");
  } catch (e) {
    assert(false, e.message);
  }
}
test("frees what it made", async () => {
  const xs = [1, 2, 3];
  await spawn(nap());
  assert(xs.length === 3);
});
test("leaks a block", () => {
  unsafe { fsh_rt_alloc(8); }
});
test("leaks a block it may", () => {
  unsafe { fsh_rt_alloc(8); }
}, { leaks: false });
test("leaves a task running", async () => {
  spawn(forever());
  await sleep(20);
});
test("leaves a task running it may", async () => {
  spawn(forever());
  await sleep(20);
}, { timeout: 5000, leaks: false });
test("leaves a file open", () => {
  opened();
});
test("leaves a file open it may", () => {
  opened();
}, { leaks: false });
`;
}

test(
  "a test leaving a block live, a task running or a file open at its end fails, unless marked leaks: false",
  () => {
    const root = scratch("fish-test-");
    const dir = pkg(root, "leaving", [["src/main.fsh", leaving()]]);
    const got = fishcTest(dir, []);
    const hint =
      "this test left the above behind at its end; free it, or give the test '{ leaks: false }' when that is expected";
    const lines = got.out.split("\n");
    same(
      lines
        .filter(
          (l) =>
            l.startsWith("ok ") ||
            l.startsWith("FAIL ") ||
            l.includes(" passed, "),
        )
        .join("\n"),
      [
        "ok src/main.fsh > frees what it made",
        "FAIL src/main.fsh > leaks a block",
        "ok src/main.fsh > leaks a block it may",
        "FAIL src/main.fsh > leaves a task running",
        "ok src/main.fsh > leaves a task running it may",
        "FAIL src/main.fsh > leaves a file open",
        "ok src/main.fsh > leaves a file open it may",
        "4 passed, 3 failed",
      ].join("\n"),
      "the verdicts",
    );
    assert(
      lines.includes("fish: leaked 1 allocations"),
      `the block:\n${got.out}`,
    );
    assert(
      lines.includes("fish: left 1 task running when main ended"),
      `the task:\n${got.out}`,
    );
    assert(
      lines.some((l) => /^fish: left 1 file open: fd \d+$/.test(l)),
      `the file:\n${got.out}`,
    );
    assert(
      lines.filter((l) => l === hint).length === 3,
      `the hint:\n${got.out}`,
    );
    assert(got.code === 1, `exited with ${got.code}`);
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "a test's leak check is taken out of its environment, so a program it runs isn't checked as the test is",
  () => {
    const root = scratch("fish-test-");
    const dir = pkg(root, "passing", [
      [
        "src/main.fsh",
        'function main() {}\ntest("sees no check asked", () => {\n  assert(process.env["FISH_LEAK_CHECK"] === undefined, "FISH_LEAK_CHECK is set");\n});\n',
      ],
    ]);
    equal(
      fishcTest(dir, []),
      {
        code: 0,
        out: "ok src/main.fsh > sees no check asked\n1 passed, 0 failed\n",
        err: "",
      },
      "fishc test",
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "a test's options are refused unless they are a timeout and leaks: false",
  () => {
    const root = scratch("fish-test-");
    const dir = pkg(root, "badoptions", [
      [
        "src/main.fsh",
        'function main() {}\ntest("a", () => {}, { leaks: "no" });\n',
      ],
    ]);
    const got = fishcTest(dir, []);
    assert(
      got.err.includes(
        "a test's options are '{ timeout: <ms>, leaks: false, release: true }'",
      ),
      `stderr:\n${got.err}`,
    );
    assert(got.code !== 0, `exited with ${got.code}`);
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "a failing test with no output is told by its exit code or signal",
  () => {
    const root = scratch("fish-test-");
    const dir = pkg(root, "silent", [
      [
        "src/main.fsh",
        `${system()}test("exits", () => {\n  process.exit(3);\n});\ntest("is killed", () => {\n  unsafe { system(cString("kill -9 $PPID")); }\n});\n`,
      ],
    ]);
    same(
      fishcTest(dir, []).out,
      "FAIL src/main.fsh > exits\nexited with 3\nFAIL src/main.fsh > is killed\nkilled by SIGKILL\n0 passed, 2 failed\n",
      "the report",
    );
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "a diagnostic names a test as the test, and --panic=abort is refused",
  () => {
    const root = scratch("fish-test-");
    const dir = pkg(root, "named", [
      [
        "src/main.fsh",
        'class Oops {}\nfunction main() {}\ntest("throws its own", () => {\n  throw new Oops();\n});\n',
      ],
    ]);
    const named = fishcTest(dir, []);
    assert(
      named.err.includes(
        "which isn't the 'Error' that the test 'throws its own' throws",
      ),
      `stderr:\n${named.err}`,
    );
    const aborting = fishcTest(dir, ["--panic=abort"]);
    assert(aborting.code === 2, `--panic=abort exited with ${aborting.code}`);
    same(aborting.err, `${usageOf("test")}\n`, "--panic=abort's stderr");
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "a test that can't be started fails rather than stalling the report",
  () => {
    const root = scratch("fish-test-");
    const path = clangShim(root, `rm -f "$out"`);
    const got = fishcTest(
      pkg(root, "missing", [
        ["src/main.fsh", 'function main() {}\ntest("missing", () => {});\n'],
      ]),
      [],
      [path],
    );
    assert(
      got.out.startsWith(
        "FAIL src/main.fsh > missing\nthe test couldn't be run:",
      ),
      `the report:\n${got.out}${got.err}`,
    );
    assert(got.code === 1, `exited with ${got.code}`);
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "a test whose name has a dot in it runs, beside a helper that can throw",
  () => {
    const root = scratch("fish-test-");
    const helper = 'function read(): string throws Error {\n  return "x";\n}\n';
    const body =
      'test("reads a.txt", () => {\n  let got = "";\n  try {\n    got = read();\n  } catch (e) {\n    assert(false, e.message);\n  }\n  assert(got === "x");\n});\n';
    equal(
      fishcTest(
        pkg(root, "dotted", [
          ["src/main.fsh", `function main() {}\n${helper}${body}`],
        ]),
        [],
      ),
      {
        code: 0,
        out: "ok src/main.fsh > reads a.txt\n1 passed, 0 failed\n",
        err: "",
      },
      "fishc test",
    );
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "fishc test --release builds the tests optimized and runs them",
  () => {
    const root = scratch("fish-test-");
    const at = pkg(root, "released", [["src/main.fsh", passing()]]);
    const plain = fishcTest(at, []);
    equal(
      fishcTest(at, ["--release"]),
      plain,
      "fishc test --release against fishc test",
    );
    assert(plain.code === 0, `fishc test exited with ${plain.code}`);
    removed(root);
  },
  { timeout: 30_000 },
);

// Properties: each run over generated inputs, a failing one shrunk to its smallest and printed with
// the seed that replays it.
function properties(): string {
  return `function main() {}
type Point = { x: i64; y: i64 };
property("reversing twice gives the array back", (xs: i64[]) => {
  let ys = xs.toReversed().toReversed();
  assert(ys.length === xs.length);
  for (let i = 0; i < xs.length; i++) assert(ys[i] === xs[i]);
});
property("points add either way round", (a: Point, b: Point, flip: boolean) => {
  const one = flip ? a.x.wrappingAdd(b.x) : b.x.wrappingAdd(a.x);
  assert(one === a.x.wrappingAdd(b.x));
});
property("strings and unions", (s: string, k: "a" | "b" | null, t: [u8, f64]) => {
  assert(s.length >= 0);
  assert(k === null || k === "a" || k === "b");
  assert(t[0] <= 255);
});
property("no number is over 50", (n: i64) => {
  assert(n <= 50, "too big");
});
`;
}

test("a property runs over generated inputs and a failure is shrunk to the smallest", () => {
  const root = scratch("fish-props-");
  try {
    const dir = pkg(root, "props", [["src/main.fsh", properties()]]);
    const got = fishcTest(dir, ["--seed", "7"]);
    assert(got.code === 1, `the run's exit code: ${shown(got)}`);
    for (const name of [
      "reversing twice gives the array back",
      "points add either way round",
      "strings and unions",
    ])
      assert(
        got.out.includes(`ok src/main.fsh > ${name}\n`),
        `'${name}' passes:\n${shown(got)}`,
      );
    assert(
      got.out.includes("FAIL src/main.fsh > no number is over 50\n"),
      `the failing property:\n${shown(got)}`,
    );
    assert(
      got.out.includes("'fishc test --seed 7' runs it again"),
      `the seed is printed:\n${shown(got)}`,
    );
    assert(
      got.out.includes("  n = 51\n"),
      `the failure shrinks to 51:\n${shown(got)}`,
    );
    // The same seed draws the same inputs.
    const again = fishcTest(dir, ["--seed", "7", "over 50"]);
    const line = (out: string) =>
      out.split("\n").find((l) => l.startsWith("property ")) ?? "";
    same(line(again.out), line(got.out), "the replay's failure");
  } finally {
    removed(root);
  }
});

test("a property's parameters need their types written, as types it can generate", () => {
  const root = scratch("fish-props-");
  try {
    const untyped = pkg(root, "untyped", [
      ["src/main.fsh", `function main() {}\nproperty("p", (n) => {});\n`],
    ]);
    assert(
      fishcTest(untyped, []).err.includes(
        "a property is written as 'property(\"name\", (x: T, ...) => { ... })'",
      ),
      "an untyped parameter",
    );
    const map = pkg(root, "map", [
      [
        "src/main.fsh",
        `function main() {}\nproperty("p", (m: Map<string, i64>) => {});\n`,
      ],
    ]);
    assert(
      fishcTest(map, []).err.includes(
        "a property's parameter can't be a 'Map<string, i64>' yet",
      ),
      "a type with no generator",
    );
  } finally {
    removed(root);
  }
});

function parameterized(): string {
  return `function main() {}
test.each([[1, 2, 3], [2, 3, 5], [2, 2, 5]])("%i + %i is %i", (a: i64, b: i64, sum: i64) => {
  assert(a + b === sum);
});
test.each(["a", "bc"])("%p has a length", (s) => {
  assert(s.length > 0);
});
test.each([{ name: "ann", age: 3 }, { name: "bo", age: 4 }])("$name is $age", ({ name, age }) => {
  assert(name.length > 1 && age > 2);
});
test.each([[1], [2, 20]])("case %# of %$ with a default", async (n: i64, m: i64 = 10) => {
  assert(m === n * 10);
}, { timeout: 5000 });
`;
}

test("test.each runs its body once per case, each case a test named from its values", () => {
  const root = scratch("fish-each-");
  try {
    const dir = pkg(root, "each", [["src/main.fsh", parameterized()]]);
    const got = fishcTest(dir, []);
    assert(got.code === 1, `the run's exit code: ${shown(got)}`);
    for (const name of [
      "1 + 2 is 3",
      "2 + 3 is 5",
      '"a" has a length',
      '"bc" has a length',
      '"ann" is 3',
      '"bo" is 4',
      "case 0 of 1 with a default",
      "case 1 of 2 with a default",
    ])
      assert(
        got.out.includes(`ok src/main.fsh > ${name}\n`),
        `'${name}' passes:\n${shown(got)}`,
      );
    assert(
      got.out.includes("FAIL src/main.fsh > 2 + 2 is 5\n"),
      `the failing case:\n${shown(got)}`,
    );
    assert(
      got.out.includes("8 passed, 1 failed\n"),
      `the counts:\n${shown(got)}`,
    );
    const listed = fishcTest(dir, ["2 + 3"]);
    assert(
      listed.out.includes("ok src/main.fsh > 2 + 3 is 5\n1 passed, 0 failed\n"),
      `a filter picks one case:\n${shown(listed)}`,
    );
  } finally {
    removed(root);
  }
});

function hooked(): string {
  return `function main() {}
const SEEN = new Lock<string[]>([]);
function note(what: string) {
  SEEN.update((l) => { l.push(what); });
}
function seen(): string {
  return SEEN.update((l) => l.join(","));
}
afterAll(() => {
  console.log("after all saw " + seen());
});
beforeEach(async () => {
  note("each");
});
beforeAll(() => {
  note("all");
});
afterEach(() => {
  note("after each");
});
test("sees what its hooks set up", () => {
  assert(seen() === "all,each");
});
test("fails with every after hook run", () => {
  note("test");
  throw new Error("boom");
});
`;
}

function brokenSetup(): string {
  return `beforeEach(() => {
  throw new Error("setup failed");
});
afterEach(() => {
  console.log("cleaned up");
});
test("never runs its body", () => {
  console.log("body ran");
});
`;
}

test(
  "hooks run around each test of their file, the after hooks even when a test or a before hook throws",
  () => {
    const root = scratch("fish-hooks-");
    try {
      const dir = pkg(root, "hooks", [
        ["src/main.fsh", hooked()],
        ["src/broken.fsh", brokenSetup()],
      ]);
      const got = fishcTest(dir, []);
      assert(got.code === 1, `the run's exit code: ${shown(got)}`);
      assert(
        got.out.includes("ok src/main.fsh > sees what its hooks set up\n"),
        `the hooks ran before the test:\n${shown(got)}`,
      );
      assert(
        got.out.includes(
          "FAIL src/main.fsh > fails with every after hook run\nafter all saw all,each,test,after each\nError: [Error: boom]\n",
        ),
        `the after hooks ran after a throw, in order:\n${shown(got)}`,
      );
      assert(
        got.out.includes(
          "FAIL src/broken.fsh > never runs its body\ncleaned up\nError: [Error: setup failed]\n",
        ),
        `a throwing before hook skips the test but not the after hooks:\n${shown(got)}`,
      );
      assert(
        !got.out.includes("body ran"),
        `the test's body didn't run:\n${shown(got)}`,
      );
      assert(
        got.out.includes("1 passed, 2 failed\n"),
        `the counts:\n${shown(got)}`,
      );
    } finally {
      removed(root);
    }
  },
  { timeout: 60_000 },
);

function grouped(): string {
  return `function main() {}
const SEEN = new Lock<string[]>([]);
function note(what: string) {
  SEEN.update((l) => { l.push(what); });
}
function seen(): string {
  return SEEN.update((l) => l.join(","));
}
beforeEach(() => {
  note("outer before");
});
afterEach(() => {
  console.log("hooks saw " + seen());
});
describe("math", () => {
  afterEach(() => {
    note("math after");
  });
  beforeEach(() => {
    note("math before");
  });
  it("adds", () => {
    note("adds");
    throw new Error("shown");
  });
  describe("deep", () => {
    test("nests", () => {});
    it.each([[1], [2]])("case %i", (n: i64) => {});
  });
});
it("stands alone", () => {
  throw new Error("alone");
});
`;
}

test("describe groups tests under its name, its hooks reaching only its own tests, outer before hooks first and inner after hooks first", () => {
  const root = scratch("fish-groups-");
  try {
    const dir = pkg(root, "groups", [["src/main.fsh", grouped()]]);
    const got = fishcTest(dir, []);
    assert(got.code === 1, `the run's exit code: ${shown(got)}`);
    assert(
      got.out.includes(
        "FAIL src/main.fsh > math adds\nhooks saw outer before,math before,adds,math after\n",
      ),
      `the group's hooks ran inside the file's:\n${shown(got)}`,
    );
    assert(
      got.out.includes("ok src/main.fsh > math deep nests\n"),
      `a nested group's test is named by both groups:\n${shown(got)}`,
    );
    assert(
      got.out.includes("ok src/main.fsh > math deep case 1\n") &&
        got.out.includes("ok src/main.fsh > math deep case 2\n"),
      `it.each inside a group:\n${shown(got)}`,
    );
    assert(
      got.out.includes(
        "FAIL src/main.fsh > stands alone\nhooks saw outer before\n",
      ),
      `a group's hooks don't reach a test outside it:\n${shown(got)}`,
    );
    assert(
      got.out.includes("3 passed, 2 failed\n"),
      `the counts:\n${shown(got)}`,
    );
  } finally {
    removed(root);
  }
});

function documentedLib(): string {
  return `/** Adds two numbers.
 *
 * \`\`\`fsh
 * console.log(add(1, 2));
 * // expect: 3
 * \`\`\`
 */
export function add(a: i64, b: i64): i64 {
  return a + b;
}

/** Wrong on purpose.
 *
 * \`\`\`fsh
 * console.log(add(2, 2));
 * // expect: 5
 * \`\`\`
 */
export function twice(a: i64): i64 {
  return add(a, a);
}
`;
}

test("the examples in doc comments run as tests, their expect lines checked, unless --no-doc", () => {
  const root = scratch("fish-doctests-");
  try {
    const dir = pkg(root, "doctests", [
      ["src/main.fsh", "function main() {}\n"],
      ["src/lib.fsh", documentedLib()],
    ]);
    const got = fishcTest(dir, []);
    assert(got.code === 1, `the run's exit code: ${shown(got)}`);
    assert(
      got.out.includes("ok src/lib.fsh > doc example at src/lib.fsh:3\n"),
      `the right example passes:\n${shown(got)}`,
    );
    assert(
      got.out.includes(
        "FAIL src/lib.fsh > doc example at src/lib.fsh:14\n--- expected\n5\n--- printed\n4\n",
      ),
      `the wrong one fails naming both:\n${shown(got)}`,
    );
    const skipped = fishcTest(dir, ["--no-doc"]);
    same(skipped.out, "no tests found\n", "--no-doc runs none");
  } finally {
    removed(root);
  }
});

test("fishc doc writes an index and a page per module, with signatures, comments and examples", () => {
  const root = scratch("fish-doc-");
  try {
    const dir = pkg(root, "site", [
      ["src/main.fsh", "function main() {}\n"],
      ["src/lib.fsh", documentedLib()],
    ]);
    const run = spawnSync(fishcPath(), ["doc"], { cwd: dir });
    assert(run.status === 0, `fishc doc: ${text(run.stderr)}`);
    same(
      text(run.stdout),
      "wrote 2 module pages and an index to build/doc\n",
      "its report",
    );
    const page = read(join(dir, "build", "doc", "src_lib.html"));
    assert(
      page.includes('id="add"') &&
        page.includes("export function add(a: i64, b: i64): i64") &&
        page.includes("<p>Adds two numbers.</p>") &&
        page.includes("console.log(add(1, 2));"),
      page,
    );
    const index = read(join(dir, "build", "doc", "index.html"));
    assert(
      index.includes('<a href="src_lib.html">src/lib.fsh</a>') &&
        index.includes('["twice","function","src_lib.html#twice"]'),
      index,
    );
  } finally {
    removed(root);
  }
});

test(
  "--show-output prints a passing test's output, each test's milliseconds and the run's",
  () => {
    const root = scratch("fish-test-");
    const dir = pkg(root, "shown", [
      [
        "src/main.fsh",
        `function main() {}
test("talks", () => {
  console.log("said on stdout");
  console.error("said on stderr");
});
test("quiet", () => {
  assert(1 + 1 === 2);
});
`,
      ],
    ]);
    const got = fishcTest(dir, ["--show-output"]);
    assert(got.code === 0, shown(got));
    const timed = got.out
      .replace(/\(\d+ ms\)/g, "(N ms)")
      .replace(/ in \d+ ms\n$/, " in N ms\n");
    same(
      timed,
      "ok src/main.fsh > talks (N ms)\nsaid on stdout\nsaid on stderr\nok src/main.fsh > quiet (N ms)\n2 passed, 0 failed in N ms\n",
      "the report",
    );
    equal(
      fishcTest(dir, ["quiet"]),
      {
        code: 0,
        out: "ok src/main.fsh > quiet\n1 passed, 0 failed\n",
        err: "",
      },
      "without --show-output",
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test("--shard slices files by stored time where known and by file otherwise, each file in exactly one shard", () => {
  const files = ["a.fsh", "b.fsh", "c.fsh", "d.fsh", "e.fsh"];
  let none = new Map<string, f64>();
  same(
    JSON.stringify([
      shardOf(files, files, 1, 2, none),
      shardOf(files, files, 2, 2, none),
    ]),
    '[["a.fsh","c.fsh","e.fsh"],["b.fsh","d.fsh"]]',
    "by file",
  );
  let times = new Map<string, f64>();
  times.set("a.fsh", 100);
  times.set("b.fsh", 10);
  times.set("c.fsh", 10);
  times.set("d.fsh", 10);
  same(
    JSON.stringify([
      shardOf(files, files, 1, 2, times),
      shardOf(files, files, 2, 2, times),
    ]),
    '[["a.fsh"],["b.fsh","c.fsh","d.fsh","e.fsh"]]',
    "by time, e.fsh at the mean",
  );
  same(
    JSON.stringify(shardOf(files, files, 6, 6, none)),
    "[]",
    "a shard past the files",
  );
  same(
    JSON.stringify([
      parseShard("2/4"),
      parseShard("0/4"),
      parseShard("5/4"),
      parseShard("2"),
      parseShard("a/b"),
    ]),
    '[{"index":2,"count":4},null,null,null,null]',
    "parsed",
  );
});

test("a run starts the tests of its slowest files first, each file's tests in order", () => {
  const keys = ["a.fsh", "a.fsh", "b.fsh", "c.fsh", "c.fsh", "d.fsh"];
  let none = new Map<string, f64>();
  same(
    JSON.stringify(slowestFirst(keys, none)),
    "[0,1,2,3,4,5]",
    "no times kept",
  );
  let times = new Map<string, f64>();
  times.set("a.fsh", 10);
  times.set("b.fsh", 5);
  times.set("c.fsh", 300);
  same(
    JSON.stringify(slowestFirst(keys, times)),
    "[3,4,5,0,1,2]",
    "by time, d.fsh at the mean",
  );
});

test(
  "fishc test --shard runs one slice of the test files and refuses a malformed one",
  () => {
    const root = scratch("fish-test-");
    const one = (n: string) => `test("${n}", () => {});\n`;
    const dir = pkg(root, "sharded", [
      ["src/main.fsh", "function main() {}\n"],
      ["src/a.fsh", one("a")],
      ["src/b.fsh", one("b")],
      ["src/c.fsh", one("c")],
    ]);
    const cache = [`FISH_CACHE_DIR=${join(root, "cache")}`];
    equal(
      fishcTest(dir, ["--shard", "1/2"], cache.clone()),
      {
        code: 0,
        out: "ok src/a.fsh > a\nok src/c.fsh > c\n2 passed, 0 failed\n",
        err: "",
      },
      "shard 1/2",
    );
    equal(
      fishcTest(dir, ["--shard", "2/2"], cache.clone()),
      { code: 0, out: "ok src/b.fsh > b\n1 passed, 0 failed\n", err: "" },
      "shard 2/2",
    );
    equal(
      fishcTest(dir, ["--shard", "4/4"], cache.clone()),
      { code: 0, out: "shard 4/4 has no test files\n", err: "" },
      "an empty shard",
    );
    const bad = fishcTest(dir, ["--shard", "3/2"], cache.clone());
    assert(
      bad.code === 2 && bad.err.includes("--shard takes <index>/<count>"),
      shown(bad),
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "fishc test --repeat runs each test n times and names one that fails only sometimes as flaky, with its count",
  () => {
    const root = scratch("fish-test-");
    const flaky = `import { existsSync, readFileSync, writeFileSync } from "node:fs";
function main() {}
test("steady", () => {});
test("sometimes", () => {
  let runs = "x";
  try {
    if (existsSync("runs.txt")) runs = readFileSync("runs.txt", "utf8") + runs;
    writeFileSync("runs.txt", runs);
  } catch (e) {
    assert(false, e.message);
  }
  assert(runs.length % 2 === 0, "an odd run");
});
test("never", () => {
  assert(false, "always");
});
`;
    const dir = pkg(root, "repeated", [["src/main.fsh", flaky]]);
    const got = fishcTest(dir, ["--repeat", "4", "--jobs", "1"]);
    assert(got.code === 1, shown(got));
    assert(
      got.out.startsWith(
        "ok src/main.fsh > steady (4 runs)\nflaky src/main.fsh > sometimes: failed 2 of 4 runs\n",
      ),
      shown(got),
    );
    assert(
      got.out.includes("an odd run") &&
        got.out.includes("FAIL src/main.fsh > never (4 runs)\n") &&
        got.out.endsWith("1 passed, 1 failed, 1 flaky\n"),
      shown(got),
    );
    const refused = fishcTest(dir, ["--repeat", "0"]);
    assert(
      refused.code === 2 &&
        refused.err.includes("--repeat takes a whole number"),
      shown(refused),
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "fishc test --failed reruns only the tests that failed last time and names one that no longer exists",
  () => {
    const root = scratch("fish-test-");
    const two =
      'function main() {}\ntest("good", () => {});\ntest("bad", () => {\n  assert(false, "bad");\n});\ntest("worse", () => {\n  assert(false, "worse");\n});\n';
    const dir = pkg(root, "rerun", [["src/main.fsh", two]]);
    const cache = [`FISH_CACHE_DIR=${join(root, "cache")}`];
    equal(
      fishcTest(dir, ["--failed"], cache.clone()),
      { code: 0, out: "no test failed in the last run\n", err: "" },
      "before any run",
    );
    assert(fishcTest(dir, [], cache.clone()).code === 1, "the first run fails");
    write(
      join(dir, "src/main.fsh"),
      'function main() {}\ntest("good", () => {});\ntest("bad", () => {});\n',
    );
    const again = fishcTest(dir, ["--failed"], cache.clone());
    equal(
      again,
      {
        code: 0,
        out: "ok src/main.fsh > bad\n1 passed, 0 failed\n",
        err: "fishc test: 'src/main.fsh > worse' failed in the last run and no longer exists\n",
      },
      "the rerun",
    );
    equal(
      fishcTest(dir, ["--failed"], cache.clone()),
      { code: 0, out: "no test failed in the last run\n", err: "" },
      "after the rerun passed",
    );
    const refused = fishcTest(dir, ["--failed", "good"], cache.clone());
    assert(
      refused.code === 2 && refused.err.includes("--failed runs every test"),
      shown(refused),
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "fishc test --sim saves its failing seed for --failed, prints the reproduce command, and clears it once fixed",
  () => {
    const root = scratch("fish-test-");
    const broken = [
      'import { enabled } from "std:sim";',
      'test("good", () => {});',
      'test("seeded race", () => {',
      '  assert(enabled(), "expected sim mode");',
      '  const seed = process.env.FISH_SIM_SEED ?? "";',
      '  assert(seed !== "7", "failed on seed 7");',
      "});",
      "",
    ].join("\n");
    const fixed = [
      'import { enabled } from "std:sim";',
      'test("good", () => {});',
      'test("seeded race", () => {',
      '  assert(enabled(), "expected sim mode");',
      '  assert(process.env.FISH_SIM_SEED === "7", "expected saved seed 7");',
      "});",
      "",
    ].join("\n");
    const dir = pkg(root, "simfailed", [["src/main.fsh", broken]]);
    const cache = [`FISH_CACHE_DIR=${join(root, "cache")}`];
    const sweep = fishcTest(
      dir,
      ["--sim", "--seed", "6", "--seeds", "3"],
      cache.clone(),
    );
    assert(sweep.code === 1, `sweep failed as expected:\n${shown(sweep)}`);
    assert(
      sweep.out.includes(
        "reproduce: fishc test --sim --seed 7 'seeded race'\n",
      ),
      `missing reproduce command:\n${shown(sweep)}`,
    );

    // The printed reproduce command reproduces the failure deterministically.
    const repro = fishcTest(
      dir,
      ["--sim", "--seed", "7", "seeded race"],
      cache.clone(),
    );
    assert(repro.code === 1, `reproduce command failed:\n${shown(repro)}`);
    assert(
      repro.out.includes("FAIL src/main.fsh > seeded race (seed 7)\n"),
      `reproduce output:\n${shown(repro)}`,
    );

    // --failed replays only the failing test with its saved seed without needing --sim or --seed.
    const rerunFail = fishcTest(dir, ["--failed"], cache.clone());
    assert(
      rerunFail.code === 1,
      `--failed rerun failed as expected:\n${shown(rerunFail)}`,
    );
    assert(
      rerunFail.out.includes("FAIL src/main.fsh > seeded race (seed 7)\n") &&
        rerunFail.out.includes(
          "reproduce: fishc test --sim --seed 7 'seeded race'\n",
        ) &&
        !rerunFail.out.includes("src/main.fsh > good"),
      `--failed rerun output:\n${shown(rerunFail)}`,
    );

    // Once fixed, --failed still runs with seed 7, passes, and clears the saved seed.
    write(join(dir, "src/main.fsh"), fixed);
    const rerunPass = fishcTest(dir, ["--failed"], cache.clone());
    equal(
      rerunPass,
      {
        code: 0,
        out: "ok src/main.fsh > seeded race (seed 7)\n1 passed, 0 failed\n",
        err: "",
      },
      "--failed after fix",
    );
    equal(
      fishcTest(dir, ["--failed"], cache.clone()),
      { code: 0, out: "no test failed in the last run\n", err: "" },
      "--failed after passing clears cache",
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "expect().toMatchSnapshot() writes a snapshot the first run, fails on a change and is rewritten by --update",
  () => {
    const root = scratch("fish-test-");
    const source = (value: string, more: string) =>
      `import { expect } from "std:test";\nfunction main() {}\ntest("shows", () => {\n  expect(${value}).toMatchSnapshot();\n${more}});\ntest("other", () => {\n  expect([1, 2]).toMatchSnapshot();\n});\n`;
    const dir = pkg(root, "snaps", [
      [
        "src/main.fsh",
        source("{ a: 1 }", '  expect("two").toMatchSnapshot();\n'),
      ],
    ]);
    const snap = join(dir, "src/__snapshots__/main.fsh.snap");
    const stored = (shows: string) =>
      `// Fish Snapshot v1\n\nexports[\`other 1\`] = \`[ 1, 2 ]\`;\n${shows}`;
    const both = stored(
      "\nexports[`shows 1`] = `{ a: 1 }`;\n\nexports[`shows 2`] = `'two'`;\n",
    );
    equal(
      fishcTest(dir, []),
      {
        code: 0,
        out: "ok src/main.fsh > shows\nok src/main.fsh > other\n2 passed, 0 failed\nsnapshots: 3 written\n",
        err: "",
      },
      "the first run",
    );
    same(read(snap), both, "the snapshot file");
    equal(
      fishcTest(dir, []),
      {
        code: 0,
        out: "ok src/main.fsh > shows\nok src/main.fsh > other\n2 passed, 0 failed\n",
        err: "",
      },
      "a run that matches",
    );
    write(
      join(dir, "src/main.fsh"),
      source("{ a: 2 }", '  expect("two").toMatchSnapshot();\n'),
    );
    const changed = fishcTest(dir, []);
    assert(
      changed.code === 1 &&
        changed.out.startsWith("FAIL src/main.fsh > shows\n") &&
        changed.out.includes(
          "snapshot 1 doesn't match the one stored; run 'fishc test --update' to store the new one\n- { a: 1 }\n+ { a: 2 }\n",
        ),
      shown(changed),
    );
    same(read(snap), both, "a failed match leaves the file");
    equal(
      fishcTest(dir, ["--update", "shows"]),
      {
        code: 0,
        out: "ok src/main.fsh > shows\n1 passed, 0 failed\nsnapshots: 1 updated\n",
        err: "",
      },
      "--update",
    );
    same(
      read(snap),
      stored(
        "\nexports[`shows 1`] = `{ a: 2 }`;\n\nexports[`shows 2`] = `'two'`;\n",
      ),
      "the updated file, the test not run kept",
    );
    write(join(dir, "src/main.fsh"), source("{ a: 2 }", ""));
    equal(
      fishcTest(dir, ["-u"]),
      {
        code: 0,
        out: "ok src/main.fsh > shows\nok src/main.fsh > other\n2 passed, 0 failed\nsnapshots: 1 removed\n",
        err: "",
      },
      "-u dropping a snapshot no longer made",
    );
    same(
      read(snap),
      stored("\nexports[`shows 1`] = `{ a: 2 }`;\n"),
      "the file after the drop",
    );
    removed(root);
  },
  { timeout: 90_000 },
);

test("a fish-expect-error comment expects an error on the line after it, which a build writes as spaces", () => {
  const text =
    'a\n// fish-expect-error E0101\nconst n: i64 = "no";\nb // fish-expect-error E0105, more\nc\n// fish-expect-error\n';
  const found = expectedErrorsIn(text);
  assert(found.length === 2, `${found.length} comments`);
  same(found[0]!.code, "E0101", "the first code");
  same(
    text.slice(found[0]!.line.start as i64, found[0]!.line.end as i64),
    'const n: i64 = "no";',
    "the first line",
  );
  same(found[1]!.code, "E0105", "the second code");
  same(
    text.slice(found[1]!.line.start as i64, found[1]!.line.end as i64),
    "c",
    "the second line",
  );
  const blank = withoutExpected(text, found);
  same(
    blank,
    "a\n// fish-expect-error E0101\n" +
      " ".repeat(20) +
      "\nb // fish-expect-error E0105, more\n \n// fish-expect-error\n",
    "both lines blank",
  );
  same(
    withoutExpected(text, found, 0),
    text.replace("\nc\n", "\n \n"),
    "the first line kept",
  );
  assert(
    expectedErrorsIn("// fish-expect-error E0101").length === 0,
    "a comment with no line after it expects nothing",
  );
  assert(
    expectedErrorsIn(
      'const s = "// fish-expect-error E0101";\nx\n`${"}"} // fish-expect-error E0101`;\ny\n',
    ).length === 0,
    "a comment's text inside a string or template expects nothing",
  );
});

test(
  "fishc test checks each fish-expect-error comment and expectType apart from the tests",
  () => {
    const root = scratch("fish-test-");
    const source = `function main() {}
type Point = { x: i64; y: i64 };
test("types", () => {
  expectType<Equal<Point, { y: i64; x: i64 }>>();
  // fish-expect-error E0101
  const n: i64 = "no";
});
// fish-expect-error E0101
const fine: i64 = 1;
// fish-expect-error E0105
const wrong: i64 = "x";
// fish-expect-error nothing
const other: i64 = 2;
`;
    const got = fishcTest(
      pkg(root, "expecting", [["src/main.fsh", source]]),
      [],
    );
    assert(got.code === 1, shown(got));
    assert(
      got.out.includes("ok src/main.fsh > fish-expect-error E0101 (line 6)\n"),
      shown(got),
    );
    assert(
      got.out.includes(
        "FAIL src/main.fsh > fish-expect-error E0101 (line 9)\n",
      ) &&
        got.out.includes(
          "error[E1122]: the error E0101 this '// fish-expect-error' comment expects on the line after it doesn't happen",
        ),
      shown(got),
    );
    assert(
      got.out.includes(
        "FAIL src/main.fsh > fish-expect-error E0105 (line 11)\n",
      ) &&
        got.out.includes(
          "expects E0105, but the program's first error is E0101: src/main.fsh:11:",
        ),
      shown(got),
    );
    assert(
      got.out.includes(
        "FAIL src/main.fsh > fish-expect-error nothing (line 13)\n",
      ) && got.out.includes("not 'nothing'"),
      shown(got),
    );
    assert(
      got.out.includes("1 expected errors happened, 3 failed\n") &&
        got.out.includes("ok src/main.fsh > types\n1 passed, 0 failed\n"),
      shown(got),
    );
    const held = fishcTest(
      pkg(root, "held", [
        [
          "src/main.fsh",
          "function main() {}\nexport function check() {\n  // fish-expect-error E1121\n  expectType<Equal<i64, string>>();\n}\n",
        ],
      ]),
      [],
    );
    assert(
      held.code === 0 &&
        held.out ===
          "ok src/main.fsh > fish-expect-error E1121 (line 4)\n1 expected errors happened, 0 failed\n",
      shown(held),
    );
    removed(root);
  },
  { timeout: 120_000 },
);

test(
  "--bail stops at the first failing test reported, counting those it never ran",
  () => {
    const root = scratch("fish-test-");
    const dir = pkg(root, "bails", [
      [
        "src/main.fsh",
        'function main() {}\ntest("a", () => {});\ntest("b", () => {\n  process.exit(2);\n});\ntest("c", () => {});\ntest("d", () => {});\n',
      ],
    ]);
    equal(
      fishcTest(dir, ["--bail"]),
      {
        code: 1,
        out: "ok src/main.fsh > a\nFAIL src/main.fsh > b\nexited with 2\n1 passed, 1 failed, 2 not run\n",
        err: "",
      },
      "--bail",
    );
    equal(
      fishcTest(dir, ["--bail", "--jobs", "1"]),
      {
        code: 1,
        out: "ok src/main.fsh > a\nFAIL src/main.fsh > b\nexited with 2\n1 passed, 1 failed, 2 not run\n",
        err: "",
      },
      "--bail --jobs 1",
    );
    equal(
      fishcTest(dir, ["c"]),
      { code: 0, out: "ok src/main.fsh > c\n1 passed, 0 failed\n", err: "" },
      "nothing failing to stop at",
    );
    const refused = fishcTest(dir, ["--bail", "--update"]);
    assert(
      refused.code === 2 &&
        refused.err.includes("--bail stops before every test has run"),
      shown(refused),
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "--shuffle runs and reports the tests in a seeded order, printing the seed, and --seed repeats it",
  () => {
    const root = scratch("fish-test-");
    const dir = pkg(root, "shuffles", [
      [
        "src/main.fsh",
        'function main() {}\ntest("a", () => {});\ntest("b", () => {});\ntest("c", () => {});\ntest("d", () => {});\n',
      ],
    ]);
    const want =
      "shuffled with seed 7\nok src/main.fsh > b\nok src/main.fsh > c\nok src/main.fsh > a\nok src/main.fsh > d\n4 passed, 0 failed\n";
    equal(
      fishcTest(dir, ["--shuffle", "--seed", "7"]),
      { code: 0, out: want, err: "" },
      "--shuffle --seed 7",
    );
    equal(
      fishcTest(dir, ["--shuffle", "--seed", "7", "--jobs", "1"]),
      { code: 0, out: want, err: "" },
      "the same seed, one at a time",
    );
    const drawn = fishcTest(dir, ["--shuffle"]);
    const seed = /^shuffled with seed (\d+)\n/.exec(drawn.out);
    assert(drawn.code === 0 && seed !== null, shown(drawn));
    same(
      fishcTest(dir, ["--shuffle", "--seed", seed![1]]).out,
      drawn.out,
      "a drawn seed given back",
    );
    removed(root);
  },
  { timeout: 60_000 },
);

// Tests whose unsafe code is wrong in each way --check-unsafe finds, one of them right, and one
// calling C, which the interpreter can't run.
function unsafeTests(): string {
  return `declare function abs(x: i32): i32;
function main() {}
function dangling(): Ptr<i64> {
  const x = 7;
  return ptrOf(x);
}
function other(): i64 {
  const y = 8;
  return y;
}
test("sums in bounds", () => {
  const xs = [10, 20, 30, 40];
  const p = ptrOf(xs[0]);
  let total = 0;
  for (let i = 0; i < 4; i++) total += unsafe { p.offset(i).read() };
  assert(total === 100);
  const a = unsafe { p as usize };
  const q = unsafe { (a + 8) as Ptr<i64> };
  assert(unsafe { q.read() } === 20);
  assert(q === ptrOf(xs[1]));
});
test("reads past the end", () => {
  const xs = [10, 20];
  const p = ptrOf(xs[0]);
  assert(unsafe { p.offset(2).read() } !== 0);
});
test("offsets past the end", () => {
  const x = 5;
  const p = ptrOf(x);
  assert(!unsafe { p.offset(2).isNull() });
});
test("reads a returned call's local", () => {
  const p = dangling();
  assert(other() === 8);
  assert(unsafe { p.read() } === 7);
});
test("writes into an array after it grew", () => {
  let xs = [1, 2];
  const p = mutPtrOf(xs[1]);
  xs.push(3);
  unsafe { p.write(9); }
});
test("reads a misaligned address", () => {
  const xs = [1, 2];
  const a = unsafe { ptrOf(xs[0]) as usize };
  const p = unsafe { (a + 1) as Ptr<i64> };
  assert(unsafe { p.read() } !== 0);
});
test("reads null", () => {
  const p = unsafe { nullPtr<i64>() };
  assert(unsafe { p.read() } !== 0);
});
test("calls C", () => {
  assert(unsafe { abs(-5) } === 5);
});
`;
}

test(
  "--check-unsafe runs unsafe code in the interpreter, failing a test at its out-of-bounds access, use after free, misaligned or null pointer, and names the tests it couldn't check",
  () => {
    const root = scratch("fish-test-");
    const dir = pkg(root, "unsafe", [["src/main.fsh", unsafeTests()]]);
    const got = fishcTest(dir, ["--check-unsafe"]);
    assert(got.code === 1, shown(got));
    const wanted: [string, string][] = [
      [
        "reads past the end",
        "undefined behavior: out-of-bounds access: element 2 of an allocation of 2",
      ],
      [
        "offsets past the end",
        "undefined behavior: out-of-bounds pointer arithmetic: offset 2 from element 0 of an allocation of 1",
      ],
      [
        "reads a returned call's local",
        "undefined behavior: use after free: the pointer points at a local of a call that has returned",
      ],
      [
        "writes into an array after it grew",
        "undefined behavior: use after free: the array the pointer points into grew, shrank or was replaced",
      ],
      [
        "reads a misaligned address",
        "undefined behavior: misaligned pointer: byte 1 of its allocation, for a value aligned to 8 bytes",
      ],
      ["reads null", "undefined behavior: null pointer dereference"],
    ];
    for (const [name, message] of wanted) {
      const at = got.out.indexOf(`FAIL src/main.fsh > ${name} (interpreted)\n`);
      assert(
        at >= 0 && got.out.indexOf(message, at) > at,
        `${name}:\n${shown(got)}`,
      );
    }
    assert(
      got.out.includes("ok src/main.fsh > sums in bounds (interpreted)\n") &&
        got.out.includes("ok src/main.fsh > calls C (native)\n") &&
        got.out.endsWith("2 passed, 6 failed\n"),
      shown(got),
    );
    assert(
      got.err.includes(
        "not checked: calls C runs natively, as the C function 'abs' can't run while compiling",
      ),
      shown(got),
    );
    const both = fishcTest(dir, ["--check-unsafe", "--interpret"]);
    assert(both.code !== 0 && both.err.includes(usageOf("test")), shown(both));
    removed(root);
  },
  { timeout: 60_000 },
);

// A package whose test prints the machine it ran on and passes, and one that fails.
function anywhere(root: string): string {
  return pkg(root, "anywhere", [
    [
      "src/main.fsh",
      'function main() {}\ntest("runs there", () => {\n  console.log(process.platform, process.arch);\n});\ntest("fails there", () => {\n  assert(1 > 2, "one isn\'t more than two");\n});\n',
    ],
  ]);
}

test(
  "--target is refused where its tests can't run, and --sysroot without it",
  () => {
    const root = scratch("fish-test-");
    const dir = anywhere(root);
    for (const t of ["wasm32-wasip1", "x86_64-w64-windows-gnu", "lambda"]) {
      const r = fishcTest(dir, ["--target", t]);
      assert(
        r.code !== 0 &&
          r.err.includes(
            "fishc test: --target runs tests built for macOS or Linux",
          ),
        `${t}: ${shown(r)}`,
      );
    }
    const both = fishcTest(dir, [
      "--target",
      "x86_64-unknown-linux-gnu",
      "--interpret",
    ]);
    assert(
      both.code !== 0 &&
        both.err.includes(
          "can't be given with -g, --watch, --interpret or --coverage",
        ),
      shown(both),
    );
    const alone = fishcTest(dir, ["--sysroot", "/s"]);
    assert(
      alone.code !== 0 &&
        alone.err.includes(
          "--sysroot names the libraries a --target build links against",
        ),
      shown(alone),
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "--target x86_64-apple-darwin runs the tests under Rosetta on Apple silicon",
  () => {
    if (
      process.platform !== "darwin" ||
      process.arch !== "arm64" ||
      spawnSync("arch", ["-x86_64", "/usr/bin/true"]).status !== 0
    ) {
      skip("needs a Mac on Apple silicon with Rosetta");
      return;
    }
    const root = scratch("fish-test-");
    const dir = anywhere(root);
    const r = fishcTest(dir, [
      "--target",
      "x86_64-apple-darwin",
      "--show-output",
      "runs there",
    ]);
    assert(
      r.code === 0 &&
        r.out.includes("\ndarwin x64\n") &&
        r.out.includes("1 passed, 0 failed"),
      shown(r),
    );
    removed(root);
  },
  { timeout: 120_000 },
);

// With a Linux sysroot named in FISH_TEST_SYSROOT_ARM64 or FISH_TEST_SYSROOT_AMD64, the tests are
// built for that Linux target and run in Docker; without one, or without Docker, the case skips.
function linuxTests(arch: string, cpu: string): void {
  const sysroot =
    arch === "arm64"
      ? process.env.FISH_TEST_SYSROOT_ARM64
      : process.env.FISH_TEST_SYSROOT_AMD64;
  const triple = `${cpu}-unknown-linux-gnu`;
  if (
    sysroot === undefined ||
    sysroot === "" ||
    spawnSync("docker", ["info"]).status !== 0
  ) {
    skip(
      `testing for ${triple} needs FISH_TEST_SYSROOT_${arch.toUpperCase()} and Docker`,
    );
    return;
  }
  const root = scratch("fish-test-");
  const dir = anywhere(root);
  const r = fishcTest(dir, [
    "--target",
    triple,
    "--sysroot",
    sysroot!,
    "--show-output",
  ]);
  assert(
    r.code === 1 &&
      r.out.includes("ok src/main.fsh > runs there") &&
      r.out.includes(`\nlinux ${arch === "amd64" ? "x64" : "arm64"}\n`) &&
      r.out.includes("FAIL src/main.fsh > fails there") &&
      r.out.includes("one isn't more than two") &&
      r.out.includes("1 passed, 1 failed"),
    shown(r),
  );
  removed(root);
}

test(
  "--target runs aarch64 Linux tests in Docker",
  () => {
    linuxTests("arm64", "aarch64");
  },
  { timeout: 300_000 },
);

test(
  "--target runs x86_64 Linux tests in Docker",
  () => {
    linuxTests("amd64", "x86_64");
  },
  { timeout: 300_000 },
);

test(
  "--reporter junit and json write one report on stdout in place of the lines and counts",
  () => {
    const root = scratch("fish-test-");
    const dir = pkg(root, "reports", [
      [
        "src/main.fsh",
        'function main() {}\ntest("passes", () => {});\ntest("fails", () => {\n  console.log("oops & <more>");\n  process.exit(2);\n});\ntest("needs a tool", () => {\n  skip("no tool");\n});\ntest.todo("to write");\n',
      ],
    ]);
    const junit = fishcTest(dir, ["--reporter", "junit"]);
    assert(junit.code === 1, `the failing test fails the run: ${shown(junit)}`);
    assert(
      junit.out.startsWith(
        '<?xml version="1.0" encoding="UTF-8"?>\n<testsuites name="fishc test" tests="4" failures="1" errors="0" skipped="2" ',
      ),
      `the totals:\n${shown(junit)}`,
    );
    for (const part of [
      '<testsuite name="src/main.fsh" tests="4" failures="1" errors="0" skipped="2" ',
      '<testcase name="passes" classname="src/main.fsh" ',
      '<failure message="failed">oops &amp; &lt;more&gt;\n',
      '<skipped message="no tool"/>',
      '<skipped message="todo"/>',
    ])
      assert(junit.out.includes(part), `'${part}':\n${shown(junit)}`);
    assert(
      junit.out.endsWith("</testsuites>\n") && !junit.out.includes("0 passed"),
      `only the report:\n${shown(junit)}`,
    );
    const json = fishcTest(dir, ["--reporter", "json"]);
    assert(json.code === 1, `the failing test fails the run: ${shown(json)}`);
    assert(
      json.out.startsWith(
        '{"version":1,"passed":1,"failed":1,"flaky":0,"skipped":1,"todo":1,"durationMs":',
      ),
      `the counts:\n${shown(json)}`,
    );
    assert(
      json.out.includes('"name":"needs a tool","status":"skipped",') &&
        json.out.includes('"reason":"no tool"') &&
        json.out.includes('"output":"oops & <more>\\n"'),
      `each test:\n${shown(json)}`,
    );
    const empty = pkg(root, "empty", [
      ["src/main.fsh", "function main() {}\n"],
    ]);
    equal(
      fishcTest(empty, ["--reporter", "json"]),
      {
        code: 0,
        out: '{"version":1,"passed":0,"failed":0,"flaky":0,"skipped":0,"todo":0,"durationMs":0,"tests":[]}\n',
        err: "no tests found\n",
      },
      "a run with no tests",
    );
    const wrong = fishcTest(dir, ["--reporter", "tap"]);
    assert(
      wrong.code !== 0 &&
        wrong.err.includes("--reporter is 'junit', 'json' or 'github', not 'tap'"),
      `an unknown reporter:\n${shown(wrong)}`,
    );
    const covered = fishcTest(dir, ["--reporter", "json", "--coverage"]);
    assert(
      covered.code !== 0 &&
        covered.err.includes("can't be given with --watch or --coverage"),
      `--coverage with a reporter:\n${shown(covered)}`,
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "--timeout and --jobs validate their arguments and enforce their limits",
  () => {
    const root = scratch("fish-test-opts-");
    const dir = pkg(root, "opts", [
      [
        "src/main.fsh",
        `function main() {}
test("fast one", () => { assert(1 + 1 === 2); });
test("fast two", () => { assert(2 + 2 === 4); });
test("slow one", async () => { await sleep(3000); });
`,
      ],
    ]);
    for (const bad of ["0", "-5", "abc"]) {
      const t = fishcTest(dir, [`--timeout=${bad}`]);
      assert(
        t.code === 2 &&
          t.err.includes(
            "--timeout takes a whole number of milliseconds above 0",
          ),
        `--timeout=${bad}:\n${shown(t)}`,
      );
      const j = fishcTest(dir, [`--jobs=${bad}`]);
      assert(
        j.code === 2 &&
          j.err.includes("--jobs takes a whole number of tests above 0"),
        `--jobs=${bad}:\n${shown(j)}`,
      );
    }
    const parallel = fishcTest(dir, ["fast", "--jobs", "2"]);
    equal(
      parallel,
      {
        code: 0,
        out: "ok src/main.fsh > fast one\nok src/main.fsh > fast two\n2 passed, 0 failed\n",
        err: "",
      },
      "--jobs 2",
    );
    const timed = fishcTest(dir, ["slow", "--timeout", "200"]);
    assert(
      timed.code === 1 && timed.out.includes("FAIL src/main.fsh > slow one"),
      `--timeout 200 should fail slow test:\n${shown(timed)}`,
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "per-test options reject invalid timeout bounds, wrong types, empty objects, duplicates, and unknown keys",
  () => {
    const root = scratch("fish-test-peropt-");
    const cases: [string, string][] = [
      ["zero", 'test("z", () => {}, { timeout: 0 });\n'],
      ["over-max", 'test("m", () => {}, { timeout: 86400001 });\n'],
      ["str-timeout", 'test("s", () => {}, { timeout: "100" });\n'],
      ["extra-key", 'test("e", () => {}, { timeout: 1000, extra: true });\n'],
      ["empty-obj", 'test("o", () => {}, {});\n'],
      ["bad-leaks", 'test("l", () => {}, { leaks: "no" });\n'],
      [
        "dup-key",
        'test("d", () => {}, { timeout: 1000, timeout: 2000 });\n',
      ],
    ];
    for (const [name, src] of cases) {
      const dir = pkg(root, name, [["src/main.fsh", src]]);
      const got = fishcTest(dir, []);
      assert(
        got.code === 1 && got.err.includes("error[E1106]"),
        `invalid option '${name}' should fail with E1106:\n${shown(got)}`,
      );
    }
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "bun:test imports resolve to Fish's test runner and expect",
  () => {
    const root = scratch("fish-test-bun-");
    const dir = pkg(root, "buntest", [
      [
        "src/math.test.fsh",
        `import {
  test,
  it,
  describe,
  expect,
  beforeAll,
  beforeEach,
  afterEach,
  afterAll,
} from "bun:test";

const log = new Lock<string[]>([]);

describe("math", () => {
  beforeAll(() => {
    log.update((xs) => {
      xs.push("beforeAll");
    });
  });
  beforeEach(() => {
    log.update((xs) => {
      xs.push("beforeEach");
    });
  });
  afterEach(() => {
    log.update((xs) => {
      xs.push("afterEach");
    });
  });
  afterAll(() => {
    log.update((xs) => {
      xs.push("afterAll");
    });
  });

  test("adds", () => {
    expect(1 + 2).toBe(3);
    expect(log.update((xs) => xs.clone())).toEqual(["beforeAll", "beforeEach"]);
  });

  it("checks arrays", () => {
    expect([1, 2, 3]).toContain(2);
    expect([1, 2]).not.toEqual([1, 3]);
  });

  test.skip("skipped", () => {
    expect(1).toBe(2);
  });

  test.each([
    [2, 3, 5],
    [4, 5, 9],
  ])("%d + %d = %d", (a: i64, b: i64, sum: i64) => {
    expect(a + b).toBe(sum);
  });
});

test("async test", async () => {
  await sleep(1);
  expect("ok").toBe("ok");
});

function main() {}
`,
      ],
    ]);
    const checked = spawnSync(fishcPath(), ["check", "src/math.test.fsh"], {
      cwd: dir,
    });
    same(String(checked.status ?? -1), "0", `fishc check:\n${text(checked.stderr)}`);
    same(text(checked.stderr), "", "fishc check emits no warnings");
    const ran = fishcTest(dir, []);
    equal(
      ran,
      {
        code: 0,
        out:
          "ok src/math.test.fsh > math adds\n" +
          "ok src/math.test.fsh > math checks arrays\n" +
          "skip src/math.test.fsh > math skipped\n" +
          "ok src/math.test.fsh > math 2 + 3 = 5\n" +
          "ok src/math.test.fsh > math 4 + 5 = 9\n" +
          "ok src/math.test.fsh > async test\n" +
          "5 passed, 0 failed, 1 skipped\n",
        err: "",
      },
      "bun:test suite",
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "node:test imports resolve to Fish's test runner",
  () => {
    const root = scratch("fish-test-node-");
    const dir = pkg(root, "nodetest", [
      [
        "src/math.test.fsh",
        `import {
  test,
  it,
  describe,
  suite,
  before,
  after,
  beforeEach,
  afterEach,
} from "node:test";
import assert from "node:assert";

const log = new Lock<string[]>([]);

describe("math", () => {
  before(() => {
    log.update((xs) => {
      xs.push("before");
    });
  });
  beforeEach(() => {
    log.update((xs) => {
      xs.push("beforeEach");
    });
  });
  afterEach(() => {
    log.update((xs) => {
      xs.push("afterEach");
    });
  });
  after(() => {
    log.update((xs) => {
      xs.push("after");
    });
  });

  test("adds", () => {
    assert.strictEqual(1 + 2, 3);
    assert.deepStrictEqual(log.update((xs) => xs.clone()), ["before", "beforeEach"]);
  });

  it("subtracts", () => {
    assert.strictEqual(5 - 2, 3);
  });

  test.skip("skipped", () => {
    assert.strictEqual(1, 2);
  });

  test.each([
    [2, 3, 5],
    [4, 5, 9],
  ])("%d + %d = %d", (a: i64, b: i64, sum: i64) => {
    assert.strictEqual(a + b, sum);
  });
});

suite("extra", () => {
  it("multiplies", () => {
    assert.strictEqual(2 * 3, 6);
  });
});

test("async test", async () => {
  await sleep(1);
  assert.strictEqual("ok", "ok");
});

function main() {}
`,
      ],
      [
        "src/default.test.fsh",
        `import test from "node:test";
import assert from "node:assert";

test("default import", () => {
  assert.strictEqual(2 + 2, 4);
});

function main() {}
`,
      ],
    ]);
    for (const file of ["src/math.test.fsh", "src/default.test.fsh"]) {
      const checked = spawnSync(fishcPath(), ["check", file], { cwd: dir });
      same(String(checked.status ?? -1), "0", `fishc check ${file}:\n${text(checked.stderr)}`);
      same(text(checked.stderr), "", `fishc check ${file} emits no warnings`);
    }
    const ran = fishcTest(dir, []);
    equal(
      ran,
      {
        code: 0,
        out:
          "ok src/default.test.fsh > default import\n" +
          "ok src/math.test.fsh > math adds\n" +
          "ok src/math.test.fsh > math subtracts\n" +
          "skip src/math.test.fsh > math skipped\n" +
          "ok src/math.test.fsh > math 2 + 3 = 5\n" +
          "ok src/math.test.fsh > math 4 + 5 = 9\n" +
          "ok src/math.test.fsh > extra multiplies\n" +
          "ok src/math.test.fsh > async test\n" +
          "7 passed, 0 failed, 1 skipped\n",
        err: "",
      },
      "node:test suite",
    );
    removed(root);
  },
  { timeout: 60_000 },
);
