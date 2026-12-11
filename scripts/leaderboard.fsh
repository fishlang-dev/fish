// Writes the portability leaderboard, a static page, from the rankings scripts/corpus.fsh
// --record kept in benchmarks/rankings and the pins in benchmarks/corpus.json. It only writes
// files; docs/leaderboard.md says how a release publishes them.
//   fishc run scripts/leaderboard.fsh -- [--rankings <dir>] [--out <dir>]
import {
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  writeFileSync,
} from "std:fs";
import { join, resolve } from "std:path";
import { readCorpus, type Corpus } from "./pinned.fsh";
import { ordered, page, readRelease, type Release } from "./standings.fsh";

const ROOT = resolve(import.meta.dir, "..");
const USAGE =
  "usage: fishc run scripts/leaderboard.fsh -- [--rankings <dir>] [--out <dir>]";

function fail(message: string): never {
  console.error(`leaderboard: ${message}`);
  return process.exit(1);
}

function main(): void throws IoError {
  let rankings = join(ROOT, "benchmarks", "rankings");
  let out = join(ROOT, "build", "leaderboard");
  const args = process.argv.slice(2);
  for (let i: usize = 0; i < args.length; i++) {
    const a = args[i]!;
    if (a === "--rankings" && i + 1 < args.length)
      rankings = resolve(args[++i]!);
    else if (a === "--out" && i + 1 < args.length) out = resolve(args[++i]!);
    else fail(USAGE);
  }
  let releases: Release[] = [];
  if (existsSync(rankings)) {
    for (const name of readdirSync(rankings)) {
      if (!name.endsWith(".json")) continue;
      try {
        releases.push(readRelease(readFileSync(join(rankings, name), "utf8")));
      } catch (e) {
        fail(`${name}: ${e.message}`);
      }
    }
  }
  let corpus: Corpus = { repos: [] };
  try {
    corpus = readCorpus(
      readFileSync(join(ROOT, "benchmarks", "corpus.json"), "utf8"),
    );
  } catch (e) {
    fail(`benchmarks/corpus.json: ${e.message}`);
  }
  mkdirSync(out, { recursive: true });
  writeFileSync(join(out, "index.html"), page(corpus, ordered(releases)));
  console.log(
    `wrote the leaderboard of ${releases.length} release${releases.length === 1 ? "" : "s"} to ${join(out, "index.html")}`,
  );
}
