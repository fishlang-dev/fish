export class Stats {
  size: i64;
  mode: i64;
  mtimeMs: f64;
  atimeMs: f64;
  ctimeMs: f64;
  birthtimeMs: f64;
  kind: i64;
  nlink: i64;
  dev: u64;
  ino: u64;
  uid: i64;
  gid: i64;
  // The numbers and times in the order the runtime's stat fills them.
  constructor(numbers: Ref<i64[]>, times: Ref<f64[]>) {
    this.size = numbers[0];
    this.mode = numbers[1];
    this.kind = numbers[2];
    this.nlink = numbers[3];
    this.dev = numbers[4] as u64;
    this.ino = numbers[5] as u64;
    this.uid = numbers[6];
    this.gid = numbers[7];
    this.mtimeMs = times[0];
    this.atimeMs = times[1];
    this.ctimeMs = times[2];
    this.birthtimeMs = times[3];
  }
  // Math.round, halves toward +Infinity, written out since a program may declare its own Math.
  get mtime(): Date {
    const half = this.mtimeMs + 0.5;
    const whole = half as i64;
    return new Date((whole as f64) > half ? whole - 1 : whole);
  }
  isFile(): boolean {
    return this.kind === 1;
  }
  isDirectory(): boolean {
    return this.kind === 2;
  }
  isSymbolicLink(): boolean {
    return this.kind === 3;
  }
}

// An entry readdir gives with withFileTypes: its name, the directory read, and its own kind, a
// link's rather than its target's.
export class Dirent {
  name: string;
  parentPath: string;
  path: string;
  kind: i64;
  constructor(name: string, parentPath: string, kind: i64) {
    this.name = name;
    this.parentPath = parentPath;
    this.path = parentPath;
    this.kind = kind;
  }
  isFile(): boolean {
    return this.kind === 1;
  }
  isDirectory(): boolean {
    return this.kind === 2;
  }
  isSymbolicLink(): boolean {
    return this.kind === 3;
  }
}

// A directory's entries, and with recursive those of every directory below it, breadth first as
// Node walks them, never into a link to a directory. Each entry's parentPath is the directory it
// was read from.
@blocking
function direntsIn(path: string, recursive: boolean): Dirent[] throws IoError {
  let entries: Dirent[] = [];
  let dirs: string[] = [path];
  let next: usize = 0;
  while (next < dirs.length) {
    const dir = dirs[next]!.clone();
    next++;
    for (const name of dirRead(dir)) {
      // An entry removed since the directory was read has no kind, as one of an unknown type has none.
      let kind: i64 = 0;
      try {
        kind = pathStat(dir + "/" + name, false)[3];
      } catch {}
      if (recursive && kind === 2) dirs.push(dir + "/" + name);
      entries.push(new Dirent(name, dir, kind));
    }
  }
  return entries;
}

// A directory's names, and with recursive the paths below it relative to it, as Node gives them.
@blocking
function namesIn(path: string, recursive: boolean): string[] throws IoError {
  if (!recursive) return dirRead(path);
  let names: string[] = [];
  for (const e of direntsIn(path, true))
    names.push(
      e.parentPath === path
        ? e.name
        : e.parentPath.slice((path.length as i64) + 1) + "/" + e.name,
    );
  return names;
}

declare function fsh_rt_errno_words(
  number: i64,
  code: MutPtr<u8>,
  codeSize: i64,
  text: MutPtr<u8>,
  textSize: i64,
): void;
declare function fsh_rt_fd_flags(flags: Ptr<u8>): i64;
declare function fsh_rt_fd_open(path: Ptr<u8>, flags: i64, mode: i64): i64;
declare function fsh_rt_fd_read(
  fd: i64,
  at: MutPtr<u8>,
  length: i64,
  position: i64,
): i64;
declare function fsh_rt_fd_write(
  fd: i64,
  at: Ptr<u8>,
  length: i64,
  position: i64,
): i64;
declare function fsh_rt_fd_stat(
  fd: i64,
  out: MutPtr<i64>,
  times: MutPtr<f64>,
): i64;
declare function fsh_rt_path_stat(
  path: Ptr<u8>,
  follow: i64,
  out: MutPtr<i64>,
  times: MutPtr<f64>,
): i64;
declare function fsh_rt_fd_open_flag(which: i64): i64;
declare function fsh_rt_fd_call(which: i64, fd: i64, value: i64): i64;

