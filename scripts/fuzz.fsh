// Robustness fuzzer for the Fish compiler's error contract and pipeline invariants.
//
// Usage:
//   fishc run scripts/fuzz.fsh -- [--seed <n>] [--count <n>] [--corpus <dir>]
//     [--fishc <path>] [--timeout <ms>] [--invariants] [--reduce] [--json]
//
// Mutates real programs from the corpus with a deterministic PRNG and asserts that the compiler
// never hangs, never crashes with an internal error or panic, and reports every compile error
// with a span inside the file it names. With `--invariants`, also verifies print-then-parse
// round-trip, rewrite-table idempotency, unique node IDs after lowering and macro expansion,
// and byte-identical LLVM IR across two separate compiler processes.

import { which } from "std:child_process";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { join, resolve } from "std:path";
import {
  checkAllInvariants,
  checkErrorContract,
  defaultEnv,
  loadCorpus,
  mutateProgram,
  reduceContractFailure,
  Rng,
  type ContractVerdict,
  type InvariantReport,
  type SeedProgram,
} from "./robustness.fsh";

type FuzzFailure = {
  caseIndex: i64;
  seed: i64;
  sourceProgram: string;
  mutations: string[];
  kind: string;
  detail: string;
  reduced?: string;
};

type FuzzSummary = {
  seed: i64;
  count: i64;
  compiled: i64;
  compileErrors: i64;
  failures: FuzzFailure[];
  invariantsChecked: i64;
  invariantFailures: InvariantReport[];
};

function parseWhole(args: Ref<string[]>, i: usize, flag: string): i64 {
  const n = i < args.length ? (parseInt(args[i]!) ?? -1) : -1;
  if (n < 0) {
    console.error(`fuzz: ${flag} expects a non-negative integer`);
    process.exit(2);
  }
  return n;
}

function defaultFishc(root: string): string {
  const fromEnv = process.env.FISHC ?? "";
  if (fromEnv !== "") return fromEnv;
  const local = join(root, "build", "fishc");
  if (existsSync(local)) return local;
  return which("fishc") ?? "fishc";
}

function printUsage(): void {
  console.error(
    "usage: fishc run scripts/fuzz.fsh -- [--seed <n>] [--count <n>] [--corpus <dir>] [--fishc <path>] [--timeout <ms>] [--invariants] [--reduce] [--json]",
  );
}

