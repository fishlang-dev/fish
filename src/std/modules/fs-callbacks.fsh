import {
  chmodSync,
  closeSync,
  constants,
  Dirent,
  existsSync,
  fchmodSync,
  fdatasyncSync,
  fstatSync,
  fsyncSync,
  ftruncateSync,
  linkSync,
  lstatSync,
  lutimesSync,
  MakeDirectoryOptions,
  mkdirSync,
  mkdtempSync,
  openSync,
  readdirSync,
  readFileSync,
  readlinkSync,
  readSync,
  realpathSync,
  renameSync,
  RmOptions,
  rmSync,
  Stats,
  statSync,
  symlinkSync,
  unlinkSync,
  utimesSync,
  writeFileSync,
  writeSync,
} from "std:fs";
import { platform } from "std:os";

declare function unlinkat(dirfd: i32, path: Ptr<u8>, flags: i32): i32;
declare function fchownat(
  dirfd: i32,
  path: Ptr<u8>,
  owner: u32,
  group: u32,
  flags: i32,
): i32;
declare function futimens(fd: i32, times: Ptr<i64>): i32;
declare function fsh_rt_errno_keep(): void;

export type FsErrCallback = (err: IoError | null) => void;
export type FsDataCallback<T> = (err: IoError | null, value?: T) => void;
export type FsReadCallback = (
  err: IoError | null,
  bytesRead: i64,
  buffer: u8[],
) => void;
export type FsWriteCallback = (
  err: IoError | null,
  bytesWritten?: i64,
) => void;

export type ReadFileCallbackOptions = {
  encoding?: string | null;
  flag?: string;
  signal?: AbortSignal;
};

export type WriteFileCallbackOptions = {
  encoding?: string | null;
  mode?: i64;
  flag?: string;
  flush?: boolean;
  signal?: AbortSignal;
};

export type StatCallbackOptions = {
  bigint?: boolean;
};

export type ReaddirCallbackOptions = {
  encoding?: string | null;
  withFileTypes?: boolean;
  recursive?: boolean;
};

export type RmdirCallbackOptions = {
  maxRetries?: i64;
  retryDelay?: i64;
  recursive?: boolean;
};

export type OpendirCallbackOptions = {
  encoding?: string | null;
  bufferSize?: i64;
  recursive?: boolean;
};

export type EncodingCallbackOptions = {
  encoding?: string | null;
};

const __FSCB_SAFE: i64 = 9007199254740991;

function __fscbInvalid(message: string): IoError {
  let e = new IoError(message);
  e.code = "ERR_INVALID_ARG_VALUE";
  return e;
}

function __fscbOutOfRange(name: string, range: string, n: i64): IoError {
  let e = new IoError(
    'The value of "' +
      name +
      '" is out of range. It must be ' +
      range +
      ". Received " +
      String(n),
  );
  e.code = "ERR_OUT_OF_RANGE";
  return e;
}

function __fscbAbortError(): IoError {
  let e = new IoError("The operation was aborted");
  e.code = "ABORT_ERR";
  return e;
}

function __fscbDirClosed(): IoError {
  let e = new IoError("Directory handle was closed");
  e.code = "ERR_DIR_CLOSED";
  return e;
}

function __fscbCheckPath(path: string): void throws IoError {
  if (path.includes("\0"))
    throw __fscbInvalid(
      "The argument 'path' must be a string, Uint8Array, or URL without null bytes. Received '" +
        path.replaceAll("\0", "\\x00") +
        "'",
    );
}

function __fscbFailedLast(syscall: string, path: string): IoError {
  const raw = lastError();
  const code = raw.code;
  const detail = raw.message;
  let e = new IoError(
    code + ": " + detail.toLowerCase() + ", " + syscall + " '" + path + "'",
  );
  e.code = code;
  e.syscall = syscall;
  e.path = path;
  return e;
}

function __fscbNormalizeEncoding(raw: string): string throws IoError {
  const lower = raw.toLowerCase();
  if (lower === "utf8" || lower === "utf-8") return "utf8";
  if (lower === "ascii") return "ascii";
  if (lower === "latin1" || lower === "binary") return "latin1";
  if (lower === "hex") return "hex";
  if (lower === "base64") return "base64";
  if (lower === "base64url") return "base64url";
  if (
    lower === "utf16le" ||
    lower === "utf-16le" ||
    lower === "ucs2" ||
    lower === "ucs-2"
  )
    return "utf16le";
  if (lower === "buffer") return "buffer";
  throw __fscbInvalid("Unknown encoding: " + raw);
}

function __fscbExtractEncoding(
  options: EncodingCallbackOptions | string | null | undefined,
): string throws IoError {
  if (options === null || options === undefined) return "utf8";
  if (typeof options === "string") return __fscbNormalizeEncoding(options);
  const enc = options.encoding;
  if (enc === null || enc === undefined) return "utf8";
  return __fscbNormalizeEncoding(enc);
}

function __fscbEncodeText(text: string, enc: string): u8[] throws IoError {
  if (enc === "utf8") return new TextEncoder().encode(text);
  if (enc === "hex") return Buffer.from(text, "hex");
  if (enc === "base64") return Buffer.from(text, "base64");
  if (enc === "base64url") return Buffer.from(text, "base64url");
  if (enc === "latin1") return Buffer.from(text, "latin1");
  if (enc === "ascii") return Buffer.from(text, "ascii");
  if (enc === "utf16le") {
    let out: u8[] = [];
    out.reserve((text.length as i64) * 2);
    for (let i: usize = 0; i < text.length; i++) {
      const code = text.charCodeAt(i);
      out.push((code & 0xff) as u8);
      out.push(((code >> 8) & 0xff) as u8);
    }
    return out;
  }
  throw __fscbInvalid("Unknown encoding: " + enc);
}

