// Unit tests for `@signalSafe` checked async-signal-safe functions:
// transitive call-graph & allocation/drop/lock/panic enforcement, codegen hardening
// (no `@fsh_rt_frames`, no `@fsh_rt_errno_keep`, `nounwind` direct-call C callback wrapper),
// and end-to-end execution as a real `signal` / `sigaction` handler.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { check } from "../../src/check.fsh";
import { codegenChecked } from "../../src/codegen.fsh";
import { newCompilation } from "../../src/compilation.fsh";
import { CompileError } from "../../src/diag.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { flatten, load, MEMORY } from "../../src/modules.fsh";
import { NATIVE } from "../../src/native.fsh";
import { same } from "./support.fsh";

function checkError(src: string): CompileError | undefined {
  try {
    let compilation = newCompilation(cachedSession());
    let loaded = load(compilation, MEMORY + "ss_test.fsh", src);
    const program = flatten(compilation, loaded, false);
    check(compilation, program, false);
  } catch (e) {
    if (e instanceof CompileError) return e;
    return new CompileError("internal", e.message, 0, 0);
  }
  return undefined;
}

function emitIr(src: string, release: boolean): string {
  let ir = "";
  try {
    let compilation = newCompilation(cachedSession());
    let loaded = load(compilation, MEMORY + "ss_ir.fsh", src);
    const program = flatten(compilation, loaded, false);
    const checked = check(compilation, program, false);
    const done = codegenChecked(checked, {
      src,
      file: MEMORY + "ss_ir.fsh",
      release,
      panic: "unwind",
      keep: false,
    });
    ir = done.ir.join("\n");
  } catch (e) {
    assert(false, `compile failed: ${e.message}`);
  }
  return ir;
}

function extractFunctionIr(ir: string, marker: string): string {
  const start = ir.indexOf(marker);
  assert(start >= 0, `expected LLVM IR to contain '${marker}'`);
  const end = ir.indexOf("\n}\n", start);
  assert(end >= 0, `expected closing brace for '${marker}'`);
  return ir.slice(start as i64, (end + 2) as i64);
}

function compileAndRun(src: string, release: boolean): string {
  const ir = emitIr(src, release);
  let out = "";
  try {
    const dir = mkdtempSync(join(tmpdir(), "fish-signal-safe-"));
    try {
      const llPath = join(dir, "prog.ll");
      const cPath = join(dir, "rt.c");
      const binPath = join(dir, "prog");
      writeFileSync(llPath, ir);
      writeFileSync(cPath, NATIVE);
      const cc = spawnSync("clang", [
        release ? "-O2" : "-O0",
        "-DFSH_LOCK_ORDER",
        "-Wno-override-module",
        llPath,
        cPath,
        "-o",
        binPath,
        "-lm",
        "-lpthread",
      ]);
      assert(
        cc.status === 0,
        `clang failed (${release ? "release" : "debug"}):\n${new TextDecoder().decode(cc.stderr)}`,
      );
      const run = spawnSync(binPath, []);
      const errOut = new TextDecoder().decode(run.stderr);
      assert(
        run.status === 0,
        `program exited with ${run.status ?? -1}:\n${errOut}`,
      );
      out = new TextDecoder().decode(run.stdout);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, `compile/run io error: ${e.message}`);
  }
  return out;
}

