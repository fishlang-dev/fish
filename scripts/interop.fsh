// The std server judged by the suites other servers are judged by: tests/interop/server.fsh built
// plain and under each sanitizer, then put through Autobahn's WebSocket fuzzing client and h2spec's
// HTTP/2 conformance tests, with the results written to `<out>/results.json`.
//   fishc run scripts/interop.fsh -- [--fishc <path>] [--sanitize <list>] [--suite autobahn|h2spec]
//                                    [--cases <list>] [--port <n>] [--out <dir>]
//
// Opt in: nothing in the build or the tests runs this. It needs Docker, and runs Autobahn and
// h2spec from the images pinned below, which Docker fetches on first use. `--sanitize` is a comma
// list of `none`, `address` and `thread` (all three unless named); a sanitizer whose build or
// start fails is recorded with why, and the others still run. Each suite gets a freshly started
// server, and a sanitizer's reports are written under `<out>/<sanitizer>/sanitizer.*` and counted.
// `--cases` narrows Autobahn's cases, as in `1.*,2.*`. The fishc is `build/fishc` unless `--fishc`
// names another; `--out` is `build/interop` unless named. Exits 1 when any case or test failed or a
// sanitizer reported anything, 2 when it can't run.
import { spawn } from "std:child_process";
import {
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { join, resolve } from "std:path";
import { environment, ran } from "../tests/harness.fsh";
import {
  summary,
  table,
  tally,
  type Results,
  type Run,
} from "./interopresults.fsh";

const AUTOBAHN =
  "crossbario/autobahn-testsuite@sha256:519915fb568b04c9383f70a1c405ae3ff44ab9e35835b085239c258b6fac3074";
const H2SPEC =
  "summerwind/h2spec@sha256:5f4a65c30cae8569558ced048b4bfe0dcf01a221e36767ae504ccd8348a7aeb0";
const BUILD_LIMIT = 900000;
const SUITE_LIMIT = 7200000;

type Options = {
  fishc: string;
  sanitizers: string[];
  suites: string[];
  cases: string[];
  port: i64;
  out: string;
};

function fail(message: string): never {
  console.error(`interop: ${message}`);
  return process.exit(2);
}

function options(root: string): Options {
  let o: Options = {
    fishc: join(root, "build", "fishc"),
    sanitizers: ["none", "address", "thread"],
    suites: ["autobahn", "h2spec"],
    cases: ["*"],
    port: 9001,
    out: join(root, "build", "interop"),
  };
  const args = process.argv.slice(2);
  for (let i = 0; i < args.length; i++) {
    const a = args[i]!;
    if (i + 1 >= args.length) fail(`'${a}' takes a value`);
    const v = args[++i]!;
    if (a === "--fishc") o.fishc = resolve(v);
    else if (a === "--sanitize") o.sanitizers = v.split(",");
    else if (a === "--suite") o.suites = [v];
    else if (a === "--cases") o.cases = v.split(",");
    else if (a === "--port") o.port = parseInt(v) ?? 0;
    else if (a === "--out") o.out = resolve(v);
    else fail(`unknown option '${a}'`);
  }
  for (const s of o.sanitizers)
    if (s !== "none" && s !== "address" && s !== "thread")
      fail(`'${s}' isn't a sanitizer this runs; name none, address or thread`);
  for (const s of o.suites)
    if (s !== "autobahn" && s !== "h2spec")
      fail(`'${s}' isn't a suite; name autobahn or h2spec`);
  if (o.port <= 0) fail("'--port' takes a port number");
  return o;
}

async function listening(port: i64): Promise<boolean> {
  for (let i = 0; i < 200; i++) {
    try {
      await TcpStream.connect("127.0.0.1", port);
      return true;
    } catch (_e) {
      await sleep(50);
    }
  }
  return false;
}

// Docker Desktop reaches the host's loopback as host.docker.internal; on Linux the container
// shares the host's network instead.
function docker(image: string, dir: string, args: string[]): string[] {
  const network: string[] =
    process.platform === "linux" ? ["--network", "host"] : [];
  return [
    "docker",
    "run",
    "--rm",
    "--platform",
    "linux/amd64",
    ...network,
    "-v",
    `${dir}:/work`,
    image,
    ...args,
  ];
}

function host(): string {
  return process.platform === "linux" ? "127.0.0.1" : "host.docker.internal";
}

// Runs one suite's command against a freshly started server, giving the command's output, or why
// it couldn't.
async function against(
  bin: string,
  dir: string,
  o: Ref<Options>,
  cmd: string[],
): Promise<{ output: string; error: string }> throws IoError {
  let env = environment("NO_COLOR");
  const log = `log_path=${join(dir, "sanitizer")}`;
  env["ASAN_OPTIONS"] = log;
  env["TSAN_OPTIONS"] = log;
  const server = spawn(bin, [String(o.port)], {
    cwd: dir,
    env,
    stdio: ["ignore", "ignore", "ignore"],
  });
  let result = { output: "", error: "" };
  const up = await listening(o.port);
  if (up) {
    const r = await ran(cmd, dir, environment("NO_COLOR"), null, SUITE_LIMIT);
    result.output = r.stdout + r.stderr;
    if (r.timedOut) result.error = "the suite ran past its limit";
  } else result.error = "the server didn't start listening";
  try {
    process.kill(server.pid, "SIGTERM");
  } catch (_e) {}
  const code = await server.exited;
  const signal = server.signalCode ?? "";
  const ended =
    signal !== "" && signal !== "SIGTERM"
      ? `signal ${signal}`
      : signal === "" && code !== 0
        ? `exit code ${code}`
        : "";
  if (ended !== "" && result.error === "")
    result.error = `the server ended with ${ended}`;
  return result;
}

async function autobahn(
  bin: string,
  dir: string,
  o: Ref<Options>,
  run: Mut<Run>,
): Promise<void> throws IoError {
  const agent = `fish-${run.sanitizer}`;
  const empty: string[] = [];
  const config = {
    outdir: "/work/reports",
    servers: [{ agent, url: `ws://${host()}:${o.port}/ws` }],
    cases: o.cases.clone(),
    "exclude-cases": empty,
  };
  writeFileSync(join(dir, "fuzzingclient.json"), JSON.stringify(config));
  const r = await against(
    bin,
    dir,
    o,
    docker(AUTOBAHN, dir, [
      "wstest",
      "-m",
      "fuzzingclient",
      "-s",
      "/work/fuzzingclient.json",
    ]),
  );
  writeFileSync(join(dir, "autobahn.txt"), r.output);
  // wstest stops at the first case the server doesn't take a connection for, keeping the rest.
  const stopped =
    /Running test case ID (\S+)[^\n]*\nConnection to \S+ failed/.exec(r.output);
  if (stopped !== null)
    run.error += `autobahn: stopped at case ${stopped[1]!}, when the server took no connection; `;
  const index = join(dir, "reports", "index.json");
  if (r.error !== "") run.error += `autobahn: ${r.error}; `;
  if (!existsSync(index)) {
    run.error += "autobahn: wrote no index.json; ";
    return;
  }
  try {
    run.autobahn = tally(readFileSync(index, "utf8"), agent);
  } catch (e) {
    run.error += `autobahn: ${(e as { message: string }).message}; `;
  }
}

async function h2spec(
  bin: string,
  dir: string,
  o: Ref<Options>,
  run: Mut<Run>,
): Promise<void> throws IoError {
  const r = await against(
    bin,
    dir,
    o,
    docker(H2SPEC, dir, [
      "-h",
      host(),
      "-p",
      String(o.port),
      "-j",
      "/work/h2spec.xml",
    ]),
  );
  writeFileSync(join(dir, "h2spec.txt"), r.output);
  if (r.error !== "") run.error += `h2spec: ${r.error}; `;
  try {
    run.h2spec = summary(r.output);
  } catch (e) {
    run.error += `h2spec: ${(e as { message: string }).message}; `;
  }
}

async function main(): Promise<void> throws IoError {
  const root = join(import.meta.dir, "..");
  const o = options(root);
  if (!existsSync(o.fishc))
    fail(
      `no fishc at ${o.fishc}; build one with scripts/build.fsh or name one with --fishc`,
    );
  const env = environment("NO_COLOR");
  const docked = await ran(["docker", "info"], root, env.clone(), null, 60000);
  if (docked.exitCode !== 0)
    fail("Docker isn't running, and Autobahn and h2spec run in it");
  const version = await ran(
    [o.fishc, "--version"],
    root,
    env.clone(),
    null,
    60000,
  );
  let results: Results = {
    fishc: version.stdout.trim(),
    date: new Date().toISOString(),
    runs: [],
  };
  for (const sanitizer of o.sanitizers) {
    const dir = join(o.out, sanitizer);
    rmSync(dir, { recursive: true, force: true });
    mkdirSync(dir, { recursive: true });
    let run: Run = { sanitizer, error: "", reports: 0 };
    const bin = join(dir, "server");
    const flags: string[] =
      sanitizer === "none" ? [] : ["--sanitize", sanitizer];
    console.error(
      `interop: building the server${sanitizer === "none" ? "" : ` under the ${sanitizer} sanitizer`}`,
    );
    const built = await ran(
      [
        o.fishc,
        "build",
        join(root, "tests", "interop", "server.fsh"),
        "-o",
        bin,
        ...flags,
      ],
      root,
      env.clone(),
      null,
      BUILD_LIMIT,
    );
    if (built.exitCode !== 0 || built.timedOut) {
      const lines = (built.stdout + built.stderr).trim().split("\n");
      run.error = `the build failed: ${lines[0]!}`;
    } else {
      for (const suite of o.suites) {
        console.error(`interop: ${suite} against the ${sanitizer} build`);
        if (suite === "autobahn") await autobahn(bin, dir, o, run);
        else await h2spec(bin, dir, o, run);
      }
      run.reports = readdirSync(dir).filter((f) => f.startsWith("sanitizer."))
        .length as i64;
    }
    run.error = run.error.replace(/; $/, "");
    results.runs.push(run);
  }
  mkdirSync(o.out, { recursive: true });
  writeFileSync(join(o.out, "results.json"), JSON.stringify(results) + "\n");
  console.log(`${results.fishc}, ${results.date}`);
  console.log(table(results.runs));
  console.log(`written to ${join(o.out, "results.json")}`);
  const bad = results.runs.some(
    (r) =>
      r.error !== "" ||
      r.reports > 0 ||
      (r.autobahn !== undefined && r.autobahn!.failed > 0) ||
      (r.h2spec !== undefined && r.h2spec!.failed > 0),
  );
  process.exit(bad ? 1 : 0);
}
