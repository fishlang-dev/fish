// The golden runner: builds and runs every program in tests/programs with a fishc binary and
// checks it against the expectations its comments state.
//   fishc run tests/run.fsh -- [--fishc <path>] [--jobs <n>] [--shard <i>/<n>] [--list]
//                               [--wine <llvm-mingw>] [--fail-fast] [--no-retry] [--slowest [<n>]]
//                               [--no-cache] [--offline] [--remote-cache <url>]
//                               [--remote-cache-key <pem-or-path>] [--update] [--spec] [--release]
//                               [--batch-files | --no-batch-files] [--worker-pool | --no-worker-pool]
//                               [--interpret] [--interpret-stats] [--diff-runtime <unit>] [<pattern>]
//
// Each program states its expectations in comments:
//   // expect: <line>   the next line of stdout, in order
//   // error: <text>    compilation must fail with a message containing <text>, and with
//                       exactly one error, so a mistake's follow-on errors fail the test
//   // errors: <n>      compilation must fail with <n> errors, its `error:` texts in order
//   // panic: <text>    the program must exit with 101 and stderr containing <text>
//   // fails: <text>    the program must exit with 1, an error escaping main, and stderr
//                       containing <text>
//   // stderr: <line>   a line of stderr; a program's `stderr:` lines must appear in it together
//                       and in order, with paths in the program's directory read from it
//   // warning: <text>  the build must warn with a message containing <text>, and a program
//                       stating any warning must give no other; one stating none may warn
//   // note: <text>     the build must print a note containing <text>, as comptime code's
//                       console.log does, or as an error or warning prints its notes
//   // note: <n>: <text>  the same, from a note pointing at line <n>
//   // mode: release    build with --release
//   // mode: overflow-checks  build with --overflow-checks, beside --release to keep its panics
//   // mode: abort      build with --panic=abort: a panic aborts (SIGABRT) instead of exiting 101
//   // mode: all-errors  build with --all-errors: errors that follow from another are shown, not folded
//   // mode: parse      only parse; passing means it parsed
//   // mode: llvm       build with --emit-llvm and run nothing; the IR is checked by:
//   // mode: sim        build with --sim and run with FISH_SIM_SEED=1 (unless // env: sets one)
//   // ir: <text>       text that must appear in the emitted IR
//   // ir-not: <text>   text that must not appear in it
//   // link: <name>     link the C library <name>, as `--link <name>` does
//   // flag: <flag>     build with `--flag <flag>`, a name or name=value std:build reads
//   // stdin: "<text>"  what the program reads on stdin, a JSON string; several are joined
//   // args: "<text>"   an argument the program runs with, a JSON string; one per argument, in order
//   // env: NAME=value  a variable set in the program's environment, beside the runner's own
//   // exit: <n>        the program must exit with <n>, in place of the 0, 101 or 1 the others imply
//   // allocs: <n>      the program must make exactly <n> heap allocations from `main` on, as the
//                       runtime counts them under FISH_ALLOCS=1, so an optimization removing some
//                       has a test that fails when they come back
//   // timeout: <s>     how many seconds the program may run before it is killed, a whole number
//                       up to 120, in place of the 10, or 30 for an `http_` or `tcp_` program
//   // os: <system>     run only on `linux` or `darwin` (several lines name several); elsewhere
//                       the program is skipped, and listed as skipped, rather than failed
// A program spanning several files is a directory holding `main.fsh`, whose comments say what
// to expect, and the files it imports.
//
// A file may hold many programs, each starting at a `// case: <name>` line and running to the
// next. Each case is built and checked on its own, as the file `<name>.fsh` holding just its
// lines, so its line numbers and messages read as they would in a file of its own; its test is
// `<file> > <name>`. Text before the first case is the file's comment and belongs to no case.
//
// With `--wine <llvm-mingw>`, every program is built for x86_64 Windows with that toolchain and run
// under Wine in the Docker image `fish-wine`, which `tests/unit/windows.fsh` builds; the repository
// and the scratch directory are mounted at their own paths, so a program's paths read as they do
// natively.
//
// The fishc is `--fishc`, else FISHC, else `fishc` on PATH. Programs are built and run as many at
// once as the machine has cores, or FISH_TEST_JOBS, or `--jobs`. A pattern keeps the tests whose
// name contains it. Each failure is printed as it is found. A program that failed while others ran
// beside it is run once more on its own when they are done, and passes if it passes then, named as
// having needed a second run: a program that waits on a timer can miss it on a busy machine;
// `--no-retry` runs none again. `--fail-fast` starts no program once one has failed, and counts
// those it didn't start. `--slowest` lists the <n> programs, 10 by default, that took longest to
// build and run. The run exits 1 if any failed.
//
// Each build is kept, by the fishc, the clang, its arguments and the program's files, under the
// cache directory's `goldens`, and a later run with the same fishc runs the kept binary instead of
// building again (`tests/goldencache.fsh`). Each program's duration is also kept there so the
// slowest programs start first on the next run and `--shard <i>/<n>` partitions the programs into
// `n` balanced slices. `--no-cache` builds everything; `--wine` keeps nothing.
//
// `--update`, which needs a pattern, rewrites the `// expect:` and `// error:` lines of each failing
// program that no longer hold from what it printed, writes them back, a case in its place in its
// file, and prints each change; a program it can't update says why (`tests/goldenupdate.fsh`).
// Nothing is run a second time.
//
// `--spec` runs only the programs with a `// spec:` line, the conformance cases of the language
// specification under docs/spec, and checks what any compiler must give: a stated error means the
// build fails, a stated panic means exit 101 (or SIGABRT under `mode: abort`), and stdout and the
// exit status are as stated. The wording of messages, warnings, notes, leak reports and allocation
// counts are fishc's own and go unchecked. `scripts/spec.fsh` runs this and scores it.
import {
  existsSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { availableParallelism, tmpdir } from "node:os";
import { basename, dirname, join } from "node:path";
import {
  binaryName,
  directive,
  environment,
  noteProblem,
  programsOf,
  ran,
  type Outcome,
  type Program,
} from "./harness.fsh";
import {
  buildKey,
  cacheable,
  cacheRoot,
  compilerRuntimeHash,
  contentHash,
  generation,
  irCacheDir,
  irKey,
  keep,
  keepIr,
  keepTimings,
  keptBinary,
  keptBuild,
  keptIr,
  parseShard,
  readTimings,
  runInputsOf,
  shardIndices,
  slowestFirst,
  type Shard,
} from "./goldencache.fsh";
import {
  batchBuildKey,
  keepBatchBuild,
  keptBatchBinary,
  planFileBatches,
  writeBatchFiles,
} from "./goldenbatch.fsh";
import {
  buildInterpretArgs,
  caseArgsOf,
  classifyProgramsForInterpret,
  emptyInterpretStats,
  formatInterpretScanReport,
  formatInterpretSummary,
  isInterpretEligible,
  isRunnableCase,
  verifyInterpretOutcome,
  type InterpretStats,
} from "./goldeninterpret.fsh";
import {
  defaultTarget,
  fetchMissingEntries,
  PUBLIC_KEY_ENV,
  REMOTE_URL_ENV,
  remoteGeneration,
} from "./remotecache.fsh";
import { caseReplaced, rewritten } from "./goldenupdate.fsh";
import { FishcWorker, probeWorkerSupport } from "./goldenworker.fsh";
import {
  buildCoverageMap,
  collectGitChanges,
  defaultCoverageMapPath,
  loadCoverageMap,
  saveCoverageMap,
  selectAffectedPrograms,
  type ProgramCoverageRecord,
} from "./goldencov.fsh";
import {
  hashBinary,
  hashBytes,
  isSimCacheDisabled,
  isSimCacheEligibleSource,
  readSimTestResult,
  SIM_TEST_CACHE_VERSION,
  simTestKey,
  writeSimTestResult,
  type SimTestKeyInput,
  type SimTestResult,
} from "../src/simtestcache.fsh";

// How many errors a build's printed output names.
function errorCount(text: string): i64 {
  let n = 0;
  const parts = text.split(": error[E");
  for (let i = 1; i < parts.length; i++) if (/^\d+\]/.test(parts[i]!)) n++;
  return n;
}

// A build's warnings or notes, as `kind` says, each its header line and the source lines under it.
// An error's header ends the note before it, so a failed build's notes hold only their own lines.
function reportedOf(stderr: string, kind: string): string[] {
  let chunks: string[] = [];
  let current: string[] = [];
  for (const line of stderr.split("\n")) {
    if (/^\S+:\d+:\d+: (error|warning|note)/.test(line) && current.length > 0) {
      chunks.push(current.join("\n"));
      current = [];
    }
    current.push(line);
  }
  chunks.push(current.join("\n"));
  return chunks.filter((w) => w.includes(`: ${kind}`));
}

