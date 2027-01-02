// Typed GPU buffers, thread/block/grid intrinsics, and deterministic CPU fallback
// kernel launchers for `@kernel` functions. On GPU targets (`--emit-ptx`, `--emit-spirv`),
// calls to the thread/block/grid intrinsics and `GpuBuffer` accessors lower directly to
// NVPTX or SPIR-V LLVM IR instructions. On host CPU builds, `launchKernel1D` and
// `launchKernel3D` execute the same `@kernel` functions deterministically over the grid.

export type Dim3 = {
  x: u32;
  y: u32;
  z: u32;
};

export function dim3(x: u32, y: u32 = 1, z: u32 = 1): Dim3 {
  return { x, y, z };
}

// Active dispatch coordinates for deterministic CPU fallback kernel execution.
const _gpuTidX = new Atomic<i64>(0);
const _gpuTidY = new Atomic<i64>(0);
const _gpuTidZ = new Atomic<i64>(0);
const _gpuBidX = new Atomic<i64>(0);
const _gpuBidY = new Atomic<i64>(0);
const _gpuBidZ = new Atomic<i64>(0);
const _gpuBdimX = new Atomic<i64>(1);
const _gpuBdimY = new Atomic<i64>(1);
const _gpuBdimZ = new Atomic<i64>(1);
const _gpuGdimX = new Atomic<i64>(1);
const _gpuGdimY = new Atomic<i64>(1);
const _gpuGdimZ = new Atomic<i64>(1);

export function threadIdxX(): u32 {
  return _gpuTidX.load() as u32;
}

export function threadIdxY(): u32 {
  return _gpuTidY.load() as u32;
}

export function threadIdxZ(): u32 {
  return _gpuTidZ.load() as u32;
}

export function blockIdxX(): u32 {
  return _gpuBidX.load() as u32;
}

export function blockIdxY(): u32 {
  return _gpuBidY.load() as u32;
}

export function blockIdxZ(): u32 {
  return _gpuBidZ.load() as u32;
}

export function blockDimX(): u32 {
  return _gpuBdimX.load() as u32;
}

export function blockDimY(): u32 {
  return _gpuBdimY.load() as u32;
}

export function blockDimZ(): u32 {
  return _gpuBdimZ.load() as u32;
}

export function gridDimX(): u32 {
  return _gpuGdimX.load() as u32;
}

export function gridDimY(): u32 {
  return _gpuGdimY.load() as u32;
}

export function gridDimZ(): u32 {
  return _gpuGdimZ.load() as u32;
}

export function globalIdX(): u32 {
  return blockIdxX() * blockDimX() + threadIdxX();
}

export function globalIdY(): u32 {
  return blockIdxY() * blockDimY() + threadIdxY();
}

export function globalIdZ(): u32 {
  return blockIdxZ() * blockDimZ() + threadIdxZ();
}

// Workgroup barrier. Lowers to `@llvm.nvvm.barrier0` on NVPTX and `_Z7barrierj(1)` on SPIR-V;
// a deterministic no-op during single-threaded CPU fallback execution.
export function barrier(): void {}

// Typed device buffer for GPU kernels. On GPU targets, each `GpuBuffer<T>` parameter lowers
// to a `(ptr addrspace(1), i64)` pointer-and-length pair; on CPU fallback it wraps a typed array.
export class GpuBuffer<T> {
  private data: T[];

  constructor(data: T[]) {
    this.data = data;
  }

  static from<T>(items: T[]): GpuBuffer<T> {
    return new GpuBuffer<T>(items);
  }

  static zerosF32(length: usize): GpuBuffer<f32> {
    let items: f32[] = [];
    let i: usize = 0;
    while (i < length) {
      items.push(0.0 as f32);
      i += 1;
    }
    return new GpuBuffer<f32>(items);
  }

  static zerosF64(length: usize): GpuBuffer<f64> {
    let items: f64[] = [];
    let i: usize = 0;
    while (i < length) {
      items.push(0.0);
      i += 1;
    }
    return new GpuBuffer<f64>(items);
  }

  static zerosI32(length: usize): GpuBuffer<i32> {
    let items: i32[] = [];
    let i: usize = 0;
    while (i < length) {
      items.push(0 as i32);
      i += 1;
    }
    return new GpuBuffer<i32>(items);
  }

