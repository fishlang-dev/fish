// Flat C-ABI entry points for the pure-Fish POSIX filesystem runtime unit,
// compiled as a standalone runtime object (`--lib --runtime-unit-obj --emit-obj`)
// when selected via `--runtime-unit fs=fish`.
import {
  rtFsClose,
  rtFsFstat,
  rtFsGetcwd,
  rtFsMkdir,
  rtFsOpen,
  rtFsRead,
  rtFsRealpath,
  rtFsRename,
  rtFsRmdir,
  rtFsStat,
  rtFsUnlink,
  rtFsWrite,
} from "./fs_core.fsh";

export function fsh_fish_fs_open(path: Ptr<u8>, flags: i32, mode: i32): i32 {
  return rtFsOpen(path, flags, mode);
}

export function fsh_fish_fs_read(fd: i32, buf: MutPtr<u8>, count: i64): i64 {
  return rtFsRead(fd, buf, count);
}

export function fsh_fish_fs_write(fd: i32, buf: Ptr<u8>, count: i64): i64 {
  return rtFsWrite(fd, buf, count);
}

export function fsh_fish_fs_close(fd: i32): i32 {
  return rtFsClose(fd);
}

export function fsh_fish_fs_stat(
  path: Ptr<u8>,
  outSize: MutPtr<i64>,
  outMode: MutPtr<u32>,
  outMtimeSec: MutPtr<i64>,
): i32 {
  return rtFsStat(path, outSize, outMode, outMtimeSec);
}

export function fsh_fish_fs_fstat(
  fd: i32,
  outSize: MutPtr<i64>,
  outMode: MutPtr<u32>,
  outMtimeSec: MutPtr<i64>,
): i32 {
  return rtFsFstat(fd, outSize, outMode, outMtimeSec);
}

export function fsh_fish_fs_mkdir(path: Ptr<u8>, mode: i32): i32 {
  return rtFsMkdir(path, mode);
}

export function fsh_fish_fs_unlink(path: Ptr<u8>): i32 {
  return rtFsUnlink(path);
}

export function fsh_fish_fs_rmdir(path: Ptr<u8>): i32 {
  return rtFsRmdir(path);
}

export function fsh_fish_fs_rename(oldPath: Ptr<u8>, newPath: Ptr<u8>): i32 {
  return rtFsRename(oldPath, newPath);
}

export function fsh_fish_fs_realpath(
  path: Ptr<u8>,
  outBuf: MutPtr<u8>,
  cap: i64,
): i64 {
  return rtFsRealpath(path, outBuf, cap);
}

export function fsh_fish_fs_getcwd(outBuf: MutPtr<u8>, cap: i64): i64 {
  return rtFsGetcwd(outBuf, cap);
}