function __fscbDecodeBytes(bytes: Ref<u8[]>, enc: string): string throws IoError {
  if (enc === "utf8") return new TextDecoder().decode(bytes);
  if (enc === "hex") return Buffer.from(bytes).toString("hex");
  if (enc === "base64") return Buffer.from(bytes).toString("base64");
  if (enc === "base64url") return Buffer.from(bytes).toString("base64url");
  if (enc === "latin1") return Buffer.from(bytes).toString("latin1");
  if (enc === "ascii") return Buffer.from(bytes).toString("ascii");
  if (enc === "utf16le") {
    let out = "";
    const n = bytes.length - (bytes.length % 2);
    for (let i: usize = 0; i < n; i += 2) {
      const code = (bytes[i] as i64) | ((bytes[i + 1] as i64) << 8);
      out += String.fromCharCode(code as u16);
    }
    return out;
  }
  throw __fscbInvalid("Unknown encoding: " + enc);
}

function __fscbEncodePath(path: string, enc: string): string throws IoError {
  if (enc === "utf8" || enc === "buffer") return path;
  const bytes = new TextEncoder().encode(path);
  return __fscbDecodeBytes(bytes, enc);
}

function __fscbEncodeData(
  data: string | u8[],
  enc: string,
): u8[] throws IoError {
  if (typeof data === "string") return __fscbEncodeText(data, enc);
  return data;
}

@blocking
function __fscbReadWithFlag(path: string, flag: string): u8[] throws IoError {
  const fd = openSync(path, flag);
  try {
    let all: u8[] = [];
    let chunk: u8[] = new Array(65536).fill(0 as u8);
    while (true) {
      const n = readSync(fd, chunk, 0, 65536, null);
      if (n === 0) return all;
      for (let i: i64 = 0; i < n; i++) all.push(chunk[i as usize]);
    }
  } finally {
    closeSync(fd);
  }
}

@blocking
function __fscbWriteWithOptions(
  path: string,
  bytes: Ref<u8[]>,
  flag: string,
  mode: i64,
  flush: boolean,
): void throws IoError {
  const fd = openSync(path, flag, mode);
  try {
    const total = bytes.length as i64;
    let done: i64 = 0;
    while (done < total)
      done += writeSync(fd, bytes, done, total - done, null);
    if (flush) fsyncSync(fd);
  } finally {
    closeSync(fd);
  }
}

@blocking
function __fscbRmdirOnce(path: string, recursive: boolean): void throws IoError {
  __fscbCheckPath(path);
  const atFdCwd: i32 = platform() === "darwin" ? -2 : -100;
  const atRemoveDir: i32 = platform() === "darwin" ? 0x0080 : 0x0200;
  if (recursive) {
    const st = lstatSync(path);
    if (!st.isDirectory()) {
      const r = unsafe { unlinkat(atFdCwd, cString(path), atRemoveDir) };
      if (r < 0) {
        unsafe {
          fsh_rt_errno_keep();
        }
        throw __fscbFailedLast("rmdir", path);
      }
    }
    rmSync(path, { recursive: true, force: false });
    return;
  }
  const r = unsafe { unlinkat(atFdCwd, cString(path), atRemoveDir) };
  if (r < 0) {
    unsafe {
      fsh_rt_errno_keep();
    }
    throw __fscbFailedLast("rmdir", path);
  }
}

type __FsCbDirState = {
  entries: Dirent[];
  index: usize;
  closed: boolean;
};

type __FsCbDirBox = {
  lock: Lock<__FsCbDirState>;
};

class __FsCbDirCloseGuard {
  #box: shared<__FsCbDirBox>;
  constructor(box: shared<__FsCbDirBox>) {
    this.#box = box;
  }
  [Symbol.dispose](): void {
    this.#box.lock.update((s: Mut<__FsCbDirState>) => {
      if (!s.closed) {
        s.closed = true;
        s.entries = [];
      }
    });
  }
}

// A directory stream returned by opendir(), supporting read(), readSync(), close(), closeSync(),
// async iteration (`for await`), and disposal (`await using` / `using`).
export class Dir {
  readonly path: string;
  #box: shared<__FsCbDirBox>;

