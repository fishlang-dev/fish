// Differential fuzzing of std against Bun: random calls to std's string, array, URL, JSON, Date
// and number APIs, built by a fishc and run natively, then run as TypeScript under Bun, and every
// call whose output differs reported.
//   fishc run scripts/stdfuzz.fsh -- [--fishc <path>] [--seed <n>] [--calls <n>] [--json] [<area>...]
//
// Opt in: nothing in the golden run or `fishc test` runs this, and nothing else here runs Bun. It
// needs `bun` on PATH, and its answers are those of the Bun it finds, whose version it prints.
//
// The calls come from scripts/fuzzcases.fsh, which reads them from std's declarations where std
// has them. A seed gives the same calls again, and every run prints its own; an area (`string`,
// `array`, `number`, `json`, `date`, `url`, `searchParams`) keeps the calls of those named. The
// fishc is `build/fishc` unless `--fishc` names another. Both runs have `TZ=UTC`.
//
// The calls are one program for each side. A call fishc refuses to compile is reported with its
// error as what Fish printed, and one that panics as `<panics>`; either is cut out and the rest
// built again. Under Bun each call is in a `try`, a throw printing `<throws>`, which a Fish panic
// agrees with. `tests/stdfuzz.txt` lists the differences that are deliberate, as
// `<call> : <bun> -> <fish>` patterns under a `## <why>` line; a difference no pattern allows fails
// the run. `--json` prints the summary as one JSON object in place of the report.
import { existsSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { environment, ran } from "../tests/harness.fsh";
import {
  agree,
  allowed,
  bunProgram,
  type Case,
  fishProgram,
  generate,
  outputs,
  refusedCase,
  Rng,
  rules,
  SOURCES,
  templates,
} from "./fuzzcases.fsh";

const BUILD_LIMIT = 600000;
const RUN_LIMIT = 60000;

// A call that differs and no rule allows.
type Difference = { call: string; body: string; bun: string; fish: string };

// What fishc's program printed for each case, cutting out and rebuilding past each case it
// refuses or that panics.
async function fishOutputs(
  fishc: string,
  cases: Ref<Case[]>,
  dir: string,
  env: Ref<{ [name: string]: string }>,
): Promise<Map<i64, string>> throws IoError {
  let got = new Map<i64, string>();
  // The cases still to run, by their place in `cases`.
  let left: i64[] = [];
  for (let i: i64 = 0; i < (cases.length as i64); i++) left.push(i);
  const file = join(dir, "main.fsh");
  const binary = join(dir, "main");
  while (left.length > 0) {
    let now: Case[] = [];
    for (const i of left)
      now.push({
        call: cases[i as usize]!.call,
        body: cases[i as usize]!.body,
      });
    const program = fishProgram(now);
    writeFileSync(file, program.text);
    const built = await ran(
      [fishc, "build", file, "-o", binary],
      dir,
      env.clone(),
      null,
      BUILD_LIMIT,
    );
    if (built.exitCode !== 0 || built.timedOut) {
      const refused = refusedCase(built.stderr + built.stdout, program.lines);
      if (refused.at < 0)
        throw new IoError(
          `fishc failed to build the generated program outside any call:\n${built.stderr}${built.stdout}`,
        );
      got.set(left[refused.at as usize]!, `<refused: ${refused.message}>`);
      left.splice(refused.at, 1);
      continue;
    }
    const run = await ran([binary], dir, env.clone(), null, RUN_LIMIT);
    const printed = outputs(run.stdout);
    let last: i64 = -1;
    for (const [k, v] of printed) {
      got.set(left[k as usize]!, v);
      if (k > last) last = k;
    }
    if (run.exitCode === 0 && !run.timedOut) break;
    // The last case to start is the one that panicked or ran past its limit.
    if (last < 0)
      throw new IoError(
        `the generated program failed before its first call:\n${run.stderr}`,
      );
    const ended = run.timedOut ? "<timed out>" : "<panics>";
    const prior = got.get(left[last as usize]!) ?? "";
    got.set(left[last as usize]!, prior === "" ? ended : `${prior}\n${ended}`);
    left = left.slice(last + 1);
  }
  return got;
}

async function main(): Promise<void> throws IoError {
  const root = join(import.meta.dir, "..");
  let fishc = join(root, "build", "fishc");
  let seed = Date.now() % 2147483646;
  let calls: i64 = 300;
  let json = false;
  let areas: string[] = [];
  const args = process.argv.slice(2);
  for (let i = 0; i < args.length; i++) {
    const a = args[i]!;
    if (a === "--fishc" && i + 1 < args.length) fishc = resolve(args[++i]!);
    else if (a === "--seed" && i + 1 < args.length)
      seed = parseInt(args[++i]!) ?? seed;
    else if (a === "--calls" && i + 1 < args.length)
      calls = Math.max(1, parseInt(args[++i]!) ?? calls);
    else if (a === "--json") json = true;
    else areas.push(a);
  }
  if (!existsSync(fishc)) {
    console.error(
      `stdfuzz: no fishc at ${fishc}; build one with scripts/build.fsh or name one with --fishc`,
    );
    process.exit(2);
  }
  let env = environment("NO_COLOR");
  env["TZ"] = "UTC";
  let version = "";
  try {
    const asked = await ran(
      ["bun", "--version"],
      root,
      env.clone(),
      null,
      RUN_LIMIT,
    );
    if (asked.exitCode === 0) version = asked.stdout.trim();
  } catch (_e) {}
  if (version === "") {
    console.error(
      "stdfuzz: this compares std's answers with Bun's, and 'bun' isn't on PATH",
    );
    process.exit(2);
  }
  let sources = new Map<string, string>();
  for (const path of SOURCES)
    sources.set(path, readFileSync(join(root, path), "utf8"));
  const all = templates(sources);
  let r = new Rng(seed);
  const cases = generate(r, all, areas, calls);
  if (cases.length === 0) {
    console.error(
      `stdfuzz: no calls in ${areas.join(", ")}; the areas are string, array, number, json, date, url and searchParams`,
    );
    process.exit(2);
  }
  const list = rules(readFileSync(join(root, "tests", "stdfuzz.txt"), "utf8"));
  const tmp = mkdtempSync(join(tmpdir(), "fish-stdfuzz-"));
  const started = performance.now();
  const ts = join(tmp, "main.ts");
  writeFileSync(ts, bunProgram(cases));
  const bunRun = await ran(
    ["bun", "run", ts],
    tmp,
    env.clone(),
    null,
    RUN_LIMIT,
  );
  if (bunRun.exitCode !== 0 || bunRun.timedOut)
    throw new IoError(`bun failed on the generated program:\n${bunRun.stderr}`);
  const bun = outputs(bunRun.stdout);
  const fish = await fishOutputs(fishc, cases, tmp, env);
  let same = 0;
  let allowedCount = 0;
  let refused = 0;
  let unexpected: Difference[] = [];
  for (let i: i64 = 0; i < (cases.length as i64); i++) {
    const c: Ref<Case> = cases[i as usize]!;
    const b = bun.get(i) ?? "<nothing>";
    const f = fish.get(i) ?? "<nothing>";
    if (agree(b, f)) same++;
    else if (allowed(list, c.call, b, f) !== "") allowedCount++;
    else {
      if (f.startsWith("<refused: ")) refused++;
      unexpected.push({ call: c.call, body: c.body, bun: b, fish: f });
    }
  }
  const seconds = (performance.now() - started) / 1000;
  if (json)
    console.log(
      JSON.stringify({
        bun: version,
        seed,
        calls: cases.length,
        same,
        differAllowed: allowedCount,
        unexpected: unexpected.clone(),
        refused,
        seconds: Math.round(seconds),
      }),
    );
  else {
    for (const u of unexpected)
      console.log(
        `differs ${u.call}\n  ${u.body.replaceAll("\n", "\n  ")}\n  bun:  ${u.bun.replaceAll("\n", "\n        ")}\n  fish: ${u.fish.replaceAll("\n", "\n        ")}\n`,
      );
    console.log(
      `bun ${version}, seed ${seed}: ${cases.length} calls, ${same} same, ${allowedCount} differ as allowed, ${unexpected.length} differ unallowed (${refused} refused by fishc), in ${seconds.toFixed(0)}s`,
    );
  }
  if (unexpected.length > 0) process.exit(1);
}
