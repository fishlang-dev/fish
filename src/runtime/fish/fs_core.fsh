// Pure-Fish POSIX filesystem runtime core.
//
// Platform-specific struct stat / struct dirent layouts and O_* open flags are
// selected at comptime from `std:build` (`target.os` and `target.arch`).
// All file descriptors and directory streams are closed deterministically.
import { target } from "std:build";

declare function openat(
  dirfd: i32,
  path: Ptr<u8>,
  oflag: i32,
  ...args: CVarArgs
): i32;
declare function read(fd: i32, buf: MutPtr<u8>, count: i64): i64;
declare function write(fd: i32, buf: Ptr<u8>, count: usize): isize;
declare function close(fd: i32): i32;
declare function stat(path: Ptr<u8>, buf: MutPtr<u8>): i32;
declare function fstat(fd: i32, buf: MutPtr<u8>): i32;
declare function mkdir(path: Ptr<u8>, mode: i32): i32;
declare function unlink(path: Ptr<u8>): i32;
declare function rmdir(path: Ptr<u8>): i32;
declare function rename(oldPath: Ptr<u8>, newPath: Ptr<u8>): i32;
declare function opendir(path: Ptr<u8>): Ptr<u8>;
declare function readdir(dirp: Ptr<u8>): Ptr<u8>;
declare function closedir(dirp: Ptr<u8>): i32;
declare function realpath(path: Ptr<u8>, resolved: MutPtr<u8>): Ptr<u8>;
declare function getcwd(buf: MutPtr<u8>, size: usize): Ptr<u8>;
declare function __error(): MutPtr<i32>;
declare function __errno_location(): MutPtr<i32>;

const POSIX_EINTR: i32 = 4;

function fsLastErrno(): i32 {
  if (comptime target.os === "macos") {
    return unsafe { __error().read() };
  } else {
    return unsafe { __errno_location().read() };
  }
}

// ============================================================================
// Portable Open Flags and Mode Constants
// ============================================================================

export const FS_O_RDONLY: i32 = 0;
export const FS_O_WRONLY: i32 = 1;
export const FS_O_RDWR: i32 = 2;
export const FS_O_CREAT: i32 = 4;
export const FS_O_TRUNC: i32 = 8;
export const FS_O_APPEND: i32 = 16;
export const FS_O_EXCL: i32 = 32;

export const FS_S_IFMT: u32 = 0o170000;
export const FS_S_IFDIR: u32 = 0o040000;
export const FS_S_IFREG: u32 = 0o100000;
export const FS_S_IFLNK: u32 = 0o120000;

export const FS_PATH_MAX: usize = 4096;
export const FS_MAX_IO_CHUNK: usize = 65536;
export const FS_MAX_READ_FILE: usize = 64 * 1024 * 1024;

export type FsStat = {
  dev: u64;
  ino: u64;
  mode: u32;
  nlink: u64;
  uid: u32;
  gid: u32;
  size: i64;
  atimeSec: i64;
  mtimeSec: i64;
  ctimeSec: i64;
  isFile: boolean;
  isDir: boolean;
};

export type FsDirEntry = {
  name: string;
  ino: u64;
  dType: u8;
};

// ============================================================================
// Comptime OS ABI Constants (O_* flags, struct stat, struct dirent)
// ============================================================================

function osAtFdcwd(): i32 {
  if (comptime target.os === "macos") {
    return -2;
  } else {
    return -100;
  }
}