  constructor(path: string, entries: Dirent[]) {
    this.path = path;
    this.#box = shared<__FsCbDirBox>({
      lock: new Lock<__FsCbDirState>({ entries, index: 0, closed: false }),
    });
  }

  readSync(): Dirent | null throws IoError {
    let closed = false;
    let next: Dirent | null = null;
    this.#box.lock.update((s: Mut<__FsCbDirState>) => {
      if (s.closed) {
        closed = true;
        return;
      }
      if (s.index < s.entries.length) {
        const e: Ref<Dirent> = s.entries[s.index]!;
        next = new Dirent(e.name.clone(), e.parentPath.clone(), e.kind);
        s.index++;
      }
    });
    if (closed) throw __fscbDirClosed();
    return next;
  }

  async read(): Promise<Dirent | null> throws IoError {
    return this.readSync();
  }

  closeSync(): void throws IoError {
    let alreadyClosed = false;
    this.#box.lock.update((s: Mut<__FsCbDirState>) => {
      if (s.closed) {
        alreadyClosed = true;
        return;
      }
      s.closed = true;
      s.entries = [];
    });
    if (alreadyClosed) throw __fscbDirClosed();
  }

  async close(): Promise<void> throws IoError {
    this.closeSync();
  }

  #closeIfOpen(): void {
    this.#box.lock.update((s: Mut<__FsCbDirState>) => {
      if (!s.closed) {
        s.closed = true;
        s.entries = [];
      }
    });
  }

  async *[Symbol.asyncIterator](): AsyncGenerator<Dirent> {
    using _guard = new __FsCbDirCloseGuard(this.#box.clone());
    while (true) {
      let entry: Dirent | null = null;
      try {
        entry = await this.read();
      } catch (_e) {
        return;
      }
      if (entry === null) return;
      yield entry;
    }
  }

  async [Symbol.asyncDispose](): Promise<void> {
    this.#closeIfOpen();
  }

  [Symbol.dispose](): void {
    this.#closeIfOpen();
  }
}

function __fscbSeconds(time: f64 | Date): f64 {
  if (time instanceof Date) return (time.getTime() as f64) / 1000;
  return time < 0 && time - time === 0 ? (Date.now() as f64) / 1000 : time;
}

function __fscbRebuildErr(
  message: string,
  code: string,
  syscall: string,
  path: string | null,
): IoError {
  let e = new IoError(message);
  e.code = code;
  e.syscall = syscall;
  e.path = path;
  return e;
}

// Delivers an error asynchronously to a void callback.
function __fscbDeliverErr(cb: FsErrCallback, err: IoError): void {
  const msg = err.message;
  const code = err.code;
  const syscall = err.syscall;
  const path = err.path;
  setTimeout(() => {
    cb(
      __fscbRebuildErr(
        msg.clone(),
        code.clone(),
        syscall.clone(),
        path.clone(),
      ),
    );
  }, 0);
}

// Delivers an error asynchronously to a value callback.
function __fscbDeliverValErr<T>(cb: FsDataCallback<T>, err: IoError): void {
  const msg = err.message;
  const code = err.code;
  const syscall = err.syscall;
  const path = err.path;
  setTimeout(() => {
    cb(
      __fscbRebuildErr(
        msg.clone(),
        code.clone(),
        syscall.clone(),
        path.clone(),
      ),
      undefined,
    );
  }, 0);
}

async function __fscbRunVoidAsync(
  work: () => void throws IoError,
  cb: FsErrCallback,
): Promise<void> {
  let err: IoError | null = null;
  try {
    await spawnBlocking(() => work());
  } catch (e) {
    err = e;
  }
  cb(err);
}

// Schedules a blocking-pool operation that delivers an optional IoError to cb.
function __fscbRunVoid(
  work: () => void throws IoError,
  cb: FsErrCallback,
): void {
  setTimeout(
    (w: () => void throws IoError, c: FsErrCallback) =>
      __fscbRunVoidAsync(w, c),
    0,
    work,
    cb,
  );
}

async function __fscbRunValueAsync<T>(
  work: () => T throws IoError,
  cb: FsDataCallback<T>,
): Promise<void> {
  try {
    const value = await spawnBlocking(() => work());
    cb(null, value);
  } catch (e) {
    cb(e, undefined);
  }
}

// Schedules a blocking-pool operation that delivers (null, value) or (err, undefined) to cb.
function __fscbRunValue<T>(
  work: () => T throws IoError,
  cb: FsDataCallback<T>,
): void {
  setTimeout(
    (w: () => T throws IoError, c: FsDataCallback<T>) =>
      __fscbRunValueAsync<T>(w, c),
    0,
    work,
    cb,
  );
}

// Reads a file on the blocking pool: readFile(path, cb) yields u8[], while
// readFile(path, "utf8" | options, cb) yields a decoded string.
export function readFile(
  path: string,
  optionsOrCb:
    | ReadFileCallbackOptions
    | string
    | FsDataCallback<u8[]>
    | null,
  cb?: FsDataCallback<string>,
): void {
  if (typeof optionsOrCb === "function") {
    const done = optionsOrCb;
    __fscbRunValue<u8[]>(move () => readFileSync(path), done);
    return;
  }
  if (cb === undefined) return;
  const done = cb;
  let enc = "utf8";
  let flag: string | undefined = undefined;
  let aborted = false;
  let badErr: IoError | null = null;
  try {
    if (typeof optionsOrCb === "string") {
      enc = __fscbNormalizeEncoding(optionsOrCb);
    } else if (optionsOrCb !== null) {
      if (optionsOrCb.signal !== undefined && optionsOrCb.signal.aborted)
        aborted = true;
      if (optionsOrCb.encoding !== undefined)
        enc = __fscbNormalizeEncoding(optionsOrCb.encoding);
      flag = optionsOrCb.flag;
    }
  } catch (e) {
    badErr = e;
  }
  if (aborted) {
    __fscbDeliverValErr<string>(done, __fscbAbortError());
    return;
  }
  if (badErr !== null) {
    __fscbDeliverValErr<string>(done, badErr);
    return;
  }
  const useEnc = enc === "buffer" ? "utf8" : enc;
  const useFlag = flag;
  __fscbRunValue<string>(move () => {
    const bytes =
      useFlag === undefined || useFlag === "r"
        ? readFileSync(path)
        : __fscbReadWithFlag(path, useFlag);
    return __fscbDecodeBytes(bytes, useEnc);
  }, done);
}