// The most a `// timeout:` may give, so a program that hangs is still caught.
const MAX_TIMEOUT = 120;

// How long a program may run, in milliseconds: its `// timeout:`; else 30 seconds for a server or
// TCP program, since some wait on real time, like closing an idle connection, or on a name lookup
// that slows under load; else 10, past which a program has hung. A program past it is killed.
function limit(p: Ref<Program>): i64 {
  const given = directive(p.src, "timeout");
  if (given.length > 0) return (parseInt(given[0]!.trim()) ?? 10) * 1000;
  return p.label.startsWith("http_") || p.label.startsWith("tcp_")
    ? 30000
    : 10000;
}

// The modes `// mode:` may name.
const MODES = [
  "release",
  "overflow-checks",
  "abort",
  "all-errors",
  "parse",
  "llvm",
  "sim",
];

// Whether a program names `mode` in a `// mode:` directive.
function hasMode(src: string, mode: string): boolean {
  return directive(src, "mode").some((m) => m.trim() === mode);
}

// Whether `fishc build` accepts `--sim`, probed once from `fishc help build`.
async function probeSimBuildSupport(fishc: string): Promise<boolean> {
  try {
    const res = await ran(
      [fishc, "help", "build"],
      process.cwd(),
      environment("NO_COLOR"),
      null,
      15000,
    );
    return res.exitCode === 0 && res.stdout.includes("--sim");
  } catch (_e) {
    return false;
  }
}

// Why a program's `// mode:` lines can't be used, or "" when they can or it has none.
function modeProblem(src: string): string {
  for (const given of directive(src, "mode")) {
    const mode = given.trim();
    if (!MODES.includes(mode))
      return `'// mode:' names one of ${MODES.join(", ")}, not '${mode}'`;
  }
  return "";
}

// The systems `// os:` may name, as `process.platform` names them.
const SYSTEMS = ["linux", "darwin"];

// Why a program's `// os:` lines can't be used, or "" when they can or it has none.
function osProblem(src: string): string {
  for (const named of directive(src, "os"))
    if (!SYSTEMS.includes(named.trim()))
      return `'// os:' names one of ${SYSTEMS.join(", ")}, not '${named.trim()}'`;
  return "";
}

// Whether a program runs on the system `os`: its `// os:` lines name it, or it has none.
function runsOn(src: string, os: string): boolean {
  const named = directive(src, "os");
  return named.length === 0 || named.some((n) => n.trim() === os);
}

// Why a program's `// allocs:` can't be used, or "" when it can or it has none.
function allocsProblem(src: string): string {
  const given = directive(src, "allocs");
  if (given.length === 0) return "";
  if (given.length > 1) return "a program gives at most one '// allocs:'";
  return /^(0|[1-9][0-9]*)$/.test(given[0]!.trim())
    ? ""
    : `'// allocs:' takes a whole number, not '${given[0]!.trim()}'`;
}

// What the runtime says a FISH_ALLOCS=1 run allocated from `main` on, or -1 when it said nothing.
function allocated(stderr: string): i64 {
  const prefix = "fish: allocated ";
  for (const line of stderr.split("\n"))
    if (line.startsWith(prefix))
      return parseInt(line.slice(prefix.length as i64)) ?? -1;
  return -1;
}

// Why a program's `// timeout:` can't be used, or "" when it can or it has none.
function timeoutProblem(src: string): string {
  const given = directive(src, "timeout");
  if (given.length === 0) return "";
  if (given.length > 1) return "a program gives at most one '// timeout:'";
  const text = given[0]!.trim();
  const seconds = /^[1-9][0-9]{0,2}$/.test(text) ? (parseInt(text) ?? 0) : 0;
  return seconds >= 1 && seconds <= MAX_TIMEOUT
    ? ""
    : `'// timeout:' takes whole seconds from 1 to ${MAX_TIMEOUT}, not '${text}'`;
}

// What runs a built program: itself, or Wine in Docker for a Windows build.
// A program's `env:` lines reach Wine through Docker's `-e`, as the runner's FISH_LEAKS does.
function runner(
  wine: string,
  tmp: string,
  binary: string,
  vars: string[],
): string[] {
  if (wine === "") return [binary];
  let cmd = [
    "docker",
    "run",
    "--rm",
    "-i",
    "--platform",
    "linux/amd64",
    "-e",
    "FISH_LEAKS=1",
  ];
  for (const v of vars) {
    cmd.push("-e");
    cmd.push(v);
  }
  return [
    ...cmd,
    "-v",
    `${tmp}:${tmp}`,
    "-v",
    `${process.cwd()}:${process.cwd()}`,
    "-w",
    process.cwd(),
    "fish-wine",
    "wine",
    binary,
  ];
}

function nothing(): Outcome {
  return {
    failed: false,
    printed: "",
    warnings: [],
    notes: [],
    stdout: "",
    stderr: "",
    exitCode: 0,
    signal: "",
    timedOut: false,
  };
}

// Details needed to record a passing run in the IR-reuse cache once verdict() confirms it passed.
type PendingIr = {
  entry: string;
  irHash: string;
  rtHash: string;
  flags: string[];
  target: string;
  runInputs: string;
  buildStderr: string;
  binary: string;
};

// What building and running a program gave, and how the cache handled it:
// 0 = built, 1 = primary cache hit, 2 = IR-reuse hit, -1 = not cached.
type OutcomeResult = {
  run: Outcome;
  cacheKind: i64;
  pendingIr: PendingIr | undefined;
  simCacheHit: boolean;
  pendingSimKey: string;
};