export function osOpenFlags(portableFlags: i32): i32 {
  const access = portableFlags & 3;
  let out: i32 = access;
  if (comptime target.os === "macos") {
    if ((portableFlags & FS_O_CREAT) !== 0) out = out | 0x0200;
    if ((portableFlags & FS_O_TRUNC) !== 0) out = out | 0x0400;
    if ((portableFlags & FS_O_APPEND) !== 0) out = out | 0x0008;
    if ((portableFlags & FS_O_EXCL) !== 0) out = out | 0x0800;
    out = out | 0x01000000; // O_CLOEXEC
  } else {
    if ((portableFlags & FS_O_CREAT) !== 0) out = out | 0x0040;
    if ((portableFlags & FS_O_TRUNC) !== 0) out = out | 0x0200;
    if ((portableFlags & FS_O_APPEND) !== 0) out = out | 0x0400;
    if ((portableFlags & FS_O_EXCL) !== 0) out = out | 0x0080;
    out = out | 0x80000; // O_CLOEXEC
  }
  return out;
}

export function osStatBufSize(): usize {
  if (comptime target.os === "macos" && target.arch === "x86_64") {
    return 120;
  } else if (comptime target.os === "macos") {
    return 144;
  } else if (comptime target.arch === "aarch64") {
    return 128;
  } else {
    return 144;
  }
}

function readU16LE(buf: Ref<u8[]>, off: usize): u16 {
  const b0 = buf[off]! as u16;
  const b1 = buf[off + 1]! as u16;
  return b0 | (b1 << 8);
}

function readU32LE(buf: Ref<u8[]>, off: usize): u32 {
  const b0 = buf[off]! as u32;
  const b1 = buf[off + 1]! as u32;
  const b2 = buf[off + 2]! as u32;
  const b3 = buf[off + 3]! as u32;
  return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
}

function readU64LE(buf: Ref<u8[]>, off: usize): u64 {
  const b0 = buf[off]! as u64;
  const b1 = buf[off + 1]! as u64;
  const b2 = buf[off + 2]! as u64;
  const b3 = buf[off + 3]! as u64;
  const b4 = buf[off + 4]! as u64;
  const b5 = buf[off + 5]! as u64;
  const b6 = buf[off + 6]! as u64;
  const b7 = buf[off + 7]! as u64;
  return (
    b0 |
    (b1 << 8) |
    (b2 << 16) |
    (b3 << 24) |
    (b4 << 32) |
    (b5 << 40) |
    (b6 << 48) |
    (b7 << 56)
  );
}

function readI64LE(buf: Ref<u8[]>, off: usize): i64 {
  return readU64LE(buf, off) as i64;
}

