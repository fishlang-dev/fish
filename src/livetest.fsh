import { spawn as spawnChild, type ChildProcess } from "std:child_process";
import { bodyOf, type Arenas, type InstanceId } from "./arenas.fsh";
import type { Checked } from "./check.fsh";
import type { CompileError } from "./diag.fsh";
import { pointerSymbol, symbolIn, symbolNames } from "./emit.fsh";
import type { Module } from "./modules.fsh";
import type { Ids } from "./nodes.fsh";
import { parse, type Stmt } from "./parser.fsh";
import { renameIn } from "./scoping.fsh";
import {
  testFunctions,
  type RunOptions,
  type Test,
} from "./tests.fsh";
import type { Typing } from "./typing.fsh";

// One test's execution result returned by the live test image over JSON lines.
export type LiveTestResult = {
  index: i64;
  code: i64;
  timedOut: boolean;
  stdout: string;
  stderr: string;
  ms: f64;
};

// One JSON-line reply from the live test image (`--live-server`).
export type LiveResponse = {
  ok: boolean;
  pid: i64;
  patched?: i64;
  error?: string;
  results?: LiveTestResult[];
};

// Which tests a hot-patch affects, computed from the static call graph.
export type AffectedTests = {
  indices: usize[];
  all: boolean;
};

// Whether a test suite and run options can run in the single-threaded, fork-isolating live image.
export function liveEligible(
  tests: Ref<Test[]>,
  release: boolean,
  options: Ref<RunOptions>,
): boolean {
  if (process.platform === "win32") return false;
  if (release) return false;
  if (
    options.sim ||
    options.interpret ||
    options.checkUnsafe ||
    options.coverage !== undefined ||
    options.target !== undefined ||
    options.bail ||
    options.repeat > 1 ||
    options.shuffle !== undefined ||
    options.propSeed !== undefined
  )
    return false;
  if (tests.length === 0) return false;
  for (const t of tests) {
    if (t.async) return false;
    if (t.release === true) return false;
  }
  return true;
}

