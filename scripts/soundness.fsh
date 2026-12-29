// The soundness gate for safe Fish: every golden program that runs, and fuzzed programs, built with
// `--sanitize ownership` beside one of clang's sanitizers and run as the golden runner runs them.
// The ownership checks stop a program at a value dropped a second time, or read through a borrow
// after its drop, even where nothing a sanitizer sees goes wrong, and the leak count reports one
// never dropped. A report from a program holding no `unsafe` is a bug in fishc and fails the gate;
// one from a program holding `unsafe` is listed apart, as possibly the program's own.
//   fishc run scripts/soundness.fsh -- [--fishc <path>] [--sanitize address|undefined|thread|memory|none]
//                                       [--fuzz <n>] [--seed <n>] [--jobs <n>] [--no-programs] [<pattern>]
//
// Opt in: nothing in the golden run or `fishc test` runs this. The goldens are those in
// tests/programs whose name holds `<pattern>`, leaving out those that fail to compile, only parse
// or emit IR, or build with `--release`, which the ownership checks don't go with. The fuzzed ones
// are scripts/comptimefuzz.fsh's, `--fuzz` of them (default 100) from seed `--seed` (default 1). A
// program that doesn't build under the sanitizer, or runs past its limit, is counted and named but
// not judged, and what a program prints is the golden runner's to judge.
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { availableParallelism, tmpdir } from "std:os";
import { basename, dirname, join } from "std:path";
import {
  binaryName,
  directive,
  environment,
  programsOf,
  ran,
} from "../tests/harness.fsh";
import { program } from "./fuzzprograms.fsh";
import { holdsUnsafe, reportsOf } from "./soundreports.fsh";

const BUILD_LIMIT = 300000;

type Job = { name: string; file: string; src: string; unsafe: boolean };

// A job's verdict: `clean`, `report` with the reports, `unbuilt` with why, or `timeout`.
type Verdict = { name: string; kind: string; detail: string; unsafe: boolean };

type Tools = {
  fishc: string;
  tmp: string;
  flags: string[];
  build: { [name: string]: string };
  run: { [name: string]: string };
};

type Queue = {
  jobs: Job[];
  next: Atomic<i64>;
  fishc: string;
  tmp: string;
  flags: string[];
  build: { [name: string]: string };
  run: { [name: string]: string };
};

// How long a program may run, in milliseconds, as the golden runner allows it, three times over for
// the sanitizer's slowing.
function limit(job: Ref<Job>): i64 {
  const given = directive(job.src, "timeout");
  const base =
    given.length > 0
      ? (parseInt(given[0]!.trim()) ?? 10) * 1000
      : basename(job.file).startsWith("http_") ||
          basename(job.file).startsWith("tcp_")
        ? 30000
        : 10000;
  return base * 3;
}

function verdict(job: Ref<Job>, kind: string, detail: string): Verdict {
  return { name: job.name, kind, detail, unsafe: job.unsafe };
}

async function judged(
  q: Ref<Tools>,
  job: Ref<Job>,
  index: i64,
): Promise<Verdict> throws IoError | JsonError {
  const bin = join(q.tmp, `${index}-${binaryName(basename(job.file))}`);
  let args = [q.fishc, "build", basename(job.file), "-o", bin, ...q.flags];
  const abort = job.src.includes("// mode: abort");
  if (abort) args.push("--panic=abort");
  for (const l of directive(job.src, "link")) {
    args.push("--link");
    args.push(l.split(" ")[0]!);
  }
  const b = await ran(
    args,
    dirname(job.file),
    q.build.clone(),
    null,
    BUILD_LIMIT,
  );
  if (b.exitCode !== 0 || b.timedOut)
    return verdict(
      job,
      "unbuilt",
      b.timedOut
        ? "the build ran past its limit"
        : `${b.stderr}${b.stdout}`.trim().split("\n")[0]!,
    );
  const input = directive(job.src, "stdin");
  let joined = "";
  for (const i of input) joined += JSON.parse<string>(i);
  const stdin = input.length > 0 ? new TextEncoder().encode(joined) : null;
  let cmd = [bin];
  for (const a of directive(job.src, "args")) cmd.push(JSON.parse<string>(a));
  let env = q.run.clone();
  env["FISH_CRASH_DIR"] = q.tmp;
  for (const e of directive(job.src, "env")) {
    const at = e.indexOf("=");
    if (at > 0) env[e.slice(0, at)] = e.slice(at + 1);
  }
  const r = await ran(cmd, process.cwd(), env, stdin, limit(job));
  rmSync(bin, { force: true });
  rmSync(`${bin}.dSYM`, { recursive: true, force: true });
  if (r.timedOut) return verdict(job, "timeout", "");
  let found = reportsOf(r.stderr, abort);
  const expectedAbort =
    abort &&
    directive(job.src, "panic").length > 0 &&
    r.signal === "SIGABRT";
  if (r.signal !== "" && !expectedAbort) found.push(`killed by ${r.signal}`);
  return found.length === 0
    ? verdict(job, "clean", "")
    : verdict(job, "report", found.join("\n"));
}