export function unpackStat(buf: Ref<u8[]>): FsStat {
  if (comptime target.os === "macos" && target.arch === "x86_64") {
    // macOS x86_64 legacy 32-bit-inode `struct stat` (120 bytes) for unversioned `stat`/`fstat`.
    const dev = readU32LE(buf, 0) as u64;
    const ino = readU32LE(buf, 4) as u64;
    const mode = readU16LE(buf, 8) as u32;
    const nlink = readU16LE(buf, 10) as u64;
    const uid = readU32LE(buf, 12);
    const gid = readU32LE(buf, 16);
    const atimeSec = readI64LE(buf, 24);
    const mtimeSec = readI64LE(buf, 40);
    const ctimeSec = readI64LE(buf, 56);
    const size = readI64LE(buf, 72);
    const kind = mode & FS_S_IFMT;
    return {
      dev,
      ino,
      mode,
      nlink,
      uid,
      gid,
      size,
      atimeSec,
      mtimeSec,
      ctimeSec,
      isFile: kind === FS_S_IFREG,
      isDir: kind === FS_S_IFDIR,
    };
  } else if (comptime target.os === "macos") {
    const dev = readU32LE(buf, 0) as u64;
    const mode = readU16LE(buf, 4) as u32;
    const nlink = readU16LE(buf, 6) as u64;
    const ino = readU64LE(buf, 8);
    const uid = readU32LE(buf, 16);
    const gid = readU32LE(buf, 20);
    const atimeSec = readI64LE(buf, 32);
    const mtimeSec = readI64LE(buf, 48);
    const ctimeSec = readI64LE(buf, 64);
    const size = readI64LE(buf, 96);
    const kind = mode & FS_S_IFMT;
    return {
      dev,
      ino,
      mode,
      nlink,
      uid,
      gid,
      size,
      atimeSec,
      mtimeSec,
      ctimeSec,
      isFile: kind === FS_S_IFREG,
      isDir: kind === FS_S_IFDIR,
    };
  } else if (comptime target.arch === "aarch64") {
    const dev = readU64LE(buf, 0);
    const ino = readU64LE(buf, 8);
    const mode = readU32LE(buf, 16);
    const nlink = readU32LE(buf, 20) as u64;
    const uid = readU32LE(buf, 24);
    const gid = readU32LE(buf, 28);
    const size = readI64LE(buf, 48);
    const atimeSec = readI64LE(buf, 72);
    const mtimeSec = readI64LE(buf, 88);
    const ctimeSec = readI64LE(buf, 104);
    const kind = mode & FS_S_IFMT;
    return {
      dev,
      ino,
      mode,
      nlink,
      uid,
      gid,
      size,
      atimeSec,
      mtimeSec,
      ctimeSec,
      isFile: kind === FS_S_IFREG,
      isDir: kind === FS_S_IFDIR,
    };
  } else {
    const dev = readU64LE(buf, 0);
    const ino = readU64LE(buf, 8);
    const nlink = readU64LE(buf, 16);
    const mode = readU32LE(buf, 24);
    const uid = readU32LE(buf, 28);
    const gid = readU32LE(buf, 32);
    const size = readI64LE(buf, 48);
    const atimeSec = readI64LE(buf, 72);
    const mtimeSec = readI64LE(buf, 88);
    const ctimeSec = readI64LE(buf, 104);
    const kind = mode & FS_S_IFMT;
    return {
      dev,
      ino,
      mode,
      nlink,
      uid,
      gid,
      size,
      atimeSec,
      mtimeSec,
      ctimeSec,
      isFile: kind === FS_S_IFREG,
      isDir: kind === FS_S_IFDIR,
    };
  }
}

// ============================================================================
// Safe C-String Helpers
// ============================================================================

export function pathToCBytes(path: string): u8[] | undefined {
  if (path.length === 0) return undefined;
  const encoded = new TextEncoder().encode(path);
  for (let i: usize = 0; i < encoded.length; i += 1) {
    if (encoded[i]! === (0 as u8)) return undefined;
  }
  let out: u8[] = new Array<u8>(encoded.length + 1).fill(0 as u8);
  for (let i: usize = 0; i < encoded.length; i += 1) {
    out[i] = encoded[i]!;
  }
  out[encoded.length] = 0 as u8;
  return out;
}

function cStringPtrToString(p: Ptr<u8>, maxLen: usize): string {
  let bytes: u8[] = [];
  for (let i: usize = 0; i < maxLen; i += 1) {
    const b = unsafe { p.offset(i as i64).read() };
    if (b === (0 as u8)) break;
    bytes.push(b);
  }
  return new TextDecoder().decode(bytes);
}

function cStringLen(p: Ptr<u8>, maxLen: usize): usize {
  let n: usize = 0;
  while (n < maxLen) {
    const b = unsafe { p.offset(n as i64).read() };
    if (b === (0 as u8)) break;
    n += 1;
  }
  return n;
}

// ============================================================================
// High-Level Fish Filesystem Operations
// ============================================================================

export function fsOpen(path: string, portableFlags: i32, mode: u32 = 0o644): i32 {
  const cpath = pathToCBytes(path);
  if (cpath === undefined) return -1;
  const rawFlags = osOpenFlags(portableFlags);
  return unsafe { openat(osAtFdcwd(), ptrOf(cpath![0]), rawFlags, mode as i32) };
}

export function fsRead(fd: i32, buf: Mut<u8[]>, count: usize): i64 {
  if (fd < 0) return -1;
  if (count === 0 || buf.length === 0) return 0;
  const limit = count < buf.length ? count : buf.length;
  while (true) {
    const n = unsafe { read(fd, mutPtrOf(buf[0]), limit as i64) };
    if (n < 0 && fsLastErrno() === POSIX_EINTR) continue;
    return n;
  }
}

