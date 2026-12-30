import {
  appendFileSync,
  closeSync,
  constants,
  Dirent,
  ftruncateSync,
  fsyncSync,
  lstatSync,
  mkdtempSync,
  openSync,
  readdirSync,
  readFileSync,
  readlinkSync,
  readSync,
  realpathSync,
  rmSync,
  Stats,
  statSync,
  unlinkSync,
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

export type ReadFileOptions = {
  encoding?: string | null;
  flag?: string;
  signal?: AbortSignal;
};

export type WriteFileOptions = {
  encoding?: string | null;
  mode?: i64;
  flag?: string;
  flush?: boolean;
  signal?: AbortSignal;
};

export type AppendFileOptions = {
  encoding?: string | null;
  mode?: i64;
  flag?: string;
  flush?: boolean;
};

export type EncodingOptions = {
  encoding?: string | null;
};

export type StatOptions = {
  bigint?: boolean;
};

export type RmdirOptions = {
  maxRetries?: i64;
  retryDelay?: i64;
  recursive?: boolean;
};

export type OpendirOptions = {
  encoding?: string | null;
  bufferSize?: i64;
  recursive?: boolean;
};

const __FSP_SAFE: i64 = 9007199254740991;

function __fspInvalid(message: string): IoError {
  let e = new IoError(message);
  e.code = "ERR_INVALID_ARG_VALUE";
  return e;
}

function __fspOutOfRange(name: string, range: string, n: i64): IoError {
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

function __fspAbortError(): IoError {
  let e = new IoError("The operation was aborted");
  e.code = "ABORT_ERR";
  return e;
}

function __fspDirClosed(): IoError {
  let e = new IoError("Directory handle was closed");
  e.code = "ERR_DIR_CLOSED";
  return e;
}

function __fspCheckPath(path: string): void throws IoError {
  if (path.includes("\0"))
    throw __fspInvalid(
      "The argument 'path' must be a string, Uint8Array, or URL without null bytes. Received '" +
        path.replaceAll("\0", "\\x00") +
        "'",
    );
}

function __fspFailedLast(syscall: string, path: string): IoError {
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

// Normalizes a Node encoding name to its canonical lowercase label.
function __fspNormalizeEncoding(raw: string): string throws IoError {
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
  throw __fspInvalid("Unknown encoding: " + raw);
}

function __fspExtractEncoding(
  options: EncodingOptions | string | null | undefined,
): string throws IoError {
  if (options === null || options === undefined) return "utf8";
  if (typeof options === "string") return __fspNormalizeEncoding(options);
  const enc = options.encoding;
  if (enc === null || enc === undefined) return "utf8";
  return __fspNormalizeEncoding(enc);
}

function __fspEncodeText(text: string, enc: string): u8[] throws IoError {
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
  throw __fspInvalid("Unknown encoding: " + enc);
}

function __fspDecodeBytes(bytes: Ref<u8[]>, enc: string): string throws IoError {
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
  throw __fspInvalid("Unknown encoding: " + enc);
}

function __fspEncodePath(path: string, enc: string): string throws IoError {
  if (enc === "utf8" || enc === "buffer") return path;
  const bytes = new TextEncoder().encode(path);
  return __fspDecodeBytes(bytes, enc);
}

@blocking
function __fspReadWithFlag(path: string, flag: string): u8[] throws IoError {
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
function __fspWriteWithOptions(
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

function __fspEncodeData(
  data: string | u8[],
  enc: string,
): u8[] throws IoError {
  if (typeof data === "string") return __fspEncodeText(data, enc);
  return data;
}

type __DirState = {
  entries: Dirent[];
  index: usize;
  closed: boolean;
};

type __DirBox = {
  lock: Lock<__DirState>;
};

class __DirCloseGuard {
  #box: shared<__DirBox>;
  constructor(box: shared<__DirBox>) {
    this.#box = box;
  }
  [Symbol.dispose](): void {
    this.#box.lock.update((s: Mut<__DirState>) => {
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
  #box: shared<__DirBox>;

  constructor(path: string, entries: Dirent[]) {
    this.path = path;
    this.#box = shared<__DirBox>({
      lock: new Lock<__DirState>({ entries, index: 0, closed: false }),
    });
  }

  readSync(): Dirent | null throws IoError {
    let closed = false;
    let next: Dirent | null = null;
    this.#box.lock.update((s: Mut<__DirState>) => {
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
    if (closed) throw __fspDirClosed();
    return next;
  }

  async read(): Promise<Dirent | null> throws IoError {
    return this.readSync();
  }

  closeSync(): void throws IoError {
    let alreadyClosed = false;
    this.#box.lock.update((s: Mut<__DirState>) => {
      if (s.closed) {
        alreadyClosed = true;
        return;
      }
      s.closed = true;
      s.entries = [];
    });
    if (alreadyClosed) throw __fspDirClosed();
  }

  async close(): Promise<void> throws IoError {
    this.closeSync();
  }

  #closeIfOpen(): void {
    this.#box.lock.update((s: Mut<__DirState>) => {
      if (!s.closed) {
        s.closed = true;
        s.entries = [];
      }
    });
  }

  async *[Symbol.asyncIterator](): AsyncGenerator<Dirent> {
    using _guard = new __DirCloseGuard(this.#box.clone());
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

export async function stat(
  path: string,
  _options: StatOptions = {},
): Promise<Stats> throws IoError {
  return await spawnBlocking(() => statSync(path));
}

export async function lstat(
  path: string,
  _options: StatOptions = {},
): Promise<Stats> throws IoError {
  return await spawnBlocking(() => lstatSync(path));
}

export async function unlink(path: string): Promise<void> throws IoError {
  await spawnBlocking(() => unlinkSync(path));
}

function __fspRmdirOnce(
  path: string,
  recursive: boolean,
): void throws IoError {
  __fspCheckPath(path);
  const atFdCwd: i32 = platform() === "darwin" ? -2 : -100;
  const atRemoveDir: i32 = platform() === "darwin" ? 0x0080 : 0x0200;
  if (recursive) {
    const st = lstatSync(path);
    if (!st.isDirectory()) {
      const r = unsafe { unlinkat(atFdCwd, cString(path), atRemoveDir) };
      if (r < 0) throw __fspFailedLast("rmdir", path);
    }
    rmSync(path, { recursive: true, force: false });
    return;
  }
  const r = unsafe { unlinkat(atFdCwd, cString(path), atRemoveDir) };
  if (r < 0) throw __fspFailedLast("rmdir", path);
}

export async function rmdir(
  path: string,
  options: RmdirOptions = {},
): Promise<void> throws IoError {
  const recursive = options.recursive ?? false;
  const maxRetries = options.maxRetries ?? 0;
  const retryDelay = options.retryDelay ?? 100;
  let attempt: i64 = 0;
  while (true) {
    try {
      await spawnBlocking(() => __fspRmdirOnce(path, recursive));
      return;
    } catch (e) {
      const retryable =
        e.code === "EBUSY" ||
        e.code === "EMFILE" ||
        e.code === "ENFILE" ||
        e.code === "ENOTEMPTY" ||
        e.code === "EPERM";
      if (!retryable || attempt >= maxRetries) throw e;
      attempt++;
      if (retryDelay > 0) await sleep(retryDelay);
    }
  }
}

export async function truncate(
  path: string,
  len: i64 = 0,
): Promise<void> throws IoError {
  if (len < -__FSP_SAFE || len > __FSP_SAFE)
    throw __fspOutOfRange(
      "len",
      ">= -9007199254740991 && <= 9007199254740991",
      len,
    );
  await spawnBlocking(() => {
    const fd = openSync(path, constants.O_WRONLY);
    try {
      ftruncateSync(fd, len);
    } finally {
      closeSync(fd);
    }
  });
}

export async function opendir(
  path: string,
  options: OpendirOptions = {},
): Promise<Dir> throws IoError {
  if (options.encoding !== undefined)
    __fspNormalizeEncoding(options.encoding);
  const recursive = options.recursive ?? false;
  const dirPath = path.clone();
  const entries = await spawnBlocking(() => {
    const opts: { withFileTypes: true; recursive: boolean } = {
      withFileTypes: true,
      recursive,
    };
    return readdirSync(path, opts);
  });
  return new Dir(dirPath, entries);
}

export async function chown(
  path: string,
  uid: i64,
  gid: i64,
): Promise<void> throws IoError {
  __fspCheckPath(path);
  if (uid < -1 || uid > 4294967295)
    throw __fspOutOfRange("uid", ">= -1 && <= 4294967295", uid);
  if (gid < -1 || gid > 4294967295)
    throw __fspOutOfRange("gid", ">= -1 && <= 4294967295", gid);
  await spawnBlocking(() => {
    const atFdCwd: i32 = platform() === "darwin" ? -2 : -100;
    const owner = (uid as i32) as u32;
    const group = (gid as i32) as u32;
    const r = unsafe { fchownat(atFdCwd, cString(path), owner, group, 0) };
    if (r < 0) throw __fspFailedLast("chown", path);
  });
}

// Standalone-testable option wrappers for the six functions whose options argument was added.
export async function __fspReadFileSyncBacked(
  path: string,
  options: ReadFileOptions | string | null = null,
): Promise<u8[]> throws IoError {
  let flag: string | undefined = undefined;
  if (typeof options === "string") {
    __fspNormalizeEncoding(options);
  } else if (options !== null) {
    if (options.signal !== undefined && options.signal.aborted)
      throw __fspAbortError();
    if (options.encoding !== undefined)
      __fspNormalizeEncoding(options.encoding);
    flag = options.flag;
  }
  if (flag === undefined || flag === "r")
    return await spawnBlocking(() => readFileSync(path));
  const useFlag = flag;
  return await spawnBlocking(() => __fspReadWithFlag(path, useFlag));
}

export async function __fspReadFileTextSyncBacked(
  path: string,
  options: ReadFileOptions | string | null = null,
): Promise<string> throws IoError {
  let enc = "utf8";
  let flag: string | undefined = undefined;
  if (typeof options === "string") {
    enc = __fspNormalizeEncoding(options);
  } else if (options !== null) {
    if (options.signal !== undefined && options.signal.aborted)
      throw __fspAbortError();
    if (options.encoding !== undefined)
      enc = __fspNormalizeEncoding(options.encoding);
    flag = options.flag;
  }
  let bytes: u8[] = [];
  if (flag === undefined || flag === "r") {
    bytes = await spawnBlocking(() => readFileSync(path));
  } else {
    const useFlag = flag;
    bytes = await spawnBlocking(() => __fspReadWithFlag(path, useFlag));
  }
  return __fspDecodeBytes(bytes, enc);
}

export async function __fspWriteFileSyncBacked(
  path: string,
  data: string | u8[],
  options: WriteFileOptions | string | null = null,
): Promise<void> throws IoError {
  let enc = "utf8";
  let flag: string | undefined = undefined;
  let mode: i64 | undefined = undefined;
  let flush = false;
  if (typeof options === "string") {
    enc = __fspNormalizeEncoding(options);
  } else if (options !== null) {
    if (options.signal !== undefined && options.signal.aborted)
      throw __fspAbortError();
    if (options.encoding !== undefined)
      enc = __fspNormalizeEncoding(options.encoding);
    flag = options.flag;
    mode = options.mode;
    flush = options.flush ?? false;
  }
  const bytes = __fspEncodeData(data, enc);
  if ((flag === undefined || flag === "w") && mode === undefined && !flush) {
    await spawnBlocking(() => writeFileSync(path, bytes));
    return;
  }
  const useFlag = flag ?? "w";
  const useMode = mode ?? 0o666;
  await spawnBlocking(() =>
    __fspWriteWithOptions(path, bytes, useFlag, useMode, flush),
  );
}

export async function __fspAppendFileSyncBacked(
  path: string,
  data: string | u8[],
  options: AppendFileOptions | string | null = null,
): Promise<void> throws IoError {
  let enc = "utf8";
  let flag: string | undefined = undefined;
  let mode: i64 | undefined = undefined;
  let flush = false;
  if (typeof options === "string") {
    enc = __fspNormalizeEncoding(options);
  } else if (options !== null) {
    if (options.encoding !== undefined)
      enc = __fspNormalizeEncoding(options.encoding);
    flag = options.flag;
    mode = options.mode;
    flush = options.flush ?? false;
  }
  const bytes = __fspEncodeData(data, enc);
  if ((flag === undefined || flag === "a") && mode === undefined && !flush) {
    await spawnBlocking(() => appendFileSync(path, bytes));
    return;
  }
  const useFlag = flag ?? "a";
  const useMode = mode ?? 0o666;
  await spawnBlocking(() =>
    __fspWriteWithOptions(path, bytes, useFlag, useMode, flush),
  );
}

export async function __fspMkdtempSyncBacked(
  prefix: string,
  options: EncodingOptions | string | null = null,
): Promise<string> throws IoError {
  const enc = __fspExtractEncoding(options);
  const made = await spawnBlocking(() => mkdtempSync(prefix));
  return __fspEncodePath(made, enc);
}

export async function __fspReadlinkSyncBacked(
  path: string,
  options: EncodingOptions | string | null = null,
): Promise<string> throws IoError {
  const enc = __fspExtractEncoding(options);
  const target = await spawnBlocking(() => readlinkSync(path));
  return __fspEncodePath(target, enc);
}

export async function __fspRealpathSyncBacked(
  path: string,
  options: EncodingOptions | string | null = null,
): Promise<string> throws IoError {
  const enc = __fspExtractEncoding(options);
  const resolved = await spawnBlocking(() => realpathSync(path));
  return __fspEncodePath(resolved, enc);
}
