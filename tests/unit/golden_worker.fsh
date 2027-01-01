// Unit tests for the long-lived `fishc worker` batch-worker protocol, shared std section
// caching, per-request state isolation, crash-restarting FishcWorker client, and `tests/run.fsh`
// worker-pool integration.
import { spawnSync } from "std:child_process";
import { existsSync, rmSync } from "std:fs";
import { join } from "std:path";
import { handleWorkerRequest, newWorkerCache } from "../../src/main.fsh";
import {
  formatWorkerRequest,
  formatWorkerResponse,
  parseWorkerBuildFlags,
  parseWorkerRequest,
  parseWorkerResponse,
  type WorkerRequest,
  type WorkerResponse,
} from "../../src/worker.fsh";
import {
  FishcWorker,
  probeWorkerSupport,
  workerRequestFromCliArgs,
} from "../goldenworker.fsh";
import { environment } from "../harness.fsh";
import { fishcPath, root, same, scratch, write } from "./support.fsh";

test("worker JSON-lines protocol parses and formats requests and responses", () => {
  const req: WorkerRequest = {
    id: "req-1",
    command: "build",
    file: "main.fsh",
    cwd: "/tmp/work",
    out: "/tmp/work/app",
    emitLlvm: false,
    release: true,
    overflowChecks: true,
    panic: "abort",
    allErrors: true,
    noCache: true,
    target: "x86_64-unknown-linux-gnu",
    sysroot: "/opt/sysroot",
    links: ["m", "z"],
    flags: ["FEATURE", "MODE=fast"],
    runtimeUnits: ["strings=c"],
    colour: false,
  };
  const encoded = formatWorkerRequest(req);
  assert(encoded.endsWith("\n"), "formatted request must end with newline");
  const parsed = parseWorkerRequest(encoded);
  assert(parsed.ok, `expected valid request, got: ${parsed.error}`);
  same(parsed.request!.id, "req-1", "request id");
  same(parsed.request!.command, "build", "request command");
  same(parsed.request!.file, "main.fsh", "request file");
  same(parsed.request!.out ?? "", "/tmp/work/app", "request out");
  assert(parsed.request!.release === true, "release preserved");
  assert(parsed.request!.overflowChecks === true, "overflowChecks preserved");
  assert(parsed.request!.allErrors === true, "allErrors preserved");
  same(parsed.request!.panic ?? "", "abort", "request panic");
  same(parsed.request!.links!.join(","), "m,z", "request links");
  same(
    parsed.request!.flags!.join(","),
    "FEATURE,MODE=fast",
    "request flags",
  );
  same(
    parsed.request!.runtimeUnits!.join(","),
    "strings=c",
    "request runtimeUnits",
  );

  const resp: WorkerResponse = {
    id: "req-1",
    exitCode: 0,
    stdout: "define i32 @main()",
    stderr: "",
  };
  const respLine = formatWorkerResponse(resp);
  assert(respLine.endsWith("\n"), "formatted response must end with newline");
  const parsedResp = parseWorkerResponse(respLine);
  assert(parsedResp !== undefined, "response should parse back");
  same(parsedResp!.id, "req-1", "response id");
  assert(parsedResp!.exitCode === 0, "response exitCode");
  same(parsedResp!.stdout, "define i32 @main()", "response stdout");

  // Malformed and invalid requests return structured errors rather than throwing.
  assert(!parseWorkerRequest("").ok, "empty line rejected");
  assert(!parseWorkerRequest("{not json").ok, "bad JSON rejected");
  assert(
    !parseWorkerRequest('{"id":"x","command":"bogus","file":"a.fsh"}').ok,
    "unknown command rejected",
  );
  assert(
    !parseWorkerRequest('{"id":"x","command":"build","file":""}').ok,
    "build without file rejected",
  );
  assert(
    !parseWorkerRequest(
      '{"id":"x","command":"build","file":"a.fsh","panic":"weird"}',
    ).ok,
    "invalid panic rejected",
  );
  assert(
    !parseWorkerRequest(
      '{"id":"x","command":"build","file":"a.fsh","errorFormat":"xml"}',
    ).ok,
    "invalid errorFormat rejected",
  );
  assert(parseWorkerResponse("not-json") === undefined, "bad response JSON");

  const goodFlags = parseWorkerBuildFlags(["FOO", "BAR=123", "FOO=override"]);
  assert(goodFlags.ok, "valid flags should parse");
  assert(goodFlags.flags.length === 2, "two deduplicated flags");
  same(goodFlags.flags[0]!.name, "FOO", "first flag name");
  same(goodFlags.flags[0]!.value ?? "", "override", "first flag overridden");
  same(goodFlags.flags[1]!.name, "BAR", "second flag name");
  same(goodFlags.flags[1]!.value ?? "", "123", "second flag value");

  const badFlags = parseWorkerBuildFlags(["123bad"]);
  assert(!badFlags.ok, "invalid flag name rejected");
});