async function worker(q: shared<Queue>): Promise<Verdict[]> {
  let out: Verdict[] = [];
  const tools: Tools = {
    fishc: q.fishc,
    tmp: q.tmp,
    flags: q.flags.clone(),
    build: q.build.clone(),
    run: q.run.clone(),
  };
  while (true) {
    const i = q.next.add(1);
    if (i >= (q.jobs.length as i64)) return out;
    const job = q.jobs[i as usize]!.clone();
    try {
      const v = await judged(tools, job, i);
      out.push(v);
    } catch (e) {
      out.push(verdict(job, "unbuilt", e.message));
    }
  }
}

function count(args: string[], i: usize, flag: string): i64 {
  const n = i < args.length ? (parseInt(args[i]!) ?? -1) : -1;
  if (n < 0) {
    console.error(`soundness: ${flag} takes a whole number`);
    process.exit(2);
  }
  return n;
}

// Every source file of a golden entry: the file, or each `.fsh` file of its directory.
function sourceOf(dir: string, entry: string): string throws IoError {
  if (entry.endsWith(".fsh")) return readFileSync(join(dir, entry), "utf8");
  let all = "";
  for (const f of readdirSync(join(dir, entry)))
    if (f.endsWith(".fsh")) all += readFileSync(join(dir, entry, f), "utf8");
  return all;
}

// Whether a golden program runs under the gate: it builds, as a dev build, on this system.
function runs(src: string): boolean {
  if (directive(src, "error").length > 0 || directive(src, "errors").length > 0)
    return false;
  if (
    ["parse", "llvm", "release", "overflow-checks"].some((m) =>
      src.includes(`// mode: ${m}`),
    )
  )
    return false;
  const named = directive(src, "os");
  return named.length === 0 || named.some((n) => n.trim() === process.platform);
}

// Programs that intentionally exhaust or push the OS stack limit overflow ASan's larger frames.
const ASAN_STACK_SKIP: string[] = [
  "stack_overflow.fsh > stack_overflow_main",
  "stack_overflow.fsh > stack_overflow_async",
  "stack_overflow.fsh > stack_overflow_deep_but_bounded",
  "tail_calls.fsh > tail_calls_recursion",
];

function goldens(
  root: string,
  tmp: string,
  pattern: string,
  sanitizer: string,
): Job[] throws IoError {
  const dir = join(root, "tests", "programs");
  let jobs: Job[] = [];
  let entries = readdirSync(dir).filter(
    (f) => f.endsWith(".fsh") || existsSync(join(dir, f, "main.fsh")),
  );
  entries.sort();
  for (const entry of entries) {
    const whole = sourceOf(dir, entry);
    for (const p of programsOf(dir, tmp, entry)) {
      if (
        p.problem !== "" ||
        !p.name.includes(pattern) ||
        !runs(p.src) ||
        (sanitizer === "address" && ASAN_STACK_SKIP.includes(p.name))
      )
        continue;
      jobs.push({
        name: p.name,
        file: p.file,
        src: p.src,
        unsafe: holdsUnsafe(entry.endsWith(".fsh") ? p.src : whole),
      });
    }
  }
  return jobs;
}

function fuzzed(tmp: string, seed: i64, total: i64): Job[] throws IoError {
  const dir = join(tmp, "fuzz");
  mkdirSync(dir, { recursive: true });
  let jobs: Job[] = [];
  for (let s = seed; s < seed + total; s++) {
    const file = join(dir, `seed${s}.fsh`);
    const src = program(s, false);
    writeFileSync(file, src);
    jobs.push({ name: `fuzz seed ${s}`, file, src, unsafe: false });
  }
  return jobs;
}