// Computes the subset of tests that statically reach any symbol in `changedSymbols` through
// direct calls, accessor setters, dynamic dispatch tables, closures/environments, error
// wrappers, or inner closures. Falls back conservatively to all runnable tests when a changed
// symbol cannot be localized cleanly (missing from instances, referenced as a function value /
// callback, or a method/Drop/disposer that may be invoked dynamically or implicitly).
export function affectedTests(
  checked: Ref<Checked>,
  tests: Ref<Test[]>,
  modules: Ref<Module[]>,
  changedSymbols: Ref<string[]>,
): AffectedTests {
  let allRunnable: usize[] = [];
  for (const t of tests) {
    if (t.mark === undefined) allRunnable.push(t.index);
  }
  if (changedSymbols.length === 0) return { indices: [], all: false };

  const arenas: Ref<Arenas> = checked.tables.arenas;
  const typing: Ref<Typing> = checked.tables.typing;
  const names = symbolNames(arenas, typing);
  const functions = testFunctions(tests, modules);

  let changedSet = new Set<string>();
  for (const sym of changedSymbols) changedSet.add(sym);

  let changedIds = new Set<InstanceId>();
  let matchedSymbols = new Set<string>();
  let conservativeAll = false;
  let edges = new Map<InstanceId, InstanceId[]>();
  let madeWrapperIds = new Set<InstanceId>();
  let testRoots = new Map<string, InstanceId>();
  let testFnKeys: string[] = [];
  let testFnSet = new Set<string>();
  for (const fn of functions) {
    const bare = fn.replace(/-fsh\d+$/, "");
    testFnKeys.push(bare);
    testFnSet.add(fn);
    testFnSet.add(bare);
  }

  for (const id of checked.instances) {
    const inst = arenas.instanceOf(id);
    if (inst.retired === true || !inst.concrete) continue;
    const body = bodyOf(arenas, inst);

    if (testFnSet.has(inst.symbol)) testRoots.set(inst.symbol, id);
    if (testFnSet.has(body.name)) testRoots.set(body.name, id);
    if (body.closure !== undefined && body.closure!.made === true) {
      madeWrapperIds.add(id);
    }

    const baseSym = symbolIn(arenas, inst, names);
    const ptrSym = pointerSymbol(baseSym);
    let isChanged = false;
    if (changedSet.has(baseSym)) {
      matchedSymbols.add(baseSym);
      isChanged = true;
    }
    if (changedSet.has(ptrSym)) {
      matchedSymbols.add(ptrSym);
      isChanged = true;
    }
    if (isChanged) {
      changedIds.add(id);
      if (
        body.self !== undefined ||
        body.name === "drop" ||
        body.name === "dispose" ||
        body.name.startsWith("__drop")
      ) {
        conservativeAll = true;
      }
    }

    let next: InstanceId[] = [];
    for (const callee of inst.calls.values()) next.push(callee);
    for (const setter of inst.setters.values()) next.push(setter);
    if (inst.inner !== undefined) {
      for (const cl of inst.inner!) next.push(cl);
    }
    if (inst.dyns !== undefined) {
      for (const d of inst.dyns!.values()) {
        for (const m of d.methods) {
          if (m !== undefined) next.push(m!);
        }
        for (const f of d.fields) {
          if (f !== undefined) next.push(f!);
        }
        if (d.setters !== undefined) {
          for (const s of d.setters!) {
            if (s !== undefined) next.push(s!);
          }
        }
        if (d.clone !== undefined && d.clone !== "copy") {
          next.push(d.clone! as InstanceId);
        }
      }
    }
    if (inst.envs !== undefined) {
      for (const e of inst.envs!.values()) next.push(e.of);
    }
    if (inst.made !== undefined) {
      for (const list of inst.made!.values()) {
        for (const e of list) next.push(e.of);
      }
    }
    for (const r of inst.raises.values()) {
      if (r.via !== undefined) next.push(r.via!);
    }
    if (next.length > 0) edges.set(id, next);
  }

  // If any changed symbol could not be mapped to a concrete instance, run all tests conservatively.
  for (const sym of changedSymbols) {
    if (!matchedSymbols.has(sym)) {
      return { indices: allRunnable, all: true };
    }
  }
  if (conservativeAll) return { indices: allRunnable, all: true };

  // If any changed function is referenced as a function value / callback wrapper, fall back
  // conservatively to all runnable tests since callbacks may flow through indirect structures.
  for (const wrapperId of madeWrapperIds) {
    const outs = edges.get(wrapperId);
    if (outs !== undefined) {
      for (const dep of outs!) {
        if (changedIds.has(dep)) return { indices: allRunnable, all: true };
      }
    }
  }

  let selected: usize[] = [];
  let localized = true;
  for (const t of tests) {
    if (t.mark !== undefined) continue;
    const fnName = functions[t.index]!;
    const bareName = testFnKeys[t.index]!;
    const root = testRoots.get(fnName) ?? testRoots.get(bareName);
    if (root === undefined) {
      localized = false;
      selected.push(t.index);
      continue;
    }
    let visited = new Set<InstanceId>();
    let queue: InstanceId[] = [root!];
    visited.add(root!);
    let head: usize = 0;
    let hits = false;
    while (head < queue.length) {
      const cur = queue[head++]!;
      if (changedIds.has(cur)) {
        hits = true;
        break;
      }
      const outs = edges.get(cur);
      if (outs !== undefined) {
        for (const dep of outs!) {
          if (!visited.has(dep)) {
            visited.add(dep);
            queue.push(dep);
          }
        }
      }
    }
    if (hits) selected.push(t.index);
  }

  if (!localized) return { indices: allRunnable, all: true };
  return { indices: selected, all: false };
}