test("workerRequestFromCliArgs maps golden runner CLI invocations accurately", () => {
  const parseReq = workerRequestFromCliArgs(
    "p1",
    ["fishc", "parse", "hello.fsh"],
    "/tmp/dir",
  );
  assert(parseReq !== undefined, "parse args should translate");
  same(parseReq!.command, "parse", "parse command");
  same(parseReq!.file, "hello.fsh", "parse file");
  same(parseReq!.cwd ?? "", "/tmp/dir", "parse cwd");

  const llvmReq = workerRequestFromCliArgs(
    "l1",
    [
      "fishc",
      "build",
      "ir_test.fsh",
      "--emit-llvm",
      "--release",
      "--overflow-checks",
      "--panic=abort",
      "--all-errors",
      "--flag",
      "K=V",
      "--link",
      "m",
      "--runtime-unit",
      "strings=c",
    ],
    "/tmp/dir",
  );
  assert(llvmReq !== undefined, "emit-llvm args should translate");
  same(llvmReq!.command, "build", "llvm command");
  assert(llvmReq!.emitLlvm === true, "emitLlvm set");
  assert(llvmReq!.release === true, "release set");
  assert(llvmReq!.overflowChecks === true, "overflowChecks set");
  same(llvmReq!.panic ?? "", "abort", "llvm panic");
  assert(llvmReq!.allErrors === true, "allErrors set");
  same(llvmReq!.flags!.join(","), "K=V", "llvm flags");
  same(llvmReq!.links!.join(","), "m", "llvm links");
  same(llvmReq!.runtimeUnits!.join(","), "strings=c", "llvm runtimeUnits");

  const binReq = workerRequestFromCliArgs(
    "b1",
    ["fishc", "build", "app.fsh", "-o", "/tmp/out/app"],
    "/tmp/dir",
  );
  assert(binReq !== undefined, "native build args should translate");
  same(binReq!.out ?? "", "/tmp/out/app", "native out");
  assert(binReq!.emitLlvm !== true, "emitLlvm false");

  const unsupported = workerRequestFromCliArgs(
    "u1",
    ["fishc", "build", "app.fsh", "--some-unknown-flag"],
    "/tmp/dir",
  );
  assert(
    unsupported === undefined,
    "unknown flags should return undefined for direct fallback",
  );
});

function makeReq(r: WorkerRequest): WorkerRequest {
  return r;
}

