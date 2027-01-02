// End-to-end integration tests for the umbrella Fish runtime (all Fish-ported runtime units,
// `--runtime-unit all=fish` / `all=c` shorthand and override precedence, full archive symbol
// collision check across every Fish runtime object, and combined multi-unit runtime exercise).
import { spawnSync } from "std:child_process";
import {
  existsSync,
  mkdtempSync,
  readdirSync,
  rmSync,
  statSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { join, resolve } from "std:path";
import {
  fishAlloc,
  fishAllocPurge,
  fishAllocSetPageHooks,
  fishAllocThreadExit,
  fishFree,
  fishRealloc,
  fishUsableSize,
  SLAB_SIZE,
} from "../../src/runtime/fish/alloc_core.fsh";
import {
  rtExecComplete,
  rtExecInit,
  rtExecNext,
  rtExecPending,
  rtExecShutdown,
  rtExecSpawn,
  rtMutexFree,
  rtMutexLock,
  rtMutexNew,
  rtMutexUnlock,
  rtSemAcquire,
  rtSemAvailable,
  rtSemFree,
  rtSemNew,
  rtSemRelease,
} from "../../src/runtime/fish/executor_core.fsh";
import {
  fsMkdir,
  fsReadFile,
  fsRmdir,
  fsStat,
  fsUnlink,
  fsWriteFile,
} from "../../src/runtime/fish/fs_core.fsh";
import {
  NET_SHUT_RDWR,
  netAccept,
  netBindIpv4,
  netClose,
  netConnectIpv4,
  netListen,
  netLocalPort,
  netRecv,
  netSend,
  netSetReuseAddr,
  netShutdown,
  netSocketTcp,
  parseIpv4,
} from "../../src/runtime/fish/net_core.fsh";
import {
  procGetcwd,
  procGetenv,
  procPid,
  procPpid,
  procSetenv,
  procUnsetenv,
} from "../../src/runtime/fish/process_core.fsh";
import {
  rtReactorBackend,
  rtReactorClose,
  rtReactorNew,
  rtReactorTimerAdd,
  rtReactorTimerCancel,
  rtReactorWake,
} from "../../src/runtime/fish/reactor_core.fsh";
import {
  strFromBytes,
  strHashWyhash,
  strIsSmall,
  strToBytes,
  toLowerCaseFish,
  toUpperCaseFish,
} from "../../src/runtime/fish/strings_core.fsh";
import {
  availableFishRuntimeUnits,
  fishRuntimeUnitInputs,
  fishRuntimeUnits,
  isKnownRuntimeUnit,
  parseRuntimeUnitFlags,
  resolveRuntimeUnitBackend,
  RUNTIME_UNITS,
  runtimeUnitCacheKey,
  runtimeUnitCoverage,
  runtimeUnitSpec,
  runtimeUnitSymbolPrefix,
} from "../../src/runtime_units.fsh";
import {
  fsh_rt_mmap_map,
  fsh_rt_mmap_unmap,
} from "../../src/std/modules/mmap.fsh";

const REPO_ROOT = resolve(join(import.meta.dir, "..", ".."));

function findFishc(): string {
  const fromEnv = process.env["FISHC"];
  if (fromEnv !== undefined && fromEnv! !== "" && existsSync(fromEnv!))
    return fromEnv!;
  const local = join(REPO_ROOT, "build", "fishc");
  if (existsSync(local)) return local;
  const sibling = resolve(join(REPO_ROOT, "..", "fish", "build", "fishc"));
  if (existsSync(sibling)) return sibling;
  return "fishc";
}

// Ensures the Fish allocator has a working anonymous page mapping backend even when the host
// binary predates anonymous mmap(-1, len) support.
const ALLOC_HOOKS_INIT = new Atomic<i32>(0);
const FALLBACK_SLABS: Lock<u8[][]> = new Lock<u8[][]>([]);

function ensureAllocatorPages(): void {
  if (ALLOC_HOOKS_INIT.load() !== 0) return;
  const probe = unsafe { fsh_rt_mmap_map(-1, SLAB_SIZE) };
  if (probe > 0) {
    unsafe {
      fsh_rt_mmap_unmap(probe, SLAB_SIZE);
    }
    ALLOC_HOOKS_INIT.store(1);
    return;
  }
  fishAllocSetPageHooks({
    map: (len: i64): i64 => {
      if (len <= 0) return -1;
      const align = SLAB_SIZE;
      const total = (len + align) as usize;
      let buf: u8[] = [];
      for (let i: usize = 0; i < total; i++) buf.push(0);
      const raw = unsafe { ptrOf(buf[0]) as usize };
      const mask = (align - 1) as usize;
      const aligned = (raw + mask) & ~mask;
      FALLBACK_SLABS.update((slabs) => {
        slabs.push(buf);
      });
      return aligned as i64;
    },
    unmap: (_at: i64, _len: i64): void => {},
  });
  ALLOC_HOOKS_INIT.store(1);
}

// ============================================================================
// 1. Registry Audit & Coverage Report
// ============================================================================

test("1a. Every src/runtime/fish entry file is wired in RUNTIME_UNITS and runtimeUnitCoverage()", () => {
  const fishDir = join(REPO_ROOT, "src", "runtime", "fish");
  let diskEntries: string[] = [];
  try {
    const names = readdirSync(fishDir);
    for (const name of names) {
      if (!name.endsWith(".fsh")) continue;
      if (
        name.endsWith("_core.fsh") ||
        name.endsWith("_decode.fsh") ||
        name.endsWith("_exec.fsh")
      ) {
        continue;
      }
      diskEntries.push(name.slice(0, (name.length as i64) - 4));
    }
  } catch (e) {
    assert(false, `failed reading ${fishDir}: ${e.message}`);
    return;
  }
  assert(
    diskEntries.length >= 21,
    `expected at least 21 Fish runtime entry files, found ${diskEntries.length}`,
  );

  for (const unit of diskEntries) {
    assert(
      isKnownRuntimeUnit(unit),
      `Fish runtime entry '${unit}.fsh' must be registered in RUNTIME_UNITS`,
    );
    const spec = runtimeUnitSpec(unit)!;
    assert(
      spec.defaultBackend === "c",
      `unit '${unit}' must default to 'c' for backwards compatibility`,
    );
    assert(
      spec.fishSource === `src/runtime/fish/${unit}.fsh`,
      `unexpected fishSource for '${unit}': ${spec.fishSource}`,
    );
    const inputs = fishRuntimeUnitInputs(unit);
    assert(inputs.length >= 1, `unit '${unit}' must list fishInputs`);
    for (const rel of inputs) {
      assert(
        existsSync(join(REPO_ROOT, rel)),
        `declared fishInput '${rel}' for '${unit}' must exist on disk`,
      );
    }
  }

  const report = runtimeUnitCoverage({ sourceRoot: REPO_ROOT });
  assert(
    report.totalUnits === (RUNTIME_UNITS.length as i64),
    "totalUnits matches RUNTIME_UNITS.length",
  );
  assert(
    report.fishPortedUnits + report.cOnlyUnits === report.totalUnits,
    "fishPortedUnits + cOnlyUnits === totalUnits",
  );
  assert(
    report.fishPortedUnits === (diskEntries.length as i64),
    `coverage fishPortedUnits (${report.fishPortedUnits}) must match disk entries (${diskEntries.length})`,
  );
  for (const entry of report.entries) {
    assert(
      entry.symbolPrefix.startsWith("fsh_"),
      `symbolPrefix for '${entry.name}' must start with fsh_, got '${entry.symbolPrefix}'`,
    );
  }
});

// ============================================================================
// 2. --runtime-unit all=fish, all=c, and Override Precedence
// ============================================================================

test("2a. --runtime-unit all=fish switches all Fish-capable units and respects subsequent overrides", () => {
  const available = availableFishRuntimeUnits({ sourceRoot: REPO_ROOT });
  assert(
    available.length >= 21,
    `expected >= 21 Fish-capable units, got ${available.length}`,
  );

  // Default (no flags): everything resolves to "c".
  const defParsed = parseRuntimeUnitFlags([], { sourceRoot: REPO_ROOT });
  assert(defParsed.ok, "empty flags should succeed");
  if (!defParsed.ok) return;
  assert(defParsed.overrides.length === 0, "default has no overrides");
  assert(
    resolveRuntimeUnitBackend("alloc", defParsed.overrides) === "c",
    "alloc defaults to c",
  );

  // all=fish selects every Fish-capable unit while keeping C-only units on c.
  const allFish = parseRuntimeUnitFlags(["all=fish"], {
    sourceRoot: REPO_ROOT,
  });
  assert(allFish.ok, "all=fish should succeed when Fish ports exist");
  if (!allFish.ok) return;
  const activeFish = fishRuntimeUnits(allFish.overrides);
  assert(
    activeFish.length === available.length,
    `all=fish should activate all ${available.length} Fish-capable units, got ${activeFish.length}`,
  );
  for (const spec of available) {
    assert(
      resolveRuntimeUnitBackend(spec.name, allFish.overrides) === "fish",
      `expected '${spec.name}' to resolve to fish under all=fish`,
    );
  }
  assert(
    resolveRuntimeUnitBackend("prelude", allFish.overrides) === "c",
    "C-only unit 'prelude' stays on c under all=fish",
  );

  // Override precedence: --runtime-unit all=fish --runtime-unit alloc=c
  const withoutAlloc = parseRuntimeUnitFlags(["all=fish", "alloc=c"], {
    sourceRoot: REPO_ROOT,
  });
  assert(withoutAlloc.ok, "all=fish followed by alloc=c should succeed");
  if (!withoutAlloc.ok) return;
  assert(
    resolveRuntimeUnitBackend("alloc", withoutAlloc.overrides) === "c",
    "alloc should be overridden back to c",
  );
  assert(
    resolveRuntimeUnitBackend("strings", withoutAlloc.overrides) === "fish",
    "strings remains fish",
  );
  assert(
    resolveRuntimeUnitBackend("executor", withoutAlloc.overrides) === "fish",
    "executor remains fish",
  );
  assert(
    fishRuntimeUnits(withoutAlloc.overrides).length === available.length - 1,
    "all=fish + alloc=c leaves available.length - 1 Fish units",
  );

  // Comma-separated equivalent produces the exact same cache key.
  const commaForm = parseRuntimeUnitFlags(["all=fish,alloc=c"], {
    sourceRoot: REPO_ROOT,
  });
  assert(commaForm.ok, "comma form all=fish,alloc=c should succeed");
  if (!commaForm.ok) return;
  assert(
    runtimeUnitCacheKey(withoutAlloc.overrides) ===
      runtimeUnitCacheKey(commaForm.overrides),
    "repeatable and comma-separated forms must share one cache key",
  );

  // all=c resets everything back to C.
  const resetC = parseRuntimeUnitFlags(["all=fish", "all=c"], {
    sourceRoot: REPO_ROOT,
  });
  assert(resetC.ok, "all=fish followed by all=c should succeed");
  if (!resetC.ok) return;
  assert(resetC.overrides.length === 0, "all=c leaves zero overrides");
  assert(
    runtimeUnitCacheKey(resetC.overrides) === "",
    "all=c yields empty cache key",
  );
});

// ============================================================================
// 3. Compile Every Fish Runtime Unit Object & Verify Zero Symbol Collisions
// ============================================================================

test("3a. Every Fish-capable runtime unit compiles via --runtime-unit-obj with zero symbol collisions", () => {
  const fishc = findFishc();
  const available = availableFishRuntimeUnits({ sourceRoot: REPO_ROOT });
  assert(available.length >= 21, "must test all Fish-capable units");

  let tmpDir = "";
  try {
    tmpDir = mkdtempSync(join(tmpdir(), "fish-rt-all-"));
  } catch (e) {
    assert(false, `mkdtempSync failed: ${e.message}`);
    return;
  }

  try {
    let objPaths: string[] = [];
    let symbolOwners = new Map<string, string>();
    let collisions: string[] = [];

    for (const spec of available) {
      const srcPath = join(REPO_ROOT, spec.fishSource);
      const objPath = join(tmpDir, `${spec.name}.o`);
      const res = spawnSync(fishc, [
        "build",
        srcPath,
        "--lib",
        "--runtime-unit-obj",
        "--emit-obj",
        "-o",
        objPath,
      ]);
      const errOut = new TextDecoder().decode(res.stderr);
      assert(
        res.status === 0,
        `failed compiling ${spec.fishSource} (exit ${res.status ?? -1}):\n${errOut}`,
      );
      assert(existsSync(objPath), `missing object output for ${spec.name}`);
      const st = statSync(objPath);
      assert(st.size > 0, `empty object output for ${spec.name}`);
      objPaths.push(objPath);

      // Inspect defined global symbols for this object.
      const nmRes = spawnSync("nm", ["-g", "--defined-only", objPath]);
      assert(
        nmRes.status === 0,
        `nm failed on ${objPath} (exit ${nmRes.status ?? -1})`,
      );
      const nmOut = new TextDecoder().decode(nmRes.stdout);
      const prefix = runtimeUnitSymbolPrefix(spec.name);
      let matchedPrefix = false;
      for (const rawLine of nmOut.split("\n")) {
        const line = rawLine.trim();
        if (line === "") continue;
        const cols = line.split(" ").filter((c) => c !== "");
        if (cols.length < 3) continue;
        const kind = cols[1]!;
        if (
          kind !== "T" &&
          kind !== "D" &&
          kind !== "B" &&
          kind !== "R" &&
          kind !== "C" &&
          kind !== "S"
        ) {
          continue;
        }
        const rawSym = cols[2]!;
        const sym = rawSym.startsWith("_") ? rawSym.slice(1) : rawSym;
        if (sym.startsWith(prefix)) matchedPrefix = true;
        const prev = symbolOwners.get(sym);
        if (prev !== undefined) {
          collisions.push(`${sym} (${prev} vs ${spec.name})`);
        } else {
          symbolOwners.set(sym, spec.name);
        }
      }
      assert(
        matchedPrefix,
        `unit '${spec.name}' exported no symbol starting with '${prefix}'`,
      );
    }

    assert(
      collisions.length === 0,
      `duplicate global symbols across Fish runtime objects: ${collisions.join(", ")}`,
    );

    // Archive all Fish runtime objects together into one static library.
    const archivePath = join(tmpDir, "libfish_runtime.a");
    let arArgs: string[] = ["rcs", archivePath];
    for (const p of objPaths) arArgs.push(p);
    const arRes = spawnSync("ar", arArgs);
    assert(
      arRes.status === 0,
      `ar rcs failed (exit ${arRes.status ?? -1}): ${new TextDecoder().decode(arRes.stderr)}`,
    );
    assert(existsSync(archivePath), "libfish_runtime.a should exist");
    assert(
      statSync(archivePath).size > 0,
      "libfish_runtime.a should be non-empty",
    );
  } catch (e) {
    assert(false, `unexpected error compiling runtime objects: ${e.message}`);
  } finally {
    try {
      rmSync(tmpDir, { recursive: true, force: true });
    } catch (_err) {}
  }
});

// ============================================================================
// 4. End-to-End Combined Multi-Unit Fish Runtime Exercise (FISH_LEAKS=1 clean)
// ============================================================================

test("4a. Combined exercise across Fish allocator, strings, executor, reactor, fs, net, and process", () => {
  ensureAllocatorPages();

  // --- Allocator ---
  const p1 = fishAlloc(64);
  assert(!unsafe { p1.isNull() }, "fishAlloc(64) must succeed");
  assert(fishUsableSize(p1) >= 64, "fishUsableSize >= 64");
  for (let i: i64 = 0; i < 64; i++) {
    unsafe {
      p1.offset(i).write(((i * 7 + 3) & 0xff) as u8);
    }
  }
  const p2 = fishRealloc(p1, 256);
  assert(!unsafe { p2.isNull() }, "fishRealloc(256) must succeed");
  for (let i: i64 = 0; i < 64; i++) {
    const got = unsafe { p2.offset(i).read() };
    assert(
      got === (((i * 7 + 3) & 0xff) as u8),
      `realloc preserved byte ${i}`,
    );
  }
  fishFree(p2);
  fishAllocThreadExit();
  fishAllocPurge();

  // --- Strings ---
  const sampleBytes: u8[] = [102, 105, 115, 104, 33]; // "fish!" (small inline string)
  const smallStr = strFromBytes(sampleBytes);
  assert(strIsSmall(unsafe { smallStr as Ptr<u8> }), "5-byte string is inline");
  const roundBytes = strToBytes(unsafe { smallStr as Ptr<u8> });
  assert(roundBytes.length === 5 && roundBytes[0]! === 102, "strToBytes round-trip");
  assert(toUpperCaseFish("fish-rt") === "FISH-RT", "toUpperCaseFish");
  assert(toLowerCaseFish("FISH-RT") === "fish-rt", "toLowerCaseFish");
  const h1 = strHashWyhash(smallStr, 0);
  const h2 = strHashWyhash(smallStr, 0);
  assert(h1 === h2, "strHashWyhash is deterministic");

  // --- Executor ---
  const execInitRc = rtExecInit(2, 16);
  assert(execInitRc === 0, `rtExecInit failed: ${execInitRc}`);
  try {
    assert(rtExecSpawn(101, 0) === 1, "spawn task 101");
    assert(rtExecSpawn(202, 1) === 1, "spawn task 202");
    assert(rtExecPending() === 2, "2 pending tasks");
    let gotTask: i64 = 0;
    assert(
      rtExecNext(0, unsafe { mutPtrOf(gotTask) }) === 1,
      "worker 0 pops task",
    );
    assert(gotTask === 101 || gotTask === 202, "valid popped task id");
    rtExecComplete();
    assert(
      rtExecNext(1, unsafe { mutPtrOf(gotTask) }) === 1,
      "worker 1 pops task",
    );
    rtExecComplete();
    assert(rtExecPending() === 0, "all tasks completed");

    const mtx = rtMutexNew();
    assert(mtx > 0, "rtMutexNew");
    assert(rtMutexLock(mtx) === 1, "rtMutexLock");
    assert(rtMutexUnlock(mtx) === 1, "rtMutexUnlock");
    rtMutexFree(mtx);

    const sem = rtSemNew(2);
    assert(sem > 0, "rtSemNew");
    assert(rtSemAcquire(sem, 1) === 1, "rtSemAcquire");
    assert(rtSemAvailable(sem) === 1, "rtSemAvailable === 1");
    assert(rtSemRelease(sem, 1) === 1, "rtSemRelease");
    assert(rtSemAvailable(sem) === 2, "rtSemAvailable === 2");
    rtSemFree(sem);
  } finally {
    rtExecShutdown();
  }

  // --- Reactor ---
  assert(rtReactorBackend() > 0, "reactor backend must be available");
  const reactor = rtReactorNew(16);
  assert(reactor > 0, "rtReactorNew must succeed");
  try {
    const tid = rtReactorTimerAdd(reactor, 60000, 0, 777);
    assert(tid > 0, "rtReactorTimerAdd");
    assert(rtReactorTimerCancel(reactor, tid) === 1, "rtReactorTimerCancel");
    assert(rtReactorWake(reactor) === 1, "rtReactorWake");
  } finally {
    rtReactorClose(reactor);
  }

  // --- Filesystem ---
  let tmpDir = "";
  try {
    tmpDir = mkdtempSync(join(tmpdir(), "fish-rt-e2e-"));
  } catch (e) {
    assert(false, `mkdtempSync failed: ${e.message}`);
    return;
  }
  try {
    const subDir = join(tmpDir, "sub");
    const filePath = join(subDir, "msg.txt");
    assert(fsMkdir(subDir, 0o755), "fsMkdir");
    const msg: u8[] = [111, 107, 45, 102, 105, 115, 104]; // "ok-fish"
    assert(fsWriteFile(filePath, msg), "fsWriteFile");
    const st = fsStat(filePath);
    assert(st !== null && st!.size === 7, "fsStat reports size 7");
    const readRes = fsReadFile(filePath);
    assert(readRes !== null && readRes!.length === 7, "fsReadFile");
    assert(
      readRes![0]! === 111 && readRes![6]! === 104,
      "fsReadFile bytes match",
    );
    assert(fsUnlink(filePath), "fsUnlink");
    assert(fsRmdir(subDir), "fsRmdir");
  } finally {
    try {
      rmSync(tmpDir, { recursive: true, force: true });
    } catch (_err) {}
  }

  // --- Networking (TCP loopback) ---
  const lo = parseIpv4("127.0.0.1");
  assert(lo !== null && lo!.length === 4, "parseIpv4 127.0.0.1");
  const serverFd = netSocketTcp();
  assert(serverFd >= 0, "netSocketTcp server");
  let clientFd: i32 = -1;
  let acceptedFd: i32 = -1;
  try {
    assert(netSetReuseAddr(serverFd, true), "netSetReuseAddr");
    assert(netBindIpv4(serverFd, "127.0.0.1", 0), "netBindIpv4 ephemeral port");
    assert(netListen(serverFd, 4), "netListen");
    const port = netLocalPort(serverFd);
    assert(port > 0, "netLocalPort > 0");

    clientFd = netSocketTcp();
    assert(clientFd >= 0, "netSocketTcp client");
    assert(netConnectIpv4(clientFd, "127.0.0.1", port as u16), "netConnectIpv4");
    acceptedFd = netAccept(serverFd);
    assert(acceptedFd >= 0, "netAccept");

    const ping: u8[] = [112, 105, 110, 103]; // "ping"
    const sent = netSend(clientFd, ping, 0, 4);
    assert(sent === 4, `netSend expected 4, got ${sent}`);
    let recvBuf: u8[] = [0, 0, 0, 0, 0, 0, 0, 0];
    const recvd = netRecv(acceptedFd, recvBuf, 8);
    assert(recvd === 4, `netRecv expected 4, got ${recvd}`);
    assert(
      recvBuf[0]! === 112 && recvBuf[3]! === 103,
      "netRecv payload matches",
    );
    netShutdown(clientFd, NET_SHUT_RDWR);
  } finally {
    if (acceptedFd >= 0) netClose(acceptedFd);
    if (clientFd >= 0) netClose(clientFd);
    netClose(serverFd);
  }

  // --- Process ---
  assert(procPid() > 0, "procPid > 0");
  assert(procPpid() >= 0, "procPpid >= 0");
  const cwd = procGetcwd();
  assert(cwd !== null && cwd!.length > 0, "procGetcwd non-empty");
  const envKey = `FISH_RT_E2E_${String(procPid())}`;
  assert(procSetenv(envKey, "fish-runtime-ok", true), "procSetenv");
  try {
    const val = procGetenv(envKey);
    assert(val === "fish-runtime-ok", "procGetenv matches");
  } finally {
    assert(procUnsetenv(envKey), "procUnsetenv");
  }
});
