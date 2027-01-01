// The `fishc` commands, run as the native fishc. Each test makes its own
// directory and removes it at its end. `indented` alone is called in process, with Node's
// `JSON.stringify` as its reference.
import { spawnSync } from "std:child_process";
import { existsSync, mkdirSync, statSync, writeFileSync } from "std:fs";
import { dirname, join } from "std:path";
import { indented } from "../../src/main.fsh";
import { explain } from "../../src/codes.fsh";
import {
  COMMANDS,
  completionScript,
  flagsOf,
  helpOf,
  overview,
  usageOf,
  VERSION,
} from "../../src/commands.fsh";
import {
  fishcPath,
  ran,
  ranFor,
  read,
  reference,
  removed,
  same,
  scratch,
  text,
  write,
  type Ran,
} from "./support.fsh";

// Runs the native fishc with `args` in `cwd`, without the variables that decide whether output is
// coloured, and with `vars`, each `NAME=value`, set.
function fishcIn(cwd: string, args: string[], vars: string[] = []): Ran {
  const run = spawnSync(
    "env",
    ["-u", "FORCE_COLOR", "-u", "NO_COLOR", ...vars, fishcPath(), ...args],
    { cwd },
  );
  return {
    code: run.status ?? -1,
    out: text(run.stdout),
    err: text(run.stderr),
  };
}

// A directory under `root` holding `files`.
function dir(
  root: string,
  name: string,
  files: [string, string][] = [],
): string {
  const at = join(root, name);
  try {
    for (const [path, contents] of files) {
      mkdirSync(dirname(join(at, path)), { recursive: true });
      writeFileSync(join(at, path), contents);
    }
    mkdirSync(at, { recursive: true });
  } catch (e) {
    assert(false, `can't make ${at}: ${e.message}`);
  }
  return at;
}

function ranOut(file: string): string {
  return text(spawnSync(file, []).stdout);
}

function firstLine(s: string): string {
  return s.split("\n")[0];
}