async function outcome(
  fishc: string,
  tmp: string,
  p: Program,
  wine: string,
  cache: string,
  irCache: string,
  rtHash: string,
  irTarget: string,
  release: boolean,
  simBuild: boolean,
  fcWorker: Mut<FishcWorker>,
  runtimeUnit = "",
): Promise<OutcomeResult> {
  const empty = nothing();
  try {
    const parseOnly = p.src.includes("// mode: parse");
    const llvm = p.src.includes("// mode: llvm");
    const simMode = hasMode(p.src, "sim");
    const releaseMode = p.src.includes("// mode: release") || (release && !llvm);
    const unitSuffix =
      runtimeUnit === "" ? "" : `-${runtimeUnit.replaceAll("=", "-")}`;
    const out =
      parseOnly || llvm
        ? ""
        : join(
            tmp,
            binaryName(p.name) + unitSuffix + (wine === "" ? "" : ".exe"),
          );
    let extraFlags: string[] = [];
    if (!parseOnly) {
      if (wine !== "")
        for (const a of [
          "--target",
          "x86_64-w64-windows-gnu",
          "--sysroot",
          wine,
        ])
          extraFlags.push(a);
      if (releaseMode) extraFlags.push("--release");
      if (simMode && !llvm && (simBuild || releaseMode))
        extraFlags.push("--sim");
      if (p.src.includes("// mode: overflow-checks"))
        extraFlags.push("--overflow-checks");
      if (p.src.includes("// mode: abort")) extraFlags.push("--panic=abort");
      if (p.src.includes("// mode: all-errors"))
        extraFlags.push("--all-errors");
      if (!llvm && runtimeUnit !== "") {
        extraFlags.push("--runtime-unit");
        extraFlags.push(runtimeUnit);
      }
      for (const l of directive(p.src, "link")) {
        extraFlags.push("--link");
        extraFlags.push(l.split(" ")[0]!);
      }
      for (const f of directive(p.src, "flag")) {
        extraFlags.push("--flag");
        extraFlags.push(f.split(" ")[0]!);
      }
    }
    let args = parseOnly
      ? [fishc, "parse", basename(p.file)]
      : llvm
        ? [fishc, "build", basename(p.file), "--emit-llvm", ...extraFlags]
        : [fishc, "build", basename(p.file), "-o", out, ...extraFlags];
    const entry =
      cache === "" || !cacheable(p.src)
        ? ""
        : join(
            cache,
            buildKey(
              args.filter((a) => a !== fishc && a !== out),
              p,
            ),
          );
    const hit = entry === "" ? undefined : keptBuild(entry);
    let binary = hit === undefined || out === "" ? out : keptBinary(entry, p);
    const missed = hit === undefined;
    let built = hit ?? empty.clone();
    let cacheKind: i64 = missed ? 0 : 1;
    let irEntry = "";
    let irHash = "";
    let irFlags: string[] = [];
    let runIn = "";
    if (missed) {
      const canIrReuse =
        irCache !== "" &&
        rtHash !== "" &&
        runtimeUnit === "" &&
        wine === "" &&
        !parseOnly &&
        !llvm &&
        cacheable(p.src) &&
        directive(p.src, "error").length === 0;
      if (canIrReuse) {
        const irArgs = [
          fishc,
          "build",
          basename(p.file),
          "--emit-llvm",
          ...extraFlags,
        ];
        const irBuilt = await fcWorker.runArgs(
          irArgs,
          dirname(p.file),
          300000,
        );
        if (irBuilt.exitCode !== 0 || irBuilt.timedOut) {
          if (entry !== "") keep(entry, irBuilt, "", p);
          const text = `${irBuilt.stderr}${irBuilt.stdout}`;
          return {
            run: {
              ...empty,
              failed: true,
              printed:
                text === ""
                  ? `fishc exited with ${irBuilt.signal === "" ? String(irBuilt.exitCode) : irBuilt.signal}`
                  : text,
              exitCode: irBuilt.exitCode,
              signal: irBuilt.signal,
              timedOut: irBuilt.timedOut,
            },
            cacheKind: 0,
            pendingIr: undefined,
            simCacheHit: false,
            pendingSimKey: "",
          };
        }
        irHash = contentHash(irBuilt.stdout);
        irFlags = ["build", basename(p.file), ...extraFlags];
        runIn = runInputsOf(p);
        irEntry = join(
          irCache,
          irKey(irBuilt.stdout, rtHash, irFlags, irTarget, runIn),
        );
        const reused = keptIr(
          irEntry,
          irHash,
          rtHash,
          irFlags,
          irTarget,
          runIn,
        );
        if (reused !== undefined) {
          return {
            run: {
              failed: false,
              printed: "",
              warnings: reportedOf(irBuilt.stderr, "warning"),
              notes: reportedOf(irBuilt.stderr, "note:"),
              stdout: reused!.stdout,
              stderr: reused!.stderr,
              exitCode: reused!.exitCode,
              signal: reused!.signal,
              timedOut: false,
            },
            cacheKind: 2,
            pendingIr: undefined,
            simCacheHit: false,
            pendingSimKey: "",
          };
        }
      }
      built = await fcWorker.runArgs(args, dirname(p.file), 300000);
      if (entry !== "") binary = keep(entry, built, out, p);
    }
    if (built.exitCode !== 0 || built.timedOut) {
      const text = `${built.stderr}${built.stdout}`;
      return {
        run: {
          ...empty,
          failed: true,
          printed:
            text === ""
              ? `fishc exited with ${built.signal === "" ? String(built.exitCode) : built.signal}`
              : text,
          exitCode: built.exitCode,
          signal: built.signal,
          timedOut: built.timedOut,
        },
        cacheKind,
        pendingIr: undefined,
        simCacheHit: false,
        pendingSimKey: "",
      };
    }
    if (parseOnly)
      return {
        run: empty,
        cacheKind,
        pendingIr: undefined,
        simCacheHit: false,
        pendingSimKey: "",
      };
    if (llvm)
      return {
        run: {
          ...empty,
          stdout: built.stdout,
          warnings: reportedOf(built.stderr, "warning"),
          notes: reportedOf(built.stderr, "note:"),
        },
        cacheKind,
        pendingIr: undefined,
        simCacheHit: false,
        pendingSimKey: "",
      };
    const input = directive(p.src, "stdin");
    let joined = "";
    for (const i of input) joined += JSON.parse<string>(i);
    const stdin = input.length > 0 ? new TextEncoder().encode(joined) : null;
    // Every program is checked for leaks: the runtime reports what is still allocated at exit. It
    // runs where the runner does, so its paths to fixtures are relative to the repository.
    let vars = directive(p.src, "env");
    const hasAllocs = directive(p.src, "allocs").length > 0;
    if (hasAllocs) vars.push("FISH_ALLOCS=1");
    if (simMode && !vars.some((v) => v.startsWith("FISH_SIM_SEED=")))
      vars.push("FISH_SIM_SEED=1");
    let parsedArgs: string[] = [];
    for (const a of directive(p.src, "args"))
      parsedArgs.push(JSON.parse<string>(a));
    let pendingSimKey = "";
    if (
      simMode &&
      wine === "" &&
      runtimeUnit === "" &&
      cache !== "" &&
      !isSimCacheDisabled(false) &&
      isSimCacheEligibleSource(p.src)
    ) {
      const binHash = hashBinary(binary) ?? "";
      if (binHash !== "") {
        let simSeedVal = "";
        let propSeedVal = "";
        let envPairs: [string, string][] = [];
        for (const e of vars) {
          const at = e.indexOf("=");
          if (at <= 0) continue;
          const k = e.slice(0, at);
          const v = e.slice(at + 1);
          if (k === "FISH_SIM_SEED") simSeedVal = v;
          else if (k === "FISH_PROP_SEED") propSeedVal = v;
          else if (k !== "FISH_ALLOCS") envPairs.push([k, v]);
        }
        if (simSeedVal !== "") {
          const simKeyInput: SimTestKeyInput = {
            binaryHash: binHash,
            testId: p.name.clone(),
            simSeed: simSeedVal,
            propSeed: propSeedVal,
            leaks: true,
            allocs: hasAllocs,
            budgetReport: false,
            args: parsedArgs.clone(),
            stdinHash: hashBytes(stdin),
            env: envPairs,
            snapshotHash: "",
            os: process.platform,
            arch: process.arch,
          };
          const simKey = simTestKey(simKeyInput);
          const cachedSim = readSimTestResult(simKey);
          if (cachedSim !== undefined) {
            return {
              run: {
                failed: false,
                printed: "",
                warnings: reportedOf(built.stderr, "warning"),
                notes: reportedOf(built.stderr, "note:"),
                stdout: cachedSim!.stdout,
                stderr: cachedSim!.stderr,
                exitCode: cachedSim!.exitCode,
                signal: "",
                timedOut: false,
              },
              cacheKind,
              pendingIr: undefined,
              simCacheHit: true,
              pendingSimKey: "",
            };
          }
          pendingSimKey = simKey;
        }
      }
    }
    let cmd = runner(wine, tmp, binary, vars.clone());
    for (const a of parsedArgs) cmd.push(a);
    let env = environment("FISH_LEAKS");
    // A release build's panic writes a crash report; the scratch directory takes it.
    env["FISH_CRASH_DIR"] = tmp;
    for (const e of vars) {
      const at = e.indexOf("=");
      if (at > 0) env[e.slice(0, at)] = e.slice(at + 1);
    }
    const run = await ran(
      cmd,
      process.cwd(),
      env,
      stdin,
      limit(p) * (wine === "" ? 1 : 3),
    );
    const pendingIr: PendingIr | undefined =
      irEntry !== "" && !run.timedOut
        ? {
            entry: irEntry,
            irHash,
            rtHash,
            flags: irFlags,
            target: irTarget,
            runInputs: runIn,
            buildStderr: built.stderr,
            binary,
          }
        : undefined;
    return {
      run: {
        ...run,
        warnings: reportedOf(built.stderr, "warning"),
        notes: reportedOf(built.stderr, "note:"),
      },
      cacheKind,
      pendingIr,
      simCacheHit: false,
      pendingSimKey,
    };
  } catch (e) {
    return {
      run: {
        ...empty,
        failed: true,
        printed: `the runner failed: ${e.message}`,
      },
      cacheKind: -1,
      pendingIr: undefined,
      simCacheHit: false,
      pendingSimKey: "",
    };
  }
}

// Runs an eligible golden program via `fishc run --interpret`, which executes pure cases in the
// comptime interpreter and falls back to native compilation automatically when needed.
async function interpretOutcome(
  fishc: string,
  tmp: string,
  p: Program,
  timeoutMs: i64,
): Promise<Outcome> {
  try {
    const caseArgs = caseArgsOf(p.src);
    const cmd = buildInterpretArgs(fishc, p.file, caseArgs);
    let env = environment("FISH_LEAKS");
    env["FISH_CRASH_DIR"] = tmp;
    return await ran(cmd, process.cwd(), env, null, timeoutMs);
  } catch (e) {
    return {
      ...nothing(),
      failed: true,
      printed: `the runner failed: ${e.message}`,
    };
  }
}

// Escapes nothing: texts are compared literally, each found after the last.
function inOrder(text: string, parts: Ref<string[]>): boolean {
  let at = 0;
  for (const part of parts) {
    const found = text.indexOf(part, at);
    if (found < 0) return false;
    at = found + (part.length as i64);
  }
  return true;
}

// A `mode: llvm` program only builds, so what it states about running has nothing to check.
const RUN_DIRECTIVES = [
  "expect",
  "panic",
  "fails",
  "stderr",
  "stdin",
  "args",
  "env",
  "exit",
  "allocs",
];

