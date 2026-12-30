// Deterministic simulation testing: FISH_SIM_SEED single-threaded runtime, virtual clocks,
// seeded PRNG/scheduling, virtual TCP + fault injection (std:sim), deadlock detection, and
// `fishc test --sim [--seed <n>] [--seeds <count>]`.
import { spawnSync } from "std:child_process";
import { existsSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { fishc, removed, scratch, text } from "./support.fsh";

function write(path: string, contents: string): void {
  try {
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function envWith(extra: [string, string][]): { [name: string]: string } {
  let env: { [name: string]: string } = {};
  for (const [k, v] of Object.entries(process.env)) {
    if (k !== "FISH_SIM_SEED" && k !== "FISH_LEAKS") env[k] = v;
  }
  for (const [k, v] of extra) env[k] = v;
  return env;
}

function runBin(
  bin: string,
  cwd: string,
  extra: [string, string][],
): { code: i64; out: string; err: string } {
  const ran = spawnSync(bin, [], { cwd, env: envWith(extra) });
  assert(ran.error === null, `can't run ${bin}: ${ran.error?.message ?? ""}`);
  return {
    code: ran.status ?? -1,
    out: text(ran.stdout),
    err: text(ran.stderr),
  };
}

test(
  "FISH_SIM_SEED replays concurrent tasks, PRNG, clocks, and virtual TCP identically and explores interleavings across seeds",
  () => {
    const dir = scratch("fish-sim-replay-");
    try {
      const file = join(dir, "replay.fsh");
      write(
        file,
        `import { enabled, now, seed } from "std:sim";

async function worker(id: i64, ch: Channel<string>): Promise<void> {
  for (let step = 0; step < 4; step++) {
    await sleep(1);
    const r = Math.floor(Math.random() * 1000);
    await ch.send(\`\${id}:\${step}:\${r}@\${now()}\`);
  }
}

async function echoServer(listener: TcpListener): Promise<void> throws IoError {
  const conn = await listener.accept();
  const req = await conn.read(64);
  await conn.write(req);
}

async function main(): Promise<void> throws IoError {
  console.log("meta", enabled(), seed(), Date.now(), Math.floor(performance.now()));
  const ch = new Channel<string>(32);
  const t1 = spawn(worker(1, ch.clone()));
  const t2 = spawn(worker(2, ch.clone()));
  const t3 = spawn(worker(3, ch.clone()));
  await t1;
  await t2;
  await t3;
  ch.close();
  let items: string[] = [];
  while (true) {
    const v = await ch.receive();
    if (v === null) break;
    items.push(v);
  }
  console.log("trace", items.join(","));

  // Virtual TCP echo over simulated network.
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const server = spawn(echoServer(listener));
  const client = await TcpStream.connect("127.0.0.1", port);
  await client.write(new TextEncoder().encode("ping-sim"));
  const reply = await client.read(64);
  console.log("tcp", new TextDecoder().decode(reply));
  await server;
}
`,
      );
      const bin = join(dir, "replay");
      const built = fishc(dir, ["build", file, "-o", bin]);
      assert(built.code === 0, `build failed: ${built.err}`);

      // Identical seed produces byte-identical output AND zero leaks under FISH_LEAKS=1.
      const r1 = runBin(bin, dir, [
        ["FISH_SIM_SEED", "42"],
        ["FISH_LEAKS", "1"],
      ]);
      const r2 = runBin(bin, dir, [
        ["FISH_SIM_SEED", "42"],
        ["FISH_LEAKS", "1"],
      ]);
      assert(r1.code === 0, `seed 42 run 1 failed: ${r1.err}`);
      assert(r2.code === 0, `seed 42 run 2 failed: ${r2.err}`);
      assert(
        r1.err === "",
        `expected 0 leaks on seed 42, got stderr:\n${r1.err}`,
      );
      assert(
        r1.out === r2.out,
        `same seed diverged:\n--- run 1 ---\n${r1.out}\n--- run 2 ---\n${r2.out}`,
      );
      assert(
        r1.out.includes("meta true 42 1704067200000 0"),
        `unexpected meta line:\n${r1.out}`,
      );
      assert(
        r1.out.includes("tcp ping-sim"),
        `missing virtual TCP echo:\n${r1.out}`,
      );

      // Different seed explores a different interleaving/random trace.
      const r3 = runBin(bin, dir, [["FISH_SIM_SEED", "99"]]);
      assert(r3.code === 0, `seed 99 failed: ${r3.err}`);
      assert(r3.out !== r1.out, "expected different trace for different seed");

      // Invalid FISH_SIM_SEED exits cleanly with code 2.
      const bad = runBin(bin, dir, [["FISH_SIM_SEED", "not-a-seed"]]);
      assert(bad.code === 2, `expected exit 2 on bad seed, got ${bad.code}`);
      assert(
        bad.err.includes("invalid FISH_SIM_SEED"),
        `expected error message:\n${bad.err}`,
      );
    } finally {
      removed(dir);
    }
  },
  { timeout: 60_000 },
);

test(
  "virtual clock advances 60s instantly and virtual network supports delay, partition, and heal",
  () => {
    const dir = scratch("fish-sim-net-");
    try {
      const file = join(dir, "net.fsh");
      write(
        file,
        `import { advance, heal, now, partition, resetFaults, setDelay } from "std:sim";

async function serveTwo(listener: TcpListener): Promise<void> throws IoError {
  for (let i = 0; i < 2; i++) {
    const conn = await listener.accept();
    const data = await conn.read(64);
    await conn.write(data);
  }
}

async function main(): Promise<void> throws IoError {
  const t0 = Date.now();
  await sleep(60_000);
  const t1 = Date.now();
  console.log("slept", t1 - t0, now());

  advance(500);
  console.log("advanced", now());

  // Simulated latency and partition/heal on virtual TCP.
  const listener = await TcpListener.bind("10.0.0.1", 8080);
  setDelay(25, 25);
  const server = spawn(serveTwo(listener));

  // Connect 1 succeeds with simulated 25ms one-way latency (connect + write + reply >= 75ms).
  const before = now();
  const c1 = await TcpStream.connect("10.0.0.1", 8080);
  await c1.write(new TextEncoder().encode("hello"));
  const got1 = await c1.read(64);
  const elapsed = now() - before;
  console.log("c1", new TextDecoder().decode(got1), elapsed >= 75);

  // Partition isolates 10.0.0.1:8080 from all peers -> connect fails with EHOSTUNREACH.
  partition("*", "10.0.0.1:8080");
  let partFailed = false;
  try {
    const _blocked = await TcpStream.connect("10.0.0.1", 8080);
  } catch (e) {
    partFailed = e.code === "EHOSTUNREACH";
  }
  console.log("partitioned", partFailed);

  // Heal restores connectivity.
  heal("*", "10.0.0.1:8080");
  resetFaults();
  const c2 = await TcpStream.connect("10.0.0.1", 8080);
  await c2.write(new TextEncoder().encode("healed"));
  const got2 = await c2.read(64);
  console.log("c2", new TextDecoder().decode(got2));
  await server;
}
`,
      );
      const bin = join(dir, "net");
      const built = fishc(dir, ["build", file, "-o", bin]);
      assert(built.code === 0, `build failed: ${built.err}`);

      const wallStart = performance.now();
      const ran = runBin(bin, dir, [
        ["FISH_SIM_SEED", "7"],
        ["FISH_LEAKS", "1"],
      ]);
      const wallMs = performance.now() - wallStart;
      assert(ran.code === 0, `sim net failed: ${ran.err}`);
      assert(ran.err === "", `expected 0 leaks in sim net, got:\n${ran.err}`);
      assert(
        wallMs < 5000,
        `expected 60s virtual sleep to finish instantly, took ${wallMs}ms`,
      );
      const out = ran.out;
      assert(
        out.includes("slept 60000 60000"),
        `unexpected sleep output:\n${out}`,
      );
      assert(
        out.includes("advanced 60500"),
        `unexpected advance output:\n${out}`,
      );
      assert(
        out.includes("c1 hello true"),
        `unexpected latency/echo output:\n${out}`,
      );
      assert(
        out.includes("partitioned true"),
        `expected EHOSTUNREACH under partition:\n${out}`,
      );
      assert(out.includes("c2 healed"), `expected healed echo:\n${out}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 60_000 },
);

test(
  "simulation detects deadlocks loudly naming the seed",
  () => {
    const dir = scratch("fish-sim-deadlock-");
    try {
      const file = join(dir, "deadlock.fsh");
      write(
        file,
        `async function waitForever(ch: Channel<i64>): Promise<void> {
  const v = await ch.receive();
  console.log(v);
}

async function main() {
  const ch = new Channel<i64>(1);
  // Keep ch open while awaiting waiter so neither task can progress.
  const waiter = spawn(waitForever(ch.clone()));
  await waiter;
  await ch.send(1);
}
`,
      );
      const bin = join(dir, "deadlock");
      const built = fishc(dir, ["build", file, "-o", bin]);
      assert(built.code === 0, `build failed: ${built.err}`);
      const ran = runBin(bin, dir, [["FISH_SIM_SEED", "777"]]);
      assert(ran.code === 101, `expected deadlock exit 101, got ${ran.code}`);
      assert(
        ran.err.includes("fish sim deadlock (seed 777)"),
        `expected seed in deadlock diagnostic:\n${ran.err}`,
      );
    } finally {
      removed(dir);
    }
  },
  { timeout: 60_000 },
);

test(
  "fishc test --sim --seeds finds a concurrency race and --seed replays it deterministically",
  () => {
    const dir = scratch("fish-sim-test-");
    try {
      write(
        join(dir, "fish.toml"),
        `[package]\nname = "simrace"\nversion = "0.1.0"\n`,
      );
      write(
        join(dir, "race.fsh"),
        `import { enabled } from "std:sim";

async function sendTag(ch: Channel<string>, tag: string): Promise<void> {
  await sleep(1);
  await ch.send(tag);
}

test("concurrent order race", async () => {
  assert(enabled(), "expected sim mode enabled");
  const ch = new Channel<string>(4);
  const a = spawn(sendTag(ch.clone(), "A"));
  const b = spawn(sendTag(ch.clone(), "B"));
  await a;
  await b;
  const raw = await ch.receive();
  const first = raw ?? "";
  // Fails whenever B runs before A.
  assert(first === "A", \`race: got \${first} first\`);
});
`,
      );
      // Running 16 seeds must hit both A-first (pass) and B-first (FAIL with seed tag).
      const sweep = fishc(dir, [
        "test",
        "--sim",
        "--seed",
        "1",
        "--seeds",
        "16",
      ]);
      assert(
        sweep.code === 1,
        `expected sweep to catch race, got exit ${sweep.code}:\n${sweep.out}\n${sweep.err}`,
      );
      const lines = sweep.out.split("\n");
      let failSeed = "";
      let passSeed = "";
      for (const line of lines) {
        const m = /\(seed ([0-9]+)\)/.exec(line);
        if (m === null) continue;
        if (line.startsWith("FAIL ") && failSeed === "") failSeed = m[1]!;
        if (line.startsWith("ok ") && passSeed === "") passSeed = m[1]!;
      }
      assert(
        failSeed !== "",
        `expected a failing seed in output:\n${sweep.out}\n${sweep.err}`,
      );
      assert(
        passSeed !== "",
        `expected a passing seed in output:\n${sweep.out}\n${sweep.err}`,
      );

      // Replaying the failing seed reproduces the failure deterministically.
      const replayFail = fishc(dir, ["test", "--sim", "--seed", failSeed]);
      assert(
        replayFail.code === 1,
        `expected replay of failing seed ${failSeed} to fail:\n${replayFail.out}`,
      );
      assert(
        replayFail.out.includes(`(seed ${failSeed})`),
        `missing seed tag on replay:\n${replayFail.out}`,
      );

      // Replaying the passing seed passes deterministically.
      const replayPass = fishc(dir, ["test", "--sim", "--seed", passSeed]);
      assert(
        replayPass.code === 0,
        `expected replay of passing seed ${passSeed} to pass:\n${replayPass.out}`,
      );
    } finally {
      removed(dir);
    }
  },
  { timeout: 60_000 },
);

test(
  "virtual HTTP serve/fetch and setDropRate work deterministically with zero leaks",
  () => {
    const dir = scratch("fish-sim-http-");
    try {
      const file = join(dir, "http.fsh");
      write(
        file,
        `import { resetFaults, setDropRate } from "std:sim";

async function main(): Promise<void> throws Error | IoError | AbortError {
  const ctl = new AbortController();
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const srv = spawn(serve(
    {
      hostname: "127.0.0.1",
      port: 0,
      signal: ctl.signal,
      onListen: (info: ServeInfo) => {
        seen.port.store(info.port);
      },
    },
    async (req: Request): Promise<Response> => new Response("sim-ok:" + req.url),
  ));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  const url = \`http://localhost:\${port}/hello\`;
  const resp = await fetch(url);
  const body = await resp.text();
  console.log("http", resp.status, body);

  // Drop rate 1.0 causes virtual connect to fail with ECONNRESET.
  setDropRate(1.0);
  let dropped = false;
  try {
    const _c = await TcpStream.connect("127.0.0.1", port);
  } catch (e) {
    dropped = e.code === "ECONNRESET";
  }
  resetFaults();
  console.log("dropped", dropped);

  ctl.abort();
  const running = await srv;
  await running.finished;
}
`,
      );
      const bin = join(dir, "http");
      const built = fishc(dir, ["build", file, "-o", bin]);
      assert(built.code === 0, `http build failed: ${built.err}`);
      const ran = runBin(bin, dir, [
        ["FISH_SIM_SEED", "123"],
        ["FISH_LEAKS", "1"],
      ]);
      assert(ran.code === 0, `sim http failed: ${ran.err}`);
      assert(ran.err === "", `expected 0 leaks in sim http, got:\n${ran.err}`);
      assert(
        ran.out.includes("http 200 sim-ok:http://localhost:10000/hello"),
        `unexpected HTTP response:\n${ran.out}`,
      );
      assert(
        ran.out.includes("dropped true"),
        `expected ECONNRESET under dropRate=1.0:\n${ran.out}`,
      );
    } finally {
      removed(dir);
    }
  },
  { timeout: 60_000 },
);

test(
  "simulation supports AbortSignal.timeout, setTimeout drain, spawnBlocking, and rejects UDP/Unix cleanly",
  () => {
    const dir = scratch("fish-sim-edge-");
    try {
      const file = join(dir, "edge.fsh");
      write(
        file,
        `import { now } from "std:sim";

async function main(): Promise<void> throws IoError | AbortError {
  // AbortSignal.timeout cancels virtual accept cleanly with zero leaks.
  const listener = await TcpListener.bind("0.0.0.0", 0);
  let aborted = false;
  try {
    const _conn = await listener.accept(AbortSignal.timeout(50));
  } catch (e) {
    aborted = e instanceof AbortError;
  }
  console.log("aborted", aborted, now());

  // spawnBlocking runs deterministically on the single simulation thread.
  const bh = spawnBlocking(() => 21 * 2);
  const val = await bh;
  console.log("blocking", val);

  // UDP and Unix sockets fail fast with ENOTSUP instead of deadlocking.
  let udpErr = "";
  try {
    const _u = await UdpSocket.bind("127.0.0.1", 0);
  } catch (e) {
    udpErr = e.code;
  }
  let unixErr = "";
  try {
    const _x = await UnixListener.bind("/tmp/fish-sim-unused.sock");
  } catch (e) {
    unixErr = e.code;
  }
  console.log("unsupported", udpErr, unixErr);

  // Phase 2 setTimeout drains after main returns via virtual clock.
  setTimeout(() => {
    console.log("timeout-fired", now());
  }, 5000);
}
`,
      );
      const bin = join(dir, "edge");
      const built = fishc(dir, ["build", file, "-o", bin]);
      assert(built.code === 0, `edge build failed: ${built.err}`);
      const ran = runBin(bin, dir, [
        ["FISH_SIM_SEED", "55"],
        ["FISH_LEAKS", "1"],
      ]);
      assert(ran.code === 0, `sim edge failed: ${ran.err}`);
      assert(ran.err === "", `expected 0 leaks in sim edge, got:\n${ran.err}`);
      assert(
        ran.out.includes("aborted true 50"),
        `unexpected abort output:\n${ran.out}`,
      );
      assert(
        ran.out.includes("blocking 42"),
        `unexpected blocking output:\n${ran.out}`,
      );
      assert(
        ran.out.includes("unsupported ENOTSUP ENOTSUP"),
        `expected ENOTSUP for UDP/Unix:\n${ran.out}`,
      );
      assert(
        ran.out.includes("timeout-fired 5050"),
        `expected virtual setTimeout drain:\n${ran.out}`,
      );

      // Overflow guard on --seed + --seeds.
      write(
        join(dir, "fish.toml"),
        `[package]\nname = "simovf"\nversion = "0.1.0"\n`,
      );
      const ovf = fishc(dir, [
        "test",
        "--sim",
        "--seed",
        "18446744073709551615",
        "--seeds",
        "2",
      ]);
      assert(
        ovf.code === 2,
        `expected exit 2 on u64 seed overflow, got ${ovf.code}`,
      );
    } finally {
      removed(dir);
    }
  },
  { timeout: 60_000 },
);

test(
  "simulated filesystem stays in memory with POSIX semantics and deterministic replay",
  () => {
    const dir = scratch("fish-sim-fs-");
    try {
      const hostProbe = join(dir, "never-on-host.txt");
      const file = join(dir, "simfs.fsh");
      write(
        file,
        `import {
  closeSync,
  existsSync,
  fstatSync,
  ftruncateSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  openSync,
  readdirSync,
  readFileSyncText,
  readlinkSync,
  readSync,
  realpathSync,
  renameSync,
  rmSync,
  statSync,
  symlinkSync,
  unlinkSync,
  writeFileAtomicSync,
  writeFileSync,
  writeSync,
} from "std:fs";
import { readFileText, writeFile } from "std:fs/promises";

async function main(): Promise<void> throws IoError {
  // Recursive mkdir and relative/absolute file operations stay in memory.
  const firstMade = mkdirSync("/work/sub/deep", { recursive: true });
  console.log("mkdir", firstMade ?? "none");

  const hostPath = ${JSON.stringify(hostProbe)};
  mkdirSync(${JSON.stringify(dir)}, { recursive: true });
  writeFileSync(hostPath, "in-memory-only");
  console.log("hostProbeInSim", existsSync(hostPath), readFileSyncText(hostPath));

  // Async fs/promises readFile/writeFile also use the simulated filesystem.
  await writeFile("/work/async.txt", "async-ok");
  console.log("async", await readFileText("/work/async.txt"));

  // File descriptors: open, write, pwrite, pread, fstat, ftruncate, unlink-while-open.
  const fd = openSync("/work/fd.txt", "wx+");
  let exclCode = "";
  try {
    const _dup = openSync("/work/fd.txt", "wx");
  } catch (e) {
    exclCode = e.code;
  }
  writeSync(fd, "hello world");
  writeSync(fd, "FISH!", 6);
  let buf: u8[] = new Array(16).fill(0 as u8);
  const got = readSync(fd, buf, 0, 11, 0);
  const txt = new TextDecoder().decode(buf.slice(0, got));
  unlinkSync("/work/fd.txt");
  const stillThere = existsSync("/work/fd.txt");
  ftruncateSync(fd, 5);
  const st = fstatSync(fd);
  closeSync(fd);
  console.log("fd", exclCode, txt, stillThere, st.size, st.nlink);

  // Symlinks, lstat vs stat, readlink, realpath, ELOOP.
  writeFileSync("/work/target.txt", "pointed");
  symlinkSync("/work/target.txt", "/work/link");
  const ls = lstatSync("/work/link");
  const fs = statSync("/work/link");
  console.log(
    "sym",
    ls.isSymbolicLink(),
    fs.isFile(),
    readlinkSync("/work/link"),
    realpathSync("/work/link"),
  );
  symlinkSync("/work/loop_b", "/work/loop_a");
  symlinkSync("/work/loop_a", "/work/loop_b");
  let loopCode = "";
  try {
    const _s = statSync("/work/loop_a");
  } catch (e) {
    loopCode = e.code;
  }
  console.log("eloop", loopCode);

  // Atomic rename replace and POSIX error semantics (EISDIR, ENOTDIR, ENOTEMPTY).
  writeFileAtomicSync("/work/target.txt", "atomic-v2");
  console.log("atomic", readFileSyncText("/work/target.txt"));
  let eisdir = "";
  try {
    renameSync("/work/target.txt", "/work/sub");
  } catch (e) {
    eisdir = e.code;
  }
  let enotdir = "";
  try {
    renameSync("/work/sub", "/work/target.txt");
  } catch (e) {
    enotdir = e.code;
  }
  mkdirSync("/work/empty");
  let enotempty = "";
  try {
    renameSync("/work/empty", "/work/sub");
  } catch (e) {
    enotempty = e.code;
  }
  console.log("renameErrs", eisdir, enotdir, enotempty);

  // Deterministic mkdtemp and sorted readdir.
  const tmp = mkdtempSync("/tmp/sim-");
  const names = readdirSync("/work");
  rmSync("/work/sub", { recursive: true });
  console.log("tmp", tmp, "entries", names.join(","), "subGone", !existsSync("/work/sub"));
}
`,
      );
      const bin = join(dir, "simfs");
      const built = fishc(dir, ["build", file, "-o", bin]);
      assert(built.code === 0, `simfs build failed: ${built.err}`);

      const r1 = runBin(bin, dir, [
        ["FISH_SIM_SEED", "42"],
        ["FISH_LEAKS", "1"],
      ]);
      const r2 = runBin(bin, dir, [
        ["FISH_SIM_SEED", "42"],
        ["FISH_LEAKS", "1"],
      ]);
      assert(r1.code === 0, `simfs run 1 failed: ${r1.err}`);
      assert(r2.code === 0, `simfs run 2 failed: ${r2.err}`);
      assert(r1.err === "", `expected 0 leaks in simfs, got:\n${r1.err}`);
      assert(
        r1.out === r2.out,
        `simfs diverged on same seed:\n--- run 1 ---\n${r1.out}\n--- run 2 ---\n${r2.out}`,
      );
      // Verify host filesystem was untouched.
      assert(
        !existsSync(hostProbe),
        `simulated write leaked onto host disk at ${hostProbe}`,
      );
      assert(r1.out.includes("mkdir /work"), `unexpected mkdir:\n${r1.out}`);
      assert(
        r1.out.includes("hostProbeInSim true in-memory-only"),
        `unexpected hostProbeInSim:\n${r1.out}`,
      );
      assert(r1.out.includes("async async-ok"), `unexpected async:\n${r1.out}`);
      assert(
        r1.out.includes("fd EEXIST hello FISH! false 5 0"),
        `unexpected fd output:\n${r1.out}`,
      );
      assert(
        r1.out.includes("sym true true /work/target.txt /work/target.txt"),
        `unexpected sym output:\n${r1.out}`,
      );
      assert(r1.out.includes("eloop ELOOP"), `unexpected eloop:\n${r1.out}`);
      assert(
        r1.out.includes("atomic atomic-v2"),
        `unexpected atomic:\n${r1.out}`,
      );
      assert(
        r1.out.includes("renameErrs EISDIR ENOTDIR ENOTEMPTY"),
        `unexpected renameErrs:\n${r1.out}`,
      );
      assert(r1.out.includes("subGone true"), `unexpected rmSync:\n${r1.out}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 60_000 },
);

test(
  "simulated filesystem fault injection triggers ENOSPC, EIO, partial writes, and slow fsync deterministically",
  () => {
    const dir = scratch("fish-sim-fs-faults-");
    try {
      const file = join(dir, "faults.fsh");
      write(
        file,
        `import {
  closeSync,
  existsSync,
  fdatasyncSync,
  fsyncSync,
  openSync,
  readFileSyncText,
  writeFileSync,
  writeSync,
} from "std:fs";
import { now, resetFaults, resetFs, resetFsFaults, setFsFaults } from "std:sim";

async function main(): Promise<void> throws IoError {
  // 1. diskFull -> ENOSPC
  setFsFaults({ diskFull: true });
  let fullCode = "";
  try {
    writeFileSync("/blocked.txt", "data");
  } catch (e) {
    fullCode = e.code;
  }
  resetFsFaults();
  console.log("diskFull", fullCode, existsSync("/blocked.txt"));

  // 2. diskLimitBytes -> partial write up to limit then ENOSPC
  resetFs();
  setFsFaults({ diskLimitBytes: 10 });
  const lfd = openSync("/limited.txt", "w+");
  const bytes = new TextEncoder().encode("0123456789abcdef");
  const wLim = writeSync(lfd, bytes, 0, bytes.length as i64, null);
  let limCode = "";
  try {
    writeSync(lfd, "extra");
  } catch (e) {
    limCode = e.code;
  }
  closeSync(lfd);
  resetFsFaults();
  console.log("limit", wLim, limCode, readFileSyncText("/limited.txt"));

  // 3. ioErrorRate: 1.0 -> EIO
  setFsFaults({ ioErrorRate: 1.0 });
  let ioCode = "";
  try {
    const _txt = readFileSyncText("/limited.txt");
  } catch (e) {
    ioCode = e.code;
  }
  resetFsFaults();
  console.log("ioError", ioCode);

  // 4. partialWriteRate: 1.0 -> short writeSync and full writeFileSync
  setFsFaults({ partialWriteRate: 1.0 });
  const pfd = openSync("/partial.txt", "w+");
  const payload = new TextEncoder().encode("abcdefghijklmnopqrstuvwxyz");
  const first = writeSync(pfd, payload, 0, payload.length as i64, null);
  let done = first;
  while (done < (payload.length as i64)) {
    done += writeSync(pfd, payload, done, (payload.length as i64) - done, null);
  }
  closeSync(pfd);
  writeFileSync("/whole.txt", "written-through-partial-writes");
  resetFsFaults();
  console.log(
    "partial",
    first,
    first >= 1 && first < 26,
    readFileSyncText("/partial.txt"),
    readFileSyncText("/whole.txt"),
  );

  // 5. slowFsyncMs -> advances virtual clock cleanly and fires timers
  const fired = shared({ at: new Atomic(-1) });
  const firedSeen = fired.clone();
  setTimeout(() => {
    firedSeen.at.store(now());
  }, 100);
  const t0 = now();
  setFsFaults({ slowFsyncMs: 120 });
  const sfd = openSync("/whole.txt", "r+");
  fsyncSync(sfd);
  const t1 = now();
  fdatasyncSync(sfd);
  const t2 = now();
  closeSync(sfd);
  resetFaults();
  await sleep(1);
  console.log("slowFsync", t1 - t0, t2 - t1, fired.at.load() >= 100);
}
`,
      );
      const bin = join(dir, "faults");
      const built = fishc(dir, ["build", file, "-o", bin]);
      assert(built.code === 0, `faults build failed: ${built.err}`);

      const wallStart = performance.now();
      const r1 = runBin(bin, dir, [
        ["FISH_SIM_SEED", "42"],
        ["FISH_LEAKS", "1"],
      ]);
      const wallMs = performance.now() - wallStart;
      const r2 = runBin(bin, dir, [
        ["FISH_SIM_SEED", "42"],
        ["FISH_LEAKS", "1"],
      ]);
      const r3 = runBin(bin, dir, [["FISH_SIM_SEED", "99"]]);
      assert(r1.code === 0, `faults run 1 failed: ${r1.err}`);
      assert(r2.code === 0, `faults run 2 failed: ${r2.err}`);
      assert(r3.code === 0, `faults run 3 failed: ${r3.err}`);
      assert(r1.err === "", `expected 0 leaks in faults, got:\n${r1.err}`);
      assert(
        wallMs < 5000,
        `expected slowFsync virtual advance to finish instantly, took ${wallMs}ms`,
      );
      assert(
        r1.out === r2.out,
        `faults diverged on same seed:\n--- run 1 ---\n${r1.out}\n--- run 2 ---\n${r2.out}`,
      );
      assert(
        r1.out !== r3.out,
        `expected different partial write split on different seed:\n${r1.out}`,
      );
      assert(
        r1.out.includes("diskFull ENOSPC false"),
        `unexpected diskFull:\n${r1.out}`,
      );
      assert(
        r1.out.includes("limit 10 ENOSPC 0123456789"),
        `unexpected limit:\n${r1.out}`,
      );
      assert(r1.out.includes("ioError EIO"), `unexpected ioError:\n${r1.out}`);
      assert(
        r1.out.includes(
          "true abcdefghijklmnopqrstuvwxyz written-through-partial-writes",
        ),
        `unexpected partial:\n${r1.out}`,
      );
      assert(
        r1.out.includes("slowFsync 120 120 true"),
        `unexpected slowFsync:\n${r1.out}`,
      );
    } finally {
      removed(dir);
    }
  },
  { timeout: 60_000 },
);