test(
  "fishc build with no file builds the package around the working directory into target",
  () => {
    const root = scratch("fish-cli-");
    const p = dir(root, "app", [
      ["fish.toml", `[package]\nname = "app"\nversion = "0.1.0"\n`],
      ["src/main.fsh", `function main() { console.log("from app"); }\n`],
    ]);
    ran(fishcIn(p, ["build"]), 0, "", "", "fishc build");
    same(
      ranOut(join(p, "target", "debug", "app")),
      "from app\n",
      "the debug build",
    );
    assert(
      fishcIn(join(p, "src"), ["build", "--release"]).code === 0,
      "the release build failed",
    );
    same(
      ranOut(join(p, "target", "release", "app")),
      "from app\n",
      "the release build",
    );
    assert(
      fishcIn(p, ["build", "-o", "elsewhere"]).code === 0,
      "the -o build failed",
    );
    same(ranOut(join(p, "elsewhere")), "from app\n", "the -o build");
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "the same package built from two directories, dev and release, is byte-identical",
  () => {
    const root = scratch("fish-cli-");
    const files: [string, string][] = [
      ["fish.toml", `[package]\nname = "app"\nversion = "0.1.0"\n`],
      ["src/main.fsh", `function main() { console.log("same"); }\n`],
    ];
    const one = dir(root, "one", files.clone());
    const two = dir(root, "two", files);
    for (const flags of [["build"], ["build", "--release"]]) {
      ran(fishcIn(one, flags.clone()), 0, "", "", `${flags.join(" ")} in one`);
      ran(fishcIn(two, flags.clone()), 0, "", "", `${flags.join(" ")} in two`);
      const kind = flags.length === 1 ? "debug" : "release";
      const cmp = spawnSync("cmp", [
        join(one, "target", kind, "app"),
        join(two, "target", kind, "app"),
      ]);
      assert(
        cmp.status === 0,
        `the ${kind} binaries differ: ${text(cmp.stdout)}`,
      );
    }
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "a package's entry and its errors are found through the manifest",
  () => {
    const root = scratch("fish-cli-");
    const p = dir(root, "entry", [
      [
        "fish.toml",
        `[package]\nname = "entry"\nversion = "1.0.0"\nentry = "app/start.fsh"\n`,
      ],
      ["app/start.fsh", `function main() { const x: i64 = "no"; }\n`],
    ]);
    const bad = fishcIn(p, ["build"]);
    assert(bad.code === 1, `exited with ${bad.code}`);
    same(
      firstLine(bad.err),
      `app/start.fsh:1:34: error[E0101]: type '"no"' is not assignable to type 'i64'`,
      "the entry's error",
    );
    const gone = dir(root, "gone", [
      [
        "fish.toml",
        `[package]\nname = "gone"\nversion = "1.0.0"\nentry = "src/app.fsh"\n`,
      ],
    ]);
    same(
      firstLine(fishcIn(gone, ["build"]).err),
      `fish.toml:4:9: error[E0905]: the entry 'src/app.fsh' doesn't exist; create it, or name another with entry = "..."`,
      "a missing entry",
    );
    const typo = dir(root, "typo", [
      ["fish.toml", `[package]\nname = "typo"\nverison = "1.0.0"\n`],
    ]);
    same(
      firstLine(fishcIn(typo, ["build"]).err),
      "fish.toml:3:1: error[E0905]: [package] has no key 'verison'; it has name, version, entry, lib, edition, capabilities, include, exclude, unstable, toolchain, description, license, repository, authors, links",
      "a misspelled key",
    );
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "fishc build with no file and no package says how to make one",
  () => {
    const root = scratch("fish-cli-");
    const none = dir(root, "none");
    assert(!existsSync(join(root, "fish.toml")), "a fish.toml in the root");
    ran(
      fishcIn(none, ["build"]),
      2,
      "",
      "fishc build: no fish.toml here or in any directory above; give a file to build, or make a package with 'fishc new <name>' or 'fishc init'\n",
      "fishc build",
    );
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "fishc new makes a package that builds and greets",
  () => {
    const root = scratch("fish-cli-");
    const here = dir(root, "news");
    ran(
      fishcIn(here, ["new", "hello"]),
      0,
      "created the package 'hello' in hello/\n",
      "",
      "fishc new",
    );
    const p = join(here, "hello");
    try {
      assert(statSync(join(p, "fish.toml")).size > 0, "an empty fish.toml");
    } catch (e) {
      assert(false, e.message);
    }
    same(read(join(p, ".gitignore")), "/target\n", "the .gitignore");
    assert(fishcIn(p, ["build"]).code === 0, "the build failed");
    same(
      ranOut(join(p, "target", "debug", "hello")),
      "Hello from hello!\n",
      "the program",
    );
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "fishc init makes a package where it is run, keeping code already there",
  () => {
    const root = scratch("fish-cli-");
    const fresh = dir(root, "tool");
    ran(
      fishcIn(fresh, ["init"]),
      0,
      "created the package 'tool'\n",
      "",
      "fishc init",
    );
    assert(fishcIn(fresh, ["build"]).code === 0, "the fresh build failed");
    same(
      ranOut(join(fresh, "target", "debug", "tool")),
      "Hello from tool!\n",
      "the fresh program",
    );
    const existing = dir(root, "existing", [
      ["src/main.fsh", `function main() { console.log("mine"); }\n`],
      [".gitignore", "/out\n"],
    ]);
    assert(
      fishcIn(existing, ["init", "kept"]).code === 0,
      "fishc init kept failed",
    );
    assert(
      fishcIn(existing, ["build"]).code === 0,
      "the existing build failed",
    );
    same(
      ranOut(join(existing, "target", "debug", "kept")),
      "mine\n",
      "the existing program",
    );
    same(read(join(existing, ".gitignore")), "/out\n", "the kept .gitignore");
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "fishc init beside a package.json carries over its name, version and dependencies",
  () => {
    const root = scratch("fish-cli-");
    const pkg = `{ "name": "@acme/shop", "version": "2.1.0", "dependencies": { "express": "^4.18.2" }, "devDependencies": { "left-pad": "^1.3.0" }, "optionalDependencies": {} }`;
    const shop = dir(root, "web", [["package.json", pkg]]);
    ran(
      fishcIn(shop, ["init"]),
      0,
      "created the package 'shop' 2.1.0 from package.json\nno Fish counterpart, noted in fish.toml: left-pad\n",
      "",
      "fishc init",
    );
    const notes =
      "# From package.json, as `fishc survey` sorts them:\n# express ^4.18.2: in std, serve and Router\n# left-pad ^1.3.0 (dev): no Fish counterpart, not installed\n";
    same(
      read(join(shop, "fish.toml")),
      `[package]\nname = "shop"\nversion = "2.1.0"\n\n[dependencies]\n${notes}`,
      "the manifest",
    );
    assert(fishcIn(shop, ["build"]).code === 0, "the build failed");
    const odd = dir(root, "odd", [
      ["package.json", `{ "name": "my_app", "version": "1.0" }`],
    ]);
    const rule =
      "a package name is lowercase letters, digits and '-', starting with a letter, at most 64 characters";
    ran(
      fishcIn(odd, ["init"]),
      2,
      "",
      `fishc init: package.json's name 'my_app' isn't a package name: ${rule}; give one, as in 'fishc init my-app'\n`,
      "an npm name Fish can't take",
    );
    ran(
      fishcIn(odd, ["init", "mine"]),
      0,
      "created the package 'mine' 0.1.0 from package.json\n",
      "",
      "a version Fish can't take",
    );
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "fishc new --lib makes a library package whose example test passes",
  () => {
    const root = scratch("fish-cli-");
    const here = dir(root, "libs");
    ran(
      fishcIn(here, ["new", "maths", "--lib"]),
      0,
      "created the library package 'maths' in maths/\n",
      "",
      "fishc new --lib",
    );
    const p = join(here, "maths");
    same(
      read(join(p, "fish.toml")),
      `[package]\nname = "maths"\nversion = "0.1.0"\nlib = "src/lib.fsh"\n\n[dependencies]\n`,
      "the manifest",
    );
    assert(!existsSync(join(p, "src", "main.fsh")), "a library got a main.fsh");
    assert(
      read(join(p, "src", "lib.fsh")).includes("export function add"),
      "the lib exports nothing",
    );
    assert(fishcIn(p, ["test"]).code === 0, "the example test failed");
    const fresh = dir(root, "tools");
    ran(
      fishcIn(fresh, ["init", "--lib"]),
      0,
      "created the library package 'tools'\n",
      "",
      "fishc init --lib",
    );
    assert(
      existsSync(join(fresh, "src", "lib.fsh")),
      "init --lib wrote no lib",
    );
    assert(
      fishcIn(here, ["new", "other", "--lib=shared"]).code === 2,
      "new took --lib=shared",
    );
    assert(!existsSync(join(here, "other")), "a refused new made a package");
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "new and init refuse bad names and overwriting",
  () => {
    const root = scratch("fish-cli-");
    const here = dir(root, "refusals", [["taken/file.txt", "x"]]);
    const rule =
      "a package name is lowercase letters, digits and '-', starting with a letter, at most 64 characters";
    ran(
      fishcIn(here, ["new", "Bad_Name"]),
      2,
      "",
      `fishc new: 'Bad_Name' isn't a package name: ${rule}\n`,
      "a bad name",
    );
    same(
      fishcIn(here, ["new", "taken"]).err,
      "fishc new: 'taken' already exists and isn't empty; choose another name, or run 'fishc init' inside it\n",
      "a taken name",
    );
    assert(fishcIn(here, ["new"]).code === 2, "fishc new with no name");
    const odd = dir(root, "Odd Dir");
    same(
      fishcIn(odd, ["init"]).err,
      `fishc init: this directory's name 'Odd Dir' isn't a package name: ${rule}; give one, as in 'fishc init my-app'\n`,
      "an odd directory",
    );
    assert(fishcIn(odd, ["init", "odd"]).code === 0, "fishc init odd failed");
    ran(
      fishcIn(odd, ["init", "odd"]),
      2,
      "",
      "fishc init: there is already a fish.toml here\n",
      "a second init",
    );
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "fishc new --template api makes an API package that builds and passes its own tests",
  () => {
    const root = scratch("fish-cli-");
    const here = dir(root, "templates");
    ran(
      fishcIn(here, ["new", "shop", "--template", "api"]),
      0,
      "created the package 'shop' in shop/\n",
      "",
      "fishc new --template api",
    );
    const p = join(here, "shop");
    for (const f of [
      "README.md",
      ".env.example",
      "migrations/001_users.sql",
      "src/main.fsh",
      "src/routes.fsh",
      "src/auth.fsh",
      "src/db.fsh",
      "src/jobs.fsh",
      "src/config.fsh",
      "tests/api.fsh",
    ]) {
      assert(existsSync(join(p, f)), `no ${f}`);
    }
    assert(
      read(join(p, "README.md")).startsWith("# shop\n"),
      "the README's name",
    );
    assert(
      read(join(p, "fish.toml")).includes(`reads = ["migrations/*.sql"]`),
      "the manifest's comptime reads",
    );
    same(
      read(join(p, ".gitignore")),
      "/target\n.env\n*.db\n",
      "the .gitignore",
    );
    const built = fishcIn(p, ["build"]);
    assert(built.code === 0, `the build failed: ${built.err}`);
    const tested = fishcIn(p, ["test"]);
    assert(
      tested.code === 0 && tested.out.includes("3 passed, 0 failed"),
      `the tests: ${tested.out}${tested.err}`,
    );
    ran(
      fishcIn(here, ["new", "other", "--template", "web"]),
      2,
      "",
      "fishc new: there is no template 'web'; the templates are api, cli, worker, lib\n",
      "an unknown template",
    );
    assert(
      !existsSync(join(here, "other")),
      "an unknown template made a directory",
    );
    removed(root);
  },
  { timeout: 300_000 },
);

test(
  "fishc new --template cli makes a parseArgs CLI package that builds, runs and passes its tests",
  () => {
    const root = scratch("fish-cli-");
    const here = dir(root, "templates");
    ran(
      fishcIn(here, ["new", "greeter", "--template", "cli"]),
      0,
      "created the package 'greeter' in greeter/\n",
      "",
      "fishc new --template cli",
    );
    const p = join(here, "greeter");
    for (const f of [
      "fish.toml",
      "README.md",
      "src/main.fsh",
      "src/format.fsh",
      "tests/cli.fsh",
    ]) {
      assert(existsSync(join(p, f)), `no ${f}`);
    }
    assert(
      read(join(p, "README.md")).startsWith("# greeter\n"),
      "the README's name",
    );
    same(read(join(p, ".gitignore")), "/target\n", "the .gitignore");
    const built = fishcIn(p, ["build"]);
    assert(built.code === 0, `the build failed: ${built.err}`);
    const bin = join(p, "target", "debug", "greeter");
    const help = spawnSync(bin, ["--help"], { cwd: p });
    assert(
      help.status === 0 &&
        text(help.stdout).includes("--name <text>") &&
        text(help.stdout).includes("--shout"),
      `--help failed: ${text(help.stdout)}${text(help.stderr)}`,
    );
    const greeted = spawnSync(
      bin,
      ["--name", "Fish", "--count", "2", "--shout", "aboard"],
      { cwd: p },
    );
    assert(
      greeted.status === 0 &&
        text(greeted.stdout) === "HELLO, FISH! ABOARD\nHELLO, FISH! ABOARD\n",
      `cli run failed: ${text(greeted.stdout)}${text(greeted.stderr)}`,
    );
    const tested = fishcIn(p, ["test"]);
    assert(
      tested.code === 0 && tested.out.includes("2 passed, 0 failed"),
      `the tests: ${tested.out}${tested.err}`,
    );
    removed(root);
  },
  { timeout: 300_000 },
);

test(
  "fishc new --template worker makes a spawnWorker package that builds, runs and passes its tests",
  () => {
    const root = scratch("fish-cli-");
    const here = dir(root, "templates");
    ran(
      fishcIn(here, ["new", "jobs", "--template", "worker"]),
      0,
      "created the package 'jobs' in jobs/\n",
      "",
      "fishc new --template worker",
    );
    const p = join(here, "jobs");
    for (const f of [
      "fish.toml",
      "README.md",
      "src/main.fsh",
      "src/job.fsh",
      "tests/worker.fsh",
    ]) {
      assert(existsSync(join(p, f)), `no ${f}`);
    }
    assert(
      read(join(p, "README.md")).startsWith("# jobs\n"),
      "the README's name",
    );
    same(read(join(p, ".gitignore")), "/target\n", "the .gitignore");
    const built = fishcIn(p, ["build"]);
    assert(built.code === 0, `the build failed: ${built.err}`);
    const bin = join(p, "target", "debug", "jobs");
    const exec = spawnSync(bin, [], { cwd: p });
    assert(
      exec.status === 0 &&
        text(exec.stdout).includes("job 1: 3 words, 15 bytes") &&
        text(exec.stdout).includes("job 2: 6 words, 34 bytes"),
      `worker run failed: ${text(exec.stdout)}${text(exec.stderr)}`,
    );
    const tested = fishcIn(p, ["test"]);
    assert(
      tested.code === 0 && tested.out.includes("2 passed, 0 failed"),
      `the tests: ${tested.out}${tested.err}`,
    );
    removed(root);
  },
  { timeout: 300_000 },
);

test(
  "fishc new --template lib makes a library package with tests and bench() blocks",
  () => {
    const root = scratch("fish-cli-");
    const here = dir(root, "templates");
    ran(
      fishcIn(here, ["new", "mathkit", "--template", "lib"]),
      0,
      "created the library package 'mathkit' in mathkit/\n",
      "",
      "fishc new --template lib",
    );
    const p = join(here, "mathkit");
    for (const f of [
      "fish.toml",
      "README.md",
      "src/lib.fsh",
      "tests/lib.fsh",
      "benches/lib.fsh",
    ]) {
      assert(existsSync(join(p, f)), `no ${f}`);
    }
    assert(!existsSync(join(p, "src", "main.fsh")), "a library got a main.fsh");
    assert(
      read(join(p, "README.md")).startsWith("# mathkit\n"),
      "the README's name",
    );
    assert(
      read(join(p, "fish.toml")).includes(`lib = "src/lib.fsh"`),
      "the manifest's lib field",
    );
    same(read(join(p, ".gitignore")), "/target\n", "the .gitignore");
    const built = fishcIn(p, ["build", "src/lib.fsh", "--lib"]);
    assert(built.code === 0, `the library build failed: ${built.err}`);
    const tested = fishcIn(p, ["test"]);
    assert(
      tested.code === 0 && tested.out.includes("3 passed, 0 failed"),
      `the tests: ${tested.out}${tested.err}`,
    );
    const listed = fishcIn(p, ["bench", "--list"]);
    assert(
      listed.code === 0 &&
        listed.out.includes("benches/lib.fsh > gcd 1071 and 462") &&
        listed.out.includes("benches/lib.fsh > sumTo 1000"),
      `bench --list failed: ${listed.out}${listed.err}`,
    );
    removed(root);
  },
  { timeout: 300_000 },
);

function compat(): string {
  return "this file is in the TS-compat edition, which Fish doesn't compile; run 'fishc lint' to find what to change, then mark it '// @fish-edition native'";
}

function manifestOf(name: string, extra: string): string {
  return `[package]\nname = "${name}"\nversion = "0.1.0"\n${extra}\n[dependencies]\n`;
}

test(
  "a TS-compat package's files are refused by build and test, at each file's first line",
  () => {
    const root = scratch("fish-cli-");
    const pkg = dir(root, "compat-pkg", [
      ["fish.toml", manifestOf("compat-pkg", 'edition = "ts-compat"\n')],
      ["src/main.fsh", 'function main() {\n  console.log("hi");\n}\n'],
    ]);
    const refusal = `src/main.fsh:1:1: error[E0006]: ${compat()}\n 1 | function main() {\n   | ^^^^^^^^^^^^^^^^^\n\nhelp: run 'fishc explain E0006' to learn more about E0006\n`;
    ran(fishcIn(pkg, ["build"]), 1, "", refusal, "fishc build");
    const tested = fishcIn(pkg, ["test"]);
    assert(tested.code === 1, `fishc test exited with ${tested.code}`);
    same(tested.err, refusal, "fishc test's stderr");
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "a file's directive sets its edition, over its package's, after any shebang",
  () => {
    const root = scratch("fish-cli-");
    const pkg = dir(root, "directives", [
      ["fish.toml", manifestOf("directives", 'edition = "ts-compat"\n')],
      [
        "src/main.fsh",
        '#!/usr/bin/env fishc\n// @fish-edition native\nimport { two } from "./two.fsh";\nfunction main() {\n  console.log(two());\n}\n',
      ],
      [
        "src/two.fsh",
        "// @fish-edition native\nexport function two(): i64 {\n  return 2;\n}\n",
      ],
    ]);
    assert(fishcIn(pkg, ["build"]).code === 0, "the build failed");
    same(
      ranOut(join(pkg, "target", "debug", "directives")),
      "2\n",
      "the program",
    );
    // An imported file marked TS-compat is refused at its directive, in a native package too.
    const mixed = dir(root, "mixed-editions", [
      [
        "main.fsh",
        'import { two } from "./two.fsh";\nfunction main() {\n  console.log(two());\n}\n',
      ],
      [
        "two.fsh",
        "// @fish-edition ts-compat\nexport function two(): i64 {\n  return 2;\n}\n",
      ],
    ]);
    ran(
      fishcIn(mixed, ["build", "main.fsh"]),
      1,
      "",
      `two.fsh:1:1: error[E0006]: ${compat()}\n 1 | // @fish-edition ts-compat\n   | ^^^^^^^^^^^^^^^^^^^^^^^^^^\n\nhelp: run 'fishc explain E0006' to learn more about E0006\n`,
      "a TS-compat import",
    );
    const unknown = dir(root, "unknown-edition", [
      [
        "main.fsh",
        "#!/usr/bin/env fishc\n// @fish-edition typescript\nfunction main() {}\n",
      ],
    ]);
    ran(
      fishcIn(unknown, ["build", "main.fsh"]),
      1,
      "",
      "main.fsh:2:1: error[E0005]: an edition directive is written '// @fish-edition native', '// @fish-edition rc' or '// @fish-edition ts-compat'\n 2 | // @fish-edition typescript\n   | ^^^^^^^^^^^^^^^^^^^^^^^^^^^\n\nhelp: run 'fishc explain E0005' to learn more about E0005\n",
      "an unknown edition",
    );
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "a .ts file builds in place under a native directive, and is TS-compat without one",
  () => {
    const root = scratch("fish-cli-");
    const at = dir(root, "ts-in-place", [
      [
        "main.ts",
        '// @fish-edition native\nimport { two } from "./two.ts";\nimport { three } from "./three";\nfunction main() {\n  console.log(two() + three());\n}\n',
      ],
      [
        "two.ts",
        "// @fish-edition native\nexport function two(): i64 {\n  return 2;\n}\n",
      ],
      [
        "three.ts",
        "// @fish-edition native\nexport function three(): i64 {\n  return 3;\n}\n",
      ],
    ]);
    assert(fishcIn(at, ["build", "main.ts"]).code === 0, "the build failed");
    same(
      ranOut(join(at, "main")),
      "5\n",
      "the program, named without its extension",
    );
    ran(fishcIn(at, ["run", "main.ts"]), 0, "5\n", "", "fishc run main.ts");
    const plain = dir(root, "ts-compat-default", [
      ["main.ts", 'function main() {\n  console.log("hi");\n}\n'],
    ]);
    ran(
      fishcIn(plain, ["build", "main.ts"]),
      1,
      "",
      `main.ts:1:1: error[E0006]: ${compat()}\n 1 | function main() {\n   | ^^^^^^^^^^^^^^^^^\n\nhelp: run 'fishc explain E0006' to learn more about E0006\n`,
      "an unmarked .ts file",
    );
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "a dependency's TS-compat file is refused where the dependency is built",
  () => {
    const root = scratch("fish-cli-");
    dir(root, "compat-dep/words", [
      ["fish.toml", manifestOf("words", 'edition = "ts-compat"\n')],
      [
        "src/lib.fsh",
        'export function word(): string {\n  return "fish";\n}\n',
      ],
    ]);
    const app = dir(root, "compat-dep/app", [
      [
        "fish.toml",
        manifestOf("app", "").replace(
          "[dependencies]\n",
          '[dependencies]\nwords = { path = "../words" }\n',
        ),
      ],
      [
        "src/main.fsh",
        'import { word } from "words";\nfunction main() {\n  console.log(word());\n}\n',
      ],
    ]);
    const built = fishcIn(app, ["build"]);
    assert(built.code === 1, `exited with ${built.code}`);
    same(
      built.err,
      `../../words/src/lib.fsh:1:1: error[E0006]: ${compat()}\n 1 | export function word(): string {\n   | ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^\n\nhelp: run 'fishc explain E0006' to learn more about E0006\n`,
      "the build's stderr",
    );
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "only a debug build keeps frames for panic backtraces",
  () => {
    const root = scratch("fish-cli-");
    const at = dir(root, "backtrace-frames", [
      [
        "main.fsh",
        "function twice(n: i64): i64 {\n  return n * 2;\n}\nfunction main() {\n  console.log(twice(3));\n}\n",
      ],
    ]);
    const debug = fishcIn(at, ["build", "main.fsh", "--emit-llvm"]);
    assert(debug.code === 0, `the debug build exited with ${debug.code}`);
    assert(
      debug.out.includes("store ptr %fsh.site, ptr @fsh_rt_frames"),
      "the debug IR keeps no frames",
    );
    const release = fishcIn(at, [
      "build",
      "main.fsh",
      "--release",
      "--emit-llvm",
    ]);
    assert(release.code === 0, `the release build exited with ${release.code}`);
    assert(
      !/fsh_rt_frames|%fsh\.(site|name|link|prev)/.test(release.out),
      "the release IR keeps frames",
    );
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "fishc check checks a file or package without building, exiting 1 on an error",
  () => {
    const root = scratch("fish-cli-");
    const p = dir(root, "checked", [
      ["fish.toml", `[package]\nname = "checked"\nversion = "0.1.0"\n`],
      ["src/main.fsh", `function main() { console.log("ok"); }\n`],
      ["bad.fsh", `function main() {\n  const n: i64 = "no";\n}\n`],
    ]);
    ran(fishcIn(p, ["check"]), 0, "", "", "fishc check");
    ran(
      fishcIn(p, ["check", "src/main.fsh"]),
      0,
      "",
      "",
      "fishc check src/main.fsh",
    );
    assert(!existsSync(join(p, "target")), "check made a target directory");
    const bad = fishcIn(p, ["check", "bad.fsh"]);
    assert(bad.code === 1, `exited with ${bad.code}`);
    same(
      bad.err,
      fishcIn(p, ["build", "bad.fsh"]).err,
      "check's error against build's",
    );
    assert(
      bad.err.includes("bad.fsh:2:18: error[E0101]:"),
      `stderr: ${bad.err}`,
    );
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "fishc check --files reports each file, writes a baseline with --update, and fails when a file regresses",
  () => {
    const root = scratch("fish-cli-");
    const p = dir(root, "files", [
      ["fish.toml", `[package]\nname = "files"\nversion = "0.1.0"\n`],
      [
        "src/main.fsh",
        `import { one } from "./lib.fsh";\nfunction main() { console.log(one()); }\n`,
      ],
      ["src/lib.fsh", `export function one(): i64 { return 1; }\n`],
      ["src/bad.fsh", `export function two(): i64 {\n  return "two";\n}\n`],
    ]);
    const first = fishcIn(p, ["check", "--files"]);
    assert(first.code === 1, `with no baseline: exited with ${first.code}`);
    assert(
      first.out.startsWith(
        "fail  src/bad.fsh  src/bad.fsh:2:10: error[E0101]:",
      ) &&
        first.out.includes(
          "\nok    src/lib.fsh\nok    src/main.fsh\n\n2 of 3 files check\n",
        ),
      `stdout: ${first.out}`,
    );
    assert(
      first.err.includes(
        "1 file(s) failed that the baseline doesn't list as failing: src/bad.fsh",
      ),
      `stderr: ${first.err}`,
    );
    const updated = fishcIn(p, ["check", "--files", "--update"]);
    assert(
      updated.code === 0 && updated.out.endsWith("wrote check-files.json\n"),
      `--update: code ${updated.code}, stdout: ${updated.out}`,
    );
    assert(
      read(join(p, "check-files.json")).includes(`"file": "src/bad.fsh"`),
      "the baseline doesn't list the failing file",
    );
    same(
      `${fishcIn(p, ["check", "--files"]).code}`,
      "0",
      "against the baseline",
    );
    write(
      join(p, "src/lib.fsh"),
      `export function one(): i64 { return "one"; }\n`,
    );
    const worse = fishcIn(p, ["check", "--files"]);
    assert(
      worse.code === 1 &&
        worse.err.includes("baseline doesn't list as failing: src/lib.fsh"),
      `a regression: code ${worse.code}, stderr: ${worse.err}`,
    );
    write(join(p, "src/lib.fsh"), `export function one(): i64 { return 1; }\n`);
    write(
      join(p, "src/bad.fsh"),
      `export function two(): i64 {\n  return 2;\n}\n`,
    );
    const better = fishcIn(p, ["check", "--files"]);
    assert(
      better.code === 0 &&
        better.out.includes(
          "1 file(s) the baseline lists as failing now check: src/bad.fsh",
        ),
      `a fix: code ${better.code}, stdout: ${better.out}`,
    );
    same(
      `${fishcIn(p, ["check", "--update"]).code}`,
      "2",
      "--update without --files",
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "fishc run <name> runs the script fish.toml names, in the package's directory, unless <name>.fsh is there",
  () => {
    const root = scratch("fish-cli-");
    const program = `import { argv } from "node:process";\nfunction main() {\n  console.log(argv().slice(2).join(","));\n}\n`;
    const manifest = `[package]\nname = "scripted"\nversion = "0.1.0"\n[scripts]\nwhere = "basename \\"$PWD\\"; echo"\nfails = "exit 7"\nhello = "echo from the script"\n`;
    const p = dir(root, "scripted", [
      ["fish.toml", manifest],
      ["src/main.fsh", program],
      ["hello.fsh", `function main() { console.log("from hello.fsh"); }\n`],
      ["sub/keep", ""],
    ]);
    ran(
      fishcIn(join(p, "sub"), ["run", "where", "a b", "c"]),
      0,
      "scripted\na b c\n",
      '$ basename "$PWD"; echo\n',
      "a script, from below the package, with arguments",
    );
    ran(
      fishcIn(p, ["run", "fails"]),
      7,
      "",
      "$ exit 7\n",
      "a script's exit code",
    );
    ran(
      fishcIn(p, ["run", "hello"]),
      0,
      "from hello.fsh\n",
      "",
      "a file of the script's name",
    );
    ran(
      fishcIn(p, ["run", "--", "where"]),
      0,
      "where\n",
      "",
      "a name after --, passed to the program",
    );
    ran(
      fishcIn(p, ["run", "other", "x"]),
      0,
      "other,x\n",
      "",
      "a name no script has, passed to the program",
    );
    write(
      join(p, "fish.toml"),
      `[package]\nname = "scripted"\nversion = "0.1.0"\n[scripts]\nwhere = 3\n`,
    );
    const bad = fishcIn(p, ["run", "where"]);
    assert(
      bad.code === 1 &&
        bad.err.includes(
          "fish.toml:5:9: error[E0905]: a script is the shell command",
        ),
      `stderr: ${bad.err}`,
    );
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "fishc run builds and runs a program with its arguments and exit code",
  () => {
    const root = scratch("fish-cli-");
    const program = `import { argv, exit } from "node:process";\nfunction main() {\n  const args = argv();\n  console.log(args.slice(2).join(","));\n  if (args.length > 3) exit(3);\n}\n`;
    const p = dir(root, "runs", [
      ["fish.toml", `[package]\nname = "runs"\nversion = "0.1.0"\n`],
      ["src/main.fsh", program],
      ["one.fsh", program],
      ["bad.fsh", `function main() {\n  const n: i64 = "no";\n}\n`],
    ]);
    ran(
      fishcIn(p, ["run", "one.fsh", "a"]),
      0,
      "a\n",
      "",
      "fishc run one.fsh a",
    );
    ran(
      fishcIn(p, ["run", "one.fsh", "--", "a", "--flag"]),
      3,
      "a,--flag\n",
      "",
      "fishc run one.fsh -- a --flag",
    );
    ran(fishcIn(p, ["run", "--", "x"]), 0, "x\n", "", "fishc run -- x");
    assert(
      existsSync(join(p, "target", "debug", "runs")),
      "no target/debug/runs",
    );
    const bad = fishcIn(p, ["run", "bad.fsh"]);
    assert(bad.code === 1, `exited with ${bad.code}`);
    same(bad.out, "", "stdout");
    assert(bad.err.includes("error[E0101]:"), `stderr: ${bad.err}`);
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "--comptime-depth and --comptime-steps raise or lower comptime's limits, and say so when reached",
  () => {
    const root = scratch("fish-cli-");
    const program = `function deep(n: i64): i64 { return n === 0 ? 0 : 1 + deep(n - 1); }\nfunction count(n: i64): i64 {\n  let t = 0;\n  for (let i = 0; i < n; i++) t += i;\n  return t;\n}\nfunction main() { console.log(comptime deep(300), comptime count(10)); }\n`;
    const p = dir(root, "limits", [
      ["fish.toml", `[package]\nname = "limits"\nversion = "0.1.0"\n`],
      ["deep.fsh", program],
    ]);
    ran(
      fishcIn(p, ["run", "deep.fsh"]),
      0,
      "300 45\n",
      "",
      "fishc run with the default limits",
    );
    const stopped = fishcIn(p, ["run", "--comptime-depth", "100", "deep.fsh"]);
    assert(
      stopped.code === 1 &&
        stopped.err.includes("nests calls more than 100 deep") &&
        stopped.err.includes("--comptime-depth"),
      `depth 100: code ${stopped.code}, stderr: ${stopped.err}`,
    );
    const steps = fishcIn(p, ["run", "--comptime-steps", "50", "deep.fsh"]);
    assert(
      steps.code === 1 &&
        steps.err.includes("took more than 50 steps") &&
        steps.err.includes("--comptime-steps"),
      `50 steps: code ${steps.code}, stderr: ${steps.err}`,
    );
    const zero = fishcIn(p, ["check", "--comptime-steps", "0", "deep.fsh"]);
    assert(
      zero.code !== 0 &&
        zero.err.includes(
          "--comptime-steps takes a whole number of steps above 0, not '0'",
        ),
      `0 steps: code ${zero.code}, stderr: ${zero.err}`,
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "fishc build --trace-comptime shows each comptime call and macro expansion as a tree or JSON, filtered by name",
  () => {
    const root = scratch("fish-cli-");
    const program = `macro function withDouble(input: AstStmt): Ast[] {\n  return [input, quote\`function \${ident("double")}(n: i64): i64 { return n * 2; }\`];\n}\nfunction fib(n: i64): i64 { return n < 2 ? n : fib(n - 1) + fib(n - 2); }\n@withDouble function one(): i64 { return 1; }\nfunction none(n: i64 | null): boolean { return n === null; }\nfunction main() { console.log(comptime fib(3), double(one()), comptime none(new Map<string, i64>().get("k"))); }\n`;
    const p = dir(root, "traced", [["main.fsh", program]]);
    const tree = fishcIn(p, ["build", "--trace-comptime", "main.fsh"]);
    assert(tree.code === 0, `tree: code ${tree.code}, stderr: ${tree.err}`);
    for (const line of [
      "comptime trace:",
      "\n@withDouble on one -> ",
      "\nfib(3) -> 2  (main.fsh:7:",
      "\n  fib(2) -> 1  (main.fsh:4:",
      "\n    fib(0) -> 0  (main.fsh:4:",
      "\nnone(null) -> true  (main.fsh:7:",
      "\n  fib(1) -> 1  (main.fsh:4:",
    ])
      assert(tree.err.includes(line), `tree lacks '${line}': ${tree.err}`);
    assert(
      tree.err
        .split("\n")
        .some(
          (l) => l.startsWith("@withDouble on one -> ") && l.includes("double"),
        ),
      `the expansion's result: ${tree.err}`,
    );
    const filtered = fishcIn(p, [
      "build",
      "--trace-comptime",
      "--trace-filter",
      "fib",
      "main.fsh",
    ]);
    assert(
      filtered.code === 0 &&
        filtered.err.includes("\nfib(3) -> 2") &&
        !filtered.err.includes("withDouble"),
      `filtered: code ${filtered.code}, stderr: ${filtered.err}`,
    );
    const json = fishcIn(p, [
      "build",
      "--trace-comptime",
      "--trace-format",
      "json",
      "--trace-filter",
      "fib",
      "main.fsh",
    ]);
    assert(
      json.code === 0 &&
        json.out.startsWith(`[{"kind":"call","name":"fib","at":"main.fsh:7:`) &&
        json.out.includes(
          `"args":["3"],"result":"2","threw":false,"calls":[{"kind":"call","name":"fib"`,
        ),
      `json: code ${json.code}, stdout: ${json.out}`,
    );
    const alone = fishcIn(p, ["build", "--trace-filter", "fib", "main.fsh"]);
    assert(
      alone.code !== 0 && alone.err.includes("give '--trace-comptime' too"),
      `filter alone: code ${alone.code}, stderr: ${alone.err}`,
    );
    removed(root);
  },
  { timeout: 120_000 },
);

test(
  "fishc explain prints a code's explanation, lists every code with none, and refuses a code that isn't one",
  () => {
    const root = scratch("fish-cli-");
    const explained = fishcIn(root, ["explain", "e0201"]);
    assert(explained.code === 0, `exited with ${explained.code}`);
    same(firstLine(explained.out), "E0201: use of a moved value", "the title");
    same(explained.err, "", "stderr");
    assert(
      explained.out.includes(
        "In TypeScript, both names would refer to the same object",
      ),
      `stdout: ${explained.out}`,
    );
    ran(
      fishcIn(root, ["explain", "E9999"]),
      2,
      "",
      "fishc explain: 'E9999' isn't an error code; a code looks like E0201 or W0001, as an error shows it\n",
      "an unknown code",
    );
    const listed = fishcIn(root, ["explain"]);
    assert(listed.code === 0, `exited with ${listed.code}`);
    same(
      firstLine(listed.out),
      "E0001: syntax error",
      "the listing's first code",
    );
    assert(
      listed.out.includes("\nE0201: use of a moved value\n"),
      `stdout: ${listed.out}`,
    );
    same(
      fishcIn(root, ["explain", "E0201", "E0202"]).err,
      "usage: fishc explain [<code>]\n",
      "two codes",
    );
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "fishc check reports every error, with a closing count, painted only when asked for",
  () => {
    const root = scratch("fish-cli-");
    const p = dir(root, "several", [
      [
        "main.fsh",
        `function a(): i64 {\n  return "x";\n}\nfunction b(): void {\n  const s: string = 1;\n}\nfunction main() {\n  b();\n  console.log(a());\n}\n`,
      ],
    ]);
    const plain = fishcIn(p, ["check", "main.fsh"]);
    assert(plain.code === 1, `exited with ${plain.code}`);
    same(
      plain.err
        .split("\n")
        .filter((l) => l.includes("error"))
        .join("\n"),
      [
        `main.fsh:2:10: error[E0101]: type '"x"' is not assignable to return type 'i64'`,
        "main.fsh:5:21: error[E0101]: type 'i64' is not assignable to type 'string'",
        "error: could not compile due to 2 previous errors",
      ].join("\n"),
      "the error lines",
    );
    const painted = (vars: string[]) =>
      fishcIn(p, ["check", "main.fsh"], vars).err;
    const forced = painted(["FORCE_COLOR=1"]);
    assert(
      forced.includes(
        `\x1b[1mmain.fsh:2:10:\x1b[0m \x1b[1;31merror[E0101]\x1b[0m\x1b[1m: type '"x"' is not assignable to return type 'i64'\x1b[0m`,
      ),
      `FORCE_COLOR=1 gave: ${JSON.stringify(forced)}`,
    );
    assert(
      forced.includes("|          \x1b[1;31m^^^\x1b[0m"),
      `no painted caret: ${JSON.stringify(forced)}`,
    );
    assert(!plain.err.includes("\x1b["), "a piped stderr is painted");
    same(painted(["FORCE_COLOR=0"]), plain.err, "FORCE_COLOR=0");
    same(painted(["NO_COLOR=1"]), plain.err, "NO_COLOR=1");
    dir(p, "parse", [["broken.fsh", "function main() {\n  const = 1;\n}\n"]]);
    const parsed = fishcIn(
      join(p, "parse"),
      ["parse", "broken.fsh"],
      ["FORCE_COLOR=1"],
    );
    assert(
      parsed.code === 1 &&
        parsed.err.startsWith("\x1b[1mbroken.fsh:2:") &&
        parsed.err.includes("\x1b[1;31merror["),
      `fishc parse painted: ${JSON.stringify(parsed.err)}`,
    );
    assert(
      !fishcIn(
        join(p, "parse"),
        ["parse", "broken.fsh"],
        ["NO_COLOR=1"],
      ).err.includes("\x1b["),
      "fishc parse with NO_COLOR",
    );
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "a failed build ends with one line naming fishc explain for its first error's code",
  () => {
    const root = scratch("fish-cli-");
    const p = dir(root, "hinted", [
      [
        "main.fsh",
        `function a(): i64 {\n  return "x";\n}\nfunction main() {\n  const s: string = 1;\n  console.log(a());\n}\n`,
      ],
    ]);
    const built = fishcIn(p, ["build", "main.fsh"]);
    assert(built.code === 1, `exited with ${built.code}`);
    const hint = "help: run 'fishc explain E0101' to learn more about E0101";
    assert(
      built.err.endsWith(`previous errors\n\n${hint}\n`),
      `stderr: ${built.err}`,
    );
    same(`${built.err.split(hint).length - 1}`, "1", "the hint's count");
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "fishc build --explain follows each error with its code's explanation, once per code",
  () => {
    const root = scratch("fish-cli-");
    const p = dir(root, "explained", [
      [
        "main.fsh",
        `function a(): i64 {\n  return "x";\n}\nfunction main() {\n  const s: string = 1;\n  console.log(a());\n}\n`,
      ],
    ]);
    const built = fishcIn(p, ["build", "main.fsh", "--explain"]);
    assert(built.code === 1, `exited with ${built.code}`);
    const text = explain("E0101")!;
    same(`${built.err.split(text).length - 1}`, "1", "the explanation's count");
    const [first, second] = built.err.split(`\n\n${text}\n\n`);
    assert(
      first!.startsWith("main.fsh:2:10: error[E0101]") &&
        !first!.includes("main.fsh:5:"),
      `before the explanation: ${built.err}`,
    );
    assert(
      second!.startsWith("main.fsh:5:21: error[E0101]") &&
        second!.endsWith("previous errors\n"),
      `after the explanation: ${built.err}`,
    );
    assert(
      !built.err.includes("help: run 'fishc explain"),
      `stderr: ${built.err}`,
    );
    ran(
      fishcIn(p, ["check", "main.fsh", "--explain"]),
      2,
      "",
      "fishc: '--explain' follows each of a build's errors with its explanation; 'fishc check' takes no '--explain', and 'fishc explain <code>' explains one code\n",
      "a check",
    );
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "fishc build --error-format github prints each error as a GitHub Actions annotation",
  () => {
    const root = scratch("fish-cli-");
    const p = dir(root, "annotated", [
      ["main.fsh", `function main() {\n  const s: string = 1;\n}\n`],
    ]);
    const built = fishcIn(p, ["build", "main.fsh", "--error-format", "github"]);
    assert(built.code === 1, `exited with ${built.code}`);
    assert(
      /^::error file=main\.fsh,line=2,col=21,endLine=2,endColumn=22,title=error\[E0101\]::/.test(
        built.err,
      ),
      `stderr: ${built.err}`,
    );
    assert(!built.err.includes("fishc explain"), `stderr: ${built.err}`);
    ran(
      fishcIn(p, ["build", "main.fsh", "--error-format", "json"]),
      2,
      "",
      "fishc build: '--error-format' takes human or github, not 'json'\n",
      "an unknown format",
    );
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "fishc build --json prints errors and warnings as versioned JSON on stdout",
  () => {
    const root = scratch("fish-cli-");
    const p = dir(root, "json", [
      [
        "bad.fsh",
        `function a(): i64 {\n  return "x";\n}\nfunction b(): void {\n  const s: string = 1;\n}\nfunction main() {\n  b();\n  console.log(a());\n}\n`,
      ],
      ["warned.fsh", `function main() {\n  const x = 1;\n}\n`],
      ["fine.fsh", `function main() {\n  console.log(1);\n}\n`],
    ]);
    ran(
      fishcIn(p, ["build", "bad.fsh", "--json"]),
      1,
      `{"version":1,"diagnostics":[{"severity":"error","code":"E0101","message":"type '\\"x\\"' is not assignable to return type 'i64'","file":"bad.fsh","line":2,"column":10,"endLine":2,"endColumn":13,"start":29,"end":32},{"severity":"error","code":"E0101","message":"type 'i64' is not assignable to type 'string'","file":"bad.fsh","line":5,"column":21,"endLine":5,"endColumn":22,"start":77,"end":78}]}\n`,
      "",
      "two errors",
    );
    const warned = fishcIn(p, ["build", "warned.fsh", "--json"]);
    assert(
      warned.code === 0 && warned.err === "",
      `the warned build: ${warned.code} ${warned.err}`,
    );
    assert(
      warned.out.startsWith(
        `{"version":1,"diagnostics":[{"severity":"warning","code":"W0001","message":"unused variable 'x'`,
      ),
      `the warning: ${warned.out}`,
    );
    ran(
      fishcIn(p, ["build", "fine.fsh", "--json"]),
      0,
      `{"version":1,"diagnostics":[]}\n`,
      "",
      "a clean build",
    );
    same(ranOut(join(p, "fine")), "1\n", "the clean build's program");
    assert(
      fishcIn(p, ["build", "fine.fsh", "--json", "--emit-llvm"]).err.includes(
        "'--json' prints a build's errors and warnings as JSON",
      ),
      "--emit-llvm is refused",
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "fishc check --json prints what fishc build --json prints, and writes no binary",
  () => {
    const root = scratch("fish-cli-");
    const p = dir(root, "check-json", [
      [
        "bad.fsh",
        `function a(): i64 {\n  return "x";\n}\nfunction b(): void {\n  const s: string = 1;\n}\nfunction main() {\n  b();\n  console.log(a());\n}\n`,
      ],
      ["warned.fsh", `function main() {\n  const x = 1;\n}\n`],
      ["fine.fsh", `function main() {\n  console.log(1);\n}\n`],
    ]);
    const fine = fishcIn(p, ["check", "fine.fsh", "--json"]);
    ran(fine, 0, `{"version":1,"diagnostics":[]}\n`, "", "a clean check");
    assert(!existsSync(join(p, "fine")), "a check writes no binary");
    const bad = fishcIn(p, ["check", "bad.fsh", "--json"]);
    ran(
      bad,
      1,
      fishcIn(p, ["build", "bad.fsh", "--json"]).out,
      "",
      "two errors",
    );
    assert(
      bad.out.split(`"code":"E0101"`).length === 3,
      `both errors: ${bad.out}`,
    );
    const warned = fishcIn(p, ["check", "warned.fsh", "--json"]);
    ran(
      warned,
      0,
      fishcIn(p, ["build", "warned.fsh", "--json"]).out,
      "",
      "a warning",
    );
    assert(
      warned.out.includes(`"severity":"warning","code":"W0001"`),
      `the warning: ${warned.out}`,
    );
    const plain = fishcIn(p, ["check", "warned.fsh"]);
    assert(
      plain.code === 0 && plain.out === "" && plain.err.includes("W0001"),
      `without --json: ${plain.code} ${plain.out} ${plain.err}`,
    );
    const both = fishcIn(p, ["check", "fine.fsh", "--json", "--portable"]);
    assert(
      both.code !== 0 &&
        both.out === "" &&
        both.err.includes("'--portable' doesn't report through yet"),
      `--portable is refused: ${both.code} ${both.out} ${both.err}`,
    );
    const q = dir(root, "bad-manifest", [
      ["fish.toml", `[package]\nname = 1\n`],
      ["src/main.fsh", `function main() {\n  console.log(1);\n}\n`],
    ]);
    const manifest = fishcIn(q, ["check", "--json"]);
    assert(
      manifest.code === 1 &&
        manifest.err === "" &&
        manifest.out.startsWith(
          `{"version":1,"diagnostics":[{"severity":"error"`,
        ) &&
        manifest.out.includes(`"file":"fish.toml"`),
      `the manifest: ${manifest.code} ${manifest.out} ${manifest.err}`,
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "fishc build --deny-warnings fails a build that reports a warning, showing each as an error",
  () => {
    const root = scratch("fish-cli-");
    const p = dir(root, "deny", [
      ["warned.fsh", `function main() {\n  const x = 1;\n  const y = 2;\n}\n`],
      ["fine.fsh", `function main() {\n  console.log(1);\n}\n`],
    ]);
    const denied = fishcIn(p, ["build", "warned.fsh", "--deny-warnings"]);
    assert(denied.code === 1, `exited with ${denied.code}: ${denied.err}`);
    assert(
      denied.err.includes("error[W0001]: unused variable 'x'") &&
        denied.err.includes("error[W0001]: unused variable 'y'"),
      `stderr: ${denied.err}`,
    );
    assert(
      denied.err.endsWith(
        "fishc build: 2 warnings denied by '--deny-warnings'\n",
      ),
      `stderr: ${denied.err}`,
    );
    const json = fishcIn(p, [
      "build",
      "warned.fsh",
      "--deny-warnings",
      "--json",
    ]);
    assert(
      json.code === 1 &&
        json.out.startsWith(
          `{"version":1,"diagnostics":[{"severity":"error","code":"W0001"`,
        ),
      `--json: ${json.code} ${json.out}`,
    );
    const github = fishcIn(p, [
      "build",
      "warned.fsh",
      "--deny-warnings",
      "--error-format",
      "github",
    ]);
    assert(
      github.code === 1 &&
        github.err.startsWith("::error file=warned.fsh,line=2,"),
      `github: ${github.code} ${github.err}`,
    );
    const llvm = fishcIn(p, [
      "build",
      "warned.fsh",
      "--deny-warnings",
      "--emit-llvm",
    ]);
    assert(
      llvm.code === 1 && llvm.out === "",
      `--emit-llvm: ${llvm.code} ${llvm.out}`,
    );
    ran(
      fishcIn(p, ["build", "fine.fsh", "--deny-warnings"]),
      0,
      "",
      "",
      "a clean build",
    );
    same(ranOut(join(p, "fine")), "1\n", "the clean build's program");
    const warned = fishcIn(p, ["build", "warned.fsh"]);
    assert(
      warned.code === 0 &&
        warned.err.includes("warning[W0001]: unused variable 'x'"),
      `without the flag: ${warned.code} ${warned.err}`,
    );
    const checkDenied = fishcIn(p, ["check", "warned.fsh", "--deny-warnings"]);
    assert(
      checkDenied.code === 1 &&
        checkDenied.err.includes("error[W0001]: unused variable 'x'"),
      `check --deny-warnings: ${checkDenied.code} ${checkDenied.err}`,
    );
    ran(
      fishcIn(p, ["check", "fine.fsh", "--deny-warnings"]),
      0,
      "",
      "",
      "a clean check",
    );
    ran(
      fishcIn(p, ["run", "warned.fsh", "--deny-warnings"]),
      2,
      "",
      "fishc run: '--deny-warnings' fails a build or check that reports a warning; pass it to 'fishc build' or 'fishc check'\n",
      "another command",
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "fishc build --emit-asm and --emit-obj write the assembly or object beside the binary",
  () => {
    const root = scratch("fish-cli-");
    const p = dir(root, "emit", [
      ["hello.fsh", `function main() {\n  console.log(1);\n}\n`],
    ]);
    ran(
      fishcIn(p, ["build", "hello.fsh", "--emit-asm"]),
      0,
      "",
      "",
      "--emit-asm",
    );
    assert(
      read(join(p, "hello.s")).includes("fsh.main"),
      "no fsh.main in hello.s",
    );
    ran(
      fishcIn(p, [
        "build",
        "hello.fsh",
        "--emit-obj",
        "--release",
        "-o",
        "out.o",
      ]),
      0,
      "",
      "",
      "--emit-obj --release -o",
    );
    const symbols = text(spawnSync("nm", [join(p, "out.o")]).stdout);
    assert(/ T _?main$/m.test(symbols), `no main in out.o: ${symbols}`);
    assert(!existsSync(join(p, "hello")), "a binary was linked");
    const both = fishcIn(p, ["build", "hello.fsh", "--emit-asm", "--emit-obj"]);
    assert(
      both.code === 2 && both.err.includes("give one of them"),
      `both: ${both.err}`,
    );
    assert(
      fishcIn(p, ["build", "hello.fsh", "--emit-obj", "--static"]).code === 2,
      "--static is refused",
    );
    const pkg = dir(root, "pkg", [
      ["fish.toml", `[package]\nname = "pkg"\nversion = "0.1.0"\n`],
      ["src/main.fsh", `function main() {}\n`],
    ]);
    ran(
      fishcIn(pkg, ["build", "--emit-obj"]),
      0,
      "",
      "",
      "a package's --emit-obj",
    );
    assert(
      existsSync(join(pkg, "target", "debug", "pkg.o")),
      "no target/debug/pkg.o",
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "fishc build --emit-ast and --emit-types print the parsed tree and each expression's type",
  () => {
    const root = scratch("fish-cli-");
    const p = dir(root, "dump", [
      ["tree.fsh", "const x = 1 + 2;\n"],
      [
        "main.fsh",
        "function main() {\n  const x = 1 + 2;\n  console.log(x);\n}\n",
      ],
      ["bad.fsh", "function main() {\n  const x: string = 1;\n}\n"],
    ]);
    const ast = fishcIn(p, ["build", "tree.fsh", "--emit-ast"]);
    assert(
      ast.code === 0 && ast.out.startsWith(`let 1:1\n  keyword: "const"\n`),
      `--emit-ast: ${ast.out}${ast.err}`,
    );
    assert(
      ast.out.includes("binary 1:11\n") && ast.out.includes(`op: "+"`),
      `--emit-ast: ${ast.out}`,
    );
    const types = fishcIn(p, ["build", "main.fsh", "--emit-types"]);
    assert(
      types.code === 0 &&
        types.out.includes("2:13  1 + 2: i64\n") &&
        types.out.includes("3:15  x: i64\n"),
      `--emit-types: ${types.out}${types.err}`,
    );
    assert(!existsSync(join(p, "main")), "a binary was linked");
    const bad = fishcIn(p, ["build", "bad.fsh", "--emit-types"]);
    assert(
      bad.code === 1 && bad.err.includes("bad.fsh:2:"),
      `a type error: ${bad.err}`,
    );
    const both = fishcIn(p, [
      "build",
      "main.fsh",
      "--emit-ast",
      "--emit-types",
    ]);
    assert(
      both.code === 2 && both.err.includes("give one of them and a file"),
      `both: ${both.err}`,
    );
    removed(root);
  },
  { timeout: 60_000 },
);

type Stage = { stage: string; ms: f64; note: string | null };

// Each `--timings` line as its stage, milliseconds and note, up to the table of files; the numbers
// are only checked to parse.
function stages(err: string): Stage[] {
  let found: Stage[] = [];
  for (const l of err.trimEnd().split("\n")) {
    if (l.startsWith("file ")) break;
    const m = /^(\w+) +(\d+\.\d) ms(?: \((.+)\))?$/.exec(l);
    assert(m !== null, `not a timings line: ${l}`);
    const ms = parseFloat(m![2]);
    assert(ms !== null, `not a number: ${l}`);
    const note = m![3];
    found.push({ stage: m![1], ms: ms!, note });
  }
  return found;
}

function names(err: string): string {
  return stages(err)
    .map((s) => s.stage)
    .join(",");
}

function timedProgram(): string {
  return `function fib(n: i64): i64 { return n < 2 ? n : fib(n - 1) + fib(n - 2); }\nconst N = comptime fib(10);\nfunction main() { console.log(N); }\n`;
}

test(
  "fishc check --timings prints each front-end stage's time, then the total",
  () => {
    const root = scratch("fish-cli-");
    const p = dir(root, "timings-check", [["main.fsh", timedProgram()]]);
    const checked = fishcIn(p, ["check", "main.fsh", "--timings"]);
    assert(checked.code === 0, `exited with ${checked.code}`);
    same(checked.out, "", "stdout");
    same(
      names(checked.err),
      "parse,macros,check,moves,comptime,total",
      "check's stages",
    );
    assert(
      /\nmain\.fsh +\d+\.\d ms +\d+\.\d ms +\d+\.\d ms +\d+\n/.test(
        checked.err,
      ),
      `no line for main.fsh in the table of files: ${checked.err}`,
    );
    const json = join(p, "timings.json");
    const quiet = fishcIn(p, ["check", "main.fsh", "--timings-json", json]);
    ran(quiet, 0, "", "", "fishc check --timings-json alone");
    const written = read(json);
    assert(
      written.startsWith('{"version":1,') &&
        written.includes('"files":[') &&
        written.includes('"file":"main.fsh"') &&
        written.includes('"stage":"check"'),
      `--timings-json wrote: ${written}`,
    );
    ran(
      fishcIn(p, ["check", "main.fsh"]),
      0,
      "",
      "",
      "fishc check without --timings",
    );
    const ir = fishcIn(p, ["build", "main.fsh", "--emit-llvm", "--timings"]);
    assert(ir.out.includes('@"fsh.main"'), "no fsh.main in the IR");
    same(
      names(ir.err),
      "parse,macros,check,moves,comptime,codegen,total",
      "--emit-llvm's stages",
    );
    const bad = fishcIn(p, [
      "check",
      "--timings",
      dir(root, "timings-bad", [
        ["bad.fsh", `function main() { const n: i64 = "no"; }\n`],
      ]) + "/bad.fsh",
    ]);
    assert(bad.code === 1, `exited with ${bad.code}`);
    assert(
      !bad.err.includes(" ms"),
      `a failed check printed timings: ${bad.err}`,
    );
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "fishc build and run --timings print every stage, saying which objects were built or cached",
  () => {
    const root = scratch("fish-cli-");
    const p = dir(root, "timings-build", [["main.fsh", timedProgram()]]);
    const all =
      "parse,macros,check,moves,comptime,codegen,instrument,split,runtime,compile,link,total";
    // A cache of its own, so the first build compiles the runtime's objects and the second reuses them.
    const cache = [`FISH_CACHE_DIR=${join(p, "cache")}`];
    const first = fishcIn(p, ["build", "main.fsh", "--timings"], cache.clone());
    same(names(first.err), all, "the first build's stages");
    const firstNote = stages(first.err)[8].note ?? "";
    assert(
      /^built program, runtime, std, .+; 0 cached$/.test(firstNote),
      `the first build's runtime note: ${firstNote}`,
    );
    const again = fishcIn(p, ["build", "main.fsh", "--timings"], cache);
    assert(again.code === 0, `the second build exited with ${again.code}`);
    const againNote = stages(again.err)[8].note ?? "";
    assert(
      /^\d+ cached$/.test(againNote),
      `the second build's runtime note: ${againNote}`,
    );
    same(ranOut(join(p, "main")), "55\n", "the program");
    const run = fishcIn(p, ["run", "main.fsh", "--timings", "--release"]);
    assert(run.code === 0, `fishc run exited with ${run.code}`);
    same(run.out, "55\n", "fishc run's output");
    same(names(run.err), all, "fishc run's stages");
    ran(
      fishcIn(p, ["build", "main.fsh", "--lib", "--timings"]),
      2,
      "",
      "fishc build: '--timings' times an executable's build; leave out '--lib' to time the program it would be built from\n",
      "--lib --timings",
    );
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "fishc --timings=functions prints per-function check, codegen and instance counts",
  () => {
    const root = scratch("fish-cli-");
    const p = dir(root, "timings-functions", [
      [
        "main.fsh",
        `function id<T>(x: T): T { return x; }\nfunction main() { console.log(id(1), id("a"), id(true)); }\n`,
      ],
    ]);
    const checked = fishcIn(p, ["check", "main.fsh", "--timings=functions"]);
    assert(checked.code === 0, `check exited with ${checked.code}: ${checked.err}`);
    assert(
      checked.err.includes("function ") &&
        checked.err.includes("instances") &&
        checked.err.includes("codegen"),
      `check --timings=functions stderr:\n${checked.err}`,
    );
    const json = join(p, "timings-fn.json");
    const built = fishcIn(p, [
      "build",
      "main.fsh",
      "--timings=functions",
      "--timings-json",
      json,
    ]);
    assert(built.code === 0, `build exited with ${built.code}: ${built.err}`);
    assert(
      built.err.includes("function ") &&
        built.err.includes("instances") &&
        built.err.includes("codegen"),
      `build --timings=functions stderr:\n${built.err}`,
    );
    const written = read(json);
    assert(
      written.includes('"functions":[') &&
        written.includes('"name":"id"') &&
        written.includes('"instances":3'),
      `--timings=functions --timings-json wrote: ${written}`,
    );
    const bad = fishcIn(p, ["check", "main.fsh", "--timings=bogus"]);
    assert(bad.code === 2, `invalid --timings exited with ${bad.code}`);
    assert(
      bad.err.includes("isn't a timings view"),
      `invalid --timings stderr: ${bad.err}`,
    );
    const echoArgs = dir(root, "timings-child-args", [
      [
        "args.fsh",
        `function main() { console.log(Bun.argv.slice(2).join(",")); }\n`,
      ],
    ]);
    const passed = fishcIn(echoArgs, [
      "run",
      "args.fsh",
      "--",
      "--timings=bogus",
      "--timings=functions",
    ]);
    assert(
      passed.code === 0,
      `run with child --timings=* exited with ${passed.code}: ${passed.err}`,
    );
    same(
      passed.out,
      "--timings=bogus,--timings=functions\n",
      "child args after -- passed verbatim",
    );
    removed(root);
  },
  { timeout: 30_000 },
);

// Node's `JSON.stringify(JSON.parse(s), null, 2)` for each of `inputs`.
function nodeIndented(inputs: Ref<string[]>): string[] {
  const script = `console.log(JSON.stringify(JSON.parse(process.argv[1]).map((s) => JSON.stringify(JSON.parse(s), null, 2))));`;
  const given = JSON.stringify(inputs);
  const run = reference("cli-json-indented", `${script}\n${given}`, () =>
    ranFor("node", ["-e", script, given]),
  );
  assert(run.status === 0, `node failed: ${run.stderr}`);
  try {
    return JSON.parse<string[]>(run.stdout);
  } catch (e) {
    assert(false, `node gave: ${run.stdout}`);
    return [];
  }
}

test(
  "indented lays compact JSON out as JSON.stringify does with an indent of 2",
  () => {
    // JSON.stringify's compact output for each value the layout is checked on.
    const values = [
      `{"a":1,"b":[1,2,{"c":"x,y:\\"z"}],"d":{},"e":[],"f":null,"g":"\\\\"}`,
      "[]",
      "{}",
      "[[]]",
      `"s"`,
      "3",
      `{"n":{"m":{}}}`,
    ];
    const want = nodeIndented(values);
    assert(want.length === values.length, "node gave too few");
    for (let i: usize = 0; i < values.length; i++)
      same(indented(values[i]), want[i], values[i]);
  },
  { timeout: 30_000 },
);

test(
  "fishc parse parses a file without checking it, and reports a syntax error",
  () => {
    const root = scratch("fish-cli-");
    const at = dir(root, "parse-only", [
      ["ok.fsh", "function f(): i64 { return undefinedName; }\n"],
      ["bad.fsh", "function f( {\n"],
    ]);
    ran(fishcIn(at, ["parse", "ok.fsh"]), 0, "", "", "fishc parse ok.fsh");
    const bad = fishcIn(at, ["parse", "bad.fsh"]);
    assert(bad.code === 1, `exited with ${bad.code}`);
    assert(bad.err.includes("bad.fsh:2:1: error[E0001]"), `stderr: ${bad.err}`);
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "fishc expand prints a file with its macros, decorators and derives expanded",
  () => {
    const root = scratch("fish-cli-");
    const program = [
      "macro function withExtra(input: AstStmt): Ast[] {",
      '  return [input, quote`function ${ident("extra")}(): string { return "made"; }`, quote`function made(): i64 { return 5; }`];',
      "}",
      "@withExtra function three(): i64 { return 3; }",
      "@derive(Eq, Json) class P { x: i64 = 1; }",
      "function main() {}",
      "",
    ].join("\n");
    const at = dir(root, "expand", [
      ["main.fsh", program],
      ["bad.fsh", "@nope function f() {}\nfunction main() {}\n"],
    ]);
    const got = fishcIn(at, ["expand", "main.fsh"]);
    assert(got.code === 0, `exited with ${got.code}: ${got.err}`);
    for (const line of [
      "function three(): i64 {",
      "function extra(): string {",
      '  return "made";',
      "function made$m0(): i64 {",
      "  return 5;",
      "@derive(Json)",
      "  equals(other: Ref<this>): boolean {",
      "    return this.x === other.x;",
    ]) {
      assert(got.out.includes(`${line}\n`), `no '${line}' in:\n${got.out}`);
    }
    assert(
      !got.out.includes("@withExtra") && !got.out.includes("Eq"),
      `a decorator is left in:\n${got.out}`,
    );
    const bad = fishcIn(at, ["expand", "bad.fsh"]);
    assert(bad.code === 1, `exited with ${bad.code}`);
    assert(bad.err.includes("'nope' isn't a macro"), `stderr: ${bad.err}`);
    ran(fishcIn(at, ["expand"]), 2, "", `${usageOf("expand")}\n`, "no file");
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "fishc type prints the type and declaration site at a position",
  () => {
    const root = scratch("fish-cli-");
    const program = [
      "function twice(n: i64): i64 { return n * 2; }",
      "",
      "function main() {",
      "  let total = twice(4);",
      "  console.log(total);",
      "}",
      "",
    ].join("\n");
    const at = dir(root, "type", [
      ["main.fsh", program],
      ["bad.fsh", 'function main() { let x: i64 = "no"; }\n'],
    ]);
    ran(
      fishcIn(at, ["type", "main.fsh:5:15"]),
      0,
      "total: i64\ndefined at main.fsh:4:7\n",
      "",
      "a local's use",
    );
    const call = fishcIn(at, ["type", "main.fsh:4:15"]);
    assert(
      call.code === 0 && call.out.includes("defined at main.fsh:1:10\n"),
      `a call: ${call.code} ${call.out} ${call.err}`,
    );
    const blank = fishcIn(at, ["type", "main.fsh:2:1"]);
    assert(
      blank.code === 1 &&
        blank.err.includes("nothing at main.fsh:2:1 has a type"),
      `a blank line: ${blank.code} ${blank.err}`,
    );
    const bad = fishcIn(at, ["type", "bad.fsh:1:23"]);
    assert(
      bad.code === 1 && bad.err.includes("bad.fsh:1:"),
      `a file that doesn't check: ${bad.code} ${bad.err}`,
    );
    ran(
      fishcIn(at, ["type", "main.fsh"]),
      2,
      "",
      `${usageOf("type")}\n`,
      "no position",
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "fishc --version prints the version fish.toml gives",
  () => {
    const root = scratch("fish-cli-");
    const toml = read(join(import.meta.dir, "..", "..", "fish.toml"));
    const line = toml.split("\n").find((l) => l.startsWith("version = "));
    same(
      `version = "${VERSION}"`,
      line ?? "no version line",
      "VERSION against fish.toml",
    );
    ran(fishcIn(root, ["--version"]), 0, `fishc ${VERSION}\n`, "", "--version");
    ran(fishcIn(root, ["-V"]), 0, `fishc ${VERSION}\n`, "", "-V");
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "fishc help lists the commands, and help, --help and -h show one's usage",
  () => {
    const root = scratch("fish-cli-");
    ran(fishcIn(root, ["help"]), 0, `${overview()}\n`, "", "fishc help");
    ran(fishcIn(root, ["--help"]), 0, `${overview()}\n`, "", "fishc --help");
    ran(fishcIn(root, []), 2, "", `${overview()}\n`, "fishc alone");
    for (const c of COMMANDS) {
      const help = `${helpOf(c.name)!}\n`;
      ran(fishcIn(root, ["help", c.name]), 0, help, "", `fishc help ${c.name}`);
      ran(
        fishcIn(root, [c.name, "--help"]),
        0,
        help,
        "",
        `fishc ${c.name} --help`,
      );
    }
    ran(
      fishcIn(root, ["build", "x.fsh", "-h"]),
      0,
      `${helpOf("build")!}\n`,
      "",
      "-h after a file",
    );
    ran(
      fishcIn(root, ["help", "nope"]),
      2,
      "",
      "fishc help: 'nope' isn't a command; run 'fishc help' for the list\n",
      "help for no command",
    );
    ran(
      fishcIn(root, ["nope"]),
      2,
      "",
      "fishc: 'nope' isn't a command; run 'fishc help' for the list\n",
      "no such command",
    );
    ran(
      fishcIn(root, ["check", "--release", "x.fsh"]),
      2,
      "",
      `${usageOf("check")}\n`,
      "check with a flag it doesn't take",
    );
    ran(
      fishcIn(root, ["buidl", "x.fsh"]),
      2,
      "",
      "fishc: 'buidl' isn't a command; did you mean 'build'?\n",
      "a misspelled command",
    );
    ran(
      fishcIn(root, ["help", "tesst"]),
      2,
      "",
      "fishc help: 'tesst' isn't a command; did you mean 'test'?\n",
      "help for a misspelled command",
    );
    ran(
      fishcIn(root, ["build", "--relase", "x.fsh"]),
      2,
      "",
      "fishc: unknown option '--relase'; did you mean '--release'?\n",
      "a misspelled flag",
    );
    removed(root);
  },
  { timeout: 120_000 },
);

// What bash's completion offers for `words` typed so far in `cwd`, the last word being completed.
function bashOffers(script: string, cwd: string, words: string[]): string {
  const typed = words.map((w) => `'${w}'`).join(" ");
  const run = spawnSync(
    "bash",
    [
      "-c",
      `source ${script}; COMP_WORDS=(fishc ${typed}); COMP_CWORD=${words.length}; _fishc; printf '%s\\n' "\${COMPREPLY[@]}" | sort`,
    ],
    { cwd },
  );
  return text(run.stdout);
}

test(
  "completions read each command's flags from its usage lines",
  () => {
    same(
      flagsOf("explain-borrows").join(" "),
      "--fn --line --json --html",
      "explain-borrows",
    );
    same(
      flagsOf("fmt").join(" "),
      "-p --check --diff --exclude --range",
      "fmt, whose '-' reads stdin",
    );
    same(
      flagsOf("run").slice(0, 3).join(" "),
      "--release --overflow-checks -g",
      "run, whose '--' passes the program's arguments",
    );
    same(
      flagsOf("test").join(" "),
      "-p --release --offline --timeout --jobs --shard --repeat --failed --fail-on-skip --bail --shuffle -u --update --no-doc --seed --sim --seeds --show-output --reporter --comptime-steps --comptime-depth --target --sysroot --watch --interpret --check-unsafe --coverage --coverage-reporter --mutate -g -o --list",
      "test",
    );
    assert(
      flagsOf("build").includes("--panic") &&
        flagsOf("build").includes("--pgo-instrument") &&
        flagsOf("build").includes("--mobile"),
      `build: ${flagsOf("build").join(" ")}`,
    );
    assert(
      completionScript("powershell") === undefined,
      "a shell with no script",
    );
  },
  { timeout: 30_000 },
);

test(
  "fishc completions prints bash's script, which completes commands, flags and .fsh files",
  () => {
    const root = scratch("fish-cli-");
    const at = dir(root, "complete", [
      ["app.fsh", ""],
      ["notes.txt", ""],
      ["lib/x.fsh", ""],
    ]);
    const script = fishcIn(at, ["completions", "bash"]);
    ran(script, 0, completionScript("bash")!, "", "fishc completions bash");
    const file = join(
      dir(root, "script", [["fishc.bash", script.out]]),
      "fishc.bash",
    );
    same(
      bashOffers(file, at, ["ex"]),
      "expand\nexplain\nexplain-borrows\nexplore\n",
      "commands",
    );
    same(
      bashOffers(file, at, ["a"]),
      "add\nallocs\napp.fsh\naudit\naudit-unsafe\n",
      "commands and scripts",
    );
    same(
      bashOffers(file, at, ["help", "comp"]),
      "compare\ncompletions\n",
      "help's command",
    );
    same(
      bashOffers(file, at, ["explain-borrows", "app.fsh", "--"]),
      "--fn\n--html\n--json\n--line\n",
      "explain-borrows' flags",
    );
    same(
      bashOffers(file, at, ["build", "--rel"]),
      "--release\n",
      "build's flags",
    );
    same(
      bashOffers(file, at, ["check", ""]),
      "app.fsh\nlib\n",
      "files to check",
    );
    ran(
      fishcIn(at, ["completions", "nope"]),
      2,
      "",
      `${usageOf("completions")}\n`,
      "a shell with no script",
    );
    ran(
      fishcIn(at, ["completions"]),
      2,
      "",
      `${usageOf("completions")}\n`,
      "no shell",
    );
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "fishc completions prints zsh's and fish's scripts, naming every command",
  () => {
    const root = scratch("fish-cli-");
    for (const shell of ["zsh", "fish"]) {
      const got = fishcIn(root, ["completions", shell]);
      ran(got, 0, completionScript(shell)!, "", `fishc completions ${shell}`);
      for (const c of COMMANDS)
        assert(got.out.includes(` ${c.name}`), `${shell} leaves out ${c.name}`);
      const parsed = spawnSync(shell, [
        "-n",
        join(dir(root, shell, [[`fishc.${shell}`, got.out]]), `fishc.${shell}`),
      ]);
      // A shell that isn't installed can't parse the script; the script is still the table's.
      if (parsed.error === null) same(text(parsed.stderr), "", `${shell} -n`);
    }
    removed(root);
  },
  { timeout: 30_000 },
);

test(
  "process.build gives the package's version, a hash of the code, and the time only SOURCE_DATE_EPOCH sets",
  () => {
    const root = scratch("fish-cli-");
    const p = dir(root, "ident", [
      ["fish.toml", `[package]\nname = "ident"\nversion = "2.3.4"\n`],
      [
        "src/main.fsh",
        `function main() {\n  const b = process.build;\n  console.log(b.version, b.commit === "", b.hash.length, b.time ?? "none");\n  console.error(b.hash);\n}\n`,
      ],
    ]);
    ran(fishcIn(p, ["build", "-o", "plain"]), 0, "", "", "the plain build");
    same(
      ranOut(join(p, "plain")),
      "2.3.4 true 64 none\n",
      "the plain build's identity",
    );
    // The second build of the same code links what the first kept, and the hash is the code's.
    ran(fishcIn(p, ["build", "-o", "again"]), 0, "", "", "the build again");
    const hash = (exe: string) =>
      new TextDecoder().decode(spawnSync(join(p, exe), []).stderr).trim();
    same(hash("again"), hash("plain"), "the hash of a kept build");
    ran(
      fishcIn(p, ["build", "-o", "dated"], ["SOURCE_DATE_EPOCH=86400"]),
      0,
      "",
      "",
      "the dated build",
    );
    same(
      ranOut(join(p, "dated")),
      "2.3.4 true 64 1970-01-02T00:00:00.000Z\n",
      "the dated build's identity",
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "a package's [profile.dev] and [profile.release] shape its builds, and flags override them",
  () => {
    const root = scratch("fish-cli-");
    const program = `function bump(x: i64): i64 {\n  return x + 1;\n}\nfunction main() {\n  console.log(bump(9223372036854775807));\n}\n`;
    const p = dir(root, "profiles", [
      [
        "fish.toml",
        `[package]\nname = "profiles"\nversion = "1.0.0"\n[profile.dev]\noverflow-checks = false\n[profile.release]\noverflow-checks = true\nopt = 1\n`,
      ],
      ["src/main.fsh", program],
    ]);
    ran(fishcIn(p, ["build"]), 0, "", "", "the dev build");
    same(
      ranOut(join(p, "target", "debug", "profiles")),
      "-9223372036854775808\n",
      "a dev build whose profile wraps overflow",
    );
    ran(fishcIn(p, ["build", "--release"]), 0, "", "", "the release build");
    const checked = spawnSync(join(p, "target", "release", "profiles"), []);
    assert(
      checked.status === 101 &&
        text(checked.stderr).includes("attempt to add with overflow"),
      `a release build whose profile checks overflow exited ${checked.status ?? -1}: ${text(checked.stderr)}`,
    );
    ran(
      fishcIn(p, ["build", "--overflow-checks"]),
      0,
      "",
      "",
      "the dev build with --overflow-checks",
    );
    const flagged = spawnSync(join(p, "target", "debug", "profiles"), []);
    assert(
      flagged.status === 101,
      `--overflow-checks didn't override the profile: exited ${flagged.status ?? -1}`,
    );
    const bad = dir(root, "bad", [
      [
        "fish.toml",
        `[package]\nname = "bad"\nversion = "1.0.0"\n[profile.release]\npanic = "exit"\n`,
      ],
      ["src/main.fsh", program],
    ]);
    same(
      firstLine(fishcIn(bad, ["build", "--release"]).err),
      `fish.toml:5:9: error[E0905]: 'exit' isn't a panic strategy; 'panic' is "unwind" or "abort"`,
      "a bad profile",
    );
    removed(root);
  },
  { timeout: 120_000 },
);

test(
  "--opt sets the optimization level a build compiles at, and takes only clang's levels",
  () => {
    const root = scratch("fish-cli-");
    const p = dir(root, "opt", [
      [
        "main.fsh",
        `function sum(n: i64): i64 {\n  let s = 0;\n  for (let i = 0; i < n; i++) s += i * i;\n  return s;\n}\nfunction main() {\n  console.log(sum(1000));\n}\n`,
      ],
    ]);
    for (const level of ["0", "3", "z"]) {
      ran(
        fishcIn(p, ["build", "main.fsh", `--opt=${level}`, "-o", `o${level}`]),
        0,
        "",
        "",
        `--opt=${level}`,
      );
      same(
        ranOut(join(p, `o${level}`)),
        "332833500\n",
        `the --opt=${level} build`,
      );
    }
    try {
      assert(
        statSync(join(p, "o0")).size !== statSync(join(p, "o3")).size,
        "--opt=0 and --opt=3 built the same binary",
      );
    } catch (e) {
      assert(false, e.message);
    }
    same(
      fishcIn(p, ["build", "main.fsh", "--opt=4"]).err,
      "fishc build: '--opt' takes 0, 1, 2, 3, s or z, not '4'\n",
      "a level clang lacks",
    );
    same(
      fishcIn(p, ["run", "main.fsh", "--opt=2"]).err,
      "fishc run: '--opt' sets a build's optimization level; build with 'fishc build --opt=<level>'\n",
      "--opt on run",
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test("a build stopped by a signal leaves no scratch directory, and a later one removes a killed one's", () => {
  const root = scratch("fishc-stopped-");
  const at = dir(root, "p", [
    ["main.fsh", `function main() {\n  console.log("hi");\n}\n`],
  ]);
  const tmp = dir(root, "tmp");
  // One left by a process that has ended, one a running process holds, and two of that name no
  // build made: a directory others may write in, and a link to one.
  const old = dir(tmp, "fishc-run-p999999-aaaaaa");
  const held = dir(tmp, "fishc-p1-bbbbbb");
  const open = dir(tmp, "fishc-p999998-cccccc");
  const link = join(tmp, "fishc-p999997-dddddd");
  spawnSync("ln", ["-s", dir(root, "elsewhere"), link]);
  spawnSync("chmod", ["700", old, held]);
  spawnSync("chmod", ["777", open]);
  spawnSync("touch", ["-t", "202001010000", old, held, open, link]);
  const script = `
export TMPDIR="$1"
"$2" build main.fsh -g --release -o main &
build=$!
while kill -0 $build 2>/dev/null; do
  if ls "$TMPDIR" | grep -q "p$build-"; then kill -TERM $build; break; fi
done
wait $build
echo "$?"
`;
  const run = spawnSync("sh", ["-c", script, "sh", tmp, fishcPath()], {
    cwd: at,
  });
  assert(
    text(run.stdout) === "143\n",
    `exit ${text(run.stdout)}${text(run.stderr)}`,
  );
  const left = text(spawnSync("ls", [tmp]).stdout);
  same(
    left,
    "fishc-p1-bbbbbb\nfishc-p999997-dddddd\nfishc-p999998-cccccc\n",
    "what is left",
  );
  removed(root);
});

test("fishc db with no subcommand prints its usage", () => {
  const root = scratch("fishc-db-usage-");
  const run = fishcIn(root, ["db"]);
  assert(run.code !== 101 && run.err.includes("fishc db"), run.err);
  removed(root);
});

test("a program's file named as std's modules are is none of them", () => {
  const dir = scratch("fish-std-named-");
  const internal = "function main() { const cron = __cronParse; }\n";
  write(join(dir, "std:cron.fsh"), internal);
  write(
    join(dir, "std:made.fsh"),
    "export function made(): i64 { return 3; }\n",
  );
  write(
    join(dir, "main.fsh"),
    'import { made } from "./std:made.fsh";\nfunction main() { console.log(made()); }\n',
  );
  write(
    join(dir, "inner.fsh"),
    'import { parsed } from "./std:inner.fsh";\nfunction main() { parsed(); }\n',
  );
  write(
    join(dir, "std:inner.fsh"),
    'import { __retryDelay } from "std:jobs";\nexport function parsed(): void { console.log(__retryDelay(1000, 1)); }\n',
  );
  const entry = fishcIn(dir, ["check", "std:cron.fsh"]);
  assert(
    entry.code === 1 && entry.err.includes("'__cronParse' is internal to std"),
    entry.err,
  );
  const imported = fishcIn(dir, ["check", "inner.fsh"]);
  assert(
    imported.code === 1 &&
      imported.err.includes("'__retryDelay' is internal to std:jobs"),
    imported.err,
  );
  const plain = fishcIn(dir, ["run", "main.fsh"]);
  assert(plain.code === 0 && plain.out === "3\n", plain.err);
  removed(dir);
});

test(
  "fishc build --emit-llvm --panic=abort emits no invoke or landingpad instructions",
  () => {
    const root = scratch("fish-cli-abort-ir-");
    const at = dir(root, "abort-ir", [
      [
        "main.fsh",
        'function work(n: i64): string {\n  const s = "a" + n;\n  return s + "!";\n}\nfunction main() {\n  const keep = "k" + 1;\n  console.log(work(2), keep);\n}\n',
      ],
    ]);
    const unwind = fishcIn(at, ["build", "main.fsh", "--emit-llvm"]);
    assert(unwind.code === 0, `unwind emit exited with ${unwind.code}: ${unwind.err}`);
    assert(
      unwind.out.includes("landingpad") && unwind.out.includes("invoke "),
      "expected default unwind IR to contain invoke and landingpad",
    );
    const aborted = fishcIn(at, [
      "build",
      "main.fsh",
      "--emit-llvm",
      "--panic=abort",
    ]);
    assert(aborted.code === 0, `abort emit exited with ${aborted.code}: ${aborted.err}`);
    assert(
      !aborted.out.includes("landingpad") && !aborted.out.includes("invoke "),
      "expected --panic=abort IR to contain no invoke or landingpad",
    );
    removed(root);
  },
  { timeout: 30_000 },
);