// A failed descriptor call's IoError, from the -errno the runtime gave: its code and words,
// naming the path only for open.
function failed(result: i64, syscall: string, path: string | null): IoError {
  let code: u8[] = new Array(32).fill(0 as u8);
  let text: u8[] = new Array(200).fill(0 as u8);
  unsafe {
    fsh_rt_errno_words(-result, mutPtrOf(code[0]), 32, mutPtrOf(text[0]), 200);
  }
  const name = unsafe { fromCString(ptrOf(code[0])) };
  let e = new IoError(
    name +
      ": " +
      unsafe { fromCString(ptrOf(text[0])) } +
      ", " +
      syscall +
      (path === null ? "" : " '" + path + "'"),
  );
  e.code = name;
  e.syscall = syscall;
  e.path = path;
  return e;
}

// The RangeError for a number outside what a call takes, the number grouped by threes past
// 2^32.
// Some checks write it plainly, as given by plain.
function outOfRange(
  name: string,
  range: string,
  n: i64,
  plain: boolean = false,
): IoError {
  let shown = String(n);
  if (!plain && (n > 4294967296 || n < -4294967296)) {
    const start = n < 0 ? 1 : 0;
    let grouped = "";
    let i = shown.length as i64;
    for (; i >= start + 4; i -= 3)
      grouped = "_" + shown.slice(i - 3, i) + grouped;
    shown = shown.slice(0, i) + grouped;
  }
  let e = new IoError(
    'The value of "' +
      name +
      '" is out of range. It must be ' +
      range +
      ". Received " +
      shown,
  );
  e.code = "ERR_OUT_OF_RANGE";
  return e;
}

function invalid(message: string): IoError {
  let e = new IoError(message);
  e.code = "ERR_INVALID_ARG_VALUE";
  return e;
}

const SAFE = 9007199254740991;

function checkFd(fd: i64, plain: boolean = true): void throws IoError {
  if (fd < 0 || fd > 2147483647)
    throw outOfRange("fd", ">= 0 && <= 2147483647", fd, plain);
}

function checkMode(mode: i64): void throws IoError {
  if (mode < 0 || mode > 4294967295)
    throw outOfRange("mode", ">= 0 && <= 4294967295", mode);
}

// Node's string flags, as "r" or "wx+", or a number given to open as it is.
function checkPath(path: string): void throws IoError {
  if (path.includes("\0"))
    throw invalid(
      "The argument 'path' must be a string, Uint8Array, or URL without null bytes. Received '" +
        path.replaceAll("\0", "\\x00") +
        "'",
    );
}

@blocking
export function openSync(
  path: string,
  flags: string | i64 = "r",
  mode: i64 = 0o666,
): i64 throws IoError {
  checkPath(path);
  let bits = 0;
  if (typeof flags === "string") {
    bits = flags.includes("\0")
      ? -1
      : unsafe { fsh_rt_fd_flags(cString(flags)) };
    if (bits < 0)
      throw invalid(
        "The argument 'flags' is invalid. Received '" + flags + "'",
      );
  } else {
    bits = flags;
  }
  checkMode(mode);
  const fd = unsafe { fsh_rt_fd_open(cString(path), bits, mode) };
  if (fd < 0) throw failed(fd, "open", path);
  return fd;
}

@blocking
export function closeSync(fd: i64): void throws IoError {
  checkFd(fd);
  const r = unsafe { fsh_rt_fd_call(3, fd, 0) };
  if (r < 0) throw failed(r, "close", null);
}

