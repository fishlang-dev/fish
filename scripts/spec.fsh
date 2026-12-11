// Scores a compiler against the language specification in docs/spec/: the golden programs tagged
// with a rule are built and run by `tests/run.fsh --spec`, which checks what any conforming
// compiler must give rather than fishc's wording, and each chapter's normative and
// implementation-specific programs are counted.
//   fishc run scripts/spec.fsh -- [--fishc <path>] [--runner <fishc>] [--verbose] [--json] [<chapter>]
//
// A measurement, not a test: it fails only when it can't run. The compiler scored is `--fishc`,
// else `build/fishc`; it is driven as fishc is (`build <file> -o <out>`, `--release`,
// `--panic=abort`). The runner script itself runs under `--runner`, else `fishc` on PATH, so a
// compiler that can't run it can still be scored. A chapter keeps the rules whose id starts with
// it; `--verbose` lists each tagged program that failed, and `--json` prints the score as one
// JSON object.
import { existsSync } from "std:fs";
import { join, resolve } from "std:path";
import { environment, ran } from "../tests/harness.fsh";
import {
  allTags,
  chapterOf,
  failedIn,
  scores,
  type Count,
  type Score,
} from "./specpages.fsh";

// A run of every spec program takes as long as the golden runner does with them.
const LIMIT = 1800000;

function shown(c: Ref<Count>): string {
  return c.total === 0
    ? "-"
    : `${c.passed}/${c.total} ${(((c.passed * 100) as f64) / (c.total as f64)).toFixed(1)}%`;
}

async function main(): Promise<void> throws IoError {
  const root = join(import.meta.dir, "..");
  let fishc = join(root, "build", "fishc");
  let runner = "fishc";
  let verbose = false;
  let json = false;
  let chapter = "";
  const args = process.argv.slice(2);
  for (let i = 0; i < args.length; i++) {
    const a = args[i]!;
    if (a === "--fishc" && i + 1 < args.length) fishc = resolve(args[++i]!);
    else if (a === "--runner" && i + 1 < args.length) runner = args[++i]!;
    else if (a === "--verbose") verbose = true;
    else if (a === "--json") json = true;
    else chapter = a;
  }
  if (!existsSync(fishc)) {
    console.error(
      `spec: no compiler at ${fishc}; build one with scripts/build.fsh or name one with --fishc`,
    );
    process.exit(2);
  }
  const tags = allTags(join(root, "tests", "programs")).filter(
    (t) => chapter === "" || chapterOf(t.rule) === chapter,
  );
  if (tags.length === 0) {
    console.error(
      `spec: no program is tagged with a rule${chapter === "" ? "" : ` of '${chapter}'`}`,
    );
    process.exit(2);
  }
  const env = environment("NO_COLOR");
  const asked = await ran([fishc, "--version"], root, env.clone(), null, 30000);
  const version = asked.stdout.trim() === "" ? fishc : asked.stdout.trim();
  const run = await ran(
    [
      runner,
      "run",
      join(root, "tests", "run.fsh"),
      "--",
      "--fishc",
      fishc,
      "--spec",
      "--no-retry",
      "--no-cache",
    ],
    root,
    env,
    null,
    LIMIT,
  );
  if (run.timedOut || !/\d+ pass/.test(run.stdout)) {
    console.error(
      `spec: tests/run.fsh didn't finish:\n${run.stdout}${run.stderr}`,
    );
    process.exit(2);
  }
  const failed = failedIn(run.stdout);
  const scored = scores(tags, failed);
  const missed = tags.filter((t) => failed.includes(t.name));
  if (json) {
    console.log(
      JSON.stringify({
        compiler: version,
        chapters: scored,
        failed: missed.map((t) => ({
          rule: t.rule,
          kind: t.kind,
          program: t.name,
        })),
      }),
    );
    return;
  }
  if (verbose)
    for (const t of missed)
      console.log(`${t.kind} ${t.rule}: ${t.name} failed`);
  console.log(`${version} against the specification in docs/spec`);
  console.log(
    `  ${"chapter".padEnd(16)}${"normative".padEnd(20)}implementation-specific`,
  );
  let all: Score = {
    chapter: "all",
    normative: { passed: 0, total: 0 },
    implementation: { passed: 0, total: 0 },
  };
  for (const s of scored) {
    console.log(
      `  ${s.chapter.padEnd(16)}${shown(s.normative).padEnd(20)}${shown(s.implementation)}`,
    );
    all.normative.passed += s.normative.passed;
    all.normative.total += s.normative.total;
    all.implementation.passed += s.implementation.passed;
    all.implementation.total += s.implementation.total;
  }
  console.log(
    `  ${"all".padEnd(16)}${shown(all.normative).padEnd(20)}${shown(all.implementation)}`,
  );
}