const VALID_SIGNAL_HANDLER_SRC = `
declare function pipe(fds: MutPtr<i32>): i32;
declare function read(fd: i32, buf: MutPtr<u8>, count: usize): isize;
declare function write(fd: i32, buf: Ptr<u8>, count: usize): isize;
declare function close(fd: i32): i32;
declare function raise(sig: i32): i32;
declare function signal(sig: i32, handler: (s: i32) => void): Ptr<u8>;

@signalSafe
declare function getdtablesize(): i32;

const g_pipe_fd = new Atomic<i32>(-1);
const g_hits = new Atomic<i32>(0);

@signalSafe
function encodeSig(sig: i32): u8 {
  return (sig & 0xff) as u8;
}

@signalSafe
function onSignal(sig: i32): void {
  g_hits.add(1);
  const fd = g_pipe_fd.load();
  if (fd >= 0) {
    const b: u8 = encodeSig(sig);
    unsafe {
      write(fd, ptrOf(b), 1 as usize);
    }
  }
}

@signalSafe
function probePlatformSyscall(): i32 {
  const n = unsafe { getdtablesize() };
  return n.wrappingAdd(1);
}

function main(): void {
  let fds: FixedArray<i32, 2> = [0, 0];
  const pr = unsafe { pipe(mutPtrOf(fds[0])) };
  assert(pr === 0, "pipe failed");
  g_pipe_fd.store(fds[1]);
  // SIGUSR1 is 30 on macOS and 10 on Linux; use SIGALRM-safe or SIGUSR1 via platform check.
  // SIGINT = 2 is identical on both macOS and Linux.
  const SIGINT: i32 = 2;
  unsafe {
    signal(SIGINT, onSignal);
    raise(SIGINT);
  }
  let got: u8 = 0;
  const nr = unsafe { read(fds[0], mutPtrOf(got), 1 as usize) };
  unsafe {
    close(fds[0]);
    close(fds[1]);
  }
  const lim = probePlatformSyscall();
  console.log(\`hits=\${g_hits.load()} nr=\${nr} got=\${got} lim_ok=\${lim > 0}\`);
}
`;

test("valid @signalSafe handler emits hardened LLVM IR in debug and release", () => {
  for (const release of [false, true]) {
    const ir = emitIr(VALID_SIGNAL_HANDLER_SRC, release);
    const handlerIr = extractFunctionIr(ir, '@"fsh.onSignal"(');
    assert(
      !handlerIr.includes("@fsh_rt_frames"),
      `debug/release (${release}) @signalSafe handler must not touch @fsh_rt_frames:\n${handlerIr}`,
    );
    assert(
      !handlerIr.includes("@fsh_rt_errno_keep"),
      `debug/release (${release}) @signalSafe handler must not call @fsh_rt_errno_keep:\n${handlerIr}`,
    );
    assert(
      !handlerIr.includes("@fsh_rt_alloc"),
      `debug/release (${release}) @signalSafe handler must not call @fsh_rt_alloc:\n${handlerIr}`,
    );

    const wrapperIr = extractFunctionIr(ir, '@"fsh.c.onSignal"(');
    assert(
      wrapperIr.includes("nounwind"),
      `C callback wrapper for @signalSafe must be nounwind:\n${wrapperIr}`,
    );
    assert(
      !wrapperIr.includes("invoke "),
      `C callback wrapper for @signalSafe must use direct call, not invoke:\n${wrapperIr}`,
    );
    assert(
      !wrapperIr.includes("landingpad"),
      `C callback wrapper for @signalSafe must not emit landingpad:\n${wrapperIr}`,
    );
    assert(
      !wrapperIr.includes("@abort"),
      `C callback wrapper for @signalSafe must not call @abort:\n${wrapperIr}`,
    );
  }
});

test("valid @signalSafe handler executes as a real OS signal handler", () => {
  for (const release of [false, true]) {
    const out = compileAndRun(VALID_SIGNAL_HANDLER_SRC, release).trim();
    same(out, "hits=1 nr=1 got=2 lim_ok=true", release ? "release" : "debug");
  }
});

test("rejects heap array literal allocation inside @signalSafe", () => {
  const err = checkError(`
@signalSafe
function bad(sig: i32): i32 {
  const xs = [sig, 1, 2];
  return xs.length as i32;
}
function main(): void { bad(1); }
`);
  assert(err !== undefined, "expected E0611 for array literal");
  same(err!.code, "E0611", "array literal");
});