export function fsWrite(fd: i32, buf: Ref<u8[]>, offset: usize, count: usize): i64 {
  if (fd < 0) return -1;
  if (count === 0 || buf.length === 0 || offset >= buf.length) return 0;
  const avail = buf.length - offset;
  const limit = count < avail ? count : avail;
  while (true) {
    const n = unsafe { write(fd, ptrOf(buf[offset]), limit) } as i64;
    if (n < 0 && fsLastErrno() === POSIX_EINTR) continue;
    return n;
  }
}

export function fsClose(fd: i32): i32 {
  if (fd < 0) return -1;
  return unsafe { close(fd) };
}

export function fsWriteFile(path: string, data: Ref<u8[]>, mode: u32 = 0o644): boolean {
  const fd = fsOpen(path, FS_O_WRONLY | FS_O_CREAT | FS_O_TRUNC, mode);
  if (fd < 0) return false;
  try {
    let off: usize = 0;
    while (off < data.length) {
      const rem = data.length - off;
      const chunk = rem < FS_MAX_IO_CHUNK ? rem : FS_MAX_IO_CHUNK;
      const n = fsWrite(fd, data, off, chunk);
      if (n <= 0) return false;
      off += n as usize;
    }
    return true;
  } finally {
    fsClose(fd);
  }
}

export function fsReadFile(path: string): u8[] | undefined {
  const fd = fsOpen(path, FS_O_RDONLY, 0);
  if (fd < 0) return undefined;
  try {
    let out: u8[] = [];
    let chunk: u8[] = new Array<u8>(FS_MAX_IO_CHUNK).fill(0 as u8);
    while (true) {
      const n = fsRead(fd, chunk, FS_MAX_IO_CHUNK);
      if (n < 0) return undefined;
      if (n === 0) break;
      const got = n as usize;
      if (out.length + got > FS_MAX_READ_FILE) return undefined;
      for (let i: usize = 0; i < got; i += 1) {
        out.push(chunk[i]!);
      }
    }
    return out;
  } finally {
    fsClose(fd);
  }
}

export function fsStat(path: string): FsStat | undefined {
  const cpath = pathToCBytes(path);
  if (cpath === undefined) return undefined;
  let buf: u8[] = new Array<u8>(osStatBufSize()).fill(0 as u8);
  const rc = unsafe { stat(ptrOf(cpath![0]), mutPtrOf(buf[0])) };
  if (rc !== 0) return undefined;
  return unpackStat(buf);
}

export function fsFstat(fd: i32): FsStat | undefined {
  if (fd < 0) return undefined;
  let buf: u8[] = new Array<u8>(osStatBufSize()).fill(0 as u8);
  const rc = unsafe { fstat(fd, mutPtrOf(buf[0])) };
  if (rc !== 0) return undefined;
  return unpackStat(buf);
}

export function fsMkdir(path: string, mode: u32 = 0o755): boolean {
  const cpath = pathToCBytes(path);
  if (cpath === undefined) return false;
  return unsafe { mkdir(ptrOf(cpath![0]), mode as i32) } === 0;
}

export function fsUnlink(path: string): boolean {
  const cpath = pathToCBytes(path);
  if (cpath === undefined) return false;
  return unsafe { unlink(ptrOf(cpath![0])) } === 0;
}

export function fsRmdir(path: string): boolean {
  const cpath = pathToCBytes(path);
  if (cpath === undefined) return false;
  return unsafe { rmdir(ptrOf(cpath![0])) } === 0;
}

export function fsRename(oldPath: string, newPath: string): boolean {
  const a = pathToCBytes(oldPath);
  const b = pathToCBytes(newPath);
  if (a === undefined || b === undefined) return false;
  return unsafe { rename(ptrOf(a![0]), ptrOf(b![0])) } === 0;
}