// Writes data to path on the blocking pool, calling cb(err).
export function writeFile(
  path: string,
  data: string | u8[],
  optionsOrCb:
    | WriteFileCallbackOptions
    | string
    | FsErrCallback
    | null,
  cb?: FsErrCallback,
): void {
  let done: FsErrCallback | undefined = cb;
  let enc = "utf8";
  let flag: string | undefined = undefined;
  let mode: i64 | undefined = undefined;
  let flush = false;
  let aborted = false;
  let badErr: IoError | null = null;
  if (typeof optionsOrCb === "function") {
    done = optionsOrCb;
  } else {
    try {
      if (typeof optionsOrCb === "string") {
        enc = __fscbNormalizeEncoding(optionsOrCb);
      } else if (optionsOrCb !== null) {
        if (optionsOrCb.signal !== undefined && optionsOrCb.signal.aborted)
          aborted = true;
        if (optionsOrCb.encoding !== undefined)
          enc = __fscbNormalizeEncoding(optionsOrCb.encoding);
        flag = optionsOrCb.flag;
        mode = optionsOrCb.mode;
        flush = optionsOrCb.flush ?? false;
      }
    } catch (e) {
      badErr = e;
    }
  }
  if (done === undefined) return;
  const callback = done;
  if (aborted) {
    __fscbDeliverErr(callback, __fscbAbortError());
    return;
  }
  if (badErr !== null) {
    __fscbDeliverErr(callback, badErr);
    return;
  }
  let bytes: u8[] = [];
  try {
    bytes = __fscbEncodeData(data, enc);
  } catch (e) {
    __fscbDeliverErr(callback, e);
    return;
  }
  if ((flag === undefined || flag === "w") && mode === undefined && !flush) {
    const arg = { path, bytes };
    setTimeout(
      (a: { path: string; bytes: u8[] }, c: FsErrCallback) =>
        __fscbWriteSimpleAsync(a.path, a.bytes, c),
      0,
      arg,
      callback,
    );
    return;
  }
  const useFlag = flag ?? "w";
  const useMode = mode ?? 0o666;
  __fscbRunVoid(
    move () => __fscbWriteWithOptions(path, bytes, useFlag, useMode, flush),
    callback,
  );
}

async function __fscbWriteSimpleAsync(
  path: string,
  bytes: u8[],
  cb: FsErrCallback,
): Promise<void> {
  let err: IoError | null = null;
  try {
    await spawnBlocking(() => writeFileSync(path, bytes));
  } catch (e) {
    err = e;
  }
  cb(err);
}

// Creates a directory on the blocking pool, calling cb(err, made?).
export function mkdir(
  path: string,
  optionsOrCb: MakeDirectoryOptions | i64 | FsDataCallback<string>,
  cb?: FsDataCallback<string>,
): void {
  if (typeof optionsOrCb === "function") {
    const done = optionsOrCb;
    setTimeout(async () => {
      try {
        const made = await spawnBlocking(() => mkdirSync(path));
        done(null, made);
      } catch (e) {
        done(e, undefined);
      }
    }, 0);
    return;
  }
  if (cb === undefined) return;
  const done = cb;
  const recursive =
    typeof optionsOrCb === "number" ? false : (optionsOrCb.recursive ?? false);
  const mode =
    typeof optionsOrCb === "number" ? optionsOrCb : (optionsOrCb.mode ?? 0o777);
  setTimeout(async () => {
    try {
      const made = await spawnBlocking(() =>
        mkdirSync(path, { recursive, mode }),
      );
      done(null, made);
    } catch (e) {
      done(e, undefined);
    }
  }, 0);
}

// Reads directory entry names on the blocking pool, calling cb(err, files?).
export function readdir(
  path: string,
  optionsOrCb:
    | ReaddirCallbackOptions
    | string
    | FsDataCallback<string[]>
    | null,
  cb?: FsDataCallback<string[]>,
): void {
  let done: FsDataCallback<string[]> | undefined = cb;
  let recursive = false;
  let enc = "utf8";
  let badErr: IoError | null = null;
  if (typeof optionsOrCb === "function") {
    done = optionsOrCb;
  } else if (typeof optionsOrCb === "string") {
    try {
      enc = __fscbNormalizeEncoding(optionsOrCb);
    } catch (e) {
      badErr = e;
    }
  } else if (optionsOrCb !== null) {
    recursive = optionsOrCb.recursive ?? false;
    if (optionsOrCb.encoding !== undefined) {
      try {
        enc = __fscbNormalizeEncoding(optionsOrCb.encoding);
      } catch (e) {
        badErr = e;
      }
    }
  }
  if (done === undefined) return;
  const callback = done;
  if (badErr !== null) {
    __fscbDeliverValErr<string[]>(callback, badErr);
    return;
  }
  const useEnc = enc;
  __fscbRunValue<string[]>(move () => {
    const opts: { withFileTypes: false; recursive: boolean } = {
      withFileTypes: false,
      recursive,
    };
    const names = readdirSync(path, opts);
    if (useEnc === "utf8" || useEnc === "buffer") return names;
    let encoded: string[] = [];
    for (const name of names) encoded.push(__fscbEncodePath(name, useEnc));
    return encoded;
  }, callback);
}