test("rejects string concatenation inside @signalSafe", () => {
  const err = checkError(`
@signalSafe
function bad(a: Ref<string>): void {
  const s = a + "!";
  if (s.length > 0) {}
}
function main(): void { bad("hi"); }
`);
  assert(err !== undefined, "expected E0611 for string concatenation");
  same(err!.code, "E0611", "string concatenation");
});

test("rejects owning/dropping a heap type parameter in @signalSafe", () => {
  const err = checkError(`
@signalSafe
function bad(s: string): i32 {
  return s.length as i32;
}
function main(): void { bad("hi"); }
`);
  assert(err !== undefined, "expected E0611 for owned string parameter");
  same(err!.code, "E0611", "owned string param");
});

test("rejects Lock usage inside @signalSafe", () => {
  const errCall = checkError(`
@signalSafe
function bad(lock: Ref<Lock<{ n: i32 }>>): void {
  lock.update((v) => { v.n = 1; });
}
function main(): void {
  const lock = new Lock<{ n: i32 }>({ n: 0 });
  bad(lock);
}
`);
  assert(errCall !== undefined, "expected E0611 for Lock.update");
  same(errCall!.code, "E0611", "Lock.update");

  const errNew = checkError(`
@signalSafe
function bad(): void {
  const lock = new Lock<{ n: i32 }>({ n: 0 });
  lock.tryLock((v) => { v.n = 1; });
}
function main(): void { bad(); }
`);
  assert(errNew !== undefined, "expected E0611 for new Lock");
  same(errNew!.code, "E0611", "new Lock");
});

test("rejects calling a non-@signalSafe function directly", () => {
  const err = checkError(`
function helper(x: i32): i32 {
  return x.wrappingAdd(1);
}

@signalSafe
function handler(sig: i32): i32 {
  return helper(sig);
}
function main(): void { handler(1); }
`);
  assert(err !== undefined, "expected E0611 for unmarked callee");
  same(err!.code, "E0611", "unmarked callee");
  assert(
    err!.message.includes("helper"),
    `expected diagnostic to name 'helper', got: ${err!.message}`,
  );
  assert(
    err!.message.includes("handler -> helper"),
    `expected call chain in diagnostic, got: ${err!.message}`,
  );
});

test("rejects transitive non-@signalSafe call and reports call chain", () => {
  const err = checkError(`
declare function malloc(size: usize): MutPtr<u8>;

function allocateOne(): MutPtr<u8> {
  return unsafe { malloc(1 as usize) };
}

function mid(): MutPtr<u8> {
  return allocateOne();
}

@signalSafe
function handler(): void {
  const p = mid();
  if (unsafe { p.isNull() }) {}
}
function main(): void { handler(); }
`);
  assert(err !== undefined, "expected E0611 for transitive unsafe call");
  same(err!.code, "E0611", "transitive unsafe call");
  assert(
    err!.message.includes("handler -> mid -> allocateOne -> malloc"),
    `expected full call chain in diagnostic, got: ${err!.message}`,
  );
});

test("rejects potential integer overflow panic in @signalSafe", () => {
  const err = checkError(`
@signalSafe
function bad(sig: i32): i32 {
  return sig + 1;
}
function main(): void { bad(1); }
`);
  assert(err !== undefined, "expected E0611 for overflow panic");
  same(err!.code, "E0611", "overflow panic");
  assert(
    err!.message.includes("may panic"),
    `expected panic reason in diagnostic, got: ${err!.message}`,
  );
});

test("rejects potential out-of-bounds index panic in @signalSafe", () => {
  const err = checkError(`
@signalSafe
function bad(idx: usize): u8 {
  const buf: FixedArray<u8, 4> = [1, 2, 3, 4];
  return buf[idx];
}
function main(): void { bad(0 as usize); }
`);
  assert(err !== undefined, "expected E0611 for OOB index panic");
  same(err!.code, "E0611", "oob index panic");
});