function listed(title: string, vs: Ref<Verdict[]>, detail: boolean): void {
  if (vs.length === 0) return;
  console.log(`${title} (${vs.length}):`);
  for (const v of vs)
    console.log(
      detail && v.detail !== ""
        ? `  ${v.name}\n    ${v.detail.split("\n").join("\n    ")}`
        : `  ${v.name}`,
    );
  console.log("");
}

async function main(): Promise<void> throws IoError {
  const root = join(import.meta.dir, "..");
  let fishc = join(root, "build", "fishc");
  let sanitizer = "address";
  let seed: i64 = 1;
  let total: i64 = 100;
  let jobs = availableParallelism();
  let programs = true;
  let pattern = "";
  const args = process.argv.slice(2);
  for (let i = 0; i < args.length; i++) {
    const a = args[i]!;
    if (a === "--fishc" && i + 1 < args.length) fishc = args[++i]!;
    else if (
      a === "--sanitize" &&
      i + 1 < args.length &&
      ["address", "undefined", "thread", "memory", "none"].includes(
        args[i + 1]!,
      )
    )
      sanitizer = args[++i]!;
    else if (a === "--fuzz") total = count(args, ++i, a);
    else if (a === "--seed") seed = count(args, ++i, a);
    else if (a === "--jobs") jobs = Math.max(1, count(args, ++i, a));
    else if (a === "--no-programs") programs = false;
    else if (!a.startsWith("-") && pattern === "") pattern = a;
    else {
      console.error(
        "usage: fishc run scripts/soundness.fsh -- [--fishc <path>] [--sanitize address|undefined|thread|memory|none] [--fuzz <n>] [--seed <n>] [--jobs <n>] [--no-programs] [<pattern>]",
      );
      process.exit(2);
    }
  }
  const tmp = mkdtempSync(join(tmpdir(), "fish-soundness-"));
  let all: Job[] = programs ? goldens(root, tmp, pattern, sanitizer) : [];
  if (programs && pattern !== "" && all.length === 0) {
    rmSync(tmp, { recursive: true, force: true });
    console.error(`soundness: no golden programs matched '${pattern}'`);
    process.exit(1);
  }
  for (const j of fuzzed(tmp, seed, total)) all.push(j.clone());
  // The runtime counts what is left undropped itself, and its dropped blocks wait in a list it
  // holds, so LeakSanitizer would only repeat it.
  let run = environment("FISH_LEAKS");
  run["ASAN_OPTIONS"] = "detect_leaks=0";
  run["UBSAN_OPTIONS"] = "print_stacktrace=1";
  const flags = [
    "--sanitize",
    sanitizer === "none" ? "ownership" : `${sanitizer},ownership`,
  ];
  const started = performance.now();
  const q = shared<Queue>({
    jobs: all.clone(),
    next: new Atomic(0),
    fishc,
    tmp,
    flags: flags.clone(),
    build: environment("NO_COLOR"),
    run,
  });
  let workers: JoinHandle<Verdict[]>[] = [];
  for (let w = 0; w < jobs; w++) workers.push(spawn(worker(q.clone())));
  let verdicts: Verdict[] = [];
  while (workers.length > 0) {
    const w = workers.pop()!;
    const got = await w;
    for (const v of got) verdicts.push(v.clone());
  }
  rmSync(tmp, { recursive: true, force: true });
  verdicts.sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));
  const bugs = verdicts.filter((v) => v.kind === "report" && !v.unsafe);
  const theirs = verdicts.filter((v) => v.kind === "report" && v.unsafe);
  const unbuilt = verdicts.filter((v) => v.kind === "unbuilt");
  const slow = verdicts.filter((v) => v.kind === "timeout");
  const clean = verdicts.filter((v) => v.kind === "clean").length;
  listed("reports from safe Fish, each a bug in fishc", bugs, true);
  listed(
    "reports from programs holding unsafe, possibly their own",
    theirs,
    true,
  );
  listed("not built under the sanitizer", unbuilt, true);
  listed("ran past their limit", slow, false);
  const seconds = (performance.now() - started) / 1000;
  console.log(
    `${clean} clean, ${bugs.length} compiler bugs, ${theirs.length} from unsafe code, ${unbuilt.length} not built, ${slow.length} past their limit, of ${verdicts.length} programs under ${flags[1]!}, in ${seconds.toFixed(0)}s`,
  );
  if (bugs.length > 0 || unbuilt.length > 0 || clean === 0) process.exit(1);
}