// Builds a single-threaded sync `main` for a live hot-patch test image.
// Supports `--list`, `<index>`, and `--live-server` (JSON-line command loop on stdin/stdout).
// Each test runs in its own `fork()`ed child with stdout/stderr captured over pipes so globals,
// panics, `skip()`, leaks, and timeouts stay isolated from the live parent image.
/** @throws {CompileError} */
export function liveHarnessMain(
  ids: Mut<Ids>,
  tests: Ref<Test[]>,
  modules: Ref<Module[]>,
): Stmt[] {
  const functions = testFunctions(tests, modules);
  const call = (t: Ref<Test>) => `__test${t.index}`;
  const dispatchCases = tests.map(
    (t) =>
      `  if (index === ${t.index}) {\n    ${call(t)}();\n    return true;\n  }\n`,
  );
  const leakCases = tests.map(
    (t) => `  if (index === ${t.index}) return ${t.leaks ? "true" : "false"};\n`,
  );
  const allIndices = tests
    .filter((t) => t.mark === undefined)
    .map((t) => String(t.index))
    .join(", ");
  const errnoFn = process.platform === "darwin" ? "__error" : "__errno_location";

  const text = `
declare function fsh_rt_hotpatch_apply(path: Ptr<u8>): i32;
declare function fork(): i32;
declare function waitpid(pid: i32, status: MutPtr<i32>, options: i32): i32;
declare function pipe(fds: MutPtr<i32>): i32;
declare function dup2(oldfd: i32, newfd: i32): i32;
declare function open(path: Ptr<u8>, flags: i32): i32;
declare function close(fd: i32): i32;
declare function read(fd: i32, buf: MutPtr<u8>, count: usize): i64;
declare function poll(fds: MutPtr<u8>, nfds: u32, timeout: i32): i32;
declare function fflush(stream: Ptr<u8>): i32;
declare function getpid(): i32;
declare function kill(pid: i32, sig: i32): i32;
declare function setenv(name: Ptr<u8>, value: Ptr<u8>, overwrite: i32): i32;
declare function unsetenv(name: Ptr<u8>): i32;
declare function _exit(status: i32): void;
declare function ${errnoFn}(): Ptr<i32>;

type __LiveCmd = {
  cmd: string;
  dylib?: string;
  tests?: i64[];
  timeout?: i64;
  snapshotDir?: string;
  update?: boolean;
};

type __LiveTestOut = {
  index: i64;
  code: i64;
  timedOut: boolean;
  stdout: string;
  stderr: string;
  ms: f64;
};

type __LiveReply = {
  ok: boolean;
  pid: i64;
  patched?: i64;
  error?: string;
  results?: __LiveTestOut[];
};

function __lastErrno(): i32 {
  return unsafe { ${errnoFn}().read() };
}

function __liveTestLeaks(index: i64): boolean {
${leakCases.join("")}  return true;
}

function __liveDispatch(index: i64): boolean throws Error {
${dispatchCases.join("")}  return false;
}

function __putI32LE(buf: Mut<u8[]>, at: usize, val: i32): void {
  const u = val as u32;
  buf[at] = (u & (255 as u32)) as u8;
  buf[at + 1] = ((u >> (8 as u32)) & (255 as u32)) as u8;
  buf[at + 2] = ((u >> (16 as u32)) & (255 as u32)) as u8;
  buf[at + 3] = ((u >> (24 as u32)) & (255 as u32)) as u8;
}

function __putI16LE(buf: Mut<u8[]>, at: usize, val: i32): void {
  const u = val as u32;
  buf[at] = (u & (255 as u32)) as u8;
  buf[at + 1] = ((u >> (8 as u32)) & (255 as u32)) as u8;
}

function __getI16LE(buf: Ref<u8[]>, at: usize): i32 {
  return ((buf[at]! as i32) | ((buf[at + 1]! as i32) << 8)) as i32;
}

function __readRetry(fd: i32, buf: Mut<u8[]>, count: usize): i64 {
  while (true) {
    const n = unsafe { read(fd, mutPtrOf(buf[0]), count) };
    if (n < 0 && __lastErrno() === (4 as i32)) continue;
    return n;
  }
}

function __runOneLive(
  index: i64,
  timeoutMs: i64,
  snapshotDir: string,
  update: boolean,
): __LiveTestOut {
  unsafe { fflush(nullPtr<u8>()); }
  let outFds: i32[] = [0 as i32, 0 as i32];
  let errFds: i32[] = [0 as i32, 0 as i32];
  if (unsafe { pipe(mutPtrOf(outFds[0])) } !== 0) {
    return { index, code: 1, timedOut: false, stdout: "", stderr: "pipe(stdout) failed", ms: 0 };
  }
  if (unsafe { pipe(mutPtrOf(errFds[0])) } !== 0) {
    unsafe {
      close(outFds[0]!);
      close(outFds[1]!);
    }
    return { index, code: 1, timedOut: false, stdout: "", stderr: "pipe(stderr) failed", ms: 0 };
  }
  const outR = outFds[0]!;
  const outW = outFds[1]!;
  const errR = errFds[0]!;
  const errW = errFds[1]!;
  const began = performance.now();
  const childPid = unsafe { fork() };
  if (childPid < 0) {
    unsafe {
      close(outR);
      close(outW);
      close(errR);
      close(errW);
    }
    return { index, code: 1, timedOut: false, stdout: "", stderr: "fork() failed", ms: 0 };
  }
  if (childPid === 0) {
    unsafe {
      const devNull = open(cString("/dev/null"), 0 as i32);
      if (devNull >= 0) {
        dup2(devNull, 0 as i32);
        if (devNull > (2 as i32)) close(devNull);
      }
      dup2(outW, 1 as i32);
      dup2(errW, 2 as i32);
      close(outR);
      close(outW);
      close(errR);
      close(errW);
      setenv(cString("FISH_CRASH_REPORTS"), cString("0"), 1 as i32);
      setenv(cString("FISH_BUDGET_REPORT"), cString("1"), 1 as i32);
      if (__liveTestLeaks(index)) setenv(cString("FISH_LEAK_CHECK"), cString("1"), 1 as i32);
      else unsetenv(cString("FISH_LEAK_CHECK"));
      if (snapshotDir !== "") {
        setenv(cString("FISH_SNAPSHOT_DIR"), cString(snapshotDir + "/" + String(index)), 1 as i32);
      }
      if (update) setenv(cString("FISH_SNAPSHOT_UPDATE"), cString("1"), 1 as i32);
      else unsetenv(cString("FISH_SNAPSHOT_UPDATE"));
    }
    let exitCode: i32 = 0;
    try {
      const ok = __liveDispatch(index);
      if (!ok) {
        console.error("no test numbered '" + String(index) + "'");
        exitCode = 2;
      }
    } catch (e) {
      console.error(e);
      exitCode = 1;
    }
    unsafe {
      fflush(nullPtr<u8>());
      _exit(exitCode);
    }
    return { index, code: exitCode as i64, timedOut: false, stdout: "", stderr: "", ms: 0 };
  }

  unsafe {
    close(outW);
    close(errW);
  }
  let outBytes: u8[] = [];
  let errBytes: u8[] = [];
  let chunk: u8[] = new Array(4096).fill(0 as u8);
  let pfds: u8[] = new Array(16).fill(0 as u8);
  let outOpen = true;
  let errOpen = true;
  let timedOut = false;
  const limit = timeoutMs > 0 ? timeoutMs : 10000;
  const deadline = began + (limit as f64);

  while (outOpen || errOpen) {
    const rem = Math.ceil(deadline - performance.now()) as i64;
    if (rem <= 0) {
      timedOut = true;
      unsafe { kill(childPid, 9 as i32); }
      break;
    }
    const waitMs = rem > 50 ? (50 as i32) : (rem as i32);
    __putI32LE(pfds, 0, outOpen ? outR : (-1 as i32));
    __putI16LE(pfds, 4, 1 as i32);
    __putI16LE(pfds, 6, 0 as i32);
    __putI32LE(pfds, 8, errOpen ? errR : (-1 as i32));
    __putI16LE(pfds, 12, 1 as i32);
    __putI16LE(pfds, 14, 0 as i32);
    const ready = unsafe { poll(mutPtrOf(pfds[0]), 2 as u32, waitMs) };
    if (ready < 0) {
      if (__lastErrno() === (4 as i32)) continue;
      break;
    }
    if (ready === 0) continue;
    if (outOpen && __getI16LE(pfds, 6) !== 0) {
      const n = __readRetry(outR, chunk, 4096);
      if (n <= 0) outOpen = false;
      else {
        for (let i: i64 = 0; i < n; i++) outBytes.push(chunk[i as usize]!);
      }
    }
    if (errOpen && __getI16LE(pfds, 14) !== 0) {
      const n = __readRetry(errR, chunk, 4096);
      if (n <= 0) errOpen = false;
      else {
        for (let i: i64 = 0; i < n; i++) errBytes.push(chunk[i as usize]!);
      }
    }
  }
  unsafe {
    close(outR);
    close(errR);
  }
  let status: i32[] = [0 as i32];
  while (true) {
    const w = unsafe { waitpid(childPid, mutPtrOf(status[0]), 0 as i32) };
    if (w < 0 && __lastErrno() === (4 as i32)) continue;
    break;
  }
  const raw = status[0]!;
  let code: i64 = 0;
  if ((raw & (127 as i32)) === 0) {
    code = ((raw >> (8 as i32)) & (255 as i32)) as i64;
  } else {
    code = (128 + (raw & (127 as i32))) as i64;
  }
  const ms = performance.now() - began;
  const dec = new TextDecoder();
  return {
    index,
    code,
    timedOut,
    stdout: dec.decode(outBytes),
    stderr: dec.decode(errBytes),
    ms,
  };
}

function __liveLoop(): i32 {
  let inBuf: u8[] = [];
  let chunk: u8[] = new Array(4096).fill(0 as u8);
  const dec = new TextDecoder();
  const pid = (unsafe { getpid() }) as i64;
  const allTests: i64[] = [${allIndices}];

  while (true) {
    let line = "";
    let gotLine = false;
    while (!gotLine) {
      let nl: i64 = -1;
      for (let i: usize = 0; i < inBuf.length; i++) {
        if (inBuf[i]! === (10 as u8)) {
          nl = i as i64;
          break;
        }
      }
      if (nl >= 0) {
        const lineBytes = inBuf.slice(0, nl);
        inBuf = inBuf.slice(nl + 1);
        line = dec.decode(lineBytes).trim();
        gotLine = true;
      } else {
        const n = __readRetry(0 as i32, chunk, 4096);
        if (n <= 0) {
          if (inBuf.length === 0) return 0;
          line = dec.decode(inBuf).trim();
          inBuf = [];
          gotLine = true;
        } else {
          for (let i: i64 = 0; i < n; i++) inBuf.push(chunk[i as usize]!);
        }
      }
    }
    if (line === "") continue;

    let req: __LiveCmd = { cmd: "" };
    try {
      req = JSON.parse<__LiveCmd>(line);
    } catch (_e) {
      const bad: __LiveReply = {
        ok: false,
        pid,
        error: "invalid command JSON",
      };
      console.log(JSON.stringify(bad));
      unsafe { fflush(nullPtr<u8>()); }
      continue;
    }

    if (req.cmd === "quit") {
      const bye: __LiveReply = { ok: true, pid };
      console.log(JSON.stringify(bye));
      unsafe { fflush(nullPtr<u8>()); }
      return 0;
    }

    const timeoutMs = req.timeout ?? 10000;
    const snapDir = req.snapshotDir ?? "";
    const update = req.update === true;

    if (req.cmd === "patch") {
      const dylib = req.dylib ?? "";
      const patched = (unsafe { fsh_rt_hotpatch_apply(cString(dylib)) }) as i64;
      if (patched <= 0) {
        const errReply: __LiveReply = {
          ok: false,
          pid,
          patched,
          error:
            patched < 0
              ? "fsh_rt_hotpatch_apply failed for " + dylib
              : "fsh_rt_hotpatch_apply matched 0 slots for " + dylib,
        };
        console.log(JSON.stringify(errReply));
        unsafe { fflush(nullPtr<u8>()); }
        continue;
      }
      if (req.tests === undefined) {
        const okReply: __LiveReply = { ok: true, pid, patched };
        console.log(JSON.stringify(okReply));
        unsafe { fflush(nullPtr<u8>()); }
        continue;
      }
      let results: __LiveTestOut[] = [];
      for (const idx of req.tests!) {
        results.push(__runOneLive(idx, timeoutMs, snapDir.clone(), update));
      }
      const okReply: __LiveReply = { ok: true, pid, patched, results };
      console.log(JSON.stringify(okReply));
      unsafe { fflush(nullPtr<u8>()); }
      continue;
    }

    if (req.cmd === "run") {
      const toRun: i64[] =
        req.tests !== undefined ? req.tests! : allTests.clone();
      let results: __LiveTestOut[] = [];
      for (const idx of toRun) {
        results.push(__runOneLive(idx, timeoutMs, snapDir.clone(), update));
      }
      const okReply: __LiveReply = { ok: true, pid, results };
      console.log(JSON.stringify(okReply));
      unsafe { fflush(nullPtr<u8>()); }
      continue;
    }

    const unknownReply: __LiveReply = {
      ok: false,
      pid,
      error: "unknown command: " + req.cmd,
    };
    console.log(JSON.stringify(unknownReply));
    unsafe { fflush(nullPtr<u8>()); }
  }
  return 0;
}

function main(): i32 {
  const which = argv.length > 2 ? argv[2]! : "";
  if (which === "--list") {
${tests.map((t) => `    console.log(${JSON.stringify(t.name)});\n`).join("")}    return 0;
  }
  if (which === "--live-server") {
    return __liveLoop();
  }
  for (let i: i64 = 0; i < ${tests.length}; i++) {
    if (which === String(i)) {
      try {
        __liveDispatch(i);
        return 0;
      } catch (e) {
        console.error(e);
        return 1;
      }
    }
  }
  console.error(\`no test numbered '\${which}'; run one by its index, or list them with --list\`);
  exit(2);
  return 2;
}
`;
  let made = parse(text, ids);
  let named = new Map<string, string>();
  for (const t of tests) named.set(call(t), functions[t.index]!);
  renameIn(ids, made, (name) => named.get(name));
  return made;
}