export function fsReadDir(path: string, includeDots: boolean = false): FsDirEntry[] | undefined {
  const cpath = pathToCBytes(path);
  if (cpath === undefined) return undefined;
  const dirp = unsafe { opendir(ptrOf(cpath![0])) };
  if (unsafe { dirp.isNull() }) return undefined;
  try {
    let entries: FsDirEntry[] = [];
    while (true) {
      const ent = unsafe { readdir(dirp) };
      if (unsafe { ent.isNull() }) break;
      let hdr: u8[] = new Array<u8>(24).fill(0 as u8);
      for (let i: usize = 0; i < 24; i += 1) {
        hdr[i] = unsafe { ent.offset(i as i64).read() };
      }
      let ino: u64;
      let dType: u8;
      let nameOff: i64;
      if (comptime target.os === "macos" && target.arch === "x86_64") {
        // macOS x86_64 legacy 32-bit-inode `struct dirent` for unversioned `readdir`.
        ino = readU32LE(hdr, 0) as u64;
        dType = hdr[6]!;
        nameOff = 8;
      } else if (comptime target.os === "macos") {
        ino = readU64LE(hdr, 0);
        dType = hdr[20]!;
        nameOff = 21;
      } else {
        ino = readU64LE(hdr, 0);
        dType = hdr[18]!;
        nameOff = 19;
      }
      const name = cStringPtrToString(unsafe { ent.offset(nameOff) }, 1024);
      if (!includeDots && (name === "." || name === "..")) continue;
      entries.push({ name, ino, dType });
    }
    return entries;
  } finally {
    unsafe { closedir(dirp); }
  }
}

export function fsRealpath(path: string): string | undefined {
  const cpath = pathToCBytes(path);
  if (cpath === undefined) return undefined;
  let buf: u8[] = new Array<u8>(FS_PATH_MAX).fill(0 as u8);
  const res = unsafe { realpath(ptrOf(cpath![0]), mutPtrOf(buf[0])) };
  if (unsafe { res.isNull() }) return undefined;
  return cStringPtrToString(res, FS_PATH_MAX);
}

export function fsCwd(): string | undefined {
  let buf: u8[] = new Array<u8>(FS_PATH_MAX).fill(0 as u8);
  const res = unsafe { getcwd(mutPtrOf(buf[0]), FS_PATH_MAX) };
  if (unsafe { res.isNull() }) return undefined;
  return cStringPtrToString(res, FS_PATH_MAX);
}

// ============================================================================
// Flat C-ABI Helpers (called by src/runtime/fish/fs.fsh)
// ============================================================================

export function rtFsOpen(path: Ptr<u8>, portableFlags: i32, mode: i32): i32 {
  if (unsafe { path.isNull() }) return -1;
  if (unsafe { path.read() } === (0 as u8)) return -1;
  const rawFlags = osOpenFlags(portableFlags);
  return unsafe { openat(osAtFdcwd(), path, rawFlags, mode) };
}

export function rtFsRead(fd: i32, buf: MutPtr<u8>, count: i64): i64 {
  if (fd < 0 || count < 0) return -1;
  if (count === 0) return 0;
  if (unsafe { buf.isNull() }) return -1;
  while (true) {
    const n = unsafe { read(fd, buf, count) };
    if (n < 0 && fsLastErrno() === POSIX_EINTR) continue;
    return n;
  }
}

export function rtFsWrite(fd: i32, buf: Ptr<u8>, count: i64): i64 {
  if (fd < 0 || count < 0) return -1;
  if (count === 0) return 0;
  if (unsafe { buf.isNull() }) return -1;
  while (true) {
    const n = unsafe { write(fd, buf, count as usize) } as i64;
    if (n < 0 && fsLastErrno() === POSIX_EINTR) continue;
    return n;
  }
}

export function rtFsClose(fd: i32): i32 {
  if (fd < 0) return -1;
  return unsafe { close(fd) };
}

