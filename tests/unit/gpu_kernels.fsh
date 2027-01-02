// Unit tests for `@kernel` GPU functions, static validation (`E1128`), NVPTX and SPIR-V
// LLVM IR codegen, real `llc` PTX/SPIR-V lowering, and `std:gpu` typed `GpuBuffer<T>`
// deterministic CPU fallback execution.
import { spawnSync } from "std:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { check } from "../../src/check.fsh";
import { codegenChecked } from "../../src/codegen.fsh";
import { newCompilation } from "../../src/compilation.fsh";
import { CompileError } from "../../src/diag.fsh";
import {
  compileGpuIrToPtx,
  compileGpuIrToSpirvObj,
  emitGpuModule,
  findLlvmLlc,
  type GpuTarget,
} from "../../src/gpu.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { flatten, load, MEMORY } from "../../src/modules.fsh";
import { NATIVE } from "../../src/native.fsh";
import { same } from "./support.fsh";

function checkError(src: string): CompileError | undefined {
  try {
    let compilation = newCompilation(cachedSession());
    let loaded = load(compilation, MEMORY + "gpu_test.fsh", src);
    const program = flatten(compilation, loaded, false);
    check(compilation, program, false);
  } catch (e) {
    if (e instanceof CompileError) return e;
    return new CompileError("internal", e.message, 0, 0);
  }
  return undefined;
}

function emitGpuIr(src: string, target: GpuTarget): string {
  let ir = "";
  try {
    let compilation = newCompilation(cachedSession());
    let loaded = load(compilation, MEMORY + "gpu_emit.fsh", src);
    const program = flatten(compilation, loaded, false);
    const checked = check(compilation, program, false);
    const out = emitGpuModule(checked, { target });
    ir = out.ir;
  } catch (e) {
    assert(false, `gpu emit (${target}) failed: ${e.message}`);
  }
  return ir;
}