// Reads newline-delimited stdout chunks from a live test image child into `lines`.
async function pumpLiveLines(
  stream: Dyn<AsyncGenerator<string>>,
  lines: Channel<string>,
): Promise<void> {
  let buf = "";
  for await (const chunk of stream) {
    buf += chunk;
    while (true) {
      const nl = buf.indexOf("\n");
      if (nl < 0) break;
      const line = buf.slice(0, nl).trim();
      buf = buf.slice(nl + 1);
      if (line !== "") await lines.send(line);
    }
  }
  const rest = buf.trim();
  if (rest !== "") await lines.send(rest);
  lines.close();
}

async function drainStream(stream: Dyn<AsyncGenerator<string>>): Promise<void> {
  for await (const _chunk of stream) {
    // Drained so stderr never blocks the child.
  }
}

async function exitedFlag(p: Promise<i64>): Promise<boolean> {
  await p;
  return true;
}

async function sleepFlag(ms: i64): Promise<boolean> {
  await sleep(ms);
  return false;
}

// Controller for a running `--live-server` test image process.
export class LiveTestProcess {
  child: ChildProcess;
  lines: Channel<string>;
  closed: boolean;
  reaped: boolean;

  private constructor(child: ChildProcess, lines: Channel<string>) {
    this.child = child;
    this.lines = lines;
    this.closed = false;
    this.reaped = false;
  }

