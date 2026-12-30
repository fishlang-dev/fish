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
declare function uname(buf: MutPtr<u8>): i32;
declare function getifaddrs(ifap: MutPtr<Ptr<u8>>): i32;
declare function freeifaddrs(ifa: Ptr<u8>): void;
declare function inet_ntop(
  af: i32,
  src: Ptr<u8>,
  dst: MutPtr<u8>,
  size: u32,
): Ptr<u8>;
declare function getpriority(which: i32, who: u32): i32;
declare function setpriority(which: i32, who: u32, prio: i32): i32;
declare function isatty(fd: i32): i32;
declare function fsh_rt_errno_keep(): void;
declare function fsh_rt_last_error(
  code: MutPtr<u8>,
  codeSize: i64,
  text: MutPtr<u8>,
  textSize: i64,
): i64;

export function hostname(): string {
  return unsafe { fromCString(fsh_rt_os_hostname()) };
}

export function tmpdir(): string {
  return unsafe { fromCString(fsh_rt_os_tmpdir()) };
}

// os.constants: signals, errno, and priority constants for this platform.
class OsConstants {
  signals: Record<string, i64>;
  errno: Record<string, i64>;
  priority: Record<string, i64>;
  constructor(
    signals: Record<string, i64>,
    errno: Record<string, i64>,
    priority: Record<string, i64>,
  ) {
    this.signals = signals;
    this.errno = errno;
    this.priority = priority;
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
  const priority: Record<string, i64> = {
    PRIORITY_LOW: 19,
    PRIORITY_BELOW_NORMAL: 10,
    PRIORITY_NORMAL: 0,
    PRIORITY_ABOVE_NORMAL: -7,
    PRIORITY_HIGH: -14,
    PRIORITY_HIGHEST: -20,
  };
  return new OsConstants(signals, errno, priority);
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

function readUnameField(index: i64): string {
  let buf: u8[] = new Array(1536).fill(0 as u8);
  if (unsafe { uname(mutPtrOf(buf[0])) } !== (0 as i32)) return "";
  // macOS struct utsname has 256-byte fields; Linux has 65-byte fields.
  const stride: i64 = platform() === "darwin" ? 256 : 65;
  return unsafe { fromCString(ptrOf(buf[0]).offset(index * stride)) };
}

// The machine type as uname gives it, e.g. "arm64" or "x86_64".
export function machine(): string {
  return readUnameField(4);
}

// The operating system kernel version string as uname gives it.
export function version(): string {
  return readUnameField(3);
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

export type UserInfoBuffer = {
  uid: i64;
  gid: i64;
  username: Buffer;
  homedir: Buffer;
  shell: Buffer;
};

function encodeUserField(value: string, encoding: string): string {
  if (encoding === "utf8" || encoding === "utf-8") return value;
  const buf = Buffer.from(value);
  if (encoding === "hex") return buf.toString("hex");
  if (encoding === "base64") return buf.toString("base64");
  if (encoding === "base64url") return buf.toString("base64url");
  if (encoding === "latin1") return buf.toString("latin1");
  if (encoding === "binary") return buf.toString("binary");
  if (encoding === "ascii") return buf.toString("ascii");
  return value;
}

// The effective user, from the password database; its strings are empty when it has no entry.
export function userInfo(): UserInfo;
export function userInfo(options: { encoding: "buffer" }): UserInfoBuffer;
export function userInfo(options: { encoding?: "utf8" | "utf-8" }): UserInfo;
export function userInfo(options?: {
  encoding?: string;
}): UserInfo | UserInfoBuffer;
export function userInfo(options?: {
  encoding?: string;
}): UserInfo | UserInfoBuffer {
  let ids: i64[] = [0, 0];
  const username = unsafe { fromCString(fsh_rt_os_user(0, mutPtrOf(ids[0]))) };
  const homedir = unsafe { fromCString(fsh_rt_os_user(1, mutPtrOf(ids[0]))) };
  const shell = unsafe { fromCString(fsh_rt_os_user(2, mutPtrOf(ids[0]))) };
  const enc = options !== undefined ? options.encoding : undefined;
  if (enc === "buffer") {
    return {
      uid: ids[0],
      gid: ids[1],
      username: Buffer.from(username),
      homedir: Buffer.from(homedir),
      shell: Buffer.from(shell),
    };
  }
  if (enc !== undefined && enc !== "utf8" && enc !== "utf-8") {
    return {
      uid: ids[0],
      gid: ids[1],
      username: encodeUserField(username, enc),
      homedir: encodeUserField(homedir, enc),
      shell: encodeUserField(shell, enc),
    };
  }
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


export type NetworkInterfaceInfo = {
  address: string;
  netmask: string;
  family: "IPv4" | "IPv6";
  mac: string;
  internal: boolean;
  cidr: string | null;
  scopeid?: i64;
};

const HEX_DIGITS = "0123456789abcdef";

function hexByte(b: u8): string {
  const n = b as i64;
  return HEX_DIGITS.slice(n >> 4, (n >> 4) + 1) + HEX_DIGITS.slice(n & 15, (n & 15) + 1);
}

function readMacAddress(addr: Ptr<u8>, isDarwin: boolean): string | undefined {
  let offset: i64 = 0;
  if (isDarwin) {
    // struct sockaddr_dl: sdl_len at 0, sdl_nlen at 5, sdl_alen at 6, sdl_data at 8.
    const sdlLen = unsafe { addr.offset(0).read() } as i64;
    const nlen = unsafe { addr.offset(5).read() } as i64;
    const alen = unsafe { addr.offset(6).read() } as i64;
    if (alen !== 6) return undefined;
    if (8 + nlen + 6 > sdlLen) return "00:00:00:00:00:00";
    offset = 8 + nlen;
  } else {
    // struct sockaddr_ll: sll_halen at 11, sll_addr at 12.
    const halen = unsafe { addr.offset(11).read() } as i64;
    if (halen !== 6) return undefined;
    offset = 12;
  }
  let parts: string[] = [];
  for (let i: i64 = 0; i < 6; i++) {
    parts.push(hexByte(unsafe { addr.offset(offset + i).read() }));
  }
  return parts.join(":");
}

function maskPrefixLength(bytes: Ref<u8[]>): i64 {
  let count: i64 = 0;
  let sawZero = false;
  for (let i: usize = 0; i < bytes.length; i++) {
    const b = bytes[i]! as i64;
    for (let bit: i64 = 7; bit >= 0; bit--) {
      const one = ((b >> bit) & 1) !== 0;
      if (one) {
        if (sawZero) return -1;
        count++;
      } else {
        sawZero = true;
      }
    }
  }
  return count;
}

function formatIpAddr(af: i32, src: Ptr<u8>): string {
  let dst: u8[] = new Array(64).fill(0 as u8);
  const res = unsafe { inet_ntop(af, src, mutPtrOf(dst[0]), 64 as u32) };
  if (unsafe { res.isNull() }) return "";
  return unsafe { fromCString(ptrOf(dst[0])) };
}

function readSockaddrFamily(addr: Ptr<u8>, isDarwin: boolean): i32 {
  if (isDarwin) {
    return unsafe { addr.offset(1).read() } as i32;
  }
  return unsafe { (addr as Ptr<u16>).read() } as i32;
}

// Network interfaces that have been assigned an IPv4 or IPv6 address.
export function networkInterfaces(): Record<string, NetworkInterfaceInfo[]> {
  let headSlot: u64[] = [0 as u64];
  if (unsafe { getifaddrs(mutPtrOf(headSlot[0]) as MutPtr<Ptr<u8>>) } !== (0 as i32)) {
    return {};
  }
  const head = unsafe { (ptrOf(headSlot[0]) as Ptr<Ptr<u8>>).read() };
  if (unsafe { head.isNull() }) return {};

  const isDarwin = platform() === "darwin";
  const afInet: i32 = 2 as i32;
  const afInet6: i32 = (isDarwin ? 30 : 10) as i32;
  const afLink: i32 = (isDarwin ? 18 : 17) as i32;
  const iffUp: u32 = 1 as u32;
  const iffLoopback: u32 = 8 as u32;
  const iffRunning: u32 = 64 as u32;

  let result: Record<string, NetworkInterfaceInfo[]> = {};
  try {
    let macs = new Map<string, string>();
    // First pass: collect link-layer MAC addresses keyed by interface name.
    let cur = head;
    while (unsafe { !cur.isNull() }) {
      const next = unsafe { (cur as Ptr<Ptr<u8>>).read() };
      const namePtr = unsafe { (cur.offset(8) as Ptr<Ptr<u8>>).read() };
      const flags = unsafe { (cur.offset(16) as Ptr<u32>).read() };
      const addrPtr = unsafe { (cur.offset(24) as Ptr<Ptr<u8>>).read() };
      if (
        unsafe { !namePtr.isNull() && !addrPtr.isNull() } &&
        (flags & iffUp) !== (0 as u32) &&
        (flags & iffRunning) !== (0 as u32)
      ) {
        if (readSockaddrFamily(addrPtr, isDarwin) === afLink) {
          const mac = readMacAddress(addrPtr, isDarwin);
          if (mac !== undefined) {
            macs.set(unsafe { fromCString(namePtr) }, mac);
          }
        }
      }
      cur = next;
    }

    // Second pass: collect IPv4 and IPv6 addresses.
    cur = head;
    while (unsafe { !cur.isNull() }) {
      const next = unsafe { (cur as Ptr<Ptr<u8>>).read() };
      const namePtr = unsafe { (cur.offset(8) as Ptr<Ptr<u8>>).read() };
      const flags = unsafe { (cur.offset(16) as Ptr<u32>).read() };
      const addrPtr = unsafe { (cur.offset(24) as Ptr<Ptr<u8>>).read() };
      const netmaskPtr = unsafe { (cur.offset(32) as Ptr<Ptr<u8>>).read() };
      if (
        unsafe { !namePtr.isNull() && !addrPtr.isNull() } &&
        (flags & iffUp) !== (0 as u32) &&
        (flags & iffRunning) !== (0 as u32)
      ) {
        const family = readSockaddrFamily(addrPtr, isDarwin);
        if (family === afInet || family === afInet6) {
          const name = unsafe { fromCString(namePtr) };
          const internal = (flags & iffLoopback) !== (0 as u32);
          const mac = macs.get(name) ?? "00:00:00:00:00:00";

          if (family === afInet) {
            const address = formatIpAddr(afInet, unsafe { addrPtr.offset(4) });
            let netmask = "";
            let cidr: string | null = null;
            if (unsafe { !netmaskPtr.isNull() }) {
              netmask = formatIpAddr(afInet, unsafe { netmaskPtr.offset(4) });
              let maskBytes: u8[] = [];
              for (let i: i64 = 0; i < 4; i++) {
                maskBytes.push(unsafe { netmaskPtr.offset(4 + i).read() });
              }
              const prefix = maskPrefixLength(maskBytes);
              if (prefix >= 0 && address !== "") {
                cidr = `${address}/${prefix}`;
              }
            }
            const entry: NetworkInterfaceInfo = {
              address,
              netmask,
              family: "IPv4",
              mac,
              internal,
              cidr,
            };
            let list = result[name];
            if (list === undefined) {
              result[name] = [entry];
            } else {
              list.push(entry);
            }
          } else {
            let addrBytes: u8[] = [];
            for (let i: i64 = 0; i < 16; i++) {
              addrBytes.push(unsafe { addrPtr.offset(8 + i).read() });
            }
            let scopeid = unsafe { (addrPtr.offset(24) as Ptr<u32>).read() } as i64;
            if (isDarwin) {
              // Strip macOS KAME embedded scope ID from link-local IPv6 addresses.
              const isLinkLocal =
                addrBytes[0]! === (0xfe as u8) &&
                ((addrBytes[1]! as i64) & 0xc0) === 0x80;
              const isMcLinkLocal =
                addrBytes[0]! === (0xff as u8) &&
                (((addrBytes[1]! as i64) & 0x0f) === 0x01 ||
                  ((addrBytes[1]! as i64) & 0x0f) === 0x02);
              if (
                (isLinkLocal || isMcLinkLocal) &&
                (addrBytes[2]! !== (0 as u8) || addrBytes[3]! !== (0 as u8))
              ) {
                if (scopeid === 0) {
                  scopeid =
                    ((addrBytes[2]! as i64) << 8) | (addrBytes[3]! as i64);
                }
                addrBytes[2] = 0 as u8;
                addrBytes[3] = 0 as u8;
              }
            }
            const address = formatIpAddr(afInet6, unsafe { ptrOf(addrBytes[0]) });
            let netmask = "";
            let cidr: string | null = null;
            if (unsafe { !netmaskPtr.isNull() }) {
              netmask = formatIpAddr(afInet6, unsafe { netmaskPtr.offset(8) });
              let maskBytes: u8[] = [];
              for (let i: i64 = 0; i < 16; i++) {
                maskBytes.push(unsafe { netmaskPtr.offset(8 + i).read() });
              }
              const prefix = maskPrefixLength(maskBytes);
              if (prefix >= 0 && address !== "") {
                cidr = `${address}/${prefix}`;
              }
            }
            const entry: NetworkInterfaceInfo = {
              address,
              netmask,
              family: "IPv6",
              mac,
              internal,
              cidr,
              scopeid,
            };
            let list = result[name];
            if (list === undefined) {
              result[name] = [entry];
            } else {
              list.push(entry);
            }
          }
        }
      }
      cur = next;
    }
  } finally {
    unsafe {
      freeifaddrs(head);
    }
  }
  return result;
}

function errnoCode(err: i64, fallback: string): string {
  for (let i: i64 = 0; unsafe { !fsh_rt_errno_name(i).isNull() }; i++) {
    if (unsafe { fsh_rt_errno_number(i) } === err) {
      return unsafe { fromCString(fsh_rt_errno_name(i)) };
    }
  }
  return fallback;
}

function priorityIoError(syscall: string): IoError {
  let code: u8[] = new Array(32).fill(0 as u8);
  let text: u8[] = new Array(200).fill(0 as u8);
  const err = unsafe {
    fsh_rt_last_error(mutPtrOf(code[0]), 32, mutPtrOf(text[0]), 200)
  };
  const name = errnoCode(err, unsafe { fromCString(ptrOf(code[0])) });
  const msg = unsafe { fromCString(ptrOf(text[0])) };
  let e = new IoError(`${name}: ${msg}, ${syscall}`);
  e.code = name;
  e.syscall = syscall;
  return e;
}

// Scheduling priority for `pid` (0 for the current process), in -20..19.
export function getPriority(pid: i64 = 0): i64 throws IoError | RangeError {
  if (pid < -2147483648 || pid > 2147483647) {
    throw new RangeError(
      `The value of "pid" is out of range. It must be >= -2147483648 and <= 2147483647. Received ${pid}`,
    );
  }
  // Set errno to EBADF before getpriority so a legitimate -1 return can be distinguished
  // from an error (getpriority never sets EBADF).
  unsafe {
    isatty(-1 as i32);
  }
  const prio = unsafe { getpriority(0 as i32, pid as u32) };
  unsafe {
    fsh_rt_errno_keep();
  }
  if (prio === (-1 as i32)) {
    let code: u8[] = new Array(32).fill(0 as u8);
    let text: u8[] = new Array(200).fill(0 as u8);
    const err = unsafe {
      fsh_rt_last_error(mutPtrOf(code[0]), 32, mutPtrOf(text[0]), 200)
    };
    const name = errnoCode(err, unsafe { fromCString(ptrOf(code[0])) });
    if (err !== 0 && name !== "EBADF") {
      const msg = unsafe { fromCString(ptrOf(text[0])) };
      let e = new IoError(`${name}: ${msg}, getpriority`);
      e.code = name;
      e.syscall = "getpriority";
      throw e;
    }
  }
  return prio as i64;
}

// Set scheduling priority for a process. With one argument, sets the current process's
// priority; with two arguments, sets `pid`'s priority. Priority must be in -20..19.
export function setPriority(
  pidOrPriority: i64,
  priority?: i64,
): void throws IoError | RangeError {
  const pid = priority === undefined ? 0 : pidOrPriority;
  const prio = priority === undefined ? pidOrPriority : priority;
  if (pid < -2147483648 || pid > 2147483647) {
    throw new RangeError(
      `The value of "pid" is out of range. It must be >= -2147483648 and <= 2147483647. Received ${pid}`,
    );
  }
  if (prio < -20 || prio > 19) {
    throw new RangeError(
      `The value of "priority" is out of range. It must be >= -20 and <= 19. Received ${prio}`,
    );
  }
  const rc = unsafe { setpriority(0 as i32, pid as u32, prio as i32) };
  unsafe {
    fsh_rt_errno_keep();
  }
  if (rc !== (0 as i32)) {
    throw priorityIoError("setpriority");
  }
}
