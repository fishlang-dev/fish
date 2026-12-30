// Runs the package registry in registry/ as a service on this machine, built in release by a fishc,
// for a set time under steady traffic, and measures what only a long run finds: uptime from a
// /healthz probe each second, latency percentiles of the requests it answered, its resident memory
// from start to end (a leak shows as growth), and how often it exited and was started again.
//   fishc run scripts/soak.fsh -- [--fishc <path>] [--minutes <n>] [--port <n>] [--record]
//
// The traffic each second is one published package searched for, read, read from the index and
// downloaded, so reads and the download counter's writes both run. `--record` appends the run as
// one line of JSON to benchmarks/service.jsonl, named by the fishc's version and the checkout's
// commit, which is how the numbers are tracked per release; numbers from two machines don't
// compare. Deploying the service and publishing the numbers are left to whoever operates it.
//
// The fishc is `--fishc`, else FISHC, else `fishc` on PATH.
import { spawn } from "std:child_process";
import {
  existsSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { availableParallelism, tmpdir } from "std:os";
import { join, resolve } from "std:path";
import { gzipSync, ZlibError } from "std:zlib";
import { environment, ran } from "../tests/harness.fsh";
import { samples, shown, summarize, type Samples } from "./service.fsh";

const ROOT = resolve(import.meta.dir, "..");
const USAGE =
  "usage: fishc run scripts/soak.fsh -- [--fishc <path>] [--minutes <n>] [--port <n>] [--record]";
const TICK = 1000;
// A request not answered in this long counts as not answered, and a probe as down.
const PATIENCE = 2000;
const LIMIT = 600000;

function fail(message: string): never {
  console.error(`soak: ${message}`);
  return process.exit(1);
}

function serviceEnv(dir: string, port: i64): { [name: string]: string } {
  let env = environment("NO_COLOR");
  env["REGISTRY_DB"] = join(dir, "registry.db");
  env["REGISTRY_ARCHIVES"] = join(dir, "archives");
  env["REGISTRY_PORT"] = String(port);
  env["REGISTRY_HOST"] = "127.0.0.1";
  return env;
}

async function firstLine(
  cmd: string[],
  cwd: string,
  env: { [name: string]: string },
): Promise<string> {
  try {
    const r = await ran(cmd, cwd, env, null, LIMIT);
    return r.exitCode === 0 ? r.stdout.split("\n")[0].trim() : "";
  } catch (_e) {
    return "";
  }
}

// A request's status, or 0 when it failed or wasn't answered in time.
async function status(url: string, init: RequestInit = {}): Promise<i64> {
  try {
    const raced = await Promise.race([fetch(url, init), sleep(PATIENCE)]);
    return raced === null ? 0 : raced!.status;
  } catch (_e) {
    return 0;
  }
}

async function listening(base: string): Promise<boolean> {
  for (let i = 0; i < 100; i++) {
    if ((await status(base + "/healthz")) === 200) return true;
    await sleep(50);
  }
  return false;
}

// The service's resident memory in KiB, or -1 when ps can't say.
async function rss(pid: i64): Promise<i64> {
  return (
    parseInt(
      await firstLine(
        ["ps", "-o", "rss=", "-p", String(pid)],
        ROOT,
        environment("NO_COLOR"),
      ),
    ) ?? -1
  );
}

async function traffic(base: string, s: Mut<Samples>): Promise<void> {
  for (const path of [
    "/api/v1/search?q=soak",
    "/api/v1/packages/soak",
    "/index/so/soak",
    "/api/v1/packages/soak/1.0.0/download",
  ]) {
    const start = performance.now();
    const got = await status(base + path);
    s.requests += 1;
    if (got === 200) s.latencies.push((performance.now() - start) * 1000.0);
    else s.errors += 1;
  }
}

async function main(): Promise<void> throws IoError | ZlibError {
  let fishc = process.env.FISHC ?? "fishc";
  let minutes = 5.0;
  let port = 18792;
  let record = false;
  const args = process.argv.slice(2);
  for (let i: usize = 0; i < args.length; i++) {
    const a = args[i]!;
    if (a === "--fishc" && i + 1 < args.length) fishc = args[++i]!;
    else if (a === "--minutes" && i + 1 < args.length)
      minutes = parseFloat(args[++i]!) ?? -1.0;
    else if (a === "--port" && i + 1 < args.length)
      port = parseInt(args[++i]!) ?? -1;
    else if (a === "--record") record = true;
    else fail(USAGE);
  }
  if (minutes <= 0.0) fail("--minutes takes a number of minutes above 0");
  if (port <= 0) fail("--port takes a port number above 0");
  const dir = mkdtempSync(join(tmpdir(), "fish-soak-"));
  const server = join(dir, "registry");
  const made = await ran(
    [fishc, "build", "registry/main.fsh", "--release", "-o", server],
    ROOT,
    environment("NO_COLOR"),
    null,
    LIMIT,
  );
  if (made.exitCode !== 0 || made.timedOut)
    fail(`building the registry failed:\n${made.stdout}${made.stderr}`);
  const env = serviceEnv(dir, port);
  const base = `http://127.0.0.1:${port}`;
  const token = await firstLine([server, "token", "soak"], dir, env.clone());
  if (token === "") fail("the registry made no publish token");

  let child = spawn(server, [], {
    cwd: dir,
    env: env.clone(),
    stdio: ["ignore", "ignore", "inherit"],
  });
  if (!(await listening(base)))
    fail(
      `the registry didn't answer on port ${port}; is another program using it? Choose another with --port`,
    );
  let auth = new Headers();
  auth.set("authorization", `Bearer ${token}`);
  const published = await status(base + "/api/v1/packages/soak/1.0.0", {
    method: "PUT",
    headers: auth,
    body: gzipSync("soak"),
  });
  if (published !== 201)
    fail(`publishing the package the traffic reads was answered ${published}`);

  let s = samples();
  const started = performance.now();
  const until = started + minutes * 60000.0;
  console.log(
    `soak: running the registry for ${minutes} minute${minutes === 1.0 ? "" : "s"} on port ${port}`,
  );
  while (performance.now() < until) {
    s.probes += 1;
    if ((await status(base + "/healthz")) === 200) s.up += 1;
    await traffic(base, s);
    const kb = await rss(child.pid);
    if (kb >= 0) s.rss.push(kb);
    const ended = await Promise.race([child.exited, sleep(TICK)]);
    if (ended !== null) {
      s.restarts += 1;
      console.error(
        `soak: the registry exited with ${ended!}; starting it again`,
      );
      child = spawn(server, [], {
        cwd: dir,
        env: env.clone(),
        stdio: ["ignore", "ignore", "inherit"],
      });
      await listening(base);
    }
  }
  child.kill("SIGTERM");
  await child.exited;
  rmSync(dir, { recursive: true, force: true });

  const version = (
    await firstLine([fishc, "--version"], ROOT, environment("NO_COLOR"))
  ).replace(/^fishc /, "");
  const commit = await firstLine(
    ["git", "rev-parse", "HEAD"],
    ROOT,
    environment("NO_COLOR"),
  );
  const machine = `${process.platform}-${process.arch}, ${availableParallelism()} cores`;
  const soak = summarize(s, {
    version,
    commit,
    date: new Date().toISOString(),
    machine,
    seconds: (performance.now() - started) / 1000.0,
  });
  console.log(shown(soak));
  if (!record) return;
  const history = join(ROOT, "benchmarks", "service.jsonl");
  writeFileSync(
    history,
    (existsSync(history) ? readFileSync(history, "utf8") : "") +
      JSON.stringify(soak) +
      "\n",
  );
  console.log("recorded in benchmarks/service.jsonl");
}
