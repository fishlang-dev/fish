// Differential testing against Bun: runs each golden program that is also TypeScript under Bun and
// reports those that print something other than what the program expects of fishc.
//   fishc run scripts/differential.fsh -- [--jobs <n>] [--json] [<pattern>]
//
// Opt in: nothing in the golden run or `fishc test` runs this, and nothing else here runs Bun. It
// needs `bun` on PATH, and its answers are those of the Bun it finds, whose version it prints.
//
// A program is compared when it states only what it prints: `expect:` lines and none of `error:`,
// `panic:`, `fails:`, `stderr:`, `stdin:`, `link:`, `exit:` or `mode: parse`, and it runs on this
// OS and is a file or a case of one, not a directory. It is written out as a `.ts` file whose
// `console.log` prints as Node's does, which is what fishc follows, with a call of its `main`
// when it does not call `main` itself, and run where the golden runner runs it, with the
// arguments and environment its directives give. A program Bun refuses, or that ends in an error
// or runs past its limit there, is not TypeScript as far as this goes, and is only counted.
//
// `tests/differential.txt` lists the programs known to print something else, each under a
// `## <why>` line. A program that differs and isn't listed fails the run, and so does one listed
// that prints the same again or is gone, so the list stays true. A pattern keeps the programs
// whose name contains it.
//
// Bun runs as many programs at once as the machine has cores, or `--jobs`. `--json` prints the
// summary as one JSON object in place of the report.
import {
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  writeFileSync,
} from "std:fs";
import { availableParallelism, tmpdir } from "std:os";
import { join } from "std:path";
import {
  binaryName,
  directive,
  environment,
  programsOf,
  ran,
  type Program,
} from "../tests/harness.fsh";

const PREAMBLE =
  'import { formatWithOptions as __format } from "node:util";\nconsole.log = (...values: unknown[]) => { process.stdout.write(__format({}, ...values) + "\\n"); };\n';
// The directives that state more than what a program prints.
const UNCOMPARED = [
  "error",
  "panic",
  "fails",
  "stderr",
  "stdin",
  "link",
  "exit",
];
const LIMIT = 10000;

function compared(src: string): boolean {
  if (src.includes("// mode: parse") || directive(src, "expect").length === 0)
    return false;
  if (UNCOMPARED.some((key) => directive(src, key).length > 0)) return false;
  const named = directive(src, "os");
  return named.length === 0 || named.some((n) => n.trim() === process.platform);
}

// A main declared after other statements on its line counts, as a one-line case writes it.
function declaresMain(src: string): boolean {
  return src
    .split("\n")
    .some((line) => /(^|[;}]\s*)(export )?(async )?function main\(/.test(line));
}

// A top-level `main()` call already invokes `main`, so the harness should not call it a second time.
function callsMain(src: string): boolean {
  return src
    .split("\n")
    .some((line) =>
      /^(if\s*\(\s*import\.meta\.main\s*\)\s*)?(await\s+)?main\(\s*\)\s*;?\s*$/.test(
        line,
      ),
    );
}

// The programs the list names, each with the reason it is under.
function listed(text: string): Map<string, string> {
  let out = new Map<string, string>();
  let why = "";
  for (const raw of text.split("\n")) {
    const line = raw.trim();
    if (line.startsWith("## ")) why = line.slice(3);
    else if (line !== "" && !line.startsWith("#")) out.set(line, why);
  }
  return out;
}

// A program that prints something else and isn't listed, with the first line the outputs disagree
// on, as Bun printed it and as the program expects it.
type Difference = { name: string; bun: string; fish: string };

function firstDifference(
  name: string,
  got: string,
  expected: string,
): Difference {
  const a = got.split("\n");
  const b = expected.split("\n");
  let i = 0;
  while (i < a.length && i < b.length && a[i]! === b[i]!) i++;
  return {
    name,
    bun: i < a.length ? a[i]! : "<nothing>",
    fish: i < b.length ? b[i]! : "<nothing>",
  };
}

// A program written out for Bun, and what it expects to print.
type Job = {
  name: string;
  file: string;
  expected: string;
  args: string[];
  env: string[];
};

type Queue = {
  bun: string;
  jobs: Job[];
  next: Atomic<i64>;
  root: string;
  env: { [name: string]: string };
};

// What Bun printed for the job at a place in the queue; `ok` is false when Bun refused it, it
// ended in an error or ran past its limit, and `error` is why Bun couldn't be run at all.
type Ran = { at: i64; ok: boolean; stdout: string; error: string };

async function worker(q: shared<Queue>): Promise<Ran[]> {
  let out: Ran[] = [];
  while (true) {
    const i = q.next.add(1);
    if (i >= (q.jobs.length as i64)) return out;
    const job = q.jobs[i as usize]!.clone();
    try {
      let cmd = [q.bun, "run", job.file];
      for (const a of job.args) cmd.push(JSON.parse<string>(a));
      let env = q.env.clone();
      for (const e of job.env) {
        const at = e.indexOf("=");
        if (at > 0) env[e.slice(0, at)] = e.slice(at + 1);
      }
      const run = await ran(cmd, q.root, env, null, LIMIT);
      out.push({
        at: i,
        ok: !run.timedOut && run.exitCode === 0 && run.signal === "",
        stdout: run.stdout,
        error: "",
      });
    } catch (e) {
      out.push({ at: i, ok: false, stdout: "", error: e.message });
    }
  }
}

