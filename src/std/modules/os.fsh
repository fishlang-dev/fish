declare function fsh_rt_os_hostname(): Ptr<u8>;
declare function fsh_rt_signal_name(number: i64): Ptr<u8>;
declare function fsh_rt_os_tmpdir(): Ptr<u8>;
declare function fsh_rt_os_homedir(): Ptr<u8>;
declare function fsh_rt_os_platform(): Ptr<u8>;
declare function fsh_rt_os_parallelism(): i64;
declare function fsh_rt_errno_name(index: i64): Ptr<u8>;
declare function fsh_rt_errno_number(index: i64): i64;
declare function getloadavg(loadavg: MutPtr<f64>, count: i32): i32;
declare function fsh_rt_os_arch(): Ptr<u8>;
declare function fsh_rt_os_uname(field: i64): Ptr<u8>;
declare function fsh_rt_os_memory(free: i64): i64;
declare function fsh_rt_os_uptime(): f64;
declare function fsh_rt_os_user(field: i64, ids: MutPtr<i64>): Ptr<u8>;
declare function fsh_rt_os_cpu_times(times: MutPtr<i64>, max: i64): i64;
declare function fsh_rt_os_cpu_model(speed: MutPtr<i64>): Ptr<u8>;

export function hostname(): string {
  return unsafe { fromCString(fsh_rt_os_hostname()) };
}

export function tmpdir(): string {
  return unsafe { fromCString(fsh_rt_os_tmpdir()) };
}

// os.constants, of which Fish has signals and errno: each signal's and error's number by name, as
// this platform numbers them.
class OsConstants {
  signals: Record<string, i64>;
  errno: Record<string, i64>;
  constructor(signals: Record<string, i64>, errno: Record<string, i64>) {
    this.signals = signals;
    this.errno = errno;
  }
}

function osConstants(): OsConstants {
  let signals: Record<string, i64> = {};
  for (let n: i64 = 1; n < 65; n++) {
    const name = unsafe {
      fsh_rt_signal_name(n).isNull() ? "" : fromCString(fsh_rt_signal_name(n))
    };
    if (name !== "") signals[name] = n;
  }
  let errno: Record<string, i64> = {};
  for (let i: i64 = 0; unsafe { !fsh_rt_errno_name(i).isNull() }; i++) {
    errno[unsafe { fromCString(fsh_rt_errno_name(i)) }] = unsafe {
      fsh_rt_errno_number(i)
    };
  }
  return new OsConstants(signals, errno);
}

export { osConstants as constants };

export function homedir(): string {
  return unsafe { fromCString(fsh_rt_os_homedir()) };
}

export function platform(): string {
  return unsafe { fromCString(fsh_rt_os_platform()) };
}

export function availableParallelism(): i64 {
  return unsafe { fsh_rt_os_parallelism() };
}

export const devNull = "/dev/null";

// Every target Fish builds for is little-endian.
export function endianness(): "BE" | "LE" {
  return "LE";
}

// The 1, 5 and 15 minute load averages, all 0 where the system gives none.
export function loadavg(): f64[] {
  let out: f64[] = [0, 0, 0];
  if (unsafe { getloadavg(mutPtrOf(out[0]), 3) } < 0) return [0, 0, 0];
  return out;
}

// The end of a line, as Node gives it on macOS and Linux.
export const EOL = "\n";

// The CPU architecture the program was built for, as Node names it: "arm64" or "x64".
export function arch(): string {
  return unsafe { fromCString(fsh_rt_os_arch()) };
}

// The operating system's name as uname gives it: "Darwin" or "Linux".
export function type(): string {
  return unsafe { fromCString(fsh_rt_os_uname(0)) };
}

// The operating system's release, as uname gives it.
export function release(): string {
  return unsafe { fromCString(fsh_rt_os_uname(1)) };
}

// The system's memory in bytes.
export function totalmem(): i64 {
  return unsafe { fsh_rt_os_memory(0) };
}

// The memory available in bytes: Linux's MemAvailable, macOS's free pages, as Node reads them.
export function freemem(): i64 {
  return unsafe { fsh_rt_os_memory(1) };
}

// Seconds since the system booted.
export function uptime(): f64 {
  return unsafe { fsh_rt_os_uptime() };
}

export type UserInfo = {
  uid: i64;
  gid: i64;
  username: string;
  homedir: string;
  shell: string;
};

// The effective user, from the password database; its strings are empty when it has no entry.
export function userInfo(): UserInfo {
  let ids: i64[] = [0, 0];
  const username = unsafe { fromCString(fsh_rt_os_user(0, mutPtrOf(ids[0]))) };
  const homedir = unsafe { fromCString(fsh_rt_os_user(1, mutPtrOf(ids[0]))) };
  const shell = unsafe { fromCString(fsh_rt_os_user(2, mutPtrOf(ids[0]))) };
  return { uid: ids[0], gid: ids[1], username, homedir, shell };
}

export type CpuTimes = { user: i64; nice: i64; sys: i64; idle: i64; irq: i64 };
export type CpuInfo = { model: string; speed: i64; times: CpuTimes };

// Each logical CPU: its model and speed in MHz, the same for all, 0 where the system doesn't give
// it, as on Apple silicon; and the milliseconds it has spent in each mode since boot.
export function cpus(): CpuInfo[] {
  const most: i64 = 1024;
  let times: i64[] = [];
  for (let i: i64 = 0; i < most * 5; i++) times.push(0);
  const n = unsafe { fsh_rt_os_cpu_times(mutPtrOf(times[0]), most) };
  let speed: i64[] = [0];
  const model = unsafe { fromCString(fsh_rt_os_cpu_model(mutPtrOf(speed[0]))) };
  let out: CpuInfo[] = [];
  for (let i: i64 = 0; i < n; i++) {
    const at = (i * 5) as usize;
    out.push({
      model: model.clone(),
      speed: speed[0],
      times: {
        user: times[at],
        nice: times[at + 1],
        sys: times[at + 2],
        idle: times[at + 3],
        irq: times[at + 4],
      },
    });
  }
  return out;
}
