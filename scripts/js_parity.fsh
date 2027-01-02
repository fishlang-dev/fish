// Repeatable native-vs-JS differential parity runner across golden programs.
// Usage:
//   fishc run scripts/js_parity.fsh -- [--fishc <path>] [--jobs <n>] [--release] [--json] [<pattern>]
//
// Compiles each runnable golden program in `tests/programs/*.fsh` for both native and `--target js`,
// runs the native binary and Node on the JS module, and compares stdout, exit code, and panic reason.
// Programs refused by `--target js` with `E0803` are counted as outside the portable subset.
// Any runtime divergence between native and JS exits non-zero.
import {
  mkdirSync,
  mkdtempSync,
  readdirSync,
  rmSync,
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
} from "../tests/harness.fsh";
import { compareTargetRuns, type TargetRun } from "../src/parity.fsh";

const SKIP_DIRECTIVES = ["error", "fails", "stdin", "link"];
const LIMIT = 15000;

function runnable(src: string): boolean {
  if (src.includes("// mode: parse")) return false;
  if (
    directive(src, "expect").length === 0 &&
    directive(src, "panic").length === 0
  )
    return false;
  if (SKIP_DIRECTIVES.some((k) => directive(src, k).length > 0)) return false;
  const named = directive(src, "os");
  return named.length === 0 || named.some((n) => n.trim() === process.platform);
}

type Job = {
  name: string;
  file: string;
  dir: string;
  args: string[];
  env: string[];
};

type Divergence = {
  name: string;
  reason: string;
  nativeCode: i64;
  jsCode: i64;
  nativeOut: string;
  jsOut: string;
  nativePanic: string;
  jsPanic: string;
};

type Queue = {
  fishc: string;
  node: string;
  release: boolean;
  jobs: Job[];
  next: Atomic<i64>;
  root: string;
  env: { [name: string]: string };
};

type Result = {
  at: i64;
  kind: "identical" | "refused" | "diverged" | "native_failed";
  detail: string;
  diff: Divergence | null;
};

async function worker(q: shared<Queue>): Promise<Result[]> {
  let out: Result[] = [];
  while (true) {
    const i = q.next.add(1);
    if (i >= (q.jobs.length as i64)) return out;
    const job = q.jobs[i as usize]!.clone();
    let env = q.env.clone();
    for (const e of job.env) {
      const at = e.indexOf("=");
      if (at > 0) env[e.slice(0, at)] = e.slice(at + 1);
    }
    const nativeBin = join(job.dir, "native_out");
    const jsOut = join(job.dir, "out.js");
    let jsArgs = [q.fishc, "build", job.file, "--target", "js", "-o", jsOut];
    if (q.release) jsArgs.push("--release");
    try {
      const jsBuild = await ran(jsArgs, q.root, env.clone(), null, LIMIT);
      if (jsBuild.exitCode !== 0) {
        if (jsBuild.stderr.includes("error[E0803]")) {
          out.push({ at: i, kind: "refused", detail: "", diff: null });
        } else {
          out.push({
            at: i,
            kind: "diverged",
            detail: `js build failed: ${jsBuild.stderr.trim()}`,
            diff: {
              name: job.name,
              reason: `js build failed (exit ${jsBuild.exitCode})`,
              nativeCode: 0,
              jsCode: jsBuild.exitCode,
              nativeOut: "",
              jsOut: jsBuild.stderr,
              nativePanic: "",
              jsPanic: "",
            },
          });
        }
        continue;
      }
      let natArgs = [q.fishc, "build", job.file, "-o", nativeBin];
      if (q.release) natArgs.push("--release");
      const natBuild = await ran(natArgs, q.root, env.clone(), null, LIMIT);
      if (natBuild.exitCode !== 0) {
        out.push({
          at: i,
          kind: "native_failed",
          detail: natBuild.stderr.trim(),
          diff: null,
        });
        continue;
      }
      let parsedArgs: string[] = [];
      for (const a of job.args) parsedArgs.push(JSON.parse<string>(a));
      const natRunRaw = await ran(
        [nativeBin, ...parsedArgs],
        q.root,
        env.clone(),
        null,
        LIMIT,
      );
      const jsRunRaw = await ran(
        [q.node, jsOut, ...parsedArgs],
        q.root,
        env.clone(),
        null,
        LIMIT,
      );
      const natRun: TargetRun = {
        code: natRunRaw.exitCode,
        stdout: natRunRaw.stdout,
        stderr: natRunRaw.stderr,
      };
      const jsRun: TargetRun = {
        code: jsRunRaw.exitCode,
        stdout: jsRunRaw.stdout,
        stderr: jsRunRaw.stderr,
      };
      const cmp = compareTargetRuns(natRun, jsRun);
      if (cmp.matched) {
        out.push({ at: i, kind: "identical", detail: "", diff: null });
      } else {
        out.push({
          at: i,
          kind: "diverged",
          detail: cmp.reason,
          diff: {
            name: job.name,
            reason: cmp.reason,
            nativeCode: cmp.nativeCode,
            jsCode: cmp.jsCode,
            nativeOut: cmp.nativeOut,
            jsOut: cmp.jsOut,
            nativePanic: cmp.nativePanic,
            jsPanic: cmp.jsPanic,
          },
        });
      }
    } catch (e) {
      out.push({
        at: i,
        kind: "diverged",
        detail: e.message,
        diff: {
          name: job.name,
          reason: e.message,
          nativeCode: -1,
          jsCode: -1,
          nativeOut: "",
          jsOut: "",
          nativePanic: "",
          jsPanic: "",
        },
      });
    }
  }
}

