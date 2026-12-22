// `fishc test --coverage`: the MD5 LLVM keys a coverage mapping by, the table read from llvm-cov's
// lcov, and a package's tests run with coverage through the native fishc.
import { spawnSync } from "std:child_process";
import { existsSync, mkdirSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { coverageTable, lineRuns, md5Low } from "../../src/coverage.fsh";
import { fishcPath, read, removed, same, scratch, text } from "./support.fsh";

test("md5Low gives the first eight bytes of MD5, read little-endian", () => {
  const none: u8[] = [];
  same(md5Low(none).toString(16), "4b2008fd98c1dd4", "md5 of nothing");
  same(
    md5Low(new TextEncoder().encode("abc")).toString(16),
    "b04fd23c98500190",
    "md5 of abc",
  );
  // Past one 64-byte block, so the length spills into a second.
  assert(
    md5Low(new TextEncoder().encode("a".repeat(60))) ===
      md5Low(new TextEncoder().encode("a".repeat(60))),
    "md5 is the same twice",
  );
  assert(
    md5Low(new TextEncoder().encode("a".repeat(60))) !==
      md5Low(new TextEncoder().encode("a".repeat(61))),
    "md5 differs by a byte",
  );
});

test("lineRuns joins consecutive lines into ranges", () => {
  const lines: usize[] = [2, 3, 4, 7, 9, 10];
  same(lineRuns(lines), "2-4,7,9-10", "runs");
  const none: usize[] = [];
  same(lineRuns(none), "", "no lines");
});

test("coverageTable shows the package's files with their functions, lines and branches run", () => {
  const lcov = [
    "SF:/pkg/src/math.fsh",
    "FN:1,fsh.add",
    "FNDA:2,fsh.add",
    "FNF:2",
    "FNH:1",
    "DA:1,2",
    "DA:2,2",
    "DA:3,0",
    "DA:4,0",
    "DA:6,0",
    "BRF:2",
    "BRH:1",
    "LF:5",
    "LH:2",
    "end_of_record",
    "SF:/elsewhere/dep.fsh",
    "FNF:1",
    "FNH:0",
    "LF:1",
    "LH:0",
    "end_of_record",
    "",
  ].join("\n");
  same(
    coverageTable(lcov, "/pkg"),
    [
      "--------------|---------|---------|------------|-------------------",
      "File          | % Funcs | % Lines | % Branches | Uncovered Line #s",
      "--------------|---------|---------|------------|-------------------",
      "All files     |   50.00 |   40.00 |      50.00 |",
      " src/math.fsh |   50.00 |   40.00 |      50.00 | 3-4,6",
      "--------------|---------|---------|------------|-------------------",
      "",
    ].join("\n"),
    "table",
  );
});

// Runs `fishc test` with `args` in `cwd`.
function fishcTest(
  cwd: string,
  args: string[],
): { code: i64; out: string; err: string } {
  const run = spawnSync(fishcPath(), ["test", ...args], { cwd });
  return {
    code: run.status ?? -1,
    out: text(run.stdout),
    err: text(run.stderr),
  };
}

function counted(): string {
  return `export function sign(x: i64): string {
  if (x > 0) {
    return "positive";
  } else {
    return "not positive";
  }
}

export function unused(): i64 {
  return 1;
}

test("sign", () => {
  assert(sign(3) === "positive");
});
`;
}

test("--coverage prints each file's coverage, and --coverage-reporter lcov writes coverage/lcov.info", () => {
  const root = scratch("fish-coverage-");
  const dir = join(root, "pkg");
  try {
    mkdirSync(dir);
    writeFileSync(
      join(dir, "fish.toml"),
      `[package]\nname = "pkg"\nversion = "0.1.0"\n`,
    );
    writeFileSync(join(dir, "main.fsh"), counted());
  } catch (e) {
    assert(false, `can't write the package: ${e.message}`);
  }
  const run = fishcTest(dir, ["--coverage"]);
  assert(run.code === 0, `exit ${run.code}\n${run.out}\n${run.err}`);
  assert(run.out.includes("ok main.fsh > sign"), run.out);
  const row = run.out.split("\n").find((l) => l.startsWith(" main.fsh "));
  assert(row !== undefined, `no row for main.fsh:\n${run.out}`);
  // `unused` never runs, nor the else side of `sign`'s condition.
  assert(!row!.includes("100.00 |"), `main.fsh is fully covered:\n${run.out}`);
  assert(row!.includes("5"), `line 5 isn't uncovered:\n${run.out}`);
  const lcov = fishcTest(dir, ["--coverage", "--coverage-reporter", "lcov"]);
  assert(lcov.code === 0, `exit ${lcov.code}\n${lcov.out}\n${lcov.err}`);
  assert(
    existsSync(join(dir, "coverage", "lcov.info")),
    "no coverage/lcov.info",
  );
  const written = read(join(dir, "coverage", "lcov.info"));
  assert(written.includes("main.fsh") && written.includes("BRDA:2,"), written);
  removed(root);
});

test("--coverage-reporter needs --coverage, and --coverage is refused with --watch", () => {
  const root = scratch("fish-coverage-flags-");
  const dir = join(root, "pkg");
  try {
    mkdirSync(dir);
    writeFileSync(
      join(dir, "fish.toml"),
      `[package]\nname = "pkg"\nversion = "0.1.0"\n`,
    );
  } catch (e) {
    assert(false, `can't write the package: ${e.message}`);
  }
  const alone = fishcTest(dir, ["--coverage-reporter", "lcov"]);
  assert(
    alone.code !== 0 && alone.err.includes("give --coverage too"),
    alone.err,
  );
  const other = fishcTest(dir, ["--coverage", "--coverage-reporter", "html"]);
  assert(other.code !== 0 && other.err.includes("'text' or 'lcov'"), other.err);
  const watching = fishcTest(dir, ["--coverage", "--watch"]);
  assert(
    watching.code !== 0 && watching.err.includes("--watch or --interpret"),
    watching.err,
  );
  removed(root);
});

test("--coverage reads a doc example in a file the entry imports", () => {
  const root = scratch("fish-coverage-doc-");
  const dir = join(root, "pkg");
  try {
    mkdirSync(join(dir, "src"), { recursive: true });
    writeFileSync(
      join(dir, "fish.toml"),
      `[package]\nname = "pkg"\nversion = "0.1.0"\n`,
    );
    writeFileSync(
      join(dir, "src", "math.fsh"),
      "/**\n * @example\n * ```fsh\n * assert(add(1, 2) === 3);\n * ```\n */\nexport function add(a: i64, b: i64): i64 {\n  return a + b;\n}\n",
    );
    writeFileSync(
      join(dir, "src", "main.fsh"),
      'import { add } from "./math.fsh";\n\nfunction main() {\n  console.log(add(1, 2));\n}\n',
    );
  } catch (e) {
    assert(false, `can't write the package: ${e.message}`);
  }
  const run = fishcTest(dir, ["--coverage"]);
  assert(run.code === 0, `exit ${run.code}\n${run.out}\n${run.err}`);
  assert(run.out.includes("src/math.fsh |"), run.out);
  removed(root);
});