// Reads directory entries as Dirents on the blocking pool, calling cb(err, entries?).
export function readdirEntries(
  path: string,
  optionsOrCb: ReaddirCallbackOptions | FsDataCallback<Dirent[]>,
  cb?: FsDataCallback<Dirent[]>,
): void {
  let done: FsDataCallback<Dirent[]> | undefined = cb;
  let recursive = false;
  if (typeof optionsOrCb === "function") {
    done = optionsOrCb;
  } else {
    recursive = optionsOrCb.recursive ?? false;
  }
  if (done === undefined) return;
  const callback = done;
  __fscbRunValue<Dirent[]>(move () => {
    const opts: { withFileTypes: true; recursive: boolean } = {
      withFileTypes: true,
      recursive,
    };
    return readdirSync(path, opts);
  }, callback);
}

// Renames oldPath to newPath on the blocking pool, calling cb(err).
export function rename(
  oldPath: string,
  newPath: string,
  cb: FsErrCallback,
): void {
  __fscbRunVoid(move () => renameSync(oldPath, newPath), cb);
}

// Removes a file or directory on the blocking pool, calling cb(err).
export function rm(
  path: string,
  optionsOrCb: RmOptions | FsErrCallback,
  cb?: FsErrCallback,
): void {
  if (typeof optionsOrCb === "function") {
    const done = optionsOrCb;
    __fscbRunVoid(move () => rmSync(path), done);
    return;
  }
  if (cb === undefined) return;
  const rec = optionsOrCb.recursive ?? false;
  const force = optionsOrCb.force ?? false;
  __fscbRunVoid(move () => rmSync(path, { recursive: rec, force }), cb);
}

// Removes a directory on the blocking pool, supporting recursive and retry options.
export function rmdir(
  path: string,
  optionsOrCb: RmdirCallbackOptions | FsErrCallback,
  cb?: FsErrCallback,
): void {
  let done: FsErrCallback | undefined = cb;
  let recursive = false;
  let maxRetries: i64 = 0;
  let retryDelay: i64 = 100;
  if (typeof optionsOrCb === "function") {
    done = optionsOrCb;
  } else {
    recursive = optionsOrCb.recursive ?? false;
    maxRetries = optionsOrCb.maxRetries ?? 0;
    retryDelay = optionsOrCb.retryDelay ?? 100;
  }
  if (done === undefined) return;
  const callback = done;
  setTimeout(async () => {
    let attempt: i64 = 0;
    while (true) {
      try {
        await spawnBlocking(() => __fscbRmdirOnce(path, recursive));
        callback(null);
        return;
      } catch (e) {
        const retryable =
          e.code === "EBUSY" ||
          e.code === "EMFILE" ||
          e.code === "ENFILE" ||
          e.code === "ENOTEMPTY" ||
          e.code === "EPERM";
        if (!retryable || attempt >= maxRetries) {
          callback(e);
          return;
        }
        attempt++;
        if (retryDelay > 0) await sleep(retryDelay);
      }
    }
  }, 0);
}

// Stats path on the blocking pool, following symlinks, calling cb(err, stats?).
export function stat(
  path: string,
  optionsOrCb: StatCallbackOptions | FsDataCallback<Stats>,
  cb?: FsDataCallback<Stats>,
): void {
  const done = typeof optionsOrCb === "function" ? optionsOrCb : cb;
  if (done === undefined) return;
  __fscbRunValue<Stats>(move () => statSync(path), done);
}

// Stats path on the blocking pool without following symlinks, calling cb(err, stats?).
export function lstat(
  path: string,
  optionsOrCb: StatCallbackOptions | FsDataCallback<Stats>,
  cb?: FsDataCallback<Stats>,
): void {
  const done = typeof optionsOrCb === "function" ? optionsOrCb : cb;
  if (done === undefined) return;
  __fscbRunValue<Stats>(move () => lstatSync(path), done);
}

// Removes a link/file on the blocking pool, calling cb(err).
export function unlink(path: string, cb: FsErrCallback): void {
  __fscbRunVoid(move () => unlinkSync(path), cb);
}

// Truncates path to len bytes (default 0) on the blocking pool, calling cb(err).
export function truncate(
  path: string,
  lenOrCb: i64 | FsErrCallback,
  cb?: FsErrCallback,
): void {
  let len: i64 = 0;
  let done: FsErrCallback | undefined = cb;
  if (typeof lenOrCb === "function") {
    done = lenOrCb;
  } else {
    len = lenOrCb;
  }
  if (done === undefined) return;
  const callback = done;
  if (len < -__FSCB_SAFE || len > __FSCB_SAFE) {
    __fscbDeliverErr(
      callback,
      __fscbOutOfRange(
        "len",
        ">= -9007199254740991 && <= 9007199254740991",
        len,
      ),
    );
    return;
  }
  const targetLen = len;
  __fscbRunVoid(move () => {
    const fd = openSync(path, constants.O_WRONLY);
    try {
      ftruncateSync(fd, targetLen);
    } finally {
      closeSync(fd);
    }
  }, callback);
}

// Changes permissions of path on the blocking pool, calling cb(err).
export function chmod(
  path: string,
  mode: i64 | string,
  cb: FsErrCallback,
): void {
  __fscbRunVoid(move () => chmodSync(path, mode), cb);
}