async function main(): Promise<void> throws IoError {
  const root = resolve(join(import.meta.dir, ".."));
  let seed: i64 = 1;
  let count: i64 = 20;
  let corpusDir = join(root, "tests", "programs");
  let fishc = defaultFishc(root);
  let timeoutMs: i64 = 15000;
  let runInvariants = false;
  let doReduce = false;
  let jsonOut = false;

  const args = process.argv.slice(2);
  for (let i: usize = 0; i < args.length; i++) {
    const a = args[i]!;
    if (a === "--seed") seed = parseWhole(args, ++i, a);
    else if (a === "--count") count = parseWhole(args, ++i, a);
    else if (a === "--corpus" && i + 1 < args.length)
      corpusDir = resolve(args[++i]!);
    else if (a === "--fishc" && i + 1 < args.length)
      fishc = resolve(args[++i]!);
    else if (a === "--timeout") timeoutMs = Math.max(100, parseWhole(args, ++i, a));
    else if (a === "--invariants") runInvariants = true;
    else if (a === "--reduce") doReduce = true;
    else if (a === "--json") jsonOut = true;
    else if (a === "--help" || a === "-h") {
      printUsage();
      process.exit(0);
    } else {
      console.error(`fuzz: unknown argument '${a}'`);
      printUsage();
      process.exit(2);
    }
  }

  if (!existsSync(corpusDir)) {
    console.error(`fuzz: corpus directory '${corpusDir}' does not exist`);
    process.exit(2);
  }

  const tmp = mkdtempSync(join(tmpdir(), "fish-robustness-"));
  const env = defaultEnv();
  let summary: FuzzSummary = {
    seed,
    count,
    compiled: 0,
    compileErrors: 0,
    failures: [],
    invariantsChecked: 0,
    invariantFailures: [],
  };

  try {
    const corpus = loadCorpus(corpusDir, join(tmp, "corpus"));
    if (corpus.length === 0) {
      rmSync(tmp, { recursive: true, force: true });
      console.error(`fuzz: no seed programs found in '${corpusDir}'`);
      process.exit(2);
    }

    let rng = new Rng(seed);
    const workDir = join(tmp, "mutated");
    mkdirSync(workDir, { recursive: true });

    for (let idx: i64 = 0; idx < count; idx++) {
      const base: Ref<SeedProgram> =
        corpus[rng.below(corpus.length as i64) as usize]!;
      const donor: Ref<SeedProgram> =
        corpus[rng.below(corpus.length as i64) as usize]!;
      const mutated = mutateProgram(base.src, rng, donor.src);
      const caseFile = join(workDir, `case_${idx}.fsh`);
      writeFileSync(caseFile, mutated.src);

      const verdict: ContractVerdict = await checkErrorContract(
        fishc,
        caseFile,
        mutated.src,
        timeoutMs,
        env,
      );
      if (verdict.ok) {
        if (verdict.kind === "compiled") summary.compiled++;
        else summary.compileErrors++;
      } else {
        let failure: FuzzFailure = {
          caseIndex: idx,
          seed,
          sourceProgram: base.name,
          mutations: mutated.mutations,
          kind: verdict.kind,
          detail: verdict.detail,
        };
        if (doReduce) {
          failure.reduced = reduceContractFailure(
            fishc,
            workDir,
            mutated.src,
            verdict.kind,
            timeoutMs,
            env,
          );
        }
        summary.failures.push(failure);
      }
    }

    if (runInvariants) {
      const invCount = Math.min(count > 0 ? count : 10, corpus.length as i64);
      const invDir = join(tmp, "invariants");
      mkdirSync(invDir, { recursive: true });
      for (let i: i64 = 0; i < invCount; i++) {
        const prog: Ref<SeedProgram> =
          corpus[rng.below(corpus.length as i64) as usize]!;
        const invFile = join(invDir, `inv_${i}.fsh`);
        writeFileSync(invFile, prog.src);
        const report = await checkAllInvariants(
          fishc,
          invFile,
          prog.src,
          timeoutMs,
          env,
        );
        summary.invariantsChecked++;
        if (!report.ok) {
          summary.invariantFailures.push({
            program: prog.name,
            ok: false,
            checks: report.checks,
          });
        }
      }
    }
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }

  const totalFailures =
    summary.failures.length + summary.invariantFailures.length;

  if (jsonOut) {
    console.log(JSON.stringify(summary));
  } else {
    console.log(
      `robustness fuzz (seed=${summary.seed}, cases=${summary.count}): ${summary.compiled} compiled, ${summary.compileErrors} compile-errors, ${summary.failures.length} contract failures`,
    );
    for (const f of summary.failures) {
      console.error(
        `FAIL case #${f.caseIndex} (${f.sourceProgram}, [${f.mutations.join(", ")}]): ${f.kind}: ${f.detail}`,
      );
      if (f.reduced !== undefined) {
        console.error(`--- reduced reproducer ---\n${f.reduced!}`);
      }
    }
    if (runInvariants) {
      console.log(
        `pipeline invariants: ${summary.invariantsChecked} programs checked, ${summary.invariantFailures.length} failures`,
      );
      for (const inv of summary.invariantFailures) {
        for (const c of inv.checks) {
          if (!c.ok) {
            console.error(
              `FAIL invariant ${c.name} on ${inv.program}: ${c.detail}`,
            );
          }
        }
      }
    }
  }

  process.exit(totalFailures === 0 ? 0 : 1);
}