test("rejects non-allowlisted foreign functions malloc and printf", () => {
  const errMalloc = checkError(`
declare function malloc(size: usize): MutPtr<u8>;

@signalSafe
function bad(): void {
  const p = unsafe { malloc(8 as usize) };
  if (unsafe { p.isNull() }) {}
}
function main(): void { bad(); }
`);
  assert(errMalloc !== undefined, "expected E0611 for malloc");
  same(errMalloc!.code, "E0611", "malloc");
  assert(
    errMalloc!.message.includes("malloc"),
    `expected 'malloc' in diagnostic, got: ${errMalloc!.message}`,
  );

  const errPrintf = checkError(`
declare function printf(fmt: Ptr<u8>): i32;

@signalSafe
function bad(): void {
  unsafe { printf(nullPtr<u8>()); }
}
function main(): void { bad(); }
`);
  assert(errPrintf !== undefined, "expected E0611 for printf");
  same(errPrintf!.code, "E0611", "printf");
  assert(
    errPrintf!.message.includes("printf"),
    `expected 'printf' in diagnostic, got: ${errPrintf!.message}`,
  );
});

test("rejects throw, try, async, and @budget on @signalSafe", () => {
  const errThrow = checkError(`
@signalSafe
function bad(): void throws string {
  throw "nope";
}
function main(): void {
  try { bad(); } catch (e) {}
}
`);
  assert(errThrow !== undefined, "expected E0611 for throw");
  same(errThrow!.code, "E0611", "throw");

  const errAsync = checkError(`
@signalSafe
async function bad(): Promise<i32> {
  return 1;
}
async function main(): Promise<void> { await bad(); }
`);
  assert(errAsync !== undefined, "expected E0611 for async");
  same(errAsync!.code, "E0611", "async");

  const errBudget = checkError(`
@signalSafe
@budget({ bytes: 64 })
function bad(x: i32): i32 {
  return x;
}
function main(): void { bad(1); }
`);
  assert(errBudget !== undefined, "expected E0611 for @budget");
  same(errBudget!.code, "E0611", "budget");
});

test("rejects @signalSafe with arguments at parse time", () => {
  const err = checkError(`
@signalSafe(1)
function bad(): void {}
function main(): void { bad(); }
`);
  assert(err !== undefined, "expected E1104 for @signalSafe(1)");
  same(err!.code, "E1104", "parser arg");
});

test("rejects throw expression and throws signature on @signalSafe", () => {
  const errThrowsSig = checkError(`
@signalSafe
function bad(x: i32): i32 throws i32 {
  return x;
}
function main(): void {
  try { bad(1); } catch (e) {}
}
`);
  assert(errThrowsSig !== undefined, "expected E0611 for throws signature");
  same(errThrowsSig!.code, "E0611", "throws signature");

  const errThrowExpr = checkError(`
@signalSafe
function bad(x: i32 | undefined): i32 throws string {
  return x ?? throw "boom";
}
function main(): void {
  try { bad(1); } catch (e) {}
}
`);
  assert(errThrowExpr !== undefined, "expected E0611 for throw expression");
  same(errThrowExpr!.code, "E0611", "throw expression");
});

test("rejects overwriting Mut<string> place in @signalSafe", () => {
  const errAssign = checkError(`
@signalSafe
function bad(s: Mut<string>): void {
  s = "replaced";
}
function main(): void {
  let s = "hello";
  bad(s);
}
`);
  assert(errAssign !== undefined, "expected E0611 for Mut<string> overwrite");
  same(errAssign!.code, "E0611", "Mut<string> overwrite");
});

test("rejects temporary disposable class instance in sub-expression", () => {
  const errTemp = checkError(`
class Resource {
  x: i32;
  @signalSafe
  constructor(x: i32) {
    this.x = x;
  }
  [Symbol.dispose](): void {
    console.log(this.x);
  }
}

@signalSafe
function bad(): i32 {
  return new Resource(1).x;
}
function main(): void { bad(); }
`);
  assert(errTemp !== undefined, "expected E0611 for temporary disposable");
  same(errTemp!.code, "E0611", "temporary disposable");
});
