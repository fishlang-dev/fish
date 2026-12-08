
declare function fsh_rt_os_hostname(): Ptr<u8>;
declare function fsh_rt_signal_name(number: i64): Ptr<u8>;
declare function fsh_rt_os_tmpdir(): Ptr<u8>;
declare function fsh_rt_os_homedir(): Ptr<u8>;
declare function fsh_rt_os_platform(): Ptr<u8>;
declare function fsh_rt_os_parallelism(): i64;
declare function fsh_rt_errno_name(index: i64): Ptr<u8>;
declare function fsh_rt_errno_number(index: i64): i64;
declare function getloadavg(loadavg: MutPtr<f64>, count: i32): i32;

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
    const name = unsafe { fsh_rt_signal_name(n).isNull() ? "" : fromCString(fsh_rt_signal_name(n)) };
    if (name !== "") signals[name] = n;
  }
  let errno: Record<string, i64> = {};
  for (let i: i64 = 0; unsafe { !fsh_rt_errno_name(i).isNull() }; i++) {
    errno[unsafe { fromCString(fsh_rt_errno_name(i)) }] = unsafe { fsh_rt_errno_number(i) };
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