export function rtFsStat(
  path: Ptr<u8>,
  outSize: MutPtr<i64>,
  outMode: MutPtr<u32>,
  outMtimeSec: MutPtr<i64>,
): i32 {
  if (unsafe { path.isNull() }) return -1;
  if (unsafe { path.read() } === (0 as u8)) return -1;
  let buf: u8[] = new Array<u8>(osStatBufSize()).fill(0 as u8);
  const rc = unsafe { stat(path, mutPtrOf(buf[0])) };
  if (rc !== 0) return -1;
  const st = unpackStat(buf);
  if (unsafe { !outSize.isNull() }) unsafe { outSize.write(st.size); }
  if (unsafe { !outMode.isNull() }) unsafe { outMode.write(st.mode); }
  if (unsafe { !outMtimeSec.isNull() }) unsafe { outMtimeSec.write(st.mtimeSec); }
  return 0;
}

export function rtFsFstat(
  fd: i32,
  outSize: MutPtr<i64>,
  outMode: MutPtr<u32>,
  outMtimeSec: MutPtr<i64>,
): i32 {
  if (fd < 0) return -1;
  let buf: u8[] = new Array<u8>(osStatBufSize()).fill(0 as u8);
  const rc = unsafe { fstat(fd, mutPtrOf(buf[0])) };
  if (rc !== 0) return -1;
  const st = unpackStat(buf);
  if (unsafe { !outSize.isNull() }) unsafe { outSize.write(st.size); }
  if (unsafe { !outMode.isNull() }) unsafe { outMode.write(st.mode); }
  if (unsafe { !outMtimeSec.isNull() }) unsafe { outMtimeSec.write(st.mtimeSec); }
  return 0;
}

export function rtFsMkdir(path: Ptr<u8>, mode: i32): i32 {
  if (unsafe { path.isNull() } || unsafe { path.read() } === (0 as u8)) return -1;
  return unsafe { mkdir(path, mode) };
}

export function rtFsUnlink(path: Ptr<u8>): i32 {
  if (unsafe { path.isNull() } || unsafe { path.read() } === (0 as u8)) return -1;
  return unsafe { unlink(path) };
}

export function rtFsRmdir(path: Ptr<u8>): i32 {
  if (unsafe { path.isNull() } || unsafe { path.read() } === (0 as u8)) return -1;
  return unsafe { rmdir(path) };
}

export function rtFsRename(oldPath: Ptr<u8>, newPath: Ptr<u8>): i32 {
  if (unsafe { oldPath.isNull() || newPath.isNull() }) return -1;
  if (unsafe { oldPath.read() } === (0 as u8) || unsafe { newPath.read() } === (0 as u8)) {
    return -1;
  }
  return unsafe { rename(oldPath, newPath) };
}

export function rtFsRealpath(path: Ptr<u8>, outBuf: MutPtr<u8>, cap: i64): i64 {
  if (unsafe { path.isNull() || outBuf.isNull() } || cap <= 1) return -1;
  if (unsafe { path.read() } === (0 as u8)) return -1;
  let tmp: u8[] = new Array<u8>(FS_PATH_MAX).fill(0 as u8);
  const res = unsafe { realpath(path, mutPtrOf(tmp[0])) };
  if (unsafe { res.isNull() }) return -1;
  const n = cStringLen(res, FS_PATH_MAX);
  if ((n as i64) + 1 > cap) return -1;
  for (let i: usize = 0; i < n; i += 1) {
    unsafe { outBuf.offset(i as i64).write(res.offset(i as i64).read()); }
  }
  unsafe { outBuf.offset(n as i64).write(0 as u8); }
  return n as i64;
}

export function rtFsGetcwd(outBuf: MutPtr<u8>, cap: i64): i64 {
  if (unsafe { outBuf.isNull() } || cap <= 1) return -1;
  const res = unsafe { getcwd(outBuf, cap as usize) };
  if (unsafe { res.isNull() }) return -1;
  return cStringLen(res, cap as usize) as i64;
}
