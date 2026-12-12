// `fishc bench`: top-level `bench()` blocks left out of builds, built optimized and timed with a
// warmup and statistics, with `blackBox` keeping the optimizer from deleting the work.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { fishc, removed, scratch, text } from "./support.fsh";

function write(path: string, contents: string): void {
  try {
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

const BENCHES = `function fib(n: i64): i64 {
  return n < 2 ? n : fib(n - 1) + fib(n - 2);
}

bench("fib 15", () => {
  blackBox(fib(blackBox(15)));
});

bench("sum", () => {
  let s: i64 = 0;
  for (let i: i64 = 0; i < 100; i++) s += blackBox(i);
  blackBox(s);
});

function main() {
  console.log("normal build works");
}
`;

test("a build leaves bench blocks out", () => {
  const dir = scratch("fish-bench-build-");
  try {
    const file = join(dir, "benches.fsh");
    write(file, BENCHES);
    const bin = join(dir, "app");
    const built = fishc(dir, ["build", file, "-o", bin, "--release"]);
    assert(built.code === 0, `build failed: ${built.err}`);
    const ran = spawnSync(bin, [], { cwd: dir });
    assert(ran.status === 0, "the program exited non-zero");
    assert(
      text(ran.stdout) === "normal build works\n",
      `unexpected output: ${text(ran.stdout)}`,
    );
  } finally {
    removed(dir);
  }
});

test("fishc bench --list names the benchmarks, filtered by name", () => {
  const dir = scratch("fish-bench-list-");
  try {
    const file = join(dir, "benches.fsh");
    write(file, BENCHES);
    const listed = fishc(dir, ["bench", file, "--list"]);
    assert(listed.code === 0, `bench --list failed: ${listed.err}`);
    assert(
      listed.out === "benches.fsh > fib 15\nbenches.fsh > sum\n",
      `unexpected --list output: ${listed.out}`,
    );
    const filtered = fishc(dir, ["bench", file, "sum", "--list"]);
    assert(
      filtered.out === "benches.fsh > sum\n",
      `unexpected filtered output: ${filtered.out}`,
    );
    const none = fishc(dir, ["bench", file, "nothing"]);
    assert(
      none.code === 1 &&
        none.err.includes("no benchmark's name contains 'nothing'"),
      `unexpected: ${none.err}`,
    );
  } finally {
    removed(dir);
  }
});

test("fishc bench times each benchmark and prints its statistics", () => {
  const dir = scratch("fish-bench-run-");
  try {
    const file = join(dir, "benches.fsh");
    write(file, BENCHES);
    const ran = fishc(dir, ["bench", file]);
    assert(ran.code === 0, `bench failed: ${ran.out}\n${ran.err}`);
    const lines = ran.out.trimEnd().split("\n");
    assert(lines.length === 2, `expected a line per benchmark: ${ran.out}`);
    const shape =
      /^benches\.fsh > (fib 15|sum): [0-9.]+ (ns|µs|ms|s)\/iter \(mean [0-9.]+ (ns|µs|ms|s) ± [0-9.]+ (ns|µs|ms|s), min [0-9.]+ (ns|µs|ms|s), max [0-9.]+ (ns|µs|ms|s), [0-9]+ samples of [0-9]+\)$/;
    for (const line of lines)
      assert(shape.test(line), `unexpected line: ${line}`);
    assert(
      lines[0]!.startsWith("benches.fsh > fib 15: ") &&
        lines[1]!.startsWith("benches.fsh > sum: "),
      `out of order: ${ran.out}`,
    );
    // blackBox keeps fib's work: it can't be measured as nothing.
    assert(
      !lines[0]!.includes(": 0.00 ns/iter"),
      `fib was optimized away: ${lines[0]!}`,
    );
  } finally {
    removed(dir);
  }
});

test("fishc bench reports a file with no benchmarks and a malformed one", () => {
  const dir = scratch("fish-bench-none-");
  try {
    const empty = join(dir, "empty.fsh");
    write(empty, "function main() {}\n");
    const none = fishc(dir, ["bench", empty]);
    assert(
      none.code === 0 && none.out === "no benchmarks found\n",
      `unexpected: ${none.out}${none.err}`,
    );
    const bad = join(dir, "bad.fsh");
    write(bad, `bench("a", async () => {});\n`);
    const refused = fishc(dir, ["bench", bad]);
    assert(
      refused.code === 1 && refused.err.includes("a benchmark can't be async"),
      `unexpected: ${refused.err}`,
    );
  } finally {
    removed(dir);
  }
});