// Changes owner and group of path on the blocking pool, calling cb(err).
export function chown(
  path: string,
  uid: i64,
  gid: i64,
  cb: FsErrCallback,
): void {
  let badErr: IoError | null = null;
  try {
    __fscbCheckPath(path);
    if (uid < -1 || uid > 4294967295)
      throw __fscbOutOfRange("uid", ">= -1 && <= 4294967295", uid);
    if (gid < -1 || gid > 4294967295)
      throw __fscbOutOfRange("gid", ">= -1 && <= 4294967295", gid);
  } catch (e) {
    badErr = e;
  }
  if (badErr !== null) {
    __fscbDeliverErr(cb, badErr);
    return;
  }
  __fscbRunVoid(move () => {
    const atFdCwd: i32 = platform() === "darwin" ? -2 : -100;
    const owner = (uid as i32) as u32;
    const group = (gid as i32) as u32;
    const r = unsafe { fchownat(atFdCwd, cString(path), owner, group, 0) };
    if (r < 0) {
      unsafe {
        fsh_rt_errno_keep();
      }
      throw __fscbFailedLast("chown", path);
    }
  }, cb);
}

// Reads the target of a symbolic link on the blocking pool, calling cb(err, linkString?).
export function readlink(
  path: string,
  optionsOrCb:
    | EncodingCallbackOptions
    | string
    | FsDataCallback<string>
    | null,
  cb?: FsDataCallback<string>,
): void {
  let done: FsDataCallback<string> | undefined = cb;
  let enc = "utf8";
  let badErr: IoError | null = null;
  if (typeof optionsOrCb === "function") {
    done = optionsOrCb;
  } else {
    try {
      enc = __fscbExtractEncoding(optionsOrCb);
    } catch (e) {
      badErr = e;
    }
  }
  if (done === undefined) return;
  const callback = done;
  if (badErr !== null) {
    __fscbDeliverValErr<string>(callback, badErr);
    return;
  }
  const useEnc = enc;
  __fscbRunValue<string>(move () => {
    const target = readlinkSync(path);
    return __fscbEncodePath(target, useEnc);
  }, callback);
}

// Resolves the canonical absolute path on the blocking pool, calling cb(err, resolvedPath?).
export function realpath(
  path: string,
  optionsOrCb:
    | EncodingCallbackOptions
    | string
    | FsDataCallback<string>
    | null,
  cb?: FsDataCallback<string>,
): void {
  let done: FsDataCallback<string> | undefined = cb;
  let enc = "utf8";
  let badErr: IoError | null = null;
  if (typeof optionsOrCb === "function") {
    done = optionsOrCb;
  } else {
    try {
      enc = __fscbExtractEncoding(optionsOrCb);
    } catch (e) {
      badErr = e;
    }
  }
  if (done === undefined) return;
  const callback = done;
  if (badErr !== null) {
    __fscbDeliverValErr<string>(callback, badErr);
    return;
  }
  const useEnc = enc;
  __fscbRunValue<string>(move () => {
    const resolved = realpathSync(path);
    return __fscbEncodePath(resolved, useEnc);
  }, callback);
}

// Creates a symbolic link on the blocking pool, calling cb(err).
export function symlink(
  target: string,
  path: string,
  typeOrCb: "dir" | "file" | "junction" | FsErrCallback | null,
  cb?: FsErrCallback,
): void {
  if (typeof typeOrCb === "function") {
    const done = typeOrCb;
    __fscbRunVoid(move () => symlinkSync(target, path, null), done);
    return;
  }
  if (cb === undefined) return;
  const linkType = typeOrCb;
  __fscbRunVoid(move () => symlinkSync(target, path, linkType), cb);
}

// Creates a hard link on the blocking pool, calling cb(err).
export function link(
  existingPath: string,
  newPath: string,
  cb: FsErrCallback,
): void {
  __fscbRunVoid(move () => linkSync(existingPath, newPath), cb);
}

// Creates a unique temporary directory on the blocking pool, calling cb(err, directory?).
export function mkdtemp(
  prefix: string,
  optionsOrCb:
    | EncodingCallbackOptions
    | string
    | FsDataCallback<string>
    | null,
  cb?: FsDataCallback<string>,
): void {
  let done: FsDataCallback<string> | undefined = cb;
  let enc = "utf8";
  let badErr: IoError | null = null;
  if (typeof optionsOrCb === "function") {
    done = optionsOrCb;
  } else {
    try {
      enc = __fscbExtractEncoding(optionsOrCb);
    } catch (e) {
      badErr = e;
    }
  }
  if (done === undefined) return;
  const callback = done;
  if (badErr !== null) {
    __fscbDeliverValErr<string>(callback, badErr);
    return;
  }
  const useEnc = enc;
  __fscbRunValue<string>(move () => {
    const made = mkdtempSync(prefix);
    return __fscbEncodePath(made, useEnc);
  }, callback);
}

// Updates file access and modification timestamps on the blocking pool, calling cb(err).
export function utimes(
  path: string,
  atime: f64 | Date,
  mtime: f64 | Date,
  cb: FsErrCallback,
): void {
  const a = __fscbSeconds(atime);
  const m = __fscbSeconds(mtime);
  __fscbRunVoid(move () => utimesSync(path, a, m), cb);
}

// Updates symbolic link access and modification timestamps on the blocking pool, calling cb(err).
export function lutimes(
  path: string,
  atime: f64 | Date,
  mtime: f64 | Date,
  cb: FsErrCallback,
): void {
  const a = __fscbSeconds(atime);
  const m = __fscbSeconds(mtime);
  __fscbRunVoid(move () => lutimesSync(path, a, m), cb);
}