function irVerdict(src: string, ir: string): string {
  for (const key of RUN_DIRECTIVES)
    if (directive(src, key).length > 0)
      return `'// ${key}:' states what running gives, but a 'mode: llvm' program isn't run`;
  for (const text of directive(src, "ir"))
    if (!ir.includes(text)) return `expected the IR to contain '${text}'`;
  for (const text of directive(src, "ir-not"))
    if (ir.includes(text)) return `expected the IR not to contain '${text}'`;
  return "";
}

// Why the notes a build printed miss one a program's `// note:` lines state, or "" when none do.
function notesVerdict(src: string, notes: Ref<string[]>): string {
  for (const stated of directive(src, "note")) {
    const why = noteProblem(stated, notes);
    if (why !== "") return why;
  }
  return "";
}

// Why a program's outcome doesn't meet what its comments state, or "" when it does.
function verdict(p: Program, run: Outcome, spec: boolean): string {
  const src = p.src;
  const errors = directive(src, "error");
  const panics = directive(src, "panic");
  const failures = directive(src, "fails");
  const lines = directive(src, "stderr");
  const warned = directive(src, "warning");
  if (run.failed) {
    if (errors.length === 0) return run.printed;
    if (spec) {
      if (run.timedOut) return "the build timed out";
      if (run.signal !== "")
        return `fishc died with ${run.signal}:\n${run.printed}`;
      if (run.exitCode !== 1)
        return `expected exit 1 with a diagnostic, got exit ${run.exitCode}:\n${run.printed}`;
      if (
        run.printed.trim() === "" ||
        run.printed.startsWith("fishc exited with ")
      )
        return "expected a diagnostic with exit 1, got none";
      return "";
    }
    const stated = directive(src, "errors");
    const counted = stated.length > 0 ? (parseInt(stated[0]!) ?? 1) : 1;
    const got = errorCount(run.printed);
    if (got !== counted)
      return `expected ${counted} error(s), got ${got}:\n${run.printed}`;
    if (counted > 1 && !inOrder(run.printed, errors))
      return `expected the errors in order:\n  ${errors.join("\n  ")}\ngot:\n${run.printed}`;
    for (const e of errors)
      if (!run.printed.includes(e))
        return `expected an error containing '${e}', got:\n${run.printed}`;
    return notesVerdict(src, reportedOf(run.printed, "note:"));
  }
  if (errors.length > 0)
    return `expected an error containing '${errors[0]!}', but it built`;
  if (src.includes("// mode: parse")) return "";
  if (spec) return outcomeVerdict(p, run);
  const all = run.warnings.join("\n");
  for (const text of warned)
    if (!all.includes(text))
      return `expected a warning containing '${text}', got:\n${all}`;
  if (warned.length > 0)
    for (const w of run.warnings)
      if (!warned.some((text) => w.includes(text)))
        return `an unexpected warning:\n${w}`;
  const notes = notesVerdict(src, run.notes);
  if (notes !== "") return notes;
  if (src.includes("// mode: llvm")) return irVerdict(src, run.stdout);
  if (run.timedOut)
    return `it ran past ${limit(p) / 1000} seconds${directive(src, "timeout").length > 0 ? ", its '// timeout:'," : ""} and was killed`;
  let expected = "";
  for (const line of directive(src, "expect")) expected += line + "\n";
  if (run.stdout !== expected)
    return `stdout differs:\n--- expected\n${expected}--- got\n${run.stdout}--- stderr\n${run.stderr}`;
  for (const text of [...panics, ...failures])
    if (!run.stderr.includes(text))
      return `expected stderr containing '${text}', got:\n${run.stderr}`;
  if (
    lines.length > 0 &&
    !`\n${run.stderr.replaceAll(dirname(p.file) + "/", "")}`.includes(
      `\n${lines.join("\n")}\n`,
    )
  )
    return `expected stderr lines:\n${lines.join("\n")}\ngot:\n${run.stderr}`;
  const abort = src.includes("// mode: abort");
  // A panic that unwinds drops everything on the way out, so it leaks nothing either.
  if (!abort && run.stderr.includes("fish: leaked"))
    return `it leaked:\n${run.stderr}`;
  if (panics.length > 0 && abort)
    return run.signal === "SIGABRT"
      ? ""
      : `expected SIGABRT, got ${run.signal === "" ? `exit ${run.exitCode}` : run.signal}`;
  const exit = directive(src, "exit");
  const want =
    exit.length > 0
      ? (parseInt(exit[0]!) ?? 0)
      : panics.length > 0
        ? 101
        : failures.length > 0
          ? 1
          : 0;
  if (run.signal !== "")
    return `expected exit ${want}, got ${run.signal}:\n${run.stderr}`;
  if (run.exitCode !== want)
    return `expected exit ${want}, got ${run.exitCode}:\n${run.stderr}`;
  const allocs = directive(src, "allocs");
  if (allocs.length === 0) return "";
  const counted = allocated(run.stderr);
  const stated = parseInt(allocs[0]!.trim()) ?? 0;
  return counted === stated
    ? ""
    : counted < 0
      ? `expected ${stated} allocation(s) from main, but the runtime reported none:\n${run.stderr}`
      : `expected ${stated} allocation(s) from main, got ${counted}`;
}

// What `--spec` checks of a program that built: whether it finished in time, its stdout, and how
// it exited.
function outcomeVerdict(p: Ref<Program>, run: Ref<Outcome>): string {
  const src = p.src;
  if (src.includes("// mode: llvm")) return "";
  if (run.timedOut)
    return `it ran past ${limit(p) / 1000} seconds and was killed`;
  let expected = "";
  for (const line of directive(src, "expect")) expected += line + "\n";
  if (run.stdout !== expected)
    return `stdout differs:\n--- expected\n${expected}--- got\n${run.stdout}--- stderr\n${run.stderr}`;
  const panics = directive(src, "panic").length > 0;
  if (panics && src.includes("// mode: abort"))
    return run.signal === "SIGABRT"
      ? ""
      : `expected SIGABRT, got ${run.signal === "" ? `exit ${run.exitCode}` : run.signal}`;
  const exit = directive(src, "exit");
  const want =
    exit.length > 0
      ? (parseInt(exit[0]!) ?? 0)
      : panics
        ? 101
        : directive(src, "fails").length > 0
          ? 1
          : 0;
  if (run.signal !== "")
    return `expected exit ${want}, got ${run.signal}:\n${run.stderr}`;
  return run.exitCode === want
    ? ""
    : `expected exit ${want}, got ${run.exitCode}:\n${run.stderr}`;
}

// Compares the C runtime run and Fish runtime run of the same program for `--diff-runtime`.
function diffVerdict(
  unit: string,
  cRun: Ref<Outcome>,
  fishRun: Ref<Outcome>,
): string {
  if (cRun.failed !== fishRun.failed) {
    return cRun.failed
      ? `runtime unit '${unit}' differential mismatch: ${unit}=c failed to build while ${unit}=fish succeeded\n--- c\n${cRun.printed}`
      : `runtime unit '${unit}' differential mismatch: ${unit}=c built while ${unit}=fish failed to build\n--- fish\n${fishRun.printed}`;
  }
  if (cRun.timedOut !== fishRun.timedOut)
    return `runtime unit '${unit}' differential mismatch: timedOut c=${cRun.timedOut} vs fish=${fishRun.timedOut}`;
  if (cRun.signal !== fishRun.signal)
    return `runtime unit '${unit}' differential mismatch: signal c='${cRun.signal}' vs fish='${fishRun.signal}'`;
  if (cRun.exitCode !== fishRun.exitCode)
    return `runtime unit '${unit}' differential mismatch: exit code c=${cRun.exitCode} vs fish=${fishRun.exitCode}\n--- c stderr\n${cRun.stderr}--- fish stderr\n${fishRun.stderr}`;
  if (cRun.stdout !== fishRun.stdout)
    return `runtime unit '${unit}' differential mismatch: stdout differs\n--- ${unit}=c\n${cRun.stdout}--- ${unit}=fish\n${fishRun.stdout}`;
  if (cRun.stderr !== fishRun.stderr)
    return `runtime unit '${unit}' differential mismatch: stderr differs\n--- ${unit}=c\n${cRun.stderr}--- ${unit}=fish\n${fishRun.stderr}`;
  return "";
}

// A unit of work for a worker: either a single program (`batchFile === ""`) or a file batch
// compiling multiple eligible cases from one multi-case file into a single binary.
type WorkItem = {
  batchFile: string;
  programIndices: usize[];
};

