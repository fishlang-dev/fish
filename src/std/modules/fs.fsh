import {
  basename,
  dirname,
  isAbsolute,
  join,
  matchesGlob,
  resolve,
} from "std:path";
import { platform, tmpdir } from "std:os";

// A descriptor is read to its end from where it is. Standard input goes through readLine's
// buffer, so what a line read took is still read here.
@blocking
export function readFileSync(path: string | i64): u8[] throws IoError {
  if (typeof path === "string") return fileReadSync(path);
  if (path === 0) {
    const taken = __stdinTake(1);
    if (taken === null) return [];
    return taken;
  }
  let all: u8[] = [];
  let chunk: u8[] = new Array(65536).fill(0 as u8);
  while (true) {
    const n = readSync(path, chunk);
    if (n === 0) return all;
    for (let i: i64 = 0; i < n; i++) all.push(chunk[i as usize]);
  }
}

@blocking
export function readFileSyncText(path: string | i64): string throws IoError {
  const bytes = readFileSync(path);
  return new TextDecoder().decode(bytes);
}

@blocking
export function writeFileSync(
  path: string,
  data: string | u8[],
): void throws IoError {
  const bytes =
    typeof data === "string" ? new TextEncoder().encode(data) : data;
  fileWriteSync(path, bytes);
}

// Written at the file's end, the file made when it is missing.
@blocking
export function appendFileSync(
  path: string,
  data: string | u8[],
): void throws IoError {
  const bytes =
    typeof data === "string" ? new TextEncoder().encode(data) : data;
  const fd = openSync(path, "a");
  try {
    let done: i64 = 0;
    while (done < (bytes.length as i64)) done += writeSync(fd, bytes, done);
  } finally {
    closeSync(fd);
  }
}

@blocking
export function existsSync(path: string): boolean {
  return pathExists(path);
}

export function statSync(
  path: string,
  options?: { throwIfNoEntry?: true },
): Stats throws IoError;
export function statSync(
  path: string,
  options: { throwIfNoEntry: false },
): Stats | undefined throws IoError;
@blocking
export function statSync(
  path: string,
  options?: { throwIfNoEntry?: boolean },
): Stats | undefined throws IoError {
  return pathStats(path, true, options?.throwIfNoEntry ?? true);
}

export function lstatSync(
  path: string,
  options?: { throwIfNoEntry?: true },
): Stats throws IoError;
export function lstatSync(
  path: string,
  options: { throwIfNoEntry: false },
): Stats | undefined throws IoError;
@blocking
export function lstatSync(
  path: string,
  options?: { throwIfNoEntry?: boolean },
): Stats | undefined throws IoError {
  return pathStats(path, false, options?.throwIfNoEntry ?? true);
}

export function readdirSync(path: string): string[] throws IoError;
export function readdirSync(
  path: string,
  options: { withFileTypes?: false; recursive?: boolean },
): string[] throws IoError;
export function readdirSync(
  path: string,
  options: { withFileTypes: true; recursive?: boolean },
): Dirent[] throws IoError;
@blocking
export function readdirSync(
  path: string,
  options?: { withFileTypes?: boolean; recursive?: boolean },
): string[] | Dirent[] throws IoError {
  const recursive = options?.recursive ?? false;
  if (options?.withFileTypes ?? false) return direntsIn(path, recursive);
  return namesIn(path, recursive);
}

@blocking
export function realpathSync(path: string): string throws IoError {
  return pathReal(path);
}

@blocking
export function mkdtempSync(prefix: string): string throws IoError {
  return dirTemp(prefix);
}

// A temporary file or directory, from mkdtempDisposableSync or tempFile, removed with all it holds
// when dropped, as at the end of a `using` scope. A drop can't throw, so a failure to remove it then
// is ignored; remove() throws it.
export class TempPath {
  readonly path: string;
  #removed: boolean = false;
  constructor(path: string) {
    this.path = path;
  }