test("sequential builds in one worker cache reuse parsed std sections with zero state leakage", () => {
  const dir = scratch("golden-worker-seq-");
  try {
    let cache = newWorkerCache();

    // Ping control command.
    const ping = handleWorkerRequest(
      makeReq({ id: "p0", command: "ping", file: "" }),
      cache,
    );
    assert(ping.exitCode === 0, "ping exitCode");
    same(ping.stdout, "pong", "ping stdout");

    // Program 1: valid --emit-llvm build using std sections (Map + JSON).
    const prog1 = join(dir, "prog1.fsh");
    write(
      prog1,
      `function main(): void {\n  let m = new Map<string, i64>();\n  m.set("a", 41);\n  console.log(JSON.stringify(m.get("a")! + 1));\n}\n`,
    );
    const r1 = handleWorkerRequest(
      makeReq({
        id: "b1",
        command: "build",
        file: "prog1.fsh",
        cwd: dir,
        emitLlvm: true,
        colour: false,
      }),
      cache,
    );
    assert(r1.exitCode === 0, `prog1 build failed: ${r1.stderr}`);
    assert(r1.stdout.includes("define "), "emit-llvm should produce LLVM IR");
    const parsesAfterFirst = cache.std.parses;
    assert(
      parsesAfterFirst > 0,
      "first build should parse and eagerly cache needed std sections",
    );

    // Program 2: compile error with --all-errors must fail cleanly without corrupting worker state.
    const prog2 = join(dir, "prog2_err.fsh");
    write(
      prog2,
      `function main(): void {\n  const x: i64 = "not a number";\n  console.log(x);\n}\n`,
    );
    const r2 = handleWorkerRequest(
      makeReq({
        id: "b2",
        command: "build",
        file: "prog2_err.fsh",
        cwd: dir,
        emitLlvm: true,
        allErrors: true,
        colour: false,
      }),
      cache,
    );
    assert(r2.exitCode === 1, "prog2 should fail with exitCode 1");
    assert(
      r2.stderr.includes("error["),
      `expected diagnostic, got: ${r2.stderr}`,
    );
    same(r2.stdout, "", "failed build stdout must be empty");

    // Program 3: native binary build reusing the same std sections must succeed and not re-parse std.
    const prog3 = join(dir, "prog3.fsh");
    const out3 = join(dir, "prog3_bin");
    write(
      prog3,
      `function main(): void {\n  let m = new Map<string, i64>();\n  m.set("k", 99);\n  console.log(JSON.stringify(m.get("k")!));\n}\n`,
    );
    const r3 = handleWorkerRequest(
      makeReq({
        id: "b3",
        command: "build",
        file: "prog3.fsh",
        cwd: dir,
        out: out3,
        colour: false,
      }),
      cache,
    );
    assert(r3.exitCode === 0, `prog3 build failed: ${r3.stderr}`);
    assert(existsSync(out3), "native build should write executable");
    assert(
      cache.std.parses === parsesAfterFirst,
      `shared std sections should not be re-parsed (was ${parsesAfterFirst}, now ${cache.std.parses})`,
    );
    const run3 = spawnSync(out3, []);
    assert((run3.status ?? -1) === 0, "prog3 binary should exit 0");
    same(
      new TextDecoder().decode(run3.stdout).trim(),
      "99",
      "prog3 binary output",
    );

    // Program 4: check and parse commands on the same worker cache.
    const rCheck = handleWorkerRequest(
      makeReq({
        id: "c1",
        command: "check",
        file: "prog1.fsh",
        cwd: dir,
        colour: false,
      }),
      cache,
    );
    assert(rCheck.exitCode === 0, `check failed: ${rCheck.stderr}`);

    const rParse = handleWorkerRequest(
      makeReq({
        id: "p1",
        command: "parse",
        file: "prog1.fsh",
        cwd: dir,
        colour: false,
      }),
      cache,
    );
    assert(rParse.exitCode === 0, `parse failed: ${rParse.stderr}`);
  } finally {
    try {
      rmSync(dir, { recursive: true, force: true });
    } catch (_e) {}
  }
});

test("worker builds isolate per-request build flags across sequential builds", () => {
  const dir = scratch("golden-worker-flags-");
  try {
    let cache = newWorkerCache();
    const progFlag = join(dir, "prog_flag.fsh");
    const out4 = join(dir, "prog4_bin");
    const out5 = join(dir, "prog5_bin");
    write(
      progFlag,
      `import { flags } from "std:build";\nfunction main(): void {\n  console.log(comptime flags.get("MODE") ?? "none");\n}\n`,
    );
    const r4 = handleWorkerRequest(
      makeReq({
        id: "b4",
        command: "build",
        file: "prog_flag.fsh",
        cwd: dir,
        out: out4,
        flags: ["MODE=custom"],
        colour: false,
      }),
      cache,
    );
    assert(r4.exitCode === 0, `prog4 build failed: ${r4.stderr}`);
    const run4 = spawnSync(out4, []);
    assert((run4.status ?? -1) === 0, "prog4 binary should exit 0");
    same(
      new TextDecoder().decode(run4.stdout).trim(),
      "custom",
      "prog4 flag output",
    );

    const r5 = handleWorkerRequest(
      makeReq({
        id: "b5",
        command: "build",
        file: "prog_flag.fsh",
        cwd: dir,
        out: out5,
        colour: false,
      }),
      cache,
    );
    assert(r5.exitCode === 0, `prog5 build failed: ${r5.stderr}`);
    const run5 = spawnSync(out5, []);
    assert((run5.status ?? -1) === 0, "prog5 binary should exit 0");
    same(
      new TextDecoder().decode(run5.stdout).trim(),
      "none",
      "prog5 should not see prog4's flag",
    );
  } finally {
    try {
      rmSync(dir, { recursive: true, force: true });
    } catch (_e) {}
  }
});