// `stop` is set once a program fails under `--fail-fast`, `started` counts the programs taken.
type Queue = {
  programs: Program[];
  work: WorkItem[];
  next: Atomic<i64>;
  fishc: string;
  tmp: string;
  wine: string;
  cache: string;
  irCache: string;
  rtHash: string;
  irTarget: string;
  failFast: boolean;
  update: boolean;
  spec: boolean;
  release: boolean;
  simBuild: boolean;
  interpret: boolean;
  workerPool: boolean;
  recordCoverage: boolean;
  diffRuntime: string;
  stop: Atomic<i64>;
  started: Atomic<i64>;
};

// A program's place in the queue and how long it took, in milliseconds.
type Timed = { at: i64; ms: f64 };

// A program's text rewritten by `--update`, the lines changed, and why it fails still, or "".
type Update = { at: i64; src: string; changes: string[]; still: string };

// What a worker saw: the programs that failed, by their place in the queue, each one's time,
// under `--update` the programs it rewrote, and cache hit counts.
type Seen = {
  failed: i64[];
  times: Timed[];
  updates: Update[];
  coverage: ProgramCoverageRecord[];
  primaryHits: i64;
  irHits: i64;
  simCacheHits: i64;
  builtCount: i64;
  interpretStats: InterpretStats;
};

// More failures than this are no accident of timing, and running each again alone would take longer
// than the run did.
const SECOND_RUNS = 20;

function finishOutcome(
  q: shared<Queue>,
  i: i64,
  p: Ref<Program>,
  run: Ref<Outcome>,
  initialWhy: string,
  elapsedMs: f64,
  failed: Mut<i64[]>,
  times: Mut<Timed[]>,
  updates: Mut<Update[]>,
): void {
  let why = initialWhy;
  times.push({ at: i, ms: elapsedMs });
  if (why !== "" && q.update && p.problem === "") {
    const r = rewritten(p.src, run);
    if (r.problem === "" && r.changes.length > 0) {
      const still = verdict(
        { ...p.clone(), src: r.src.clone() },
        run.clone(),
        false,
      );
      updates.push({ at: i, src: r.src, changes: r.changes, still });
      if (still !== "") failed.push(i);
      return;
    }
    why = `${why.trimEnd()}\nnot updated: ${r.problem === "" ? "its '// expect:' and '// error:' lines already hold" : r.problem}`;
  }
  if (why !== "") {
    failed.push(i);
    if (q.failFast) q.stop.store(1);
    console.log(`fail ${p.name}\n${why.trimEnd()}\n`);
  }
}

type SingleRun = { cacheKind: i64; simCacheHit: boolean; interpretKind: i64 };

async function runSingle(
  q: shared<Queue>,
  progIdx: usize,
  fcWorker: Mut<FishcWorker>,
  failed: Mut<i64[]>,
  times: Mut<Timed[]>,
  updates: Mut<Update[]>,
  coverage: Mut<ProgramCoverageRecord[]>,
): Promise<SingleRun> {
  q.started.add(1);
  const p = q.programs[progIdx]!.clone();
  const began = performance.now();
  const seen = await checked(
    q.fishc,
    q.tmp,
    p.clone(),
    q.wine,
    q.cache,
    q.irCache,
    q.rtHash,
    q.irTarget,
    q.spec,
    q.release,
    q.simBuild,
    fcWorker,
    q.diffRuntime,
    q.interpret,
  );
  if (q.recordCoverage) {
    const reached = fcWorker.takeReached();
    if (reached.length > 0) {
      coverage.push({ program: p.name.clone(), reached });
    }
  }
  finishOutcome(
    q.clone(),
    progIdx as i64,
    p,
    seen.run,
    seen.why,
    performance.now() - began,
    failed,
    times,
    updates,
  );
  return {
    cacheKind: seen.cacheKind,
    simCacheHit: seen.simCacheHit,
    interpretKind: seen.interpretKind,
  };
}

async function worker(q: shared<Queue>): Promise<Seen> {
  let failed: i64[] = [];
  let times: Timed[] = [];
  let updates: Update[] = [];
  let coverage: ProgramCoverageRecord[] = [];
  let primaryHits: i64 = 0;
  let irHits: i64 = 0;
  let simCacheHits: i64 = 0;
  let builtCount: i64 = 0;
  let interpretStats = emptyInterpretStats();
  let fcWorker = new FishcWorker(
    q.fishc.clone(),
    environment("NO_COLOR"),
    ["worker"],
    q.workerPool,
    q.recordCoverage ? q.tmp.clone() : "",
  );
  try {
    while (true) {
      if (q.stop.load() === 1) break;
      const wi = q.next.add(1);
      if (wi >= (q.work.length as i64)) break;
      const item = q.work[wi as usize]!.clone();
      if (item.batchFile === "") {
        const res = await runSingle(
          q.clone(),
          item.programIndices[0]!,
          fcWorker,
          failed,
          times,
          updates,
          coverage,
        );
        if (res.cacheKind === 1) primaryHits++;
        else if (res.cacheKind === 2) irHits++;
        else if (res.cacheKind === 0) builtCount++;
        if (res.simCacheHit) simCacheHits++;
        if (res.interpretKind === 1) {
          interpretStats.totalRunnable++;
          interpretStats.interpretedCount++;
        } else if (res.interpretKind === 2) {
          interpretStats.totalRunnable++;
          interpretStats.ineligibleCount++;
        }
        continue;
      }
      let batchPrograms: Program[] = [];
      for (const idx of item.programIndices)
        batchPrograms.push(q.programs[idx]!.clone());
      let extraFlags: string[] = [];
      if (q.wine !== "") {
        for (const a of [
          "--target",
          "x86_64-w64-windows-gnu",
          "--sysroot",
          q.wine,
        ])
          extraFlags.push(a);
      }
      if (q.release) extraFlags.push("--release");
      const batchDir = join(q.tmp, "batches", binaryName(item.batchFile));
      let batchBin = "";
      let buildMs: f64 = 0;
      let batchOk = false;
      try {
        const materialized = writeBatchFiles(batchDir, batchPrograms);
        if (materialized !== undefined) {
          const entry =
            q.cache === ""
              ? ""
              : join(
                  q.cache,
                  batchBuildKey(item.batchFile, extraFlags, batchPrograms),
                );
          const hit =
            entry === "" ? undefined : keptBatchBinary(entry, item.batchFile);
          if (hit !== undefined) {
            batchBin = hit!;
            primaryHits++;
            batchOk = true;
          } else {
            const buildStart = performance.now();
            const out = join(
              q.tmp,
              `batch_${binaryName(item.batchFile)}${q.wine === "" ? "" : ".exe"}`,
            );
            const args = [
              q.fishc,
              "build",
              "batch_main.fsh",
              "-o",
              out,
              ...extraFlags,
            ];
            const built = await fcWorker.runArgs(args, batchDir, 300000);
            buildMs = performance.now() - buildStart;
            if (built.exitCode === 0 && !built.timedOut) {
              batchBin =
                entry === ""
                  ? out
                  : keepBatchBuild(entry, built, out, item.batchFile);
              builtCount++;
              batchOk = true;
            }
          }
        }
      } catch (_e) {
        batchOk = false;
      }
      if (!batchOk) {
        // Fall back to building and running each case individually so one case's compile error
        // fails only that case while the other cases in the file still pass.
        for (const idx of item.programIndices) {
          if (q.stop.load() === 1) break;
          const res = await runSingle(
            q.clone(),
            idx,
            fcWorker,
            failed,
            times,
            updates,
            coverage,
          );
          if (res.cacheKind === 1) primaryHits++;
          else if (res.cacheKind === 2) irHits++;
          else if (res.cacheKind === 0) builtCount++;
          if (res.simCacheHit) simCacheHits++;
        }
        continue;
      }
      const buildShare = buildMs / (item.programIndices.length as f64);
      for (let c: usize = 0; c < item.programIndices.length; c++) {
        if (q.stop.load() === 1) break;
        q.started.add(1);
        const progIdx = item.programIndices[c]!;
        const p = q.programs[progIdx]!.clone();
        const caseStart = performance.now();
        let cmd = runner(q.wine, q.tmp, batchBin, []);
        cmd.push(String(c));
        let env = environment("FISH_LEAKS");
        env["FISH_CRASH_DIR"] = q.tmp;
        let run: Outcome;
        try {
          run = await ran(
            cmd,
            process.cwd(),
            env,
            null,
            limit(p) * (q.wine === "" ? 1 : 3),
          );
        } catch (e) {
          run = {
            ...nothing(),
            failed: true,
            printed: `the runner failed: ${e.message}`,
          };
        }
        const why = verdict(p.clone(), run.clone(), q.spec);
        finishOutcome(
          q.clone(),
          progIdx as i64,
          p,
          run,
          why,
          buildShare + (performance.now() - caseStart),
          failed,
          times,
          updates,
        );
      }
    }
    await fcWorker.close();
  } finally {
    fcWorker.dispose();
  }
  return {
    failed,
    times,
    updates,
    coverage,
    primaryHits,
    irHits,
    simCacheHits,
    builtCount,
    interpretStats,
  };
}