async function main(): Promise<void> throws IoError {
  let pattern = "";
  let jobs = availableParallelism();
  let json = false;
  let release = false;
  const root = join(import.meta.dir, "..");
  let fishc = join(root, "build", "fishc");
  const args = process.argv.slice(2);
  for (let i: usize = 0; i < args.length; i++) {
    const a = args[i]!;
    if (a === "--fishc" && i + 1 < args.length) fishc = args[++i]!;
    else if (a === "--jobs" && i + 1 < args.length)
      jobs = Math.max(1, parseInt(args[++i]!) ?? jobs);
    else if (a === "--release") release = true;
    else if (a === "--json") json = true;
    else pattern = a;
  }
  const env = environment("FISH_LEAKS");
  let node = "node";
  try {
    const found = await ran(["which", "node"], root, env.clone(), null, LIMIT);
    if (found.exitCode === 0 && found.stdout.trim() !== "")
      node = found.stdout.trim();
  } catch (_e) {}
  let nodeVersion = "";
  try {
    const asked = await ran([node, "--version"], root, env.clone(), null, LIMIT);
    if (asked.exitCode === 0) nodeVersion = asked.stdout.trim();
  } catch (_e) {}
  if (nodeVersion === "") {
    console.error("js_parity: 'node' is not on PATH");
    process.exit(2);
  }
  const dir = join(root, "tests", "programs");
  const tmp = mkdtempSync(join(tmpdir(), "fish-js-parity-"));
  let failed = false;
  try {
    const started = performance.now();
    let entries = readdirSync(dir).filter((f) => f.endsWith(".fsh"));
    entries.sort();
    let jobList: Job[] = [];
    for (const entry of entries) {
      for (const p of programsOf(dir, tmp, entry)) {
        if (!p.name.includes(pattern)) continue;
        if (p.problem !== "" || !runnable(p.src)) continue;
        const folder = join(tmp, "cases", binaryName(p.name));
        mkdirSync(folder, { recursive: true });
        const file = join(folder, "main.fsh");
        writeFileSync(file, p.src);
        jobList.push({
          name: p.name,
          file,
          dir: folder,
          args: directive(p.src, "args"),
          env: directive(p.src, "env"),
        });
      }
    }
    const q = shared<Queue>({
      fishc,
      node,
      release,
      jobs: jobList.clone(),
      next: new Atomic(0),
      root,
      env: env.clone(),
    });
    let workers: JoinHandle<Result[]>[] = [];
    for (let w = 0; w < jobs; w++) workers.push(spawn(worker(q.clone())));
    let results: Result[] = [];
    while (workers.length > 0) {
      const w = workers.pop()!;
      const got = await w;
      for (const r of got)
        results.push({
          at: r.at,
          kind: r.kind,
          detail: r.detail,
          diff: r.diff !== null ? r.diff!.clone() : null,
        });
    }
    results.sort((a, b) => a.at - b.at);
    let identical: i64 = 0;
    let refused: i64 = 0;
    let nativeFailed: i64 = 0;
    let diverged: Divergence[] = [];
    for (const r of results) {
      if (r.kind === "identical") identical++;
      else if (r.kind === "refused") refused++;
      else if (r.kind === "native_failed") nativeFailed++;
      else if (r.diff !== null) diverged.push(r.diff!.clone());
    }
    const seconds = (performance.now() - started) / 1000;
    if (json) {
      console.log(
        JSON.stringify({
          node: nodeVersion,
          release,
          identical,
          refused,
          nativeFailed,
          diverged: diverged.clone(),
          seconds: Math.round(seconds),
        }),
      );
    } else {
      for (const d of diverged) {
        console.log(`DIVERGED ${d.name}: ${d.reason}`);
        if (d.nativeOut !== d.jsOut) {
          console.log(`  native stdout: ${JSON.stringify(d.nativeOut)}`);
          console.log(`  js stdout:     ${JSON.stringify(d.jsOut)}`);
        }
        if (d.nativePanic !== d.jsPanic) {
          console.log(`  native panic:  ${JSON.stringify(d.nativePanic)}`);
          console.log(`  js panic:      ${JSON.stringify(d.jsPanic)}`);
        }
      }
      console.log(
        `js_parity (${nodeVersion}${release ? ", release" : ""}): ${identical} identical, ${diverged.length} diverged, ${refused} refused (E0803), ${nativeFailed} native-failed, in ${seconds.toFixed(1)}s`,
      );
    }
    if (diverged.length > 0) failed = true;
  } finally {
    try {
      rmSync(tmp, { recursive: true, force: true });
    } catch (_e) {}
  }
  if (failed) process.exit(1);
}
