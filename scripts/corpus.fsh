// Ranks what to build next over the pinned portability corpus, benchmarks/corpus.json: each repo
// fetched at its pinned commit into the cache on first use, then its source ranked by `fishc survey
// --rank`. Names pick some of the repos. `--record` writes the ranking, with the release's version
// and the pins, to benchmarks/rankings/v<version>.json, the version being what the fishc used says,
// so each release's ranking can be kept beside the last; the record also keeps each repo's survey
// grade, which scripts/leaderboard.fsh shows.
//   fishc run scripts/corpus.fsh -- [--fishc <path>] [--plan <build-plan.md>] [--json] [--record] [<name>...]
import { spawnSync } from "std:child_process";
import {
  existsSync,
  mkdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { join, resolve } from "std:path";
import { cacheDir } from "./stage0.fsh";
import {
  checkoutOf,
  picked,
  readCorpus,
  recordText,
  versionOf,
  type Graded,
  type Pin,
} from "./pinned.fsh";

const ROOT = resolve(import.meta.dir, "..");
const USAGE =
  "usage: fishc run scripts/corpus.fsh -- [--fishc <path>] [--plan <build-plan.md>] [--json] [--record] [<name>...]";

function fail(message: string): never {
  console.error(`corpus: ${message}`);
  return process.exit(1);
}

function text(bytes: Uint8Array): string {
  return new TextDecoder().decode(bytes);
}

function git(cwd: string, args: string[]): void throws Error {
  const r = spawnSync("git", args.clone(), { cwd });
  if (r.error !== null)
    fail("git isn't on PATH, and the corpus is fetched with it");
  if (r.status !== 0)
    throw new Error(`git ${args.join(" ")}: ${text(r.stderr).trim()}`);
}

// The pin's checkout, fetched at its commit alone the first time; a marker says it finished, so a
// fetch cut short is fetched again.
function fetched(cache: string, p: Ref<Pin>): string throws IoError {
  const dir = join(cache, checkoutOf(p));
  const done = join(dir, ".fish-corpus");
  if (existsSync(done)) return dir;
  console.error(`fetching ${p.name} at ${p.commit.slice(0, 12)}`);
  rmSync(dir, { recursive: true, force: true });
  mkdirSync(dir, { recursive: true });
  try {
    git(dir, ["init", "-q"]);
    git(dir, ["fetch", "-q", "--depth", "1", p.url, p.commit]);
    git(dir, [
      "-c",
      "advice.detachedHead=false",
      "checkout",
      "-q",
      "FETCH_HEAD",
    ]);
  } catch (e) {
    rmSync(dir, { recursive: true, force: true });
    fail(`can't fetch ${p.name}: ${e.message}`);
  }
  writeFileSync(done, `${p.commit}\n`);
  return dir;
}

// A repo's grade, from `fishc survey --json` over its source, run in the cache as the ranking is.
function graded(
  fishc: string,
  cache: string,
  name: string,
  source: string,
): Graded {
  const r = spawnSync(fishc, ["survey", "--json", source], { cwd: cache });
  if (r.error !== null || r.status !== 0)
    fail(
      `${fishc} survey of ${name} exited with ${r.status ?? -1}:\n${text(r.stderr)}`,
    );
  type Survey = {
    grade: string | null;
    score: f64;
    files: usize;
    lines: usize;
  };
  try {
    const s = JSON.parse<Survey>(text(r.stdout));
    return {
      name,
      grade: s.grade,
      score: s.score,
      files: s.files,
      lines: s.lines,
    };
  } catch (e) {
    return fail(`${fishc} survey of ${name} printed no report: ${e.message}`);
  }
}

function main(): void throws IoError {
  let fishc = process.env.FISHC ?? "fishc";
  let plan: string | undefined = undefined;
  let json = false;
  let record = false;
  let names: string[] = [];
  const args = process.argv.slice(2);
  for (let i: usize = 0; i < args.length; i++) {
    const a = args[i]!;
    if (a === "--fishc" && i + 1 < args.length) fishc = args[++i]!;
    else if (a === "--plan" && i + 1 < args.length) plan = args[++i]!;
    else if (a === "--json") json = true;
    else if (a === "--record") record = true;
    else if (a.startsWith("-")) fail(USAGE);
    else names.push(a);
  }
  // The survey runs in the cache, so paths given are made absolute first.
  if (fishc.includes("/")) fishc = resolve(fishc);
  if (plan !== undefined) plan = resolve(plan!);
  if (record && names.length > 0)
    fail("--record keeps the whole corpus's ranking; leave out the names");
  let pins: Pin[] = [];
  try {
    pins = picked(
      readCorpus(readFileSync(join(ROOT, "benchmarks", "corpus.json"), "utf8")),
      names,
    );
  } catch (e) {
    fail(`benchmarks/corpus.json: ${e.message}`);
  }
  // Surveyed from the cache by relative paths, so a record names no one's home directory.
  const cache = join(cacheDir(), "corpus");
  let dirs: string[] = [];
  for (const p of pins) {
    const source = join(checkoutOf(p), p.dir);
    fetched(cache, p);
    if (!existsSync(join(cache, source)))
      fail(`${p.name} at ${p.commit.slice(0, 12)} has no '${p.dir}'`);
    dirs.push(source);
  }
  let survey = ["survey", "--rank"];
  if (json || record) survey.push("--json");
  if (plan !== undefined) survey = [...survey, "--plan", plan!];
  const r = spawnSync(fishc, [...survey, ...dirs], { cwd: cache });
  if (r.error !== null) fail(`can't run ${fishc}: ${r.error.message}`);
  if (r.status !== 0)
    fail(
      `${fishc} survey --rank exited with ${r.status ?? -1}:\n${text(r.stderr)}`,
    );
  if (!record) {
    process.stdout.write(text(r.stdout));
    return;
  }
  const v = spawnSync(fishc, ["--version"]);
  if (v.error !== null || v.status !== 0)
    fail(`can't ask ${fishc} its version`);
  let version = "";
  try {
    version = versionOf(text(v.stdout));
  } catch (e) {
    fail(e.message);
  }
  let grades: Graded[] = [];
  for (let i: usize = 0; i < pins.length; i++)
    grades.push(graded(fishc, cache, pins[i]!.name, dirs[i]!));
  const out = join(ROOT, "benchmarks", "rankings", `v${version}.json`);
  mkdirSync(join(ROOT, "benchmarks", "rankings"), { recursive: true });
  writeFileSync(out, recordText(version, pins, grades, text(r.stdout)));
  console.log(
    `recorded the ranking of ${pins.length} repos for ${version} in benchmarks/rankings/v${version}.json`,
  );
}