// Why a program fails, or "" when it passes, what its run gave, and how the cache handled it.
type Checked = {
  why: string;
  run: Outcome;
  cacheKind: i64;
  simCacheHit: boolean;
  interpretKind: i64;
};

// Whether a program uses timers, timeouts, or network servers that can miss a deadline under load.
function retryable(p: Ref<Program>): boolean {
  if (hasMode(p.src, "sim")) return false;
  return (
    p.label.startsWith("http_") ||
    p.label.startsWith("tcp_") ||
    directive(p.src, "timeout").length > 0 ||
    p.src.includes("sleep(") ||
    p.src.includes("setTimeout(") ||
    p.src.includes("setInterval(")
  );
}

async function checked(
  fishc: string,
  tmp: string,
  p: Program,
  wine: string,
  cache: string,
  irCache: string,
  rtHash: string,
  irTarget: string,
  spec: boolean,
  release: boolean,
  simBuild: boolean,
  fcWorker: Mut<FishcWorker>,
  diffRuntime = "",
  interpret = false,
): Promise<Checked> {
  if (p.problem !== "")
    return {
      why: p.problem,
      run: nothing(),
      cacheKind: -1,
      simCacheHit: false,
      interpretKind: 0,
    };
  const mode = modeProblem(p.src);
  if (mode !== "")
    return {
      why: mode,
      run: nothing(),
      cacheKind: -1,
      simCacheHit: false,
      interpretKind: 0,
    };
  const timing = timeoutProblem(p.src);
  if (timing !== "")
    return {
      why: timing,
      run: nothing(),
      cacheKind: -1,
      simCacheHit: false,
      interpretKind: 0,
    };
  const os = osProblem(p.src);
  if (os !== "")
    return {
      why: os,
      run: nothing(),
      cacheKind: -1,
      simCacheHit: false,
      interpretKind: 0,
    };
  const allocs = allocsProblem(p.src);
  if (allocs !== "")
    return {
      why: allocs,
      run: nothing(),
      cacheKind: -1,
      simCacheHit: false,
      interpretKind: 0,
    };
  if (interpret && isInterpretEligible(p)) {
    const timeoutMs = 300000 + limit(p);
    const run = await interpretOutcome(fishc, tmp, p.clone(), timeoutMs);
    const why = verifyInterpretOutcome(p, run, spec, timeoutMs);
    return { why, run, cacheKind: -1, simCacheHit: false, interpretKind: 1 };
  }
  const interpretKind: i64 = interpret && isRunnableCase(p) ? 2 : 0;
  if (
    diffRuntime !== "" &&
    !p.src.includes("// mode: parse") &&
    !p.src.includes("// mode: llvm") &&
    directive(p.src, "error").length === 0
  ) {
    const cRes = await outcome(
      fishc,
      tmp,
      p.clone(),
      wine,
      cache,
      "",
      "",
      "",
      release,
      simBuild,
      fcWorker,
      `${diffRuntime}=c`,
    );
    const cWhy = verdict(p.clone(), cRes.run.clone(), spec);
    if (cWhy !== "")
      return {
        why: `[${diffRuntime}=c] ${cWhy}`,
        run: cRes.run,
        cacheKind: cRes.cacheKind,
        simCacheHit: false,
        interpretKind,
      };
    const fishRes = await outcome(
      fishc,
      tmp,
      p.clone(),
      wine,
      cache,
      "",
      "",
      "",
      release,
      simBuild,
      fcWorker,
      `${diffRuntime}=fish`,
    );
    const diff = diffVerdict(diffRuntime, cRes.run, fishRes.run);
    if (diff !== "")
      return {
        why: diff,
        run: fishRes.run,
        cacheKind: fishRes.cacheKind,
        simCacheHit: false,
        interpretKind,
      };
    const fishWhy = verdict(p.clone(), fishRes.run.clone(), spec);
    if (fishWhy !== "")
      return {
        why: `[${diffRuntime}=fish] ${fishWhy}`,
        run: fishRes.run,
        cacheKind: fishRes.cacheKind,
        simCacheHit: false,
        interpretKind,
      };
    return {
      why: "",
      run: fishRes.run,
      cacheKind: fishRes.cacheKind,
      simCacheHit: false,
      interpretKind,
    };
  }
  const res = await outcome(
    fishc,
    tmp,
    p.clone(),
    wine,
    cache,
    irCache,
    rtHash,
    irTarget,
    release,
    simBuild,
    fcWorker,
  );
  const why = verdict(p.clone(), res.run.clone(), spec);
  if (why === "" && res.pendingIr !== undefined && !res.run.timedOut) {
    const pi = res.pendingIr!;
    keepIr(
      pi.entry,
      pi.irHash,
      pi.rtHash,
      pi.flags,
      pi.target,
      pi.runInputs,
      pi.buildStderr,
      res.run,
      pi.binary,
      p,
    );
  }
  if (
    why === "" &&
    res.pendingSimKey !== "" &&
    !res.run.timedOut &&
    res.run.signal === ""
  ) {
    const simEntry: SimTestResult = {
      version: SIM_TEST_CACHE_VERSION,
      key: res.pendingSimKey,
      passed: true,
      stdout: res.run.stdout.clone(),
      stderr: res.run.stderr.clone(),
      exitCode: res.run.exitCode,
      output: "",
    };
    writeSimTestResult(simEntry);
  }
  return {
    why,
    run: res.run,
    cacheKind: res.cacheKind,
    simCacheHit: res.simCacheHit,
    interpretKind,
  };
}

// Why a program fails, or "" when it passes.
async function failure(
  fishc: string,
  tmp: string,
  p: Program,
  wine: string,
  cache: string,
  irCache: string,
  rtHash: string,
  irTarget: string,
  spec: boolean,
  release: boolean,
  simBuild: boolean,
  diffRuntime = "",
  interpret = false,
): Promise<string> {
  let fcWorker = new FishcWorker(
    fishc.clone(),
    environment("NO_COLOR"),
    ["worker"],
    false,
  );
  const seen = await checked(
    fishc,
    tmp,
    p,
    wine,
    cache,
    irCache,
    rtHash,
    irTarget,
    spec,
    release,
    simBuild,
    fcWorker,
    diffRuntime,
    interpret,
  );
  return seen.why;
}

// Writes an updated program back: its own file, or its case's lines in the file holding it.
function written(
  dir: string,
  p: Ref<Program>,
  src: string,
): void throws IoError {
  const at = p.name.indexOf(" > ");
  if (at < 0) {
    writeFileSync(p.file, src);
    return;
  }
  const file = join(dir, p.name.slice(0, at));
  writeFileSync(
    file,
    caseReplaced(readFileSync(file, "utf8"), p.name.slice(at + 3), src),
  );
}