// What's read lands at offset; a null or -1 position reads from the file's own, which moves.
export function readSync(fd: i64, buffer: Mut<u8[]>): i64 throws IoError;
export function readSync(
  fd: i64,
  buffer: Mut<u8[]>,
  offset: i64,
  length: i64,
  position?: i64 | null,
): i64 throws IoError;
@blocking
export function readSync(
  fd: i64,
  buffer: Mut<u8[]>,
  offset: i64 = 0,
  length?: i64,
  position?: i64 | null,
): i64 throws IoError {
  checkFd(fd, false);
  // length |= 0, which FileHandle's read doesn't do.
  const n = (length ?? (buffer.length as i64) - offset) as i32 as i64;
  return readInto(fd, buffer, offset, n, position ?? -1);
}

// A read's checks, offset, buffer, length then position; false when it asks for nothing.
function readable(
  size: i64,
  offset: i64,
  n: i64,
  position: i64,
): boolean throws IoError {
  if (offset < 0 || offset > SAFE)
    throw outOfRange("offset", ">= 0 && <= 9007199254740991", offset);
  if (n === 0) return false;
  if (size === 0)
    throw invalid(
      "The argument 'buffer' is empty and cannot be written. Received Uint8Array(0) []",
    );
  if (n < 0) throw outOfRange("length", ">= 0", n);
  if (offset > size) throw outOfRange("offset", "<= " + String(size), offset);
  if (n > size - offset)
    throw outOfRange("length", "<= " + String(size - offset), n);
  if (position < -1 || position > SAFE)
    throw outOfRange("position", ">= -1 && <= 9007199254740991", position);
  return true;
}

function readInto(
  fd: i64,
  buffer: Mut<u8[]>,
  offset: i64,
  n: i64,
  position: i64,
): i64 throws IoError {
  if (!readable(buffer.length as i64, offset, n, position)) return 0;
  const got = unsafe {
    fsh_rt_fd_read(fd, mutPtrOf(buffer[offset as usize]), n, position)
  };
  if (got < 0) throw failed(got, "read", null);
  return got;
}

// A write of length bytes from offset, or of a string's UTF-8; a negative or missing position
// writes at the file's own.
export function writeSync(
  fd: i64,
  buffer: Ref<u8[]>,
  offset?: i64 | null,
  length?: i64 | null,
  position?: i64 | null,
): i64 throws IoError;
export function writeSync(
  fd: i64,
  text: string,
  position?: i64 | null,
  encoding?: "utf8" | "utf-8",
): i64 throws IoError;
@blocking
export function writeSync(
  fd: i64,
  data: Ref<string | u8[]>,
  second?: i64 | null,
  third?: i64 | "utf8" | "utf-8" | null,
  position?: i64 | null,
): i64 throws IoError {
  checkFd(fd, false);
  if (typeof data === "string") {
    const bytes = new TextEncoder().encode(data);
    return written(fd, bytes, 0, bytes.length as i64, second ?? -1);
  }
  const size = data.length as i64;
  const offset = second ?? 0;
  if (offset < 0 || offset > SAFE)
    throw outOfRange("offset", ">= 0 && <= 9007199254740991", offset);
  const n = typeof third === "number" ? third : size - offset;
  if (offset > size) throw outOfRange("offset", "<= " + String(size), offset);
  if (n > size - offset)
    throw outOfRange("length", "<= " + String(size - offset), n);
  if (n < 0) throw outOfRange("length", ">= 0", n);
  return written(fd, data, offset, n, position ?? -1);
}

function written(
  fd: i64,
  bytes: Ref<u8[]>,
  offset: i64,
  n: i64,
  position: i64,
): i64 throws IoError {
  // A pointer for an empty write, which still reaches the system.
  const none: u8[] = [0];
  const r = unsafe {
    fsh_rt_fd_write(
      fd,
      n === 0 ? ptrOf(none[0]) : ptrOf(bytes[offset as usize]),
      n,
      position,
    )
  };
  if (r < 0) throw failed(r, "write", null);
  return r;
}