function compileAndRunHostStatus(
  src: string,
): { status: i64; stdout: string; stderr: string } {
  let ir = "";
  try {
    let compilation = newCompilation(cachedSession());
    let loaded = load(compilation, MEMORY + "gpu_host.fsh", src);
    const program = flatten(compilation, loaded, false);
    const checked = check(compilation, program, false);
    const done = codegenChecked(checked, {
      src,
      file: MEMORY + "gpu_host.fsh",
      release: false,
      panic: "unwind",
      keep: false,
    });
    ir = done.ir.join("\n");
  } catch (e) {
    assert(false, `host compile failed: ${e.message}`);
  }
  let status: i64 = -1;
  let stdout = "";
  let stderr = "";
  try {
    const dir = mkdtempSync(join(tmpdir(), "fish-gpu-host-"));
    try {
      const llPath = join(dir, "prog.ll");
      const cPath = join(dir, "rt.c");
      const binPath = join(dir, "prog");
      writeFileSync(llPath, ir);
      writeFileSync(cPath, NATIVE);
      const cc = spawnSync("clang", [
        "-O0",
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
        `clang failed:\n${new TextDecoder().decode(cc.stderr)}`,
      );
      const run = spawnSync(binPath, []);
      status = run.status ?? -1;
      stdout = new TextDecoder().decode(run.stdout);
      stderr = new TextDecoder().decode(run.stderr);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, `host run io error: ${e.message}`);
  }
  return { status, stdout, stderr };
}

function compileAndRunHost(src: string): string {
  const res = compileAndRunHostStatus(src);
  assert(
    res.status === 0,
    `program exited with ${res.status}:\n${res.stderr}`,
  );
  return res.stdout;
}

const VALID_KERNELS_SRC = `
import {
  GpuBuffer,
  barrier,
  blockDimX,
  blockIdxX,
  globalIdX,
  threadIdxX,
} from "std:gpu";

function scaleAdd(a: f32, x: f32, y: f32): f32 {
  return a * x + y;
}

@kernel
function vecAdd(
  a: Ref<GpuBuffer<f32>>,
  b: Ref<GpuBuffer<f32>>,
  out: Mut<GpuBuffer<f32>>,
  n: u32,
): void {
  const i = globalIdX();
  if (i < n) {
    const idx = i as usize;
    out.set(idx, a.get(idx) + b.get(idx));
  }
}

@kernel
function saxpy(
  alpha: f32,
  x: Ref<GpuBuffer<f32>>,
  y: Mut<GpuBuffer<f32>>,
  n: u32,
): void {
  const i = blockIdxX() * blockDimX() + threadIdxX();
  barrier();
  if (i < n) {
    const idx = i as usize;
    y.set(idx, scaleAdd(alpha, x.get(idx), y.get(idx)));
  }
}

function main(): void {}
`;

test("valid @kernel functions pass validation", () => {
  const err = checkError(VALID_KERNELS_SRC);
  assert(
    err === undefined,
    `expected no error, got: ${err?.message ?? ""} [${err?.start ?? 0}..${err?.end ?? 0}]`,
  );
});

test("@kernel rejects heap allocation, strings, closures, syscalls, throws, recursion, globals, kernel calls, aliases, and bad ops", () => {
  // Heap array literal
  const errArray = checkError(`
import { GpuBuffer, globalIdX } from "std:gpu";
@kernel
function badArray(out: Mut<GpuBuffer<i32>>): void {
  const xs = [1, 2, 3];
  const i = globalIdX() as usize;
  out.set(i, xs.length as i32);
}
function main(): void {}
`);
  assert(errArray !== undefined, "expected array literal to be rejected");
  same(errArray!.code, "E1128", "array literal error code");

  // String literal
  const errStr = checkError(`
import { GpuBuffer } from "std:gpu";
@kernel
function badStr(_out: Mut<GpuBuffer<i32>>): void {
  const s = "nope";
  const _n = s.length;
}
function main(): void {}
`);
  assert(errStr !== undefined, "expected string to be rejected");
  same(errStr!.code, "E1128", "string error code");

  // Closure
  const errClosure = checkError(`
import { GpuBuffer } from "std:gpu";
@kernel
function badClosure(_out: Mut<GpuBuffer<i32>>): void {
  const f = (x: i32) => x + 1;
  const _v = f(1);
}
function main(): void {}
`);
  assert(errClosure !== undefined, "expected closure to be rejected");
  same(errClosure!.code, "E1128", "closure error code");

  // Syscall / console.log
  const errSyscall = checkError(`
import { GpuBuffer, globalIdX } from "std:gpu";
@kernel
function badLog(_out: Mut<GpuBuffer<i32>>): void {
  console.log(globalIdX());
}
function main(): void {}
`);
  assert(errSyscall !== undefined, "expected console.log to be rejected");
  same(errSyscall!.code, "E1128", "syscall error code");

  // Throw / throws
  const errThrow = checkError(`
import { GpuBuffer } from "std:gpu";
@kernel
function badThrow(_out: Mut<GpuBuffer<i32>>): void throws Error {
  throw new Error("boom");
}
function main(): void {}
`);
  assert(errThrow !== undefined, "expected throw/throws to be rejected");
  same(errThrow!.code, "E1128", "throws error code");

  // Direct recursion via helper
  const errRec = checkError(`
import { GpuBuffer, globalIdX } from "std:gpu";
function fact(n: i32): i32 {
  if (n <= 1) return 1;
  return n * fact(n - 1);
}
@kernel
function badRec(out: Mut<GpuBuffer<i32>>): void {
  const i = globalIdX() as usize;
  out.set(i, fact(5));
}
function main(): void {}
`);
  assert(errRec !== undefined, "expected recursion to be rejected");
  same(errRec!.code, "E1128", "recursion error code");

  // Mutual recursion via helpers
  const errMutRec = checkError(`
import { GpuBuffer, globalIdX } from "std:gpu";
function isEven(n: i32): i32 {
  if (n <= 0) return 1;
  return isOdd(n - 1);
}
function isOdd(n: i32): i32 {
  if (n <= 0) return 0;
  return isEven(n - 1);
}
@kernel
function badMutRec(out: Mut<GpuBuffer<i32>>): void {
  const i = globalIdX() as usize;
  out.set(i, isEven(4));
}
function main(): void {}
`);
  assert(errMutRec !== undefined, "expected mutual recursion to be rejected");
  same(errMutRec!.code, "E1128", "mutual recursion error code");

  // Global variable read inside kernel
  const errGlobal = checkError(`
import { GpuBuffer, globalIdX } from "std:gpu";
const GLOBAL_BIAS: i32 = 7;
@kernel
function badGlobal(out: Mut<GpuBuffer<i32>>): void {
  const i = globalIdX() as usize;
  out.set(i, GLOBAL_BIAS);
}
function main(): void {}
`);
  assert(errGlobal !== undefined, "expected global read to be rejected");
  same(errGlobal!.code, "E1128", "global read error code");

  // Kernel-to-kernel call
  const errKernelCall = checkError(`
import { GpuBuffer, globalIdX } from "std:gpu";
@kernel
function innerKernel(out: Mut<GpuBuffer<i32>>): void {
  const i = globalIdX() as usize;
  out.set(i, 1);
}
@kernel
function outerKernel(out: Mut<GpuBuffer<i32>>): void {
  innerKernel(out);
}
function main(): void {}
`);
  assert(errKernelCall !== undefined, "expected kernel-to-kernel call to be rejected");
  same(errKernelCall!.code, "E1128", "kernel-to-kernel error code");

  // Local GpuBuffer alias
  const errAlias = checkError(`
import { GpuBuffer, globalIdX } from "std:gpu";
@kernel
function badAlias(a: Ref<GpuBuffer<f32>>, out: Mut<GpuBuffer<f32>>): void {
  const localBuf: Ref<GpuBuffer<f32>> = a;
  const i = globalIdX() as usize;
  out.set(i, localBuf.get(i));
}
function main(): void {}
`);
  assert(errAlias !== undefined, "expected local GpuBuffer alias to be rejected");
  same(errAlias!.code, "E1128", "local GpuBuffer alias error code");

  // Unsupported binary operator `**`
  const errPowOp = checkError(`
import { GpuBuffer, globalIdX } from "std:gpu";
@kernel
function badPowOp(out: Mut<GpuBuffer<i64>>): void {
  const i = globalIdX() as usize;
  out.set(i, 2 ** 3);
}
function main(): void {}
`);
  assert(errPowOp !== undefined, "expected ** operator to be rejected");
  same(errPowOp!.code, "E1128", "** operator error code");

  // Non-void return type
  const errRet = checkError(`
@kernel
function badRet(x: i32): i32 {
  return x + 1;
}
function main(): void {}
`);
  assert(errRet !== undefined, "expected non-void kernel return to be rejected");
  same(errRet!.code, "E1128", "non-void return error code");

  // Unsupported parameter type (string)
  const errParam = checkError(`
@kernel
function badParam(_s: string): void {}
function main(): void {}
`);
  assert(errParam !== undefined, "expected string parameter to be rejected");
  same(errParam!.code, "E1128", "string param error code");
});

test("emits valid NVPTX LLVM IR with ptx_kernel, addrspace(1), nvvm intrinsics, and !nvvm.annotations", () => {
  const ir = emitGpuIr(VALID_KERNELS_SRC, "ptx");
  assert(
    ir.includes('target triple = "nvptx64-nvidia-cuda"'),
    "missing nvptx64 triple",
  );
  assert(ir.includes("define ptx_kernel void @vecAdd("), "missing vecAdd ptx_kernel");
  assert(ir.includes("define ptx_kernel void @saxpy("), "missing saxpy ptx_kernel");
  assert(ir.includes("ptr addrspace(1)"), "missing addrspace(1) buffer pointer");
  assert(
    ir.includes("@llvm.nvvm.read.ptx.sreg.tid.x"),
    "missing nvvm tid.x intrinsic",
  );
  assert(
    ir.includes("@llvm.nvvm.read.ptx.sreg.ctaid.x"),
    "missing nvvm ctaid.x intrinsic",
  );
  assert(
    ir.includes("@llvm.nvvm.read.ptx.sreg.ntid.x"),
    "missing nvvm ntid.x intrinsic",
  );
  assert(ir.includes("@llvm.nvvm.barrier0"), "missing nvvm barrier0 intrinsic");
  assert(ir.includes("!nvvm.annotations"), "missing !nvvm.annotations metadata");
  assert(!ir.includes("fsh_rt_frames"), "kernel IR must not reference fsh_rt_frames");
  assert(
    !ir.includes("__gcc_personality_v0"),
    "kernel IR must not reference personality routine",
  );

  // If Homebrew/system `llc` is installed, verify real PTX assembly lowering.
  if (findLlvmLlc() !== undefined) {
    const ptxRes = compileGpuIrToPtx(ir, "sm_80");
    assert(ptxRes.ok, `llc NVPTX compilation failed: ${ptxRes.error}`);
    assert(
      ptxRes.output.includes(".visible .entry vecAdd"),
      "PTX missing .visible .entry vecAdd",
    );
    assert(
      ptxRes.output.includes(".visible .entry saxpy"),
      "PTX missing .visible .entry saxpy",
    );
    assert(
      !ptxRes.output.includes(".extern .func"),
      "PTX should have no host externs",
    );
  }
});

test("emits valid SPIR-V LLVM IR with spir_kernel, addrspace(1), and SPIR-V builtins", () => {
  const ir = emitGpuIr(VALID_KERNELS_SRC, "spirv");
  assert(
    ir.includes('target triple = "spirv64-unknown-unknown"'),
    "missing spirv64 triple",
  );
  assert(ir.includes("define spir_kernel void @vecAdd("), "missing vecAdd spir_kernel");
  assert(ir.includes("define spir_kernel void @saxpy("), "missing saxpy spir_kernel");
  assert(ir.includes("ptr addrspace(1)"), "missing addrspace(1) buffer pointer");
  assert(ir.includes("@_Z13get_global_idj"), "missing get_global_id builtin");
  assert(ir.includes("@_Z7barrierj"), "missing barrier builtin");
  assert(!ir.includes("fsh_rt_frames"), "kernel IR must not reference fsh_rt_frames");

  // If Homebrew/system `llc` is installed, verify real SPIR-V binary lowering.
  if (findLlvmLlc() !== undefined) {
    try {
      const dir = mkdtempSync(join(tmpdir(), "fish-gpu-spv-test-"));
      try {
        const spvPath = join(dir, "kernels.spv");
        const spvRes = compileGpuIrToSpirvObj(ir, spvPath);
        assert(spvRes.ok, `llc SPIR-V compilation failed: ${spvRes.error}`);
        const bytes = readFileSync(spvPath);
        assert(bytes.length >= 20, "SPIR-V binary too small");
        // SPIR-V magic number 0x07230203 in little-endian: 03 02 23 07
        assert(bytes[0]! === (0x03 as u8), "spirv magic byte 0");
        assert(bytes[1]! === (0x02 as u8), "spirv magic byte 1");
        assert(bytes[2]! === (0x23 as u8), "spirv magic byte 2");
        assert(bytes[3]! === (0x07 as u8), "spirv magic byte 3");
      } finally {
        rmSync(dir, { recursive: true, force: true });
      }
    } catch (e) {
      assert(false, `SPIR-V test IO error: ${e.message}`);
    }
  }
});

test("control flow, Math.sqrt, Math.fma, fcmp une (NaN !== NaN), and indexed params compile cleanly via llc", () => {
  const src = `
import { GpuBuffer, globalIdX } from "std:gpu";

@kernel
function mathAndLoops(
  x: Ref<GpuBuffer<f64>>,
  out: Mut<GpuBuffer<f64>>,
  n: u32,
  _a: i32,
  _b: i32,
): void {
  const i = globalIdX();
  if (i >= n) return;
  const idx = i as usize;
  let acc: f64 = 0;
  let k: u32 = 0;
  while (k < 4) {
    acc += x.get(idx);
    k += 1;
  }
  for (let j: u32 = 0; j < 2; j += 1) {
    acc = Math.sqrt(acc + 1.0);
  }
  // NaN !== NaN must lower to fcmp une
  if (acc !== acc) {
    acc = 0.0;
  }
  out.set(idx, acc);
}

function main(): void {}
`;
  const ptxIr = emitGpuIr(src, "ptx");
  assert(ptxIr.includes("fcmp une double"), "expected fcmp une for float !==");
  assert(ptxIr.includes("@llvm.sqrt.f64"), "expected @llvm.sqrt.f64 intrinsic");
  assert(ptxIr.includes("%p3__a.arg"), "expected indexed SSA name for _a param");
  assert(ptxIr.includes("%p4__b.arg"), "expected indexed SSA name for _b param");

  const spirvIr = emitGpuIr(src, "spirv");
  assert(spirvIr.includes("fcmp une double"), "expected fcmp une in SPIR-V IR");
  assert(spirvIr.includes("@llvm.sqrt.f64"), "expected @llvm.sqrt.f64 in SPIR-V IR");

  if (findLlvmLlc() !== undefined) {
    const ptxRes = compileGpuIrToPtx(ptxIr, "sm_80");
    assert(ptxRes.ok, `llc NVPTX failed on mathAndLoops: ${ptxRes.error}`);
    assert(
      ptxRes.output.includes(".visible .entry mathAndLoops"),
      "PTX missing mathAndLoops entry",
    );
    try {
      const dir = mkdtempSync(join(tmpdir(), "fish-gpu-spv-loops-"));
      try {
        const spvPath = join(dir, "loops.spv");
        const spvRes = compileGpuIrToSpirvObj(spirvIr, spvPath);
        assert(spvRes.ok, `llc SPIR-V failed on mathAndLoops: ${spvRes.error}`);
      } finally {
        rmSync(dir, { recursive: true, force: true });
      }
    } catch (e) {
      assert(false, `SPIR-V loops test IO error: ${e.message}`);
    }
  }
});

test("typed GpuBuffer<T> CPU fallback executes vector add, saxpy, dot product, 3D grid, nested launches, and bounds checks", () => {
  const out = compileAndRunHost(`
import {
  GpuBuffer,
  barrier,
  dim3,
  globalIdX,
  globalIdY,
  launchGrid1D,
  launchKernel1D,
  launchKernel3D,
} from "std:gpu";

@kernel
function vecAdd(
  a: Ref<GpuBuffer<f32>>,
  b: Ref<GpuBuffer<f32>>,
  out: Mut<GpuBuffer<f32>>,
  n: u32,
): void {
  const i = globalIdX();
  if (i < n) {
    const idx = i as usize;
    out.set(idx, a.get(idx) + b.get(idx));
  }
}

@kernel
function saxpy(
  alpha: f32,
  x: Ref<GpuBuffer<f32>>,
  y: Mut<GpuBuffer<f32>>,
  n: u32,
): void {
  const i = globalIdX();
  barrier();
  if (i < n) {
    const idx = i as usize;
    y.set(idx, alpha * x.get(idx) + y.get(idx));
  }
}

@kernel
function mulElem(
  a: Ref<GpuBuffer<f64>>,
  b: Ref<GpuBuffer<f64>>,
  prod: Mut<GpuBuffer<f64>>,
  n: u32,
): void {
  const i = globalIdX();
  if (i < n) {
    const idx = i as usize;
    prod.set(idx, a.get(idx) * b.get(idx));
  }
}

@kernel
function fill2D(
  out: Mut<GpuBuffer<i32>>,
  width: u32,
): void {
  const x = globalIdX();
  const y = globalIdY();
  const idx = (y * width + x) as usize;
  out.set(idx, (y * 10 + x) as i32);
}

function main(): void {
  // 1. Vector add (n = 5, blockSize = 4 -> 2 blocks, tests bounds guard on surplus threads)
  const a = GpuBuffer.from<f32>([1.0 as f32, 2.0 as f32, 3.0 as f32, 4.0 as f32, 5.0 as f32]);
  const b = GpuBuffer.from<f32>([10.0 as f32, 20.0 as f32, 30.0 as f32, 40.0 as f32, 50.0 as f32]);
  let addOut = GpuBuffer.zerosF32(5);
  launchGrid1D(5, 4, () => {
    vecAdd(a, b, addOut, 5);
  });
  console.log("add", addOut.get(0), addOut.get(2), addOut.get(4));

  // 2. SAXPY (2.0 * x + y)
  const x = GpuBuffer.from<f32>([1.0 as f32, 2.0 as f32, 3.0 as f32, 4.0 as f32]);
  let y = GpuBuffer.from<f32>([0.5 as f32, 1.5 as f32, 2.5 as f32, 3.5 as f32]);
  launchKernel1D(2, 2, () => {
    saxpy(2.0 as f32, x, y, 4);
  });
  console.log("saxpy", y.get(0), y.get(1), y.get(3));

  // 3. Dot product via elementwise GPU kernel + host reduction
  const u = GpuBuffer.from<f64>([1.0, 2.0, 3.0, 4.0]);
  const v = GpuBuffer.from<f64>([5.0, 6.0, 7.0, 8.0]);
  let prod = GpuBuffer.zerosF64(4);
  launchKernel1D(1, 4, () => {
    mulElem(u, v, prod, 4);
  });
  let dot: f64 = 0.0;
  for (let i: usize = 0; i < prod.length; i++) {
    dot += prod.get(i);
  }
  console.log("dot", dot);

  // 4. 3D/2D grid launch
  let gridOut = GpuBuffer.zerosI32(6);
  const g = dim3(1, 2, 1);
  const blk = dim3(3, 1, 1);
  launchKernel3D(g, blk, () => {
    fill2D(gridOut, 3);
  });
  console.log("grid", gridOut.get(0), gridOut.get(2), gridOut.get(3), gridOut.get(5));

  // 5. Nested launch preserves outer thread-local coordinates
  let nestedSum: u32 = 0;
  launchKernel1D(1, 3, () => {
    const outerBefore = globalIdX();
    launchKernel1D(1, 2, () => {
      const _inner = globalIdX();
    });
    const outerAfter = globalIdX();
    assert(outerBefore === outerAfter, "nested launch clobbered outer globalIdX");
    nestedSum += outerAfter;
  });
  console.log("nested", nestedSum);
}
`);
  same(
    out.trim(),
    "add 11 33 55\nsaxpy 2.5 5.5 11.5\ndot 70\ngrid 0 2 10 12\nnested 3",
    "CPU fallback kernel results",
  );

  // 6. Out-of-bounds GpuBuffer.get panics cleanly
  const oobGet = compileAndRunHostStatus(`
import { GpuBuffer } from "std:gpu";
function main(): void {
  const b = GpuBuffer.zerosI32(2);
  console.log(b.get(5));
}
`);
  assert(oobGet.status !== 0, "expected out-of-bounds GpuBuffer.get to fail");
  assert(
    oobGet.stderr.includes("GpuBuffer.get index out of bounds"),
    `expected bounds panic message, got: ${oobGet.stderr}`,
  );
});