async function main(): Promise<void> throws IoError {
  let fishc = process.env.FISHC ?? "fishc";
  let jobs = availableParallelism();
  const envJobs = process.env.FISH_TEST_JOBS ?? "";
  if (envJobs !== "") {
    const parsed = /^[1-9][0-9]*$/.test(envJobs) ? (parseInt(envJobs) ?? 0) : 0;
    if (parsed < 1) {
      console.error(
        `FISH_TEST_JOBS takes a positive whole number, not '${envJobs}'`,
      );
      process.exit(2);
    }
    jobs = parsed;
  }
  let list = false;
  let pattern = "";
  let wine = "";
  let failFast = false;
  let retry = true;
  let slowest = 0;
  let caching = true;
  let offline = false;
  let remoteCacheUrl = process.env[REMOTE_URL_ENV] ?? "";
  let remoteCacheKey = process.env[PUBLIC_KEY_ENV] ?? "";
  let update = false;
  let spec = false;
  let release = false;
  let batchFiles = true;
  let workerPool = true;
  let interpret = false;
  let interpretStats = false;
  let diffRuntime = "";
  let affected = false;
  let affectedBase = "HEAD";
  let coverageMapPath = "";
  let recordCoverage = "";
  let shard: Shard | undefined = undefined;
  const args = process.argv.slice(2);
  for (let i = 0; i < args.length; i++) {
    const a = args[i]!;
    if (a === "--fishc") {
      if (i + 1 >= args.length) {
        console.error("--fishc needs a path");
        process.exit(2);
      }
      fishc = args[++i]!;
    } else if (a === "--jobs") {
      const next = i + 1 < args.length ? args[++i]! : "";
      const parsed = /^[1-9][0-9]*$/.test(next) ? (parseInt(next) ?? 0) : 0;
      if (parsed < 1) {
        console.error(`--jobs takes a positive whole number, not '${next}'`);
        process.exit(2);
      }
      jobs = parsed;
    } else if (a === "--shard" || a.startsWith("--shard=")) {
      const raw =
        a === "--shard" ? (i + 1 < args.length ? args[++i]! : "") : a.slice(8);
      const parsed = parseShard(raw);
      if (parsed === undefined) {
        console.error(
          `--shard takes <index>/<count>, the index from 1 to the count, as in '--shard 2/4', not '${raw}'`,
        );
        process.exit(2);
      }
      shard = parsed;
    } else if (a === "--list") list = true;
    else if (a === "--wine") {
      if (i + 1 >= args.length) {
        console.error("--wine needs a path");
        process.exit(2);
      }
      wine = args[++i]!;
    } else if (a === "--fail-fast") failFast = true;
    else if (a === "--no-retry") retry = false;
    else if (a === "--no-cache") caching = false;
    else if (a === "--offline") offline = true;
    else if (a === "--remote-cache" || a.startsWith("--remote-cache=")) {
      const raw =
        a === "--remote-cache"
          ? i + 1 < args.length
            ? args[++i]!
            : ""
          : a.slice(15);
      if (raw === "") {
        console.error("--remote-cache needs a URL");
        process.exit(2);
      }
      remoteCacheUrl = raw;
    } else if (
      a === "--remote-cache-key" ||
      a.startsWith("--remote-cache-key=")
    ) {
      const raw =
        a === "--remote-cache-key"
          ? i + 1 < args.length
            ? args[++i]!
            : ""
          : a.slice(19);
      if (raw === "") {
        console.error("--remote-cache-key needs a PEM string or path");
        process.exit(2);
      }
      remoteCacheKey = raw;
    } else if (a === "--update") update = true;
    else if (a === "--spec") spec = true;
    else if (a === "--release") release = true;
    else if (a === "--batch-files") batchFiles = true;
    else if (a === "--no-batch-files") batchFiles = false;
    else if (a === "--worker-pool") workerPool = true;
    else if (a === "--no-worker-pool") workerPool = false;
    else if (a === "--interpret") interpret = true;
    else if (a === "--interpret-stats") interpretStats = true;
    else if (a === "--diff-runtime" || a.startsWith("--diff-runtime=")) {
      const raw =
        a === "--diff-runtime"
          ? i + 1 < args.length
            ? args[++i]!
            : ""
          : a.slice(15);
      if (raw === "" || raw.startsWith("-") || raw.includes("=")) {
        console.error(
          `--diff-runtime takes a runtime unit name (for example '--diff-runtime strings'), not '${raw}'`,
        );
        process.exit(2);
      }
      diffRuntime = raw;
    } else if (a === "--affected" || a.startsWith("--affected=")) {
      affected = true;
      if (a.startsWith("--affected=")) {
        const raw = a.slice(11);
        if (raw === "") {
          console.error("--affected=<base-ref> needs a non-empty git ref");
          process.exit(2);
        }
        affectedBase = raw;
      }
    } else if (a === "--coverage-map" || a.startsWith("--coverage-map=")) {
      const raw =
        a === "--coverage-map"
          ? i + 1 < args.length
            ? args[++i]!
            : ""
          : a.slice(15);
      if (raw === "") {
        console.error("--coverage-map needs a file path");
        process.exit(2);
      }
      coverageMapPath = raw;
    } else if (
      a === "--record-coverage" ||
      a.startsWith("--record-coverage=")
    ) {
      const raw =
        a === "--record-coverage"
          ? i + 1 < args.length
            ? args[++i]!
            : ""
          : a.slice(18);
      if (raw === "") {
        console.error("--record-coverage needs an output path");
        process.exit(2);
      }
      recordCoverage = raw;
    } else if (a === "--slowest") {
      slowest = 10;
      if (i + 1 < args.length && /^[1-9][0-9]*$/.test(args[i + 1]!))
        slowest = parseInt(args[++i]!) ?? slowest;
    } else if (a.startsWith("-")) {
      console.error(`unknown option '${a}'`);
      process.exit(2);
    } else pattern = a;
  }
  if (update && pattern === "") {
    console.error("--update needs a pattern naming the programs to rewrite");
    process.exit(2);
  }
  if (update && diffRuntime !== "") {
    console.error("--update cannot be combined with --diff-runtime");
    process.exit(2);
  }
  if (interpret && diffRuntime !== "") {
    console.error("--interpret cannot be combined with --diff-runtime");
    process.exit(2);
  }
  if (interpret && release) {
    console.error("--interpret cannot be combined with --release");
    process.exit(2);
  }
  if (interpret && wine !== "") {
    console.error("--interpret cannot be combined with --wine");
    process.exit(2);
  }
  if (interpret && update) {
    console.error("--interpret cannot be combined with --update");
    process.exit(2);
  }
  if (interpret) batchFiles = false;
  if (recordCoverage !== "") {
    caching = false;
    batchFiles = false;
  }
  if (update) retry = false;
  const dir = join(import.meta.dir, "programs");
  const tmp = mkdtempSync(join(tmpdir(), "fishc-"));
  let exitCode: i64 = 0;
  try {
    let programs: Program[] = [];
    let entries = readdirSync(dir).filter(
      (f) => f.endsWith(".fsh") || existsSync(join(dir, f, "main.fsh")),
    );
    entries.sort();
    for (const entry of entries)
      for (const p of programsOf(dir, tmp, entry))
        if (
          p.name.includes(pattern) &&
          (!spec || directive(p.src, "spec").length > 0)
        )
          programs.push(p.clone());
    let affectedEmpty = false;
    if (affected && programs.length > 0) {
      const repoRoot = dirname(import.meta.dir);
      const mapPath =
        coverageMapPath !== ""
          ? coverageMapPath
          : defaultCoverageMapPath(repoRoot);
      const covMap = loadCoverageMap(mapPath);
      if (covMap === undefined) {
        console.log(
          `--affected: no coverage map at ${mapPath}; running all ${programs.length} programs`,
        );
      } else {
        const gitRes = collectGitChanges(repoRoot, affectedBase);
        if (!gitRes.ok) {
          console.log(
            `--affected: ${gitRes.error}; falling back to all ${programs.length} programs`,
          );
        } else {
          let allNames: string[] = [];
          for (const p of programs) allNames.push(p.name.clone());
          const sel = selectAffectedPrograms(
            covMap!,
            gitRes.changedFiles,
            gitRes.fileSources,
            allNames,
          );
          if (sel.fallbackAll) {
            console.log(
              `--affected: falling back to all ${programs.length} programs (${sel.reason})`,
            );
          } else {
            const before = programs.length;
            let keepNames = new Set<string>();
            for (const n of sel.selected) keepNames.add(n.clone());
            let filtered: Program[] = [];
            for (const p of programs) {
              if (keepNames.has(p.name)) filtered.push(p.clone());
            }
            programs = filtered;
            console.log(
              `--affected: selected ${programs.length}/${before} programs (${sel.changedFunctions.length} changed function(s))`,
            );
            if (programs.length === 0) affectedEmpty = true;
          }
        }
      }
    }
    const matched = programs.length;
    const timingsDir = cacheRoot();
    const savedTimings =
      shard !== undefined || (!list && !interpretStats)
        ? readTimings(timingsDir)
        : new Map<string, f64>();
    if (shard !== undefined && matched > 0) {
      let names: string[] = [];
      for (const p of programs) names.push(p.name.clone());
      const picked = shardIndices(
        names,
        shard!.index,
        shard!.count,
        savedTimings,
      );
      let sliced: Program[] = [];
      for (const idx of picked) sliced.push(programs[idx]!.clone());
      programs = sliced;
    }
    if (interpretStats) {
      const report = classifyProgramsForInterpret(programs);
      console.log(formatInterpretScanReport(report));
      if (pattern !== "" && matched === 0) {
        console.error(`no programs matched '${pattern}'`);
        exitCode = 1;
      }
    } else if (list) {
      for (const p of programs) console.log(p.name);
      if (pattern !== "" && matched === 0) {
        console.error(`no programs matched '${pattern}'`);
        exitCode = 1;
      }
    } else if (affectedEmpty) {
      console.log("0 pass, 0 fail, 0 programs (no golden programs affected)");
    } else if (shard !== undefined && matched > 0 && programs.length === 0) {
      console.log(`shard ${shard!.index}/${shard!.count} has no programs`);
    } else {
      // A program for another system is skipped, not failed; one whose `// os:` can't be read runs, to fail.
      const here = wine === "" ? process.platform : "win32";
      let elsewhere: Program[] = [];
      let kept: Program[] = [];
      for (const p of programs) {
        if (osProblem(p.src) === "" && !runsOn(p.src, here))
          elsewhere.push(p.clone());
        else kept.push(p.clone());
      }
      programs = kept;
      if (programs.length === 0 && elsewhere.length === 0) {
        console.error(
          pattern === ""
            ? "no programs found"
            : `no programs matched '${pattern}'`,
        );
        exitCode = 1;
      } else {
        // A kept build can't stand in for one when the compiler or clang can't be named; then nothing is kept.
        let cache = "";
        let irCache = "";
        let rtHash = "";
        let irTarget = "";
        if (caching && wine === "") {
          try {
            const clang = await ran(
              ["clang", "--version"],
              process.cwd(),
              environment("NO_COLOR"),
              null,
              30000,
            );
            if (clang.exitCode === 0) {
              cache = generation(fishc, clang.stdout);
              rtHash = compilerRuntimeHash(fishc);
              if (rtHash !== "") {
                irCache = irCacheDir();
                irTarget = `${process.platform}-${process.arch}\0${clang.stdout}`;
              }
              if (!offline && remoteCacheUrl !== "") {
                try {
                  const gen = remoteGeneration(fishc, clang.stdout);
                  const remoteRes = await fetchMissingEntries(
                    cache,
                    remoteCacheUrl,
                    { generation: gen, target: defaultTarget(), release },
                    remoteCacheKey,
                    { offline },
                  );
                  if (remoteRes.error !== "") {
                    console.error(
                      `warning: remote golden cache skipped: ${remoteRes.error}`,
                    );
                  } else if (remoteRes.rejected > 0) {
                    console.error(
                      `warning: remote golden cache rejected ${remoteRes.rejected} invalid entries`,
                    );
                  }
                } catch (e) {
                  console.error(
                    `warning: remote golden cache skipped: ${e.message}`,
                  );
                }
              }
            }
          } catch (_e) {}
        }
        if (programs.length > 1) {
          let names: string[] = [];
          for (const p of programs) names.push(p.name.clone());
          const order = slowestFirst(names, savedTimings);
          let ordered: Program[] = [];
          for (const idx of order) ordered.push(programs[idx]!.clone());
          programs = ordered;
        }
        let work: WorkItem[] = [];
        if (batchFiles && diffRuntime === "") {
          const plan = planFileBatches(programs);
          for (const b of plan.batches)
            work.push({
              batchFile: `${b.fileName}.${b.isAsync ? "async" : "sync"}`,
              programIndices: b.programIndices.clone(),
            });
          for (const idx of plan.singles)
            work.push({ batchFile: "", programIndices: [idx] });
        } else {
          for (let i: usize = 0; i < programs.length; i++)
            work.push({ batchFile: "", programIndices: [i] });
        }
        let simCount: i64 = 0;
        for (const p of programs) if (hasMode(p.src, "sim")) simCount++;
        let simBuild = false;
        if (simCount > 0) simBuild = await probeSimBuildSupport(fishc);
        let useWorkerPool = false;
        if (workerPool && !interpret)
          useWorkerPool = await probeWorkerSupport(fishc);
        const started = performance.now();
        const total = programs.length as i64;
        const q = shared<Queue>({
          programs: programs.clone(),
          work,
          next: new Atomic(0),
          fishc,
          tmp,
          wine,
          cache,
          irCache,
          rtHash,
          irTarget,
          failFast,
          update,
          spec,
          release,
          simBuild,
          interpret,
          workerPool: useWorkerPool,
          recordCoverage: recordCoverage !== "",
          diffRuntime,
          stop: new Atomic(0),
          started: new Atomic(0),
        });
        let workers: JoinHandle<Seen>[] = [];
        for (let w = 0; w < jobs; w++) workers.push(spawn(worker(q.clone())));
        let again: i64[] = [];
        let times: Timed[] = [];
        let updates: Update[] = [];
        let coverageRecords: ProgramCoverageRecord[] = [];
        let primaryHits: i64 = 0;
        let irHits: i64 = 0;
        let simCacheHits: i64 = 0;
        let builtCount: i64 = 0;
        let totalInterpretStats = emptyInterpretStats();
        while (workers.length > 0) {
          const w = workers.pop()!;
          const saw = await w;
          for (const i of saw.failed) again.push(i);
          for (const t of saw.times) times.push({ at: t.at, ms: t.ms });
          for (const u of saw.updates) updates.push(u.clone());
          for (const c of saw.coverage) coverageRecords.push(c.clone());
          primaryHits += saw.primaryHits;
          irHits += saw.irHits;
          simCacheHits += saw.simCacheHits;
          builtCount += saw.builtCount;
          totalInterpretStats.interpretedCount +=
            saw.interpretStats.interpretedCount;
          totalInterpretStats.nativeFallbackCount +=
            saw.interpretStats.nativeFallbackCount;
          totalInterpretStats.ineligibleCount +=
            saw.interpretStats.ineligibleCount;
          totalInterpretStats.totalRunnable += saw.interpretStats.totalRunnable;
        }
        // Only a whole run writes timings; a shard run leaves them untouched so sibling shards
        // sharing the same cache compute the exact same partition.
        if (wine === "" && !update && shard === undefined && times.length > 0) {
          let measured = new Map<string, f64>();
          for (const t of times)
            measured.set(programs[t.at as usize]!.name.clone(), t.ms);
          keepTimings(timingsDir, measured);
        }
        // Written here, one at a time, since two cases of one file may both have changed.
        updates.sort((a, b) => a.at - b.at);
        for (const u of updates) {
          const p = programs[u.at as usize]!.clone();
          written(dir, p, u.src);
          console.log(`updated ${p.name}\n  ${u.changes.join("\n  ")}\n`);
          if (u.still !== "")
            console.log(
              `fail ${p.name}, still, after the update\n${u.still.trimEnd()}\n`,
            );
        }
        let failed = again.length as i64;
        let second = 0;
        if (retry && jobs > 1 && failed <= SECOND_RUNS) {
          again.sort((a, b) => a - b);
          for (const i of again) {
            const p = programs[i as usize]!.clone();
            if (p.problem !== "" || !retryable(p)) continue;
            const why = await failure(
              fishc,
              tmp,
              p.clone(),
              wine,
              cache,
              "",
              "",
              "",
              spec,
              release,
              simBuild,
              diffRuntime,
              interpret,
            );
            if (why === "") {
              failed--;
              second++;
              console.log(`pass ${p.name}, on a second run alone\n`);
            } else
              console.log(
                `fail ${p.name}, on a second run alone\n${why.trimEnd()}\n`,
              );
          }
        }
        if (slowest > 0) {
          times.sort((a, b) => b.ms - a.ms);
          console.log(`slowest ${Math.min(slowest, times.length as i64)}:`);
          for (const t of times.slice(0, slowest))
            console.log(
              `  ${(t.ms / 1000).toFixed(1)}s ${programs[t.at as usize]!.name}`,
            );
          console.log("");
        }
        if (elsewhere.length > 0) {
          console.log(`skipped on ${here}:`);
          for (const p of elsewhere)
            console.log(
              `  ${p.name} (os: ${directive(p.src, "os")
                .map((n) => n.trim())
                .join(", ")})`,
            );
          console.log("");
        }
        const skipped = total - q.started.load();
        const seconds = second === 0 ? "" : ` (${second} on a second run)`;
        const unrun = skipped === 0 ? "" : `, ${skipped} not run`;
        const away =
          elsewhere.length === 0 ? "" : `, ${elsewhere.length} skipped`;
        const rewrote = update ? `, ${updates.length} updated` : "";
        const simNote =
          simCount === 0
            ? ""
            : simCacheHits === 0
              ? `, ${simCount} sim`
              : `, ${simCount} sim (${simCacheHits} cached)`;
        const cacheNote =
          cache === ""
            ? ""
            : ` (${primaryHits} cached, ${irHits} ir-reused, ${builtCount} built)`;
        console.log(
          `${total - failed - skipped} pass${seconds}, ${failed} fail${unrun}${away}${rewrote}, ${total + (elsewhere.length as i64)} programs${simNote}${cacheNote} in ${((performance.now() - started) / 1000).toFixed(0)}s`,
        );
        if (recordCoverage !== "") {
          const covMap = buildCoverageMap(coverageRecords);
          saveCoverageMap(recordCoverage, covMap);
          console.log(
            `recorded coverage map to ${recordCoverage} (${covMap.programs.length} programs, ${Object.keys(covMap.functions).length} functions)`,
          );
        }
        if (interpret) {
          console.log(formatInterpretSummary(totalInterpretStats));
        }
        if (failed > 0 || ((process.env.CI ?? "") !== "" && second > 0))
          exitCode = 1;
      }
    }
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
  if (exitCode !== 0) process.exit(exitCode);
}
