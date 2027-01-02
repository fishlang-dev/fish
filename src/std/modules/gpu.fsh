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

// Per-thread dispatch coordinates for deterministic CPU fallback kernel execution.
@threadLocal
let _gpuTidX: u32 = 0;
@threadLocal
let _gpuTidY: u32 = 0;
@threadLocal
let _gpuTidZ: u32 = 0;
@threadLocal
let _gpuBidX: u32 = 0;
@threadLocal
let _gpuBidY: u32 = 0;
@threadLocal
let _gpuBidZ: u32 = 0;
@threadLocal
let _gpuBdimX: u32 = 1;
@threadLocal
let _gpuBdimY: u32 = 1;
@threadLocal
let _gpuBdimZ: u32 = 1;
@threadLocal
let _gpuGdimX: u32 = 1;
@threadLocal
let _gpuGdimY: u32 = 1;
@threadLocal
let _gpuGdimZ: u32 = 1;

export function threadIdxX(): u32 {
  return unsafe { _gpuTidX };
}

export function threadIdxY(): u32 {
  return unsafe { _gpuTidY };
}

export function threadIdxZ(): u32 {
  return unsafe { _gpuTidZ };
}

export function blockIdxX(): u32 {
  return unsafe { _gpuBidX };
}

export function blockIdxY(): u32 {
  return unsafe { _gpuBidY };
}

export function blockIdxZ(): u32 {
  return unsafe { _gpuBidZ };
}

export function blockDimX(): u32 {
  return unsafe { _gpuBdimX };
}

export function blockDimY(): u32 {
  return unsafe { _gpuBdimY };
}

export function blockDimZ(): u32 {
  return unsafe { _gpuBdimZ };
}

export function gridDimX(): u32 {
  return unsafe { _gpuGdimX };
}

export function gridDimY(): u32 {
  return unsafe { _gpuGdimY };
}

export function gridDimZ(): u32 {
  return unsafe { _gpuGdimZ };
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
    assert(index < this.data.length, "GpuBuffer.get index out of bounds");
    return this.data[index]!.clone();
  }

  set(this: Mut<this>, index: usize, value: T): void {
    assert(index < this.data.length, "GpuBuffer.set index out of bounds");
    this.data[index] = value;
  }

  intoArray(this: Own<this>): T[] {
    return this.data;
  }
}

// Deterministically executes `body` across a 1D grid of `gridX * blockX` threads
// on the host CPU, preserving any enclosing thread-local dispatch coordinates.
export function launchKernel1D(
  gridX: u32,
  blockX: u32,
  body: () => void,
): void {
  const prevTidX = unsafe { _gpuTidX };
  const prevTidY = unsafe { _gpuTidY };
  const prevTidZ = unsafe { _gpuTidZ };
  const prevBidX = unsafe { _gpuBidX };
  const prevBidY = unsafe { _gpuBidY };
  const prevBidZ = unsafe { _gpuBidZ };
  const prevBdimX = unsafe { _gpuBdimX };
  const prevBdimY = unsafe { _gpuBdimY };
  const prevBdimZ = unsafe { _gpuBdimZ };
  const prevGdimX = unsafe { _gpuGdimX };
  const prevGdimY = unsafe { _gpuGdimY };
  const prevGdimZ = unsafe { _gpuGdimZ };
  unsafe {
    _gpuGdimX = gridX;
    _gpuGdimY = 1;
    _gpuGdimZ = 1;
    _gpuBdimX = blockX;
    _gpuBdimY = 1;
    _gpuBdimZ = 1;
    _gpuBidY = 0;
    _gpuBidZ = 0;
    _gpuTidY = 0;
    _gpuTidZ = 0;
  }
  try {
    let bx: u32 = 0;
    while (bx < gridX) {
      unsafe {
        _gpuBidX = bx;
      }
      let tx: u32 = 0;
      while (tx < blockX) {
        unsafe {
          _gpuTidX = tx;
        }
        body();
        tx += 1;
      }
      bx += 1;
    }
  } finally {
    unsafe {
      _gpuTidX = prevTidX;
      _gpuTidY = prevTidY;
      _gpuTidZ = prevTidZ;
      _gpuBidX = prevBidX;
      _gpuBidY = prevBidY;
      _gpuBidZ = prevBidZ;
      _gpuBdimX = prevBdimX;
      _gpuBdimY = prevBdimY;
      _gpuBdimZ = prevBdimZ;
      _gpuGdimX = prevGdimX;
      _gpuGdimY = prevGdimY;
      _gpuGdimZ = prevGdimZ;
    }
  }
}

// Convenience 1D launcher that computes the smallest grid covering `totalThreads`.
export function launchGrid1D(
  totalThreads: u32,
  blockSize: u32,
  body: () => void,
): void {
  if (totalThreads === 0 || blockSize === 0) return;
  const gridX: u32 = (totalThreads - 1) / blockSize + 1;
  launchKernel1D(gridX, blockSize, body);
}

// Deterministically executes `body` across a 3D grid of blocks and threads on the host CPU,
// preserving any enclosing thread-local dispatch coordinates.
export function launchKernel3D(
  grid: Ref<Dim3>,
  block: Ref<Dim3>,
  body: () => void,
): void {
  const prevTidX = unsafe { _gpuTidX };
  const prevTidY = unsafe { _gpuTidY };
  const prevTidZ = unsafe { _gpuTidZ };
  const prevBidX = unsafe { _gpuBidX };
  const prevBidY = unsafe { _gpuBidY };
  const prevBidZ = unsafe { _gpuBidZ };
  const prevBdimX = unsafe { _gpuBdimX };
  const prevBdimY = unsafe { _gpuBdimY };
  const prevBdimZ = unsafe { _gpuBdimZ };
  const prevGdimX = unsafe { _gpuGdimX };
  const prevGdimY = unsafe { _gpuGdimY };
  const prevGdimZ = unsafe { _gpuGdimZ };
  unsafe {
    _gpuGdimX = grid.x;
    _gpuGdimY = grid.y;
    _gpuGdimZ = grid.z;
    _gpuBdimX = block.x;
    _gpuBdimY = block.y;
    _gpuBdimZ = block.z;
  }
  try {
    let bz: u32 = 0;
    while (bz < grid.z) {
      unsafe {
        _gpuBidZ = bz;
      }
      let by: u32 = 0;
      while (by < grid.y) {
        unsafe {
          _gpuBidY = by;
        }
        let bx: u32 = 0;
        while (bx < grid.x) {
          unsafe {
            _gpuBidX = bx;
          }
          let tz: u32 = 0;
          while (tz < block.z) {
            unsafe {
              _gpuTidZ = tz;
            }
            let ty: u32 = 0;
            while (ty < block.y) {
              unsafe {
                _gpuTidY = ty;
              }
              let tx: u32 = 0;
              while (tx < block.x) {
                unsafe {
                  _gpuTidX = tx;
                }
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
    unsafe {
      _gpuTidX = prevTidX;
      _gpuTidY = prevTidY;
      _gpuTidZ = prevTidZ;
      _gpuBidX = prevBidX;
      _gpuBidY = prevBidY;
      _gpuBidZ = prevBidZ;
      _gpuBdimX = prevBdimX;
      _gpuBdimY = prevBdimY;
      _gpuBdimZ = prevBdimZ;
      _gpuGdimX = prevGdimX;
      _gpuGdimY = prevGdimY;
      _gpuGdimZ = prevGdimZ;
    }
  }
}