  static zerosU32(length: usize): GpuBuffer<u32> {
    let items: u32[] = [];
    let i: usize = 0;
    while (i < length) {
      items.push(0 as u32);
      i += 1;
    }
    return new GpuBuffer<u32>(items);
  }

  static zerosI64(length: usize): GpuBuffer<i64> {
    let items: i64[] = [];
    let i: usize = 0;
    while (i < length) {
      items.push(0);
      i += 1;
    }
    return new GpuBuffer<i64>(items);
  }

  static zerosU64(length: usize): GpuBuffer<u64> {
    let items: u64[] = [];
    let i: usize = 0;
    while (i < length) {
      items.push(0 as u64);
      i += 1;
    }
    return new GpuBuffer<u64>(items);
  }

  get length(): usize {
    return this.data.length;
  }

  len(): usize {
    return this.data.length;
  }

  get(index: usize): T {
    return this.data[index]!.clone();
  }

  set(this: Mut<this>, index: usize, value: T): void {
    this.data[index] = value;
  }

  intoArray(this: Own<this>): T[] {
    return this.data;
  }
}

function resetGpuState(): void {
  _gpuTidX.store(0);
  _gpuTidY.store(0);
  _gpuTidZ.store(0);
  _gpuBidX.store(0);
  _gpuBidY.store(0);
  _gpuBidZ.store(0);
  _gpuBdimX.store(1);
  _gpuBdimY.store(1);
  _gpuBdimZ.store(1);
  _gpuGdimX.store(1);
  _gpuGdimY.store(1);
  _gpuGdimZ.store(1);
}

// Deterministically executes `body` across a 1D grid of `gridDimX * blockDimX` threads
// on the host CPU, setting `blockIdxX()`, `threadIdxX()`, `blockDimX()`, `gridDimX()`, and
// `globalIdX()` for each invocation.
export function launchKernel1D(
  gridX: u32,
  blockX: u32,
  body: () => void,
): void {
  _gpuGdimX.store(gridX as i64);
  _gpuGdimY.store(1);
  _gpuGdimZ.store(1);
  _gpuBdimX.store(blockX as i64);
  _gpuBdimY.store(1);
  _gpuBdimZ.store(1);
  _gpuBidY.store(0);
  _gpuBidZ.store(0);
  _gpuTidY.store(0);
  _gpuTidZ.store(0);
  try {
    let bx: u32 = 0;
    while (bx < gridX) {
      _gpuBidX.store(bx as i64);
      let tx: u32 = 0;
      while (tx < blockX) {
        _gpuTidX.store(tx as i64);
        body();
        tx += 1;
      }
      bx += 1;
    }
  } finally {
    resetGpuState();
  }
}

// Convenience 1D launcher that computes the smallest grid covering `totalThreads`.
export function launchGrid1D(
  totalThreads: u32,
  blockSize: u32,
  body: () => void,
): void {
  if (totalThreads === 0 || blockSize === 0) return;
  const gridX: u32 = (totalThreads + blockSize - 1) / blockSize;
  launchKernel1D(gridX, blockSize, body);
}

// Deterministically executes `body` across a 3D grid of blocks and threads on the host CPU.
export function launchKernel3D(
  grid: Ref<Dim3>,
  block: Ref<Dim3>,
  body: () => void,
): void {
  _gpuGdimX.store(grid.x as i64);
  _gpuGdimY.store(grid.y as i64);
  _gpuGdimZ.store(grid.z as i64);
  _gpuBdimX.store(block.x as i64);
  _gpuBdimY.store(block.y as i64);
  _gpuBdimZ.store(block.z as i64);
  try {
    let bz: u32 = 0;
    while (bz < grid.z) {
      _gpuBidZ.store(bz as i64);
      let by: u32 = 0;
      while (by < grid.y) {
        _gpuBidY.store(by as i64);
        let bx: u32 = 0;
        while (bx < grid.x) {
          _gpuBidX.store(bx as i64);
          let tz: u32 = 0;
          while (tz < block.z) {
            _gpuTidZ.store(tz as i64);
            let ty: u32 = 0;
            while (ty < block.y) {
              _gpuTidY.store(ty as i64);
              let tx: u32 = 0;
              while (tx < block.x) {
                _gpuTidX.store(tx as i64);
                body();
                tx += 1;
              }
              ty += 1;
            }
            tz += 1;
          }
          bx += 1;
        }
        by += 1;
      }
      bz += 1;
    }
  } finally {
    resetGpuState();
  }
}