  /** @throws {IoError} */
  static async start(binary: string, cwd: string): Promise<LiveTestProcess> {
    let env: { [name: string]: string } = {};
    for (const [k, v] of Object.entries(process.env)) {
      if (k !== "FISH_HOTPATCH_FILE" && k !== "FISH_SNAPSHOT_UPDATE") env[k] = v;
    }
    const child = spawnChild(binary, ["--live-server"], {
      cwd,
      env,
      stdio: ["pipe", "pipe", "pipe"],
    });
    const lines = new Channel<string>(64);
    spawn(pumpLiveLines(child.stdout, lines.clone()));
    spawn(drainStream(child.stderr));
    return new LiveTestProcess(child, lines);
  }

  pid(): i64 {
    return this.child.pid;
  }

  async send(this: Mut<this>, payload: string): Promise<LiveResponse> {
    if (this.closed) {
      return { ok: false, pid: this.child.pid, error: "live test process closed" };
    }
    try {
      await this.child.stdin.write(`${payload}\n`);
    } catch (e) {
      this.closed = true;
      return {
        ok: false,
        pid: this.child.pid,
        error: `write failed: ${(e as { message: string }).message}`,
      };
    }
    const raw = await this.lines.receive();
    if (raw === undefined) {
      this.closed = true;
      return {
        ok: false,
        pid: this.child.pid,
        error: "live test process exited unexpectedly",
      };
    }
    try {
      return JSON.parse<LiveResponse>(raw!);
    } catch (_e) {
      return {
        ok: false,
        pid: this.child.pid,
        error: `malformed reply from live test process: ${raw!}`,
      };
    }
  }