// Opens a directory stream on the blocking pool, calling cb(err, dir?).
export function opendir(
  path: string,
  optionsOrCb: OpendirCallbackOptions | FsDataCallback<Dir>,
  cb?: FsDataCallback<Dir>,
): void {
  let done: FsDataCallback<Dir> | undefined = cb;
  let recursive = false;
  let badErr: IoError | null = null;
  if (typeof optionsOrCb === "function") {
    done = optionsOrCb;
  } else {
    recursive = optionsOrCb.recursive ?? false;
    if (optionsOrCb.encoding !== undefined) {
      try {
        __fscbNormalizeEncoding(optionsOrCb.encoding);
      } catch (e) {
        badErr = e;
      }
    }
  }
  if (done === undefined) return;
  const callback = done;
  if (badErr !== null) {
    __fscbDeliverValErr<Dir>(callback, badErr);
    return;
  }
  const dirPath = path.clone();
  __fscbRunValue<Dir>(move () => {
    const opts: { withFileTypes: true; recursive: boolean } = {
      withFileTypes: true,
      recursive,
    };
    const entries = readdirSync(path, opts);
    return new Dir(dirPath, entries);
  }, callback);
}

// Opens a file descriptor on the blocking pool, calling cb(err, fd?).
export function open(
  path: string,
  flagsOrCb: string | i64 | FsDataCallback<i64>,
  modeOrCb?: i64 | FsDataCallback<i64>,
  cb?: FsDataCallback<i64>,
): void {
  let flags: string | i64 = "r";
  let mode: i64 = 0o666;
  let done: FsDataCallback<i64> | undefined = cb;
  if (typeof flagsOrCb === "function") {
    done = flagsOrCb;
  } else {
    flags = flagsOrCb;
    if (typeof modeOrCb === "function") {
      done = modeOrCb;
    } else if (modeOrCb !== undefined) {
      mode = modeOrCb;
    }
  }
  if (done === undefined) return;
  const callback = done;
  __fscbRunValue<i64>(move () => openSync(path, flags, mode), callback);
}

// Closes a file descriptor on the blocking pool, calling cb(err) if given.
export function close(fd: i64, cb?: FsErrCallback): void {
  if (cb !== undefined) {
    __fscbRunVoid(move () => closeSync(fd), cb);
    return;
  }
  setTimeout(async () => {
    try {
      await spawnBlocking(() => closeSync(fd));
    } catch (_e) {}
  }, 0);
}

// Stats an open file descriptor on the blocking pool, calling cb(err, stats?).
export function fstat(
  fd: i64,
  optionsOrCb: StatCallbackOptions | FsDataCallback<Stats>,
  cb?: FsDataCallback<Stats>,
): void {
  const done = typeof optionsOrCb === "function" ? optionsOrCb : cb;
  if (done === undefined) return;
  __fscbRunValue<Stats>(move () => fstatSync(fd), done);
}

// Truncates an open file descriptor on the blocking pool, calling cb(err).
export function ftruncate(
  fd: i64,
  lenOrCb: i64 | FsErrCallback,
  cb?: FsErrCallback,
): void {
  let len: i64 = 0;
  let done: FsErrCallback | undefined = cb;
  if (typeof lenOrCb === "function") {
    done = lenOrCb;
  } else {
    len = lenOrCb;
  }
  if (done === undefined) return;
  const targetLen = len;
  __fscbRunVoid(move () => ftruncateSync(fd, targetLen), done);
}

// Changes permissions of an open file descriptor on the blocking pool, calling cb(err).
export function fchmod(fd: i64, mode: i64, cb: FsErrCallback): void {
  __fscbRunVoid(move () => fchmodSync(fd, mode), cb);
}

// Flushes an open file descriptor's data and metadata on the blocking pool, calling cb(err).
export function fsync(fd: i64, cb: FsErrCallback): void {
  __fscbRunVoid(move () => fsyncSync(fd), cb);
}

// Flushes an open file descriptor's data on the blocking pool, calling cb(err).
export function fdatasync(fd: i64, cb: FsErrCallback): void {
  __fscbRunVoid(move () => fdatasyncSync(fd), cb);
}

function __fscbCheckTime(t: f64): void throws IoError {
  if (t - t === 0.0) return;
  const label = t !== t ? "NaN" : t > 0.0 ? "Infinity" : "-Infinity";
  let e = new IoError(
    'The "time" argument must be an instance of Date or an Time in seconds. Received type number (' +
      label +
      ")",
  );
  e.code = "ERR_INVALID_ARG_TYPE";
  throw e;
}

function __fscbUtimeSpec(time: f64): [i64, i64] {
  let sec = time as i64;
  let nsec = ((time - (sec as f64)) * 1000000000.0) as i64;
  nsec -= nsec % 1000;
  if (nsec < 0) {
    nsec += 1000000000;
    sec -= 1;
  }
  return [sec, nsec];
}

function __fscbFailedFd(syscall: string): IoError {
  const raw = lastError();
  const code = raw.code;
  const detail = raw.message;
  let e = new IoError(code + ": " + detail.toLowerCase() + ", " + syscall);
  e.code = code;
  e.syscall = syscall;
  return e;
}

