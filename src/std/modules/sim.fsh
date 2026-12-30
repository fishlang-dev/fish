declare function fsh_rt_sim_enabled(): i32;
declare function fsh_rt_sim_seed(): u64;
declare function fsh_rt_sim_now(): i64;
declare function fsh_rt_sim_advance(ms: i64): void;
declare function fsh_rt_sim_partition(a: Ptr<u8>, b: Ptr<u8>): void;
declare function fsh_rt_sim_heal(a: Ptr<u8>, b: Ptr<u8>): void;
declare function fsh_rt_sim_set_delay(minMs: i64, maxMs: i64): void;
declare function fsh_rt_sim_set_drop_rate(rate: f64): void;
declare function fsh_rt_sim_reset_faults(): void;
declare function fsh_rt_sim_fs_set_faults(
  diskFull: i32,
  diskLimit: i64,
  ioErrorRate: f64,
  partialWriteRate: f64,
  slowFsyncMinMs: i64,
  slowFsyncMaxMs: i64,
): void;
declare function fsh_rt_sim_fs_reset_faults(): void;
declare function fsh_rt_sim_fs_reset(): void;

// Whether the runtime is executing in deterministic simulation mode (FISH_SIM_SEED set).
export function enabled(): boolean {
  return unsafe { fsh_rt_sim_enabled() !== 0 };
}

// The active simulation seed (0 when simulation mode is not enabled).
export function seed(): u64 {
  return unsafe { fsh_rt_sim_seed() };
}

// Current virtual monotonic clock in milliseconds (or real monotonic ms outside sim mode).
export function now(): i64 {
  return unsafe { fsh_rt_sim_now() };
}

// Advances the virtual clock by ms milliseconds and fires any newly due timers and network events.
export function advance(ms: i64): void {
  unsafe {
    fsh_rt_sim_advance(ms);
  }
}

// Injects a symmetric network partition between endpoints a and b (host, host:port, or "*").
export function partition(a: string, b: string): void {
  unsafe {
    fsh_rt_sim_partition(cString(a), cString(b));
  }
}

// Removes a symmetric network partition between endpoints a and b.
export function heal(a: string, b: string): void {
  unsafe {
    fsh_rt_sim_heal(cString(a), cString(b));
  }
}

// Sets simulated network latency range in milliseconds for virtual TCP delivery.
export function setDelay(minMs: i64, maxMs: i64 = minMs): void {
  unsafe {
    fsh_rt_sim_set_delay(minMs, maxMs);
  }
}

// Sets simulated network drop/reset probability in [0.0, 1.0] for virtual TCP operations.
export function setDropRate(rate: f64): void {
  unsafe {
    fsh_rt_sim_set_drop_rate(rate);
  }
}

// Clears all partitions, delays, drop-rate, and filesystem faults.
export function resetFaults(): void {
  unsafe {
    fsh_rt_sim_reset_faults();
  }
}

export type FsFaultOptions = {
  diskFull?: boolean;
  diskLimitBytes?: i64;
  ioErrorRate?: f64;
  partialWriteRate?: f64;
  slowFsyncMs?: i64;
  slowFsyncMaxMs?: i64;
};

// Configures injectable faults on the in-memory simulated filesystem (active under FISH_SIM_SEED).
// Omitted fields keep their current setting; pass resetFsFaults() or resetFaults() to clear all.
export function setFsFaults(options: FsFaultOptions): void {
  const diskFull: i32 =
    options.diskFull === undefined ? -1 : options.diskFull ? 1 : 0;
  const diskLimit: i64 = options.diskLimitBytes ?? -2;
  const ioErrorRate: f64 = options.ioErrorRate ?? -1.0;
  const partialWriteRate: f64 = options.partialWriteRate ?? -1.0;
  const slowFsyncMinMs: i64 = options.slowFsyncMs ?? -1;
  const slowFsyncMaxMs: i64 = options.slowFsyncMaxMs ?? -1;
  unsafe {
    fsh_rt_sim_fs_set_faults(
      diskFull,
      diskLimit,
      ioErrorRate,
      partialWriteRate,
      slowFsyncMinMs,
      slowFsyncMaxMs,
    );
  }
}

// Clears all injected filesystem faults without wiping the in-memory filesystem contents.
export function resetFsFaults(): void {
  unsafe {
    fsh_rt_sim_fs_reset_faults();
  }
}

// Resets the in-memory simulated filesystem back to an empty root (with /tmp) and cwd "/".
export function resetFs(): void {
  unsafe {
    fsh_rt_sim_fs_reset();
  }
}
