// `@unstable` APIs of another package, used only when the using package's fish.toml enables their
// feature, through `fishc check` run as the native fishc on packages written to a scratch directory.
import { spawnSync } from "std:child_process";
import { mkdirSync, writeFileSync } from "std:fs";
import { dirname, join } from "std:path";
import { fishcPath, removed, scratch, text } from "./support.fsh";

type Got = { code: i64; err: string };

function check(dir: string): Got {
  const run = spawnSync(fishcPath(), ["check"], { cwd: dir });
  return { code: run.status ?? -1, err: text(run.stderr).split("\n")[0] };
}

function write(path: string, contents: string): void {
  try {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function pkg(
  root: string,
  name: string,
  extra: string,
  deps: string,
  file: string,
  src: string,
): string {
  const dir = join(root, name);
  write(
    join(dir, "fish.toml"),
    `[package]\nname = "${name}"\nversion = "0.1.0"\n${extra}\n[dependencies]\n${deps}`,
  );
  write(join(dir, "src", file), src);
  return dir;
}

// A library whose stable function calls its own unstable one, which needs no feature there.
const LIB = `/** @stable */\nexport function steady(): i64 { return fast() + 1; }\n/**\n * @unstable fast-io may change shape\n */\nexport function fast(): i64 { return 1; }\nexport class Pool {\n  /** @unstable */\n  constructor() {}\n}\n`;

test(
  "another package's unstable function is refused until the using package enables its feature",
  () => {
    const root = scratch("fish-unstable-");
    pkg(root, "lib", "", "", "lib.fsh", LIB);
    const app = pkg(
      root,
      "app",
      "",
      `lib = { path = "../lib" }\n`,
      "main.fsh",
      `import { fast, steady } from "lib";\nfunction main() {\n  console.log(steady(), fast());\n}\n`,
    );
    const got = check(app);
    const want = `src/main.fsh:3:25: error[E0912]: 'fast' is unstable: may change shape; to use it, enable its feature in fish.toml with unstable = ["fast-io"] under [package]`;
    assert(
      got.code !== 0 && got.err.endsWith(want),
      `expected\n${want}\n--- got (exit ${got.code})\n${got.err}`,
    );
    pkg(
      root,
      "app",
      `unstable = ["fast-io"]`,
      `lib = { path = "../lib" }\n`,
      "main.fsh",
      `import { fast, steady } from "lib";\nfunction main() {\n  console.log(steady(), fast());\n}\n`,
    );
    const enabled = check(app);
    assert(
      enabled.code === 0 && enabled.err === "",
      `enabled: exited with ${enabled.code}: ${enabled.err}`,
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "a bare @unstable on a constructor puts new of its class behind a feature of the class's name",
  () => {
    const root = scratch("fish-unstable-");
    pkg(root, "lib", "", "", "lib.fsh", LIB);
    const app = pkg(
      root,
      "app",
      `unstable = ["fast-io"]`,
      `lib = { path = "../lib" }\n`,
      "main.fsh",
      `import { Pool } from "lib";\nfunction main() {\n  const _p = new Pool();\n}\n`,
    );
    const got = check(app);
    assert(
      got.code !== 0 &&
        got.err.includes(
          `error[E0912]: 'Pool' is unstable; to use it, enable its feature in fish.toml with unstable = ["Pool"] under [package]`,
        ),
      `got (exit ${got.code}) ${got.err}`,
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "an unstable list that isn't feature names is refused",
  () => {
    const root = scratch("fish-unstable-");
    const app = pkg(
      root,
      "app",
      `unstable = "fast-io"`,
      "",
      "main.fsh",
      `function main() {}\n`,
    );
    const got = check(app);
    assert(
      got.code !== 0 &&
        got.err.includes(
          `error[E0905]: 'unstable' is a list of the features the package uses unstable APIs of, as in unstable = ["fast-io"]`,
        ),
      `got (exit ${got.code}) ${got.err}`,
    );
    removed(root);
  },
  { timeout: 60_000 },
);