// Updates access and modification timestamps of an open file descriptor synchronously.
@blocking
export function futimesSync(
  fd: i64,
  atime: f64 | Date,
  mtime: f64 | Date,
): void throws IoError {
  if (fd < 0 || fd > 2147483647)
    throw __fscbOutOfRange("fd", ">= 0 && <= 2147483647", fd);
  const a = __fscbSeconds(atime);
  const m = __fscbSeconds(mtime);
  __fscbCheckTime(a);
  __fscbCheckTime(m);
  const [asec, ansec] = __fscbUtimeSpec(a);
  const [msec, mnsec] = __fscbUtimeSpec(m);
  const ts: i64[] = [asec, ansec, msec, mnsec];
  const r = unsafe { futimens(fd as i32, ptrOf(ts[0])) };
  if (r < 0) {
    unsafe {
      fsh_rt_errno_keep();
    }
    throw __fscbFailedFd("futime");
  }
}

// Updates access and modification timestamps of an open file descriptor on the blocking pool,
// calling cb(err).
export function futimes(
  fd: i64,
  atime: f64 | Date,
  mtime: f64 | Date,
  cb: FsErrCallback,
): void {
  const a = __fscbSeconds(atime);
  const m = __fscbSeconds(mtime);
  __fscbRunVoid(move () => futimesSync(fd, a, m), cb);
}

async function __fscbReadAsync(
  fd: i64,
  buffer: u8[],
  offset: i64,
  length: i64,
  position: i64 | null,
  cb: FsReadCallback,
): Promise<void> {
  const res = await spawnBlocking(
    (): { err: IoError | null; bytesRead: i64; buf: u8[] } => {
      let b = buffer;
      try {
        const n = readSync(fd, b, offset, length, position);
        return { err: null, bytesRead: n, buf: b };
      } catch (e) {
        return { err: e, bytesRead: 0, buf: b };
      }
    },
  );
  cb(res.err, res.bytesRead, res.buf);
}

// Reads bytes from an open file descriptor into buffer on the blocking pool, calling
// cb(err, bytesRead, buffer).
export function read(
  fd: i64,
  buffer: u8[],
  offsetOrCb: i64 | FsReadCallback,
  length?: i64,
  position?: i64 | null,
  cb?: FsReadCallback,
): void {
  let offset: i64 = 0;
  let len: i64 = buffer.length as i64;
  let pos: i64 | null = null;
  let done: FsReadCallback | undefined = cb;
  if (typeof offsetOrCb === "function") {
    done = offsetOrCb;
  } else {
    offset = offsetOrCb;
    len = length ?? (buffer.length as i64) - offset;
    pos = position ?? null;
  }
  if (done === undefined) return;
  const callback = done;
  const arg = { fd, buffer, offset, len, pos };
  setTimeout(
    (
      a: {
        fd: i64;
        buffer: u8[];
        offset: i64;
        len: i64;
        pos: i64 | null;
      },
      c: FsReadCallback,
    ) => __fscbReadAsync(a.fd, a.buffer, a.offset, a.len, a.pos, c),
    0,
    arg,
    callback,
  );
}

// Writes buffer or string data to an open file descriptor on the blocking pool, calling
// cb(err, bytesWritten?).
export function write(
  fd: i64,
  data: string | u8[],
  second: i64 | FsWriteCallback | null,
  third?: i64 | string | FsWriteCallback | null,
  fourth?: i64 | FsWriteCallback | null,
  cb?: FsWriteCallback,
): void {
  if (typeof second === "function") {
    const done = second;
    __fscbRunValue<i64>(move () => {
      if (typeof data === "string") return writeSync(fd, data);
      return writeSync(fd, data, 0, data.length as i64, null);
    }, done);
    return;
  }
  if (typeof third === "function") {
    const done = third;
    const at = second;
    __fscbRunValue<i64>(move () => {
      if (typeof data === "string") return writeSync(fd, data, at);
      return writeSync(fd, data, at ?? 0, null, null);
    }, done);
    return;
  }
  if (typeof fourth === "function") {
    const done = fourth;
    if (typeof data === "string") {
      let enc = "utf8";
      let badErr: IoError | null = null;
      if (typeof third === "string") {
        try {
          enc = __fscbNormalizeEncoding(third);
        } catch (e) {
          badErr = e;
        }
      }
      if (badErr !== null) {
        __fscbDeliverValErr<i64>(done, badErr);
        return;
      }
      const pos = second;
      const useEnc = enc;
      __fscbRunValue<i64>(move () => {
        const bytes = __fscbEncodeText(data, useEnc);
        return writeSync(fd, bytes, 0, bytes.length as i64, pos);
      }, done);
      return;
    }
    const offset = second ?? 0;
    const len = typeof third === "number" ? third : null;
    __fscbRunValue<i64>(
      move () => writeSync(fd, data, offset, len, null),
      done,
    );
    return;
  }
  if (cb === undefined) return;
  const done = cb;
  if (typeof data === "string") {
    const pos = second;
    __fscbRunValue<i64>(move () => writeSync(fd, data, pos), done);
    return;
  }
  const offset = second ?? 0;
  const len = typeof third === "number" ? third : null;
  const pos = fourth ?? null;
  __fscbRunValue<i64>(move () => writeSync(fd, data, offset, len, pos), done);
}

// Tests whether path exists on the blocking pool, calling cb(exists).
export function exists(path: string, cb: (exists: boolean) => void): void {
  setTimeout(async () => {
    const ok = await spawnBlocking(() => existsSync(path));
    cb(ok);
  }, 0);
}