  async run(
    this: Mut<this>,
    indices: Ref<usize[]>,
    timeoutMs: usize,
    snapshotDir: string,
    update: boolean,
  ): Promise<LiveResponse> {
    const nums = indices.map((i) => i as i64);
    const req = JSON.stringify({
      cmd: "run",
      tests: nums,
      timeout: timeoutMs as i64,
      snapshotDir,
      update,
    });
    return await this.send(req);
  }

  async patch(
    this: Mut<this>,
    dylib: string,
    indices: Ref<usize[]> | undefined,
    timeoutMs: usize,
    snapshotDir: string,
    update: boolean,
  ): Promise<LiveResponse> {
    if (indices === undefined) {
      const req = JSON.stringify({ cmd: "patch", dylib });
      return await this.send(req);
    }
    const nums = indices!.map((i) => i as i64);
    const req = JSON.stringify({
      cmd: "patch",
      dylib,
      tests: nums,
      timeout: timeoutMs as i64,
      snapshotDir,
      update,
    });
    return await this.send(req);
  }

  async quit(this: Mut<this>): Promise<void> {
    if (this.reaped) return;
    this.reaped = true;
    if (!this.closed) {
      this.closed = true;
      try {
        await this.child.stdin.write('{"cmd":"quit"}\n');
        await this.child.stdin.end();
      } catch (_e) {}
    }
    const exited = await Promise.race([
      exitedFlag(this.child.exited),
      sleepFlag(500),
    ]);
    if (!exited) {
      try {
        process.kill(this.child.pid, "SIGKILL");
      } catch (_e) {}
      await this.child.exited;
    }
  }
}