async function main(): Promise<void> throws IoError {
  let pattern = "";
  let jobs = availableParallelism();
  let json = false;
  const args = process.argv.slice(2);
  for (let i = 0; i < args.length; i++) {
    const a = args[i]!;
    if (a === "--jobs" && i + 1 < args.length)
      jobs = Math.max(1, parseInt(args[++i]!) ?? jobs);
    else if (a === "--json") json = true;
    else pattern = a;
  }
  const root = join(import.meta.dir, "..");
  const dir = join(root, "tests", "programs");
  // The golden runner's environment, which a program may read.
  const env = environment("FISH_LEAKS");
  let bun = "bun";
  try {
    const found = await ran(["which", "bun"], root, env.clone(), null, LIMIT);
    if (found.exitCode === 0 && found.stdout.trim() !== "")
      bun = found.stdout.trim();
  } catch (_e) {}
  let version = "";
  try {
    const asked = await ran([bun, "--version"], root, env.clone(), null, LIMIT);
    if (asked.exitCode === 0) version = asked.stdout.trim();
  } catch (_e) {}
  if (version === "") {
    console.error(
      "differential: this compares fishc's programs with Bun's answers, and 'bun' isn't on PATH",
    );
    process.exit(2);
  }
  const allowed = listed(
    readFileSync(join(root, "tests", "differential.txt"), "utf8"),
  );
  const tmp = mkdtempSync(join(tmpdir(), "fish-differential-"));
  const started = performance.now();
  let entries = readdirSync(dir).filter((f) => f.endsWith(".fsh"));
  entries.sort();
  let seen = new Set<string>();
  let uncompared = 0;
  let jobList: Job[] = [];
  for (const entry of entries) {
    for (const p of programsOf(dir, tmp, entry)) {
      if (!p.name.includes(pattern)) continue;
      seen.add(p.name);
      if (p.problem !== "" || !compared(p.src)) {
        uncompared++;
        continue;
      }
      const folder = join(tmp, "ts", binaryName(p.name));
      mkdirSync(folder, { recursive: true });
      const file = join(folder, "main.ts");
      writeFileSync(
        file,
        PREAMBLE +
          p.src +
          (declaresMain(p.src) && !callsMain(p.src)
            ? "\nawait main();\n"
            : "\n"),
      );
      let expected = "";
      for (const line of directive(p.src, "expect")) expected += line + "\n";
      jobList.push({
        name: p.name,
        file,
        expected,
        args: directive(p.src, "args"),
        env: directive(p.src, "env"),
      });
    }
  }
  const q = shared<Queue>({
    bun,
    jobs: jobList.clone(),
    next: new Atomic(0),
    root,
    env: env.clone(),
  });
  let workers: JoinHandle<Ran[]>[] = [];
  for (let w = 0; w < jobs; w++) workers.push(spawn(worker(q.clone())));
  let runs: Ran[] = [];
  while (workers.length > 0) {
    const w = workers.pop()!;
    const got = await w;
    for (const r of got)
      runs.push({ at: r.at, ok: r.ok, stdout: r.stdout, error: r.error });
  }
  // In queue order, so the report reads the same however the runs interleaved.
  runs.sort((a, b) => a.at - b.at);
  let same = 0;
  let differ = 0;
  let other = 0;
  let unexpected: Difference[] = [];
  let stale: string[] = [];
  for (const run of runs) {
    if (run.error !== "") throw new IoError(run.error);
    const job: Ref<Job> = jobList[run.at as usize]!;
    if (!run.ok) {
      other++;
      continue;
    }
    if (run.stdout === job.expected) {
      same++;
      if (allowed.has(job.name))
        stale.push(`${job.name}: listed, but it prints the same under Bun now`);
    } else if (allowed.has(job.name)) differ++;
    else unexpected.push(firstDifference(job.name, run.stdout, job.expected));
  }
  // A listed program that wasn't run at all is gone, renamed, or no longer compared.
  if (pattern === "")
    for (const name of allowed.keys())
      if (!seen.has(name)) stale.push(`${name}: listed, but no such program`);
  const seconds = (performance.now() - started) / 1000;
  if (json)
    console.log(
      JSON.stringify({
        bun: version,
        same,
        differListed: differ,
        unexpected: unexpected.clone(),
        stale: stale.clone(),
        notTypeScript: other,
        notCompared: uncompared,
        seconds: Math.round(seconds),
      }),
    );
  else {
    for (const u of unexpected)
      console.log(`differs ${u.name}\n  bun:  ${u.bun}\n  fish: ${u.fish}\n`);
    for (const s of stale) console.log(`stale ${s}\n`);
    console.log(
      `bun ${version}: ${same} same, ${differ} differ as listed, ${unexpected.length} differ unlisted, ${stale.length} stale, ${other} not TypeScript, ${uncompared} not compared, in ${seconds.toFixed(0)}s`,
    );
  }
  if (unexpected.length > 0 || stale.length > 0) process.exit(1);
}