test("FishcWorker reuses one long-lived child process, restarts on crash, and recovers from timeout", async () => {
  const dir = scratch("golden-worker-proc-");
  const marker = join(dir, "crashed_once");
  const script = join(dir, "mock_worker.py");
  write(
    script,
    `import json, os, socket, sys, time

sock_path = sys.argv[sys.argv.index("--socket") + 1]
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(sock_path)
f = s.makefile("rwb", buffering=0)
marker = ${JSON.stringify(marker)}

for raw in f:
    line = raw.decode("utf-8").strip()
    if not line:
        continue
    req = json.loads(line)
    if req.get("command") == "quit":
        f.write(b'{"id":"quit","exitCode":0,"stdout":"","stderr":""}\\n')
        break
    if req.get("file") == "crash_once.fsh" and not os.path.exists(marker):
        open(marker, "w").close()
        os._exit(139)
    if req.get("file") == "slow_hang.fsh":
        time.sleep(5)
    resp = {"id": req.get("id", ""), "exitCode": 0, "stdout": f"pid={os.getpid()}", "stderr": ""}
    f.write((json.dumps(resp) + "\\n").encode("utf-8"))
s.close()
`,
  );
  let w = new FishcWorker("python3", environment("NO_COLOR"), [script], true);
  try {
    try {
      const args1 = ["fishc", "parse", "a.fsh"];
      const args2 = ["fishc", "parse", "b.fsh"];
      const first = await w.runArgs(args1, dir, 15000);
      const second = await w.runArgs(args2, dir, 15000);
      assert(first.exitCode === 0, `first failed: ${first.stderr}`);
      assert(second.exitCode === 0, `second failed: ${second.stderr}`);
      assert(
        first.stdout.startsWith("pid="),
        `expected pid output, got ${first.stdout}`,
      );
      same(
        first.stdout,
        second.stdout,
        "sequential requests should be served by the same worker process",
      );
      assert(w.restarts === 0, "no restarts before crash");

      // Trigger an unexpected crash on first attempt; FishcWorker should restart and succeed.
      const args3 = ["fishc", "parse", "crash_once.fsh"];
      const third = await w.runArgs(args3, dir, 15000);
      assert(third.exitCode === 0, `third failed: ${third.stderr}`);
      assert(w.restarts === 1, `expected 1 restart, got ${w.restarts}`);
      assert(
        third.stdout !== first.stdout,
        "restarted worker should have a new PID",
      );

      // Trigger a request timeout; worker must be killed and subsequent request must succeed.
      const slowArgs = ["fishc", "parse", "slow_hang.fsh"];
      const slow = await w.runArgs(slowArgs, dir, 300);
      assert(slow.timedOut, "slow request should time out");
      assert(w.active === undefined, "timed-out worker should be killed");
      const afterTimeout = await w.runArgs(args1, dir, 15000);
      assert(
        afterTimeout.exitCode === 0,
        `request after timeout failed: ${afterTimeout.stderr}`,
      );
      assert(
        afterTimeout.stdout !== third.stdout,
        "worker started after timeout should have a new PID",
      );
    } catch (e) {
      assert(false, `FishcWorker test threw: ${e.message}`);
    }
    await w.close();
    assert(w.active === undefined, "worker should be closed cleanly");
  } finally {
    w.dispose();
    try {
      rmSync(dir, { recursive: true, force: true });
    } catch (_e) {}
  }
});

test("tests/run.fsh runs golden cases cleanly with --worker-pool and automatic fallback", async () => {
  const compiler = fishcPath();
  // probeWorkerSupport returns a clean boolean (true on worker-capable fishc, false on older).
  const _supported = await probeWorkerSupport(compiler);
  const run = spawnSync(
    compiler,
    [
      "run",
      join(root(), "tests", "run.fsh"),
      "--",
      "--fishc",
      compiler,
      "--jobs",
      "1",
      "--no-cache",
      "--worker-pool",
      "hello.fsh",
    ],
    { cwd: root() },
  );
  const stdout = new TextDecoder().decode(run.stdout);
  const stderr = new TextDecoder().decode(run.stderr);
  assert(
    (run.status ?? -1) === 0,
    `tests/run.fsh failed:\nstdout:\n${stdout}\nstderr:\n${stderr}`,
  );
  assert(
    stdout.includes("1 pass, 0 fail"),
    `expected 1 pass, 0 fail in output, got:\n${stdout}`,
  );
});
