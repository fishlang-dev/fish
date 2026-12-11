// Comptime against native: builds random well-typed programs twice, once printing `run()` computed
// as a binary runs and once printing `comptime run()` computed by the comptime interpreter while
// compiling, and fails on any program whose two answers differ in output or in their panic.
//   fishc run scripts/comptimefuzz.fsh -- [--fishc <path>] [--seed <n>] [--count <n>] [--jobs <n>] [--keep <dir>]
//
// Opt in: nothing in the golden run or `fishc test` runs this. The programs are those of seeds
// `--seed` (default 1) on, `--count` of them (default 100), each the same program every time, so
// `--seed <n> --count 1` gives one back. A program the interpreter stops at its step or depth
// limit is only counted. Each program that differs, or that fishc refused, is written to `--keep`
// (default a new temporary directory, named in the report) as `<seed>.fsh`, with the difference.
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { availableParallelism, tmpdir } from "std:os";
import { join } from "std:path";
import { environment, ran } from "../tests/harness.fsh";
import {
  comptimeFailure,
  difference,
  nativeEnding,
  program,
  type Ending,
} from "./fuzzprograms.fsh";

const BUILD_LIMIT = 120000;
const RUN_LIMIT = 10000;

// Where a worker builds and runs, and with what.
type Tools = { fishc: string; tmp: string; env: { [name: string]: string } };

type Queue = {
  seeds: i64[];
  next: Atomic<i64>;
  fishc: string;
  tmp: string;
  env: { [name: string]: string };
};

// A seed's verdict: `same`, with how both ended, `limit`, `differs` or `refused`, with what differed.
type Verdict = { seed: i64; kind: string; detail: string };

async function built(
  q: Ref<Tools>,
  file: string,
  bin: string,
): Promise<{ ok: boolean; stderr: string }> throws IoError {
  const b = await ran(
    [q.fishc, "build", file, "-o", bin],
    q.tmp,
    q.env.clone(),
    null,
    BUILD_LIMIT,
  );
  return {
    ok: b.exitCode === 0 && !b.timedOut,
    stderr: b.timedOut ? "the build ran past its limit" : b.stderr,
  };
}

async function executed(
  q: Ref<Tools>,
  bin: string,
): Promise<Ending> throws IoError {
  const r = await ran([bin], q.tmp, q.env.clone(), null, RUN_LIMIT);
  if (r.timedOut) return { kind: "broken", text: "ran past its limit" };
  return nativeEnding(r.signal === "" ? r.exitCode : -1, r.stdout, r.stderr);
}

async function judged(
  q: Ref<Tools>,
  seed: i64,
): Promise<Verdict> throws IoError {
  const dir = join(q.tmp, `${seed}`);
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, "native.fsh"), program(seed, false));
  writeFileSync(join(dir, "comptime.fsh"), program(seed, true));
  const n = await built(q, join(dir, "native.fsh"), join(dir, "native"));
  if (!n.ok) return { seed, kind: "refused", detail: n.stderr.trim() };
  const native = await executed(q, join(dir, "native"));
  const c = await built(q, join(dir, "comptime.fsh"), join(dir, "comptime"));
  let comptime = comptimeFailure(c.stderr);
  if (c.ok) comptime = await executed(q, join(dir, "comptime"));
  rmSync(dir, { recursive: true, force: true });
  if (comptime.kind === "limit") return { seed, kind: "limit", detail: "" };
  if (comptime.kind === "broken")
    return { seed, kind: "refused", detail: comptime.text };
  const d = difference(native, comptime);
  return {
    seed,
    kind: d === "" ? "same" : "differs",
    detail: d === "" ? native.kind : d,
  };
}

async function worker(q: shared<Queue>): Promise<Verdict[]> {
  let out: Verdict[] = [];
  const tools: Tools = { fishc: q.fishc, tmp: q.tmp, env: q.env.clone() };
  while (true) {
    const i = q.next.add(1);
    if (i >= (q.seeds.length as i64)) return out;
    const seed = q.seeds[i as usize]!;
    try {
      const v = await judged(tools, seed);
      out.push(v);
    } catch (e) {
      out.push({ seed, kind: "refused", detail: e.message });
    }
  }
}

function count(args: string[], i: usize, flag: string): i64 {
  const n = i < args.length ? (parseInt(args[i]!) ?? -1) : -1;
  if (n < 0) {
    console.error(`comptimefuzz: ${flag} takes a whole number`);
    process.exit(2);
  }
  return n;
}

async function main(): Promise<void> throws IoError {
  const root = join(import.meta.dir, "..");
  let fishc = join(root, "build", "fishc");
  let seed: i64 = 1;
  let total: i64 = 100;
  let jobs = availableParallelism();
  let keep = "";
  const args = process.argv.slice(2);
  for (let i = 0; i < args.length; i++) {
    const a = args[i]!;
    if (a === "--fishc" && i + 1 < args.length) fishc = args[++i]!;
    else if (a === "--seed") seed = count(args, ++i, a);
    else if (a === "--count") total = count(args, ++i, a);
    else if (a === "--jobs") jobs = Math.max(1, count(args, ++i, a));
    else if (a === "--keep" && i + 1 < args.length) keep = args[++i]!;
    else {
      console.error(
        "usage: fishc run scripts/comptimefuzz.fsh -- [--fishc <path>] [--seed <n>] [--count <n>] [--jobs <n>] [--keep <dir>]",
      );
      process.exit(2);
    }
  }
  const tmp = mkdtempSync(join(tmpdir(), "fish-comptimefuzz-"));
  let seeds: i64[] = [];
  for (let s = seed; s < seed + total; s++) seeds.push(s);
  const started = performance.now();
  const q = shared<Queue>({
    seeds: seeds.clone(),
    next: new Atomic(0),
    fishc,
    tmp,
    env: environment("NO_COLOR"),
  });
  let workers: JoinHandle<Verdict[]>[] = [];
  for (let w = 0; w < jobs; w++) workers.push(spawn(worker(q.clone())));
  let verdicts: Verdict[] = [];
  while (workers.length > 0) {
    const w = workers.pop()!;
    const got = await w;
    for (const v of got)
      verdicts.push({ seed: v.seed, kind: v.kind, detail: v.detail });
  }
  rmSync(tmp, { recursive: true, force: true });
  verdicts.sort((a, b) => a.seed - b.seed);
  let same = 0;
  let panicked = 0;
  let limit = 0;
  let failed = 0;
  for (const v of verdicts) {
    if (v.kind === "same") {
      same++;
      if (v.detail === "panic") panicked++;
    } else if (v.kind === "limit") limit++;
    else {
      if (keep === "")
        keep = mkdtempSync(join(tmpdir(), "fish-comptimefuzz-kept-"));
      mkdirSync(keep, { recursive: true });
      writeFileSync(join(keep, `${v.seed}.fsh`), program(v.seed, true));
      writeFileSync(join(keep, `${v.seed}.txt`), v.detail + "\n");
      console.log(
        `${v.kind} seed ${v.seed}\n  ${v.detail.split("\n").join("\n  ")}\n`,
      );
      failed++;
    }
  }
  const seconds = (performance.now() - started) / 1000;
  console.log(
    `${same} same (${panicked} of them panicking), ${failed} differ or refused, ${limit} past the interpreter's limits, of ${verdicts.length} programs from seed ${seed}, in ${seconds.toFixed(0)}s`,
  );
  if (failed > 0) {
    console.log(`kept in ${keep}`);
    process.exit(1);
  }
}