// Formats and prints results from a live test image run, returning 0 if all passed or 1 otherwise.
export function reportLiveResults(
  tests: Ref<Test[]>,
  results: Ref<LiveTestResult[]>,
  options: Ref<RunOptions>,
): i64 {
  let byIndex = new Map<i64, usize>();
  for (let i: usize = 0; i < tests.length; i++) {
    byIndex.set(tests[i]!.index as i64, i);
  }
  let passed: usize = 0;
  let failed: usize = 0;
  let skipped: usize = 0;
  let ownSkips: usize = 0;

  for (const r of results) {
    const pos = byIndex.get(r.index);
    const name = pos !== undefined ? tests[pos!]!.name : `#${r.index}`;
    const timeNote = options.showOutput ? ` (${r.ms.toFixed(1)} ms)` : "";
    if (r.code === 77 && !r.timedOut) {
      skipped++;
      ownSkips++;
      let why = "";
      for (const line of r.stdout.trimEnd().split("\n")) {
        if (line.startsWith("skip: ")) why = line.slice(6);
      }
      if (options.quiet !== true) {
        console.log(`skip  ${name}${why !== "" ? ` (${why})` : ""}${timeNote}`);
      }
      continue;
    }
    let cleanErr: string[] = [];
    let leaked = false;
    for (const line of r.stderr.split("\n")) {
      if (line.startsWith("fish: budget ")) continue;
      if (line.startsWith("fish: leaked ") || line.startsWith("fish: left ")) {
        leaked = true;
      }
      cleanErr.push(line);
    }
    const errText = cleanErr.join("\n").trim();
    const ok = r.code === 0 && !r.timedOut && !leaked;
    if (ok) {
      passed++;
      if (options.quiet !== true) {
        console.log(`ok    ${name}${timeNote}`);
        if (options.showOutput && r.stdout.trim() !== "") {
          console.log(r.stdout.trimEnd());
        }
      }
    } else {
      failed++;
      if (options.quiet !== true) {
        const reason = r.timedOut
          ? " (timed out)"
          : leaked
            ? " (leaked)"
            : "";
        console.log(`FAIL  ${name}${reason}${timeNote}`);
        if (r.stdout.trim() !== "") console.log(r.stdout.trimEnd());
        if (errText !== "") console.error(errText);
      }
    }
  }

  const exitFailed = failed > 0 || (options.failOnSkip && ownSkips > 0);
  if (options.quiet !== true) {
    console.log(
      `${passed} passed, ${failed} failed${skipped > 0 ? `, ${skipped} skipped` : ""}`,
    );
  }
  return exitFailed ? 1 : 0;
}