  remove(this: Mut<this>): void throws IoError {
    if (this.#removed) return;
    pathRemove(this.path, true, true);
    this.#removed = true;
  }

  [Symbol.dispose](this: Mut<this>): void {
    try {
      this.remove();
    } catch (_e) {}
  }
}

@blocking
export function mkdtempDisposableSync(prefix: string): TempPath throws IoError {
  return new TempPath(dirTemp(prefix));
}

export type TempFileOptions = {
  dir?: string;
  prefix?: string;
  suffix?: string;
};

// A new file in dir named prefix, six random letters or digits, then suffix, open for writing; a
// name already taken is drawn again.
function openTemp(
  dir: string,
  prefix: string,
  suffix: string,
  mode: i64,
): { path: string; fd: i64 } throws IoError {
  const letters =
    "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
  let tries = 0;
  while (true) {
    let name = prefix;
    for (let i = 0; i < 6; i++)
      name += letters.charAt(Math.floor(Math.random() * 62) as i64);
    const path = join(dir, name + suffix);
    try {
      return { path, fd: openSync(path, "wx", mode) };
    } catch (e) {
      tries++;
      if (e.code !== "EEXIST" || tries >= 100) throw e;
    }
  }
}

// An empty file only this user can read or write, made in dir or os.tmpdir() and named prefix, six
// random letters or digits, then suffix.
@blocking
export function tempFile(
  options: TempFileOptions = {},
): TempPath throws IoError {
  const made = openTemp(
    options.dir ?? tmpdir(),
    options.prefix ?? "tmp-",
    options.suffix ?? "",
    0o600,
  );
  closeSync(made.fd);
  return new TempPath(made.path);
}

export type WriteFileAtomicOptions = { mode?: i64 };

// data, a string as UTF-8, written to a new file beside path, synced and renamed over path, so a
// reader or a crash sees the old contents or the new, never part. A symlink at path is followed. The
// file gets mode under the umask, as with writeFileSync, or with no mode an existing file's bits.
@blocking
export function writeFileAtomicSync(
  path: string,
  data: string | u8[],
  options: WriteFileAtomicOptions = {},
): void throws IoError {
  const existing = statSync(path, { throwIfNoEntry: false });
  const target = existing === undefined ? path : realpathSync(path);
  const made = openTemp(
    dirname(target),
    "." + basename(target) + ".",
    ".tmp",
    options.mode ?? 0o666,
  );
  let open = true;
  try {
    const bytes =
      typeof data === "string" ? new TextEncoder().encode(data) : data;
    const total = bytes.length as i64;
    let done: i64 = 0;
    while (done < total)
      done += writeSync(made.fd, bytes, done, total - done, null);
    if (existing !== undefined && options.mode === undefined)
      fchmodSync(made.fd, existing.mode & 0o7777);
    fsyncSync(made.fd);
    open = false;
    closeSync(made.fd);
    pathRename(made.path, target);
  } catch (e) {
    try {
      if (open) closeSync(made.fd);
    } catch (_e) {}
    try {
      pathUnlink(made.path);
    } catch (_e) {}
    throw e;
  }
}

// An advisory flock held on path, from lockFileSync, released when dropped, as at the end of a
// `using` scope. A drop can't throw, so a failure to release it then is ignored; release() throws it.
export class FileLock {
  readonly path: string;
  #fd: i64;
  constructor(path: string, fd: i64) {
    this.path = path;
    this.#fd = fd;
  }

  // Unlocked before the close, so a copy of the descriptor can't keep it held.
  release(this: Mut<this>): void throws IoError {
    if (this.#fd < 0) return;
    const fd = this.#fd;
    this.#fd = -1;
    const r = unsafe { fsh_rt_fd_call(5, fd, 3) };
    closeSync(fd);
    if (r < 0) throw failed(r, "flock", this.path);
  }

  [Symbol.dispose](this: Mut<this>): void {
    try {
      this.release();
    } catch (_e) {}
  }
}

export type LockFileOptions = { shared?: boolean; wait?: boolean };

// path, made when missing, locked exclusively or with shared: true shared. The call waits for a
// lock another holder has, or with wait: false throws EAGAIN. Locks taken through separate calls
// conflict even within one process.
@blocking
export function lockFileSync(
  path: string,
  options: LockFileOptions = {},
): FileLock throws IoError {
  const fd = openSync(path, constants.O_RDONLY | constants.O_CREAT, 0o666);
  const r = unsafe {
    fsh_rt_fd_call(
      5,
      fd,
      ((options.shared ?? false) ? 1 : 2) + ((options.wait ?? true) ? 0 : 4),
    )
  };
  if (r < 0) {
    try {
      closeSync(fd);
    } catch (_e) {}
    throw failed(r, "flock", path);
  }
  return new FileLock(path, fd);
}

export type RmOptions = { recursive?: boolean; force?: boolean };

@blocking
export function rmSync(
  path: string,
  options: RmOptions = {},
): void throws IoError {
  pathRemove(path, options.recursive ?? false, options.force ?? false);
}

export type MakeDirectoryOptions = { recursive?: boolean; mode?: i64 };

// The first directory made with recursive, as the prefix of path spells it; otherwise undefined.
@blocking
export function mkdirSync(
  path: string,
  options: MakeDirectoryOptions | i64 = {},
): string | undefined throws IoError {
  if (typeof options === "number") return dirMake(path, false, options);
  return dirMake(path, options.recursive ?? false, options.mode ?? 0o777);
}

@blocking
export function renameSync(
  oldPath: string,
  newPath: string,
): void throws IoError {
  pathRename(oldPath, newPath);
}

export const constants = new FsConstants();

@blocking
export function copyFileSync(
  src: string,
  dest: string,
  mode: i64 = 0,
): void throws IoError {
  fileCopy(src, dest, mode);
}

@blocking
export function unlinkSync(path: string): void throws IoError {
  pathUnlink(path);
}
