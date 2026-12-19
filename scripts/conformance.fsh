// How much of TypeScript's checking fishc's checker agrees with: each case in the slice of
// TypeScript's conformance suite under tests/conformance (whose slice.txt says where it came from
// and how it was picked) is checked by a fishc and scored against the baseline tsc recorded for it.
//   fishc run scripts/conformance.fsh -- [--fishc <path>] [--verbose] [--json] [<pattern>]
//
// A measurement, not a test: it fails only when it can't run. Nothing here runs tsc, Bun or Node;
// tsc's answers are the vendored baselines. A case is checked as a copy with `function main():
// void {}` added as its last line, since a case is no program and fishc refuses one without a main,
// and every line and column above it stays where tsc saw it. The fishc is `build/fishc` unless
// `--fishc` names another. A pattern keeps the cases whose name contains it; `--verbose` lists each
// case the two disagree on, and `--json` prints the summary as one JSON object.
import { mkdtempSync, readFileSync, writeFileSync, existsSync } from "std:fs";
import { tmpdir } from "std:os";
import { basename, join, resolve } from "std:path";
import { environment, ran } from "../tests/harness.fsh";
import {
  fishCodes,
  fishLines,
  matched,
  tscLines,
  verdict,
} from "./verdicts.fsh";

const LIMIT = 30000;
const VERDICTS = [
  "both accept",
  "both refuse",
  "fish refuses valid",
  "fish misses errors",
  "fishc fails",
];

type Scored = {
  name: string;
  verdict: string;
  tsc: i64[];
  fish: i64[];
  first: string;
};
type Code = { code: string; count: i64; example: string };

function percent(n: i64, of: i64): string {
  return of === 0 ? "-" : `${(((n * 100) as f64) / (of as f64)).toFixed(1)}%`;
}

// The first error reported holding `marker`, from its `error`, or else the output's last line.
function firstError(output: string, marker: string): string {
  for (const line of output.split("\n"))
    if (line.includes(marker)) return line.slice(line.indexOf(": error") + 2);
  const lines = output.trim().split("\n");
  return lines.length > 0 ? lines[lines.length - 1]! : "";
}

async function main(): Promise<void> throws IoError {
  const root = join(import.meta.dir, "..");
  let fishc = join(root, "build", "fishc");
  let verbose = false;
  let json = false;
  let pattern = "";
  const args = process.argv.slice(2);
  for (let i = 0; i < args.length; i++) {
    const a = args[i]!;
    if (a === "--fishc" && i + 1 < args.length) fishc = resolve(args[++i]!);
    else if (a === "--verbose") verbose = true;
    else if (a === "--json") json = true;
    else pattern = a;
  }
  if (!existsSync(fishc)) {
    console.error(
      `conformance: no fishc at ${fishc}; build one with scripts/build.fsh or name one with --fishc`,
    );
    process.exit(2);
  }
  const env = environment("NO_COLOR");
  const tmp = mkdtempSync(join(tmpdir(), "fish-conformance-"));
  const asked = await ran([fishc, "--version"], tmp, env.clone(), null, LIMIT);
  const version = asked.stdout.trim();
  const dir = join(root, "tests", "conformance");
  let scored: Scored[] = [];
  let codes = new Map<string, Code>();
  for (const raw of readFileSync(join(dir, "slice.txt"), "utf8").split("\n")) {
    const path = raw.trim();
    if (path === "" || path.startsWith("#")) continue;
    const file = basename(path);
    const name = file.slice(0, -3);
    if (!name.includes(pattern)) continue;
    const src = readFileSync(join(dir, "cases", file), "utf8");
    const baseline = join(dir, "baselines", name + ".errors.txt");
    const tsc: i64[] = existsSync(baseline)
      ? tscLines(readFileSync(baseline, "utf8"), file)
      : [];
    const copy = join(tmp, file);
    writeFileSync(
      copy,
      /^(export )?(async )?function main\(/m.test(src)
        ? src
        : src + "\nfunction main(): void {}\n",
    );
    const run = await ran(
      [fishc, "check", file],
      tmp,
      env.clone(),
      null,
      LIMIT,
    );
    const output = run.stdout + run.stderr;
    const fish = fishLines(output);
    const failed =
      run.timedOut ||
      run.signal !== "" ||
      (run.exitCode !== 0 && fish.length === 0);
    const v = failed ? "fishc fails" : verdict(tsc, fish);
    if (v === "fish refuses valid") {
      for (const code of fishCodes(output)) {
        const had = codes.get(code);
        if (had === undefined)
          codes.set(code, {
            code,
            count: 1,
            example: firstError(
              output,
              code === "E????" ? ": error: " : `error[${code}]`,
            ),
          });
        else
          codes.set(code, {
            code,
            count: had!.count + 1,
            example: had!.example,
          });
      }
    }
    scored.push({
      name,
      verdict: v,
      tsc,
      fish,
      first: run.timedOut ? "timed out" : firstError(output, ": error"),
    });
  }
  let counts = new Map<string, i64>();
  for (const v of VERDICTS) counts.set(v, 0);
  let tscTotal: i64 = 0;
  let fishTotal: i64 = 0;
  let hits: i64 = 0;
  for (const s of scored) {
    counts.set(s.verdict, (counts.get(s.verdict) ?? 0) + 1);
    if (s.verdict === "fishc fails") continue;
    tscTotal += s.tsc.length as i64;
    fishTotal += s.fish.length as i64;
    hits += matched(s.tsc, s.fish);
  }
  const agreed =
    (counts.get("both accept") ?? 0) + (counts.get("both refuse") ?? 0);
  let common: Code[] = [];
  for (const c of codes.values())
    common.push({ code: c.code, count: c.count, example: c.example });
  common.sort((a, b) =>
    b.count !== a.count ? b.count - a.count : a.code < b.code ? -1 : 1,
  );
  if (json) {
    console.log(
      JSON.stringify({
        fishc: version,
        cases: scored.length,
        bothAccept: counts.get("both accept") ?? 0,
        bothRefuse: counts.get("both refuse") ?? 0,
        fishRefusesValid: counts.get("fish refuses valid") ?? 0,
        fishMissesErrors: counts.get("fish misses errors") ?? 0,
        fishcFails: counts.get("fishc fails") ?? 0,
        tscErrorLines: tscTotal,
        fishErrorLines: fishTotal,
        matchedLines: hits,
      }),
    );
    return;
  }
  if (verbose) {
    for (const s of scored) {
      if (s.verdict === "both accept") continue;
      console.log(
        `${s.name}: ${s.verdict}\n  tsc lines: ${s.tsc.join(", ")}\n  fish lines: ${s.fish.join(", ")}\n  ${s.first}\n`,
      );
    }
  }
  console.log(
    `${version} against ${scored.length} cases of TypeScript's conformance suite`,
  );
  for (const v of VERDICTS)
    console.log(
      `  ${v.padEnd(20)}${(counts.get(v) ?? 0).toString().padStart(5)}`,
    );
  console.log(
    `agrees with tsc on ${agreed} of ${scored.length} cases (${percent(agreed, scored.length as i64)})`,
  );
  console.log(
    `error lines: ${hits} of tsc's ${tscTotal} found (${percent(hits, tscTotal)}), ${hits} of fishc's ${fishTotal} also tsc's (${percent(hits, fishTotal)})`,
  );
  if (common.length > 0) {
    console.log("refusing what tsc accepts, fishc's commonest errors:");
    for (const c of common.slice(0, 10))
      console.log(
        `  ${c.code} ${c.count.toString().padStart(4)}  ${c.example}`,
      );
  }
}