@blocking
export function fstatSync(fd: i64): Stats throws IoError {
  checkFd(fd);
  let out: i64[] = new Array(8).fill(0);
  let times: f64[] = new Array(4).fill(0.0);
  const r = unsafe { fsh_rt_fd_stat(fd, mutPtrOf(out[0]), mutPtrOf(times[0])) };
  if (r < 0) throw failed(r, "fstat", null);
  return new Stats(out, times);
}

// A path's Stats, or undefined when it doesn't exist and throwIfNoEntry is false.
function pathStats(
  path: string,
  follow: boolean,
  throwIfNoEntry: boolean,
): Stats | undefined throws IoError {
  checkPath(path);
  let out: i64[] = new Array(8).fill(0);
  let times: f64[] = new Array(4).fill(0.0);
  const r = unsafe {
    fsh_rt_path_stat(
      cString(path),
      follow ? 1 : 0,
      mutPtrOf(out[0]),
      mutPtrOf(times[0]),
    )
  };
  if (r < 0) {
    const e = failed(r, follow ? "stat" : "lstat", path);
    if (!throwIfNoEntry && (e.code === "ENOENT" || e.code === "ENOTDIR"))
      return undefined;
    throw e;
  }
  return new Stats(out, times);
}

// The open flags are the host's, which differ between macOS and Linux, so they are read from
// the runtime when used rather than computed while compiling.
class FsConstants {
  F_OK: i64 = 0;
  R_OK: i64 = 4;
  W_OK: i64 = 2;
  X_OK: i64 = 1;
  COPYFILE_EXCL: i64 = 1;
  COPYFILE_FICLONE: i64 = 2;
  COPYFILE_FICLONE_FORCE: i64 = 4;
  get O_RDONLY(): i64 {
    return unsafe { fsh_rt_fd_open_flag(0) };
  }
  get O_WRONLY(): i64 {
    return unsafe { fsh_rt_fd_open_flag(1) };
  }
  get O_RDWR(): i64 {
    return unsafe { fsh_rt_fd_open_flag(2) };
  }
  get O_CREAT(): i64 {
    return unsafe { fsh_rt_fd_open_flag(3) };
  }
  get O_EXCL(): i64 {
    return unsafe { fsh_rt_fd_open_flag(4) };
  }
  get O_TRUNC(): i64 {
    return unsafe { fsh_rt_fd_open_flag(5) };
  }
  get O_APPEND(): i64 {
    return unsafe { fsh_rt_fd_open_flag(6) };
  }
  get O_NOFOLLOW(): i64 {
    return unsafe { fsh_rt_fd_open_flag(7) };
  }
  get O_SYNC(): i64 {
    return unsafe { fsh_rt_fd_open_flag(8) };
  }
}

// A negative length truncates to nothing.
@blocking
export function ftruncateSync(fd: i64, len: i64 = 0): void throws IoError {
  if (len < -SAFE || len > SAFE)
    throw outOfRange("len", ">= -9007199254740991 && <= 9007199254740991", len);
  checkFd(fd);
  const r = unsafe { fsh_rt_fd_call(0, fd, len < 0 ? 0 : len) };
  if (r < 0) throw failed(r, "ftruncate", null);
}

@blocking
export function fchmodSync(fd: i64, mode: i64): void throws IoError {
  checkMode(mode);
  checkFd(fd);
  const r = unsafe { fsh_rt_fd_call(1, fd, mode) };
  if (r < 0) throw failed(r, "fchmod", null);
}

@blocking
export function fsyncSync(fd: i64): void throws IoError {
  checkFd(fd);
  const r = unsafe { fsh_rt_fd_call(2, fd, 0) };
  if (r < 0) throw failed(r, "fsync", null);
}

@blocking
export function fdatasyncSync(fd: i64): void throws IoError {
  checkFd(fd);
  const r = unsafe { fsh_rt_fd_call(4, fd, 0) };
  if (r < 0) throw failed(r, "fdatasync", null);
}
