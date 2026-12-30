import {
  accessSync,
  appendFileSync,
  chmodSync,
  closeSync,
  constants,
  copyFileSync,
  Dirent,
  fsyncSync,
  lstatSync,
  mkdirSync,
  openSync,
  readdirSync,
  readlinkSync,
  readSync,
  realpathSync,
  statSync,
  symlinkSync,
  unlinkSync,
  utimesSync,
  writeSync,
} from "std:fs";
import { basename, dirname, isAbsolute, matchesGlob, resolve } from "std:path";

export type ReadStreamOptions = {
  flags?: string;
  encoding?: string | null;
  fd?: i64;
  mode?: i64;
  autoClose?: boolean;
  emitClose?: boolean;
  start?: i64;
  end?: i64;
  highWaterMark?: i64;
};

export type WriteStreamOptions = {
  flags?: string;
  encoding?: string | null;
  fd?: i64;
  mode?: i64;
  autoClose?: boolean;
  emitClose?: boolean;
  start?: i64;
  highWaterMark?: i64;
  flush?: boolean;
};

export type CopyOptions = {
  recursive?: boolean;
  force?: boolean;
  errorOnExist?: boolean;
  preserveTimestamps?: boolean;
  dereference?: boolean;
};

export type AppendFileOptions = {
  encoding?: string | null;
  mode?: i64;
  flag?: string;
  flush?: boolean;
};

export type GlobOptions = {
  cwd?: string;
  exclude?: string[];
};

function __fsInvalid(message: string): IoError {
  let e = new IoError(message);
  e.code = "ERR_INVALID_ARG_VALUE";
  return e;
}

function __fsOutOfRange(name: string, range: string, n: i64): IoError {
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

function __fsNormalizeEncoding(raw: string): string throws IoError {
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
  throw __fsInvalid("Unknown encoding: " + raw);
}

function __fsEncodeText(text: string, enc: string): u8[] throws IoError {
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
  throw __fsInvalid("Unknown encoding: " + enc);
}

function __fsDecodeBytes(bytes: Ref<u8[]>, enc: string): string throws IoError {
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
  throw __fsInvalid("Unknown encoding: " + enc);
}

function __fsEncodeData(data: string | u8[], enc: string): u8[] throws IoError {
  if (typeof data === "string") return __fsEncodeText(data, enc);
  return data;
}

type __FsReadState = {
  fd: i64;
  closed: boolean;
  destroyed: boolean;
  pos: i64;
  end: i64;
  highWaterMark: i64;
  bytesRead: i64;
  autoClose: boolean;
  encoding: string | null;
};

type __FsReadBox = {
  lock: Lock<__FsReadState>;
};

function __fsCloseReadBox(box: Ref<shared<__FsReadBox>>, onlyAuto: boolean): void {
  const fd = box.lock.update((s: Mut<__FsReadState>): i64 => {
    if (s.closed) return -1;
    if (onlyAuto && !s.autoClose) return -1;
    s.closed = true;
    const f = s.fd;
    s.fd = -1;
    return f;
  });
  if (fd >= 0) {
    try {
      closeSync(fd);
    } catch (_e) {}
  }
}

class __FsReadAutoClose {
  #box: shared<__FsReadBox>;
  constructor(box: shared<__FsReadBox>) {
    this.#box = box;
  }
  [Symbol.dispose](): void {
    __fsCloseReadBox(this.#box, true);
  }
}

async function* __fsReadChunks(box: shared<__FsReadBox>): AsyncGenerator<u8[]> {
  const _guard = shared({ guard: new __FsReadAutoClose(box.clone()) });
  while (true) {
    const step = box.lock.update(
      (s: Mut<__FsReadState>): { fd: i64; pos: i64; size: i64 } => {
        if (s.closed || s.fd < 0) return { fd: -1, pos: 0, size: 0 };
        let want = s.highWaterMark;
        if (s.end >= 0) {
          if (s.pos > s.end) return { fd: -1, pos: 0, size: 0 };
          const diff = s.end - s.pos;
          if (diff < want - 1) want = diff + 1;
        }
        return { fd: s.fd, pos: s.pos, size: want };
      },
    );
    if (step.fd < 0 || step.size <= 0) return;
    const fd = step.fd;
    const pos = step.pos;
    const size = step.size;
    let chunk: u8[] = [];
    try {
      chunk = await spawnBlocking(() => {
        let buf: u8[] = new Array(size).fill(0 as u8);
        const n = readSync(fd, buf, 0, size, pos);
        if (n < size) buf.splice(n);
        return buf;
      });
    } catch (_e) {
      return;
    }
    if (chunk.length === 0) return;
    const got = chunk.length as i64;
    box.lock.update((s: Mut<__FsReadState>) => {
      s.pos += got;
      s.bytesRead += got;
    });
    yield chunk;
  }
}

type __FsWriteState = {
  fd: i64;
  closed: boolean;
  ended: boolean;
  destroyed: boolean;
  pos: i64;
  highWaterMark: i64;
  bytesWritten: i64;
  autoClose: boolean;
  flush: boolean;
  encoding: string;
  buf: u8[];
};

type __FsWriteBox = {
  lock: Lock<__FsWriteState>;
};

function __fsCloseWriteBox(
  box: Ref<shared<__FsWriteBox>>,
  onlyAuto: boolean = false,
): void {
  const fd = box.lock.update((s: Mut<__FsWriteState>): i64 => {
    if (s.closed) return -1;
    if (onlyAuto && !s.autoClose) return -1;
    s.closed = true;
    const f = s.fd;
    s.fd = -1;
    s.buf = [];
    return f;
  });
  if (fd >= 0) {
    try {
      closeSync(fd);
    } catch (_e) {}
  }
}

@blocking
function __fsWriteAll(
  fd: i64,
  bytes: Ref<u8[]>,
  pos: i64,
): i64 throws IoError {
  const total = bytes.length as i64;
  let done: i64 = 0;
  let at = pos;
  while (done < total) {
    const wrote =
      at >= 0
        ? writeSync(fd, bytes, done, total - done, at)
        : writeSync(fd, bytes, done, total - done, null);
    done += wrote;
    if (at >= 0) at += wrote;
  }
  return done;
}

// A writable file stream returned by createWriteStream(). Supports async write(), end(),
// flush(), close(), destroy(), writable() for std's WritableStream, and RAII disposal.
// Node's EventEmitter methods (.on/.once) are refused with a reason pointing to await/pipe.
export class WriteStream {
  readonly path: string;
  #box: shared<__FsWriteBox>;

  constructor(
    path: string,
    fd: i64,
    pos: i64,
    highWaterMark: i64,
    autoClose: boolean,
    flush: boolean,
    encoding: string,
  ) {
    this.path = path;
    this.#box = shared<__FsWriteBox>({
      lock: new Lock<__FsWriteState>({
        fd,
        closed: false,
        ended: false,
        destroyed: false,
        pos,
        highWaterMark,
        bytesWritten: 0,
        autoClose,
        flush,
        encoding,
        buf: [],
      }),
    });
  }

  get fd(): i64 {
    return this.#box.lock.update((s: Mut<__FsWriteState>) => s.fd);
  }

  get closed(): boolean {
    return this.#box.lock.update((s: Mut<__FsWriteState>) => s.closed);
  }

  get destroyed(): boolean {
    return this.#box.lock.update((s: Mut<__FsWriteState>) => s.destroyed);
  }

  get writableEnded(): boolean {
    return this.#box.lock.update((s: Mut<__FsWriteState>) => s.ended);
  }

  get bytesWritten(): i64 {
    return this.#box.lock.update((s: Mut<__FsWriteState>) => s.bytesWritten);
  }

  async flush(): Promise<void> throws IoError {
    const work = this.#box.lock.update(
      (s: Mut<__FsWriteState>): { fd: i64; pos: i64; bytes: u8[] } => {
        if (s.closed || s.fd < 0 || s.buf.length === 0)
          return { fd: -1, pos: -1, bytes: [] };
        const bytes = s.buf.splice(0);
        const pos = s.pos;
        if (s.pos >= 0) s.pos += bytes.length as i64;
        return { fd: s.fd, pos, bytes };
      },
    );
    if (work.fd < 0 || work.bytes.length === 0) return;
    const fd = work.fd;
    const pos = work.pos;
    const bytes = work.bytes;
    let wrote: i64 = 0;
    try {
      wrote = await spawnBlocking(() => __fsWriteAll(fd, bytes, pos));
    } catch (e) {
      __fsCloseWriteBox(this.#box, true);
      throw e;
    }
    this.#box.lock.update((s: Mut<__FsWriteState>) => {
      s.bytesWritten += wrote;
    });
  }

  async write(
    chunk: string | u8[],
    encoding?: string,
  ): Promise<boolean> throws IoError {
    const check = this.#box.lock.update(
      (s: Mut<__FsWriteState>): { err: string; enc: string } => {
        if (s.ended) return { err: "ended", enc: s.encoding };
        if (s.closed || s.destroyed || s.fd < 0)
          return { err: "closed", enc: s.encoding };
        return { err: "", enc: s.encoding };
      },
    );
    if (check.err === "ended") {
      let e = new IoError("write after end");
      e.code = "ERR_STREAM_WRITE_AFTER_END";
      throw e;
    }
    if (check.err === "closed") {
      let e = new IoError("stream closed");
      e.code = "EBADF";
      throw e;
    }
    const enc =
      encoding !== undefined ? __fsNormalizeEncoding(encoding) : check.enc;
    const bytes = __fsEncodeData(chunk, enc);
    const shouldFlush = this.#box.lock.update((s: Mut<__FsWriteState>): boolean => {
      for (const b of bytes) s.buf.push(b);
      return (s.buf.length as i64) >= s.highWaterMark;
    });
    if (shouldFlush) await this.flush();
    return true;
  }

  async end(chunk?: string | u8[], encoding?: string): Promise<void> throws IoError {
    if (chunk !== undefined) await this.write(chunk, encoding);
    const already = this.#box.lock.update((s: Mut<__FsWriteState>): boolean => {
      if (s.ended) return true;
      s.ended = true;
      return false;
    });
    if (already) return;
    await this.flush();
    const finish = this.#box.lock.update(
      (s: Mut<__FsWriteState>): { fd: i64; doFlush: boolean; doClose: boolean } => {
        if (s.closed || s.fd < 0)
          return { fd: -1, doFlush: false, doClose: false };
        const fd = s.fd;
        const doFlush = s.flush;
        const doClose = s.autoClose;
        if (doClose) {
          s.closed = true;
          s.fd = -1;
        }
        return { fd, doFlush, doClose };
      },
    );
    if (finish.fd >= 0) {
      const fd = finish.fd;
      const doFlush = finish.doFlush;
      const doClose = finish.doClose;
      await spawnBlocking(() => {
        try {
          if (doFlush) fsyncSync(fd);
        } finally {
          if (doClose) closeSync(fd);
        }
      });
    }
  }

  __autoClose(): void {
    __fsCloseWriteBox(this.#box, true);
  }

  close(): void {
    __fsCloseWriteBox(this.#box, false);
  }

  destroy(): void {
    this.#box.lock.update((s: Mut<__FsWriteState>) => {
      s.destroyed = true;
    });
    this.close();
  }

  writable(): WritableStream<u8[]> {
    const box = this.#box.clone();
    const closeBox = this.#box.clone();
    const abortBox = this.#box.clone();
    return new WritableStream<u8[]>({
      write: move (chunk: u8[]) => {
        const step = box.lock.update(
          (s: Mut<__FsWriteState>): { fd: i64; pos: i64 } => {
            if (s.closed || s.fd < 0) return { fd: -1, pos: -1 };
            const pos = s.pos;
            if (s.pos >= 0) s.pos += chunk.length as i64;
            return { fd: s.fd, pos };
          },
        );
        if (step.fd < 0 || chunk.length === 0) return;
        try {
          const wrote = __fsWriteAll(step.fd, chunk, step.pos);
          box.lock.update((s: Mut<__FsWriteState>) => {
            s.bytesWritten += wrote;
          });
        } catch (_e) {}
      },
      close: move () => {
        __fsCloseWriteBox(closeBox);
      },
      abort: move (_reason: string) => {
        __fsCloseWriteBox(abortBox);
      },
    });
  }

  on<F = () => void>(event: string, _listener?: F): void throws TypeError {
    throw new TypeError(
      'WriteStream.on("' +
        event +
        '") is not supported in Fish; await write(chunk), end(), or readStream.pipe(writeStream) instead of Node EventEmitter listeners',
    );
  }

  once<F = () => void>(event: string, _listener?: F): void throws TypeError {
    throw new TypeError(
      'WriteStream.once("' +
        event +
        '") is not supported in Fish; await write(chunk), end(), or readStream.pipe(writeStream) instead of Node EventEmitter listeners',
    );
  }

  addListener<F = () => void>(
    event: string,
    _listener?: F,
  ): void throws TypeError {
    throw new TypeError(
      'WriteStream.addListener("' +
        event +
        '") is not supported in Fish; await write(chunk), end(), or readStream.pipe(writeStream) instead of Node EventEmitter listeners',
    );
  }

  off<F = () => void>(event: string, _listener?: F): void throws TypeError {
    throw new TypeError(
      'WriteStream.off("' +
        event +
        '") is not supported in Fish; await write(chunk), end(), or readStream.pipe(writeStream) instead of Node EventEmitter listeners',
    );
  }

  removeListener<F = () => void>(
    event: string,
    _listener?: F,
  ): void throws TypeError {
    throw new TypeError(
      'WriteStream.removeListener("' +
        event +
        '") is not supported in Fish; await write(chunk), end(), or readStream.pipe(writeStream) instead of Node EventEmitter listeners',
    );
  }

  async [Symbol.asyncDispose](): Promise<void> {
    if (!this.closed && !this.writableEnded) {
      try {
        await this.end();
      } catch (_e) {}
    }
    this.close();
  }

  [Symbol.dispose](): void {
    this.close();
  }
}

// A readable file stream returned by createReadStream(). Wraps std's ReadableStream<u8[]>,
// supports `for await`, `pipe(dest)`, `text()`, `close()`, `destroy()`, and RAII fd cleanup.
// Node's EventEmitter methods (.on/.once) are refused with a reason pointing to for await / pipe.
export class ReadStream {
  readonly path: string;
  readonly encoding: string | null;
  #box: shared<__FsReadBox>;

  constructor(
    path: string,
    fd: i64,
    start: i64,
    end: i64,
    highWaterMark: i64,
    autoClose: boolean,
    encoding: string | null,
  ) {
    this.path = path;
    this.encoding = encoding;
    this.#box = shared<__FsReadBox>({
      lock: new Lock<__FsReadState>({
        fd,
        closed: false,
        destroyed: false,
        pos: start,
        end,
        highWaterMark,
        bytesRead: 0,
        autoClose,
        encoding,
      }),
    });
  }

  get fd(): i64 {
    return this.#box.lock.update((s: Mut<__FsReadState>) => s.fd);
  }

  get closed(): boolean {
    return this.#box.lock.update((s: Mut<__FsReadState>) => s.closed);
  }

  get destroyed(): boolean {
    return this.#box.lock.update((s: Mut<__FsReadState>) => s.destroyed);
  }

  get bytesRead(): i64 {
    return this.#box.lock.update((s: Mut<__FsReadState>) => s.bytesRead);
  }

  readable(): ReadableStream<u8[]> {
    return ReadableStream.from(__fsReadChunks(this.#box.clone()));
  }

  async *[Symbol.asyncIterator](): AsyncGenerator<u8[]> {
    using _guard = new __FsReadAutoClose(this.#box.clone());
    const stream = this.readable();
    for await (const chunk of stream) {
      yield chunk;
    }
  }

  async *text(): AsyncGenerator<string> {
    using _guard = new __FsReadAutoClose(this.#box.clone());
    const enc = this.encoding ?? "utf8";
    const stream = this.readable();
    for await (const chunk of stream) {
      let decoded = "";
      try {
        decoded = __fsDecodeBytes(chunk, enc);
      } catch (_e) {
        decoded = new TextDecoder().decode(chunk);
      }
      yield decoded;
    }
  }

  async pipe(
    dest: Ref<WriteStream>,
    options: { end?: boolean } = {},
  ): Promise<void> throws IoError {
    using _guard = new __FsReadAutoClose(this.#box.clone());
    const endDest = options.end ?? true;
    const stream = this.readable();
    try {
      for await (const chunk of stream) {
        await dest.write(chunk);
      }
      if (endDest) await dest.end();
    } catch (e) {
      dest.__autoClose();
      throw e;
    }
  }

  close(): void {
    __fsCloseReadBox(this.#box, false);
  }

  destroy(): void {
    this.#box.lock.update((s: Mut<__FsReadState>) => {
      s.destroyed = true;
    });
    this.close();
  }

  on<F = () => void>(event: string, _listener?: F): void throws TypeError {
    throw new TypeError(
      'ReadStream.on("' +
        event +
        '") is not supported in Fish; use `for await (const chunk of stream)` or `await stream.pipe(dest)` instead of Node EventEmitter listeners',
    );
  }

  once<F = () => void>(event: string, _listener?: F): void throws TypeError {
    throw new TypeError(
      'ReadStream.once("' +
        event +
        '") is not supported in Fish; use `for await (const chunk of stream)` or `await stream.pipe(dest)` instead of Node EventEmitter listeners',
    );
  }

  addListener<F = () => void>(
    event: string,
    _listener?: F,
  ): void throws TypeError {
    throw new TypeError(
      'ReadStream.addListener("' +
        event +
        '") is not supported in Fish; use `for await (const chunk of stream)` or `await stream.pipe(dest)` instead of Node EventEmitter listeners',
    );
  }

  off<F = () => void>(event: string, _listener?: F): void throws TypeError {
    throw new TypeError(
      'ReadStream.off("' +
        event +
        '") is not supported in Fish; use `for await (const chunk of stream)` or `await stream.pipe(dest)` instead of Node EventEmitter listeners',
    );
  }

  removeListener<F = () => void>(
    event: string,
    _listener?: F,
  ): void throws TypeError {
    throw new TypeError(
      'ReadStream.removeListener("' +
        event +
        '") is not supported in Fish; use `for await (const chunk of stream)` or `await stream.pipe(dest)` instead of Node EventEmitter listeners',
    );
  }

  async [Symbol.asyncDispose](): Promise<void> {
    this.close();
  }

  [Symbol.dispose](): void {
    this.close();
  }
}

@blocking
export function createReadStream(
  path: string,
  options: ReadStreamOptions | string | null = null,
): ReadStream throws IoError {
  let flags = "r";
  let mode: i64 = 0o666;
  let autoClose = true;
  let start: i64 = 0;
  let end: i64 = -1;
  let highWaterMark: i64 = 65536;
  let encoding: string | null = null;
  let givenFd: i64 = -1;
  if (typeof options === "string") {
    encoding = __fsNormalizeEncoding(options);
  } else if (options !== null) {
    if (options.flags !== undefined) flags = options.flags;
    if (options.mode !== undefined) mode = options.mode;
    if (options.autoClose !== undefined) autoClose = options.autoClose;
    if (options.start !== undefined) {
      if (options.start < 0)
        throw __fsOutOfRange("start", ">= 0", options.start);
      start = options.start;
    }
    if (options.end !== undefined) {
      if (options.end < 0) throw __fsOutOfRange("end", ">= 0", options.end);
      end = options.end;
    }
    if (options.highWaterMark !== undefined)
      highWaterMark = options.highWaterMark;
    if (options.encoding !== undefined)
      encoding = __fsNormalizeEncoding(options.encoding);
    if (options.fd !== undefined) {
      if (options.fd < 0) throw __fsOutOfRange("fd", ">= 0", options.fd);
      givenFd = options.fd;
    }
  }
  if (end >= 0 && end < start)
    throw __fsOutOfRange("start", "<= " + String(end), start);
  if (highWaterMark <= 0)
    throw __fsOutOfRange("highWaterMark", "> 0", highWaterMark);
  const fd = givenFd >= 0 ? givenFd : openSync(path, flags, mode);
  return new ReadStream(
    path,
    fd,
    start,
    end,
    highWaterMark,
    autoClose,
    encoding,
  );
}

@blocking
export function createWriteStream(
  path: string,
  options: WriteStreamOptions | string | null = null,
): WriteStream throws IoError {
  let flags = "w";
  let mode: i64 = 0o666;
  let autoClose = true;
  let start: i64 = -1;
  let highWaterMark: i64 = 16384;
  let flush = false;
  let encoding = "utf8";
  let givenFd: i64 = -1;
  if (typeof options === "string") {
    encoding = __fsNormalizeEncoding(options);
  } else if (options !== null) {
    if (options.flags !== undefined) flags = options.flags;
    if (options.mode !== undefined) mode = options.mode;
    if (options.autoClose !== undefined) autoClose = options.autoClose;
    if (options.start !== undefined) {
      if (options.start < 0)
        throw __fsOutOfRange("start", ">= 0", options.start);
      start = options.start;
    }
    if (options.highWaterMark !== undefined)
      highWaterMark = options.highWaterMark;
    if (options.flush !== undefined) flush = options.flush;
    if (options.encoding !== undefined)
      encoding = __fsNormalizeEncoding(options.encoding);
    if (options.fd !== undefined) {
      if (options.fd < 0) throw __fsOutOfRange("fd", ">= 0", options.fd);
      givenFd = options.fd;
    }
  }
  if (highWaterMark <= 0)
    throw __fsOutOfRange("highWaterMark", "> 0", highWaterMark);
  const fd = givenFd >= 0 ? givenFd : openSync(path, flags, mode);
  return new WriteStream(
    path,
    fd,
    start,
    highWaterMark,
    autoClose,
    flush,
    encoding,
  );
}

export async function copyFile(
  src: string,
  dest: string,
  modeOrCb?: i64 | ((err: IoError | null) => void),
  cb?: (err: IoError | null) => void,
): Promise<void> throws IoError {
  let mode: i64 = 0;
  let callback: ((err: IoError | null) => void) | undefined = cb;
  if (typeof modeOrCb === "function") {
    callback = modeOrCb;
  } else if (modeOrCb !== undefined) {
    mode = modeOrCb;
  }
  if (callback !== undefined) {
    const done = callback;
    try {
      await spawnBlocking(() => copyFileSync(src, dest, mode));
      done(null);
    } catch (e) {
      done(e);
    }
    return;
  }
  await spawnBlocking(() => copyFileSync(src, dest, mode));
}

export async function access(
  path: string,
  modeOrCb?: i64 | ((err: IoError | null) => void),
  cb?: (err: IoError | null) => void,
): Promise<void> throws IoError {
  let mode: i64 = 0;
  let callback: ((err: IoError | null) => void) | undefined = cb;
  if (typeof modeOrCb === "function") {
    callback = modeOrCb;
  } else if (modeOrCb !== undefined) {
    mode = modeOrCb;
  }
  if (callback !== undefined) {
    const done = callback;
    try {
      await spawnBlocking(() => accessSync(path, mode));
      done(null);
    } catch (e) {
      done(e);
    }
    return;
  }
  await spawnBlocking(() => accessSync(path, mode));
}

@blocking
function __fsWriteAppendOptions(
  path: string,
  bytes: Ref<u8[]>,
  flag: string,
  mode: i64,
  flush: boolean,
): void throws IoError {
  const fd = openSync(path, flag, mode);
  try {
    __fsWriteAll(fd, bytes, -1);
    if (flush) fsyncSync(fd);
  } finally {
    closeSync(fd);
  }
}

export async function appendFile(
  path: string,
  data: string | u8[],
  optionsOrCb?:
    | AppendFileOptions
    | string
    | ((err: IoError | null) => void)
    | null,
  cb?: (err: IoError | null) => void,
): Promise<void> throws IoError {
  let callback: ((err: IoError | null) => void) | undefined = cb;
  let enc = "utf8";
  let flag: string | undefined = undefined;
  let mode: i64 | undefined = undefined;
  let flush = false;
  let optErr: IoError | null = null;
  if (typeof optionsOrCb === "function") {
    callback = optionsOrCb;
  } else {
    try {
      if (typeof optionsOrCb === "string") {
        enc = __fsNormalizeEncoding(optionsOrCb);
      } else if (optionsOrCb !== null) {
        if (optionsOrCb.encoding !== undefined)
          enc = __fsNormalizeEncoding(optionsOrCb.encoding);
        flag = optionsOrCb.flag;
        mode = optionsOrCb.mode;
        flush = optionsOrCb.flush ?? false;
      }
    } catch (e) {
      optErr = e;
    }
  }
  if (optErr !== null) {
    if (callback !== undefined) {
      callback(optErr);
      return;
    }
    throw optErr;
  }
  let bytes: u8[] = [];
  try {
    bytes = __fsEncodeData(data, enc);
  } catch (e) {
    if (callback !== undefined) {
      callback(e);
      return;
    }
    throw e;
  }
  const useFlag = flag ?? "a";
  const useMode = mode ?? 0o666;
  const simple =
    (flag === undefined || flag === "a") && mode === undefined && !flush;
  if (callback !== undefined) {
    const done = callback;
    try {
      if (simple) {
        await spawnBlocking(() => appendFileSync(path, bytes));
      } else {
        await spawnBlocking(() =>
          __fsWriteAppendOptions(path, bytes, useFlag, useMode, flush),
        );
      }
      done(null);
    } catch (e) {
      done(e);
    }
    return;
  }
  if (simple) {
    await spawnBlocking(() => appendFileSync(path, bytes));
    return;
  }
  await spawnBlocking(() =>
    __fsWriteAppendOptions(path, bytes, useFlag, useMode, flush),
  );
}

function __fsCpError(
  code: string,
  what: string,
  errno: string,
  why: string,
  path: string,
): IoError {
  let e = new IoError(
    what + ": cp returned " + errno + " (" + why + ") " + path,
  );
  e.code = code;
  e.syscall = "cp";
  return e;
}

@blocking
function __fsCopyEntry(
  src: string,
  dest: string,
  force: boolean,
  errorOnExist: boolean,
  preserve: boolean,
  dereference: boolean,
  visited: Mut<Set<string>>,
): void throws IoError {
  const s = dereference ? statSync(src) : lstatSync(src);
  const d = lstatSync(dest, { throwIfNoEntry: false });
  if (s.isDirectory()) {
    const key = String(s.dev) + ":" + String(s.ino);
    if (visited.has(key))
      throw __fsCpError(
        "ERR_FS_CP_EINVAL",
        "Invalid src or dest",
        "ELOOP",
        "cannot copy cyclic symlink directory " + src,
        src,
      );
    if (d !== undefined && !d.isDirectory())
      throw __fsCpError(
        "ERR_FS_CP_DIR_TO_NON_DIR",
        "Cannot overwrite non-directory with directory",
        "ENOTDIR",
        "cannot overwrite non-directory " + dest + " with directory " + src,
        dest,
      );
    visited.add(key);
    try {
      if (d === undefined) {
        mkdirSync(dest);
        const created = lstatSync(dest);
        visited.add(String(created.dev) + ":" + String(created.ino));
      } else {
        visited.add(String(d.dev) + ":" + String(d.ino));
      }
      for (const name of readdirSync(src))
        __fsCopyEntry(
          src + "/" + name,
          dest + "/" + name,
          force,
          errorOnExist,
          preserve,
          dereference,
          visited,
        );
      if (d === undefined) chmodSync(dest, s.mode & 0o7777);
    } finally {
      visited.delete(key);
    }
    return;
  }
  if (d !== undefined) {
    if (d.isDirectory())
      throw __fsCpError(
        "ERR_FS_CP_NON_DIR_TO_DIR",
        "Cannot overwrite directory with non-directory",
        "EISDIR",
        "cannot overwrite directory " + dest + " with non-directory " + src,
        dest,
      );
    if (!force) {
      if (errorOnExist)
        throw __fsCpError(
          "ERR_FS_CP_EEXIST",
          "Target already exists",
          "EEXIST",
          dest + " already exists",
          dest,
        );
      return;
    }
    if (s.isSymbolicLink() || d.isSymbolicLink()) unlinkSync(dest);
  }
  if (s.isSymbolicLink()) {
    const target = readlinkSync(src);
    symlinkSync(
      isAbsolute(target) ? target : resolve(dirname(src), target),
      dest,
    );
    return;
  }
  if (!s.isFile())
    throw __fsCpError(
      "ERR_FS_CP_UNKNOWN",
      "Cannot copy an unknown file type",
      "EINVAL",
      "cannot copy an unknown file type " + dest,
      dest,
    );
  copyFileSync(src, dest);
  if (preserve) utimesSync(dest, s.atimeMs / 1000, s.mtimeMs / 1000);
}

@blocking
function __fsResolveReal(path: string): string {
  const abs = resolve(path);
  try {
    return realpathSync(abs);
  } catch (_e) {}
  let cur = abs;
  let tail: string[] = [];
  while (true) {
    const parent = dirname(cur);
    if (parent === cur) return abs;
    tail.push(basename(cur));
    cur = parent;
    try {
      let real = realpathSync(cur);
      for (let i: i64 = (tail.length as i64) - 1; i >= 0; i--) {
        const part = tail[i as usize]!;
        real = real.endsWith("/") ? real + part : real + "/" + part;
      }
      return real;
    } catch (_e) {}
  }
}

@blocking
function __fsCpRun(
  src: string,
  dest: string,
  options: CopyOptions = {},
): void throws IoError {
  const from = __fsResolveReal(src);
  const to = __fsResolveReal(dest);
  if (from === to)
    throw __fsCpError(
      "ERR_FS_CP_EINVAL",
      "Invalid src or dest",
      "EINVAL",
      "src and dest cannot be the same",
      dest,
    );
  const dereference = options.dereference ?? false;
  const stat = dereference ? statSync(src) : lstatSync(src);
  if (stat.isDirectory()) {
    if (!(options.recursive ?? false))
      throw __fsCpError(
        "ERR_FS_EISDIR",
        "Recursive option is required to copy a directory",
        "EISDIR",
        src + " is a directory (not copied)",
        src,
      );
    if (to.startsWith(from.endsWith("/") ? from : from + "/"))
      throw __fsCpError(
        "ERR_FS_CP_EINVAL",
        "Invalid src or dest",
        "EINVAL",
        "cannot copy " + src + " to a subdirectory of self " + dest,
        dest,
      );
  }
  let visited = new Set<string>();
  const destExisting = lstatSync(dest, { throwIfNoEntry: false });
  if (destExisting !== undefined && destExisting.isDirectory())
    visited.add(String(destExisting.dev) + ":" + String(destExisting.ino));
  __fsCopyEntry(
    src,
    dest,
    options.force ?? true,
    options.errorOnExist ?? false,
    options.preserveTimestamps ?? false,
    dereference,
    visited,
  );
}

export async function cp(
  src: string,
  dest: string,
  optionsOrCb?: CopyOptions | ((err: IoError | null) => void),
  cb?: (err: IoError | null) => void,
): Promise<void> throws IoError {
  let opts: CopyOptions = {};
  let callback: ((err: IoError | null) => void) | undefined = cb;
  if (typeof optionsOrCb === "function") {
    callback = optionsOrCb;
  } else if (optionsOrCb !== undefined) {
    opts = optionsOrCb;
  }
  if (callback !== undefined) {
    const done = callback;
    try {
      await spawnBlocking(() => __fsCpRun(src, dest, opts));
      done(null);
    } catch (e) {
      done(e);
    }
    return;
  }
  await spawnBlocking(() => __fsCpRun(src, dest, opts));
}

function __fsHasMagic(segment: string): boolean {
  return (
    segment.includes("*") ||
    segment.includes("?") ||
    segment.includes("[") ||
    segment.includes("{")
  );
}

function __fsUnder(dir: string, name: string): string {
  if (dir === "") return name;
  return dir.endsWith("/") ? dir + name : dir + "/" + name;
}

function __fsGlobExcluded(path: string, exclude: Ref<string[]>): boolean {
  for (const x of exclude) if (matchesGlob(path, x)) return true;
  return false;
}

export function glob(
  pattern: string | string[],
  options: GlobOptions = {},
): AsyncGenerator<string> {
  const patterns = typeof pattern === "string" ? [pattern] : pattern;
  const none: string[] = [];
  return __fsGlobbed(patterns, options.cwd ?? ".", options.exclude ?? none);
}

async function* __fsGlobbed(
  patterns: string[],
  cwd: string,
  exclude: string[],
): AsyncGenerator<string> {
  let seen = new Set<string>();
  for (const written of patterns) {
    let pattern = written;
    while (pattern.startsWith("./")) pattern = pattern.slice(2);
    const segments = pattern.split("/");
    let fixed: i64 = 0;
    while (
      fixed + 1 < (segments.length as i64) &&
      !__fsHasMagic(segments[fixed as usize])
    )
      fixed++;
    const root =
      fixed === 1 && segments[0] === ""
        ? "/"
        : segments.slice(0, fixed).join("/");
    const rest = segments.slice(fixed);
    const depth = rest.includes("**") ? -1 : (rest.length as i64);
    let dotted = false;
    for (const s of rest)
      if (s.startsWith(".") || s.includes("{.") || s.includes(",."))
        dotted = true;
    let dirs: string[] = [root];
    let levels: i64[] = [1];
    let next: usize = 0;
    while (next < dirs.length) {
      const dir = dirs[next].clone();
      const level = levels[next];
      next++;
      const onDisk =
        dir === "" ? cwd : isAbsolute(dir) ? dir : __fsUnder(cwd, dir);
      let entries: Dirent[] = [];
      try {
        entries = await spawnBlocking(() =>
          readdirSync(onDisk, { withFileTypes: true, recursive: false }),
        );
      } catch {
        continue;
      }
      if (
        level === 1 &&
        dir !== "" &&
        rest.every((s) => s === "**") &&
        !seen.has(dir)
      ) {
        seen.add(dir.clone());
        yield dir;
      }
      for (const e of entries) {
        const path = __fsUnder(dir, e.name);
        if (__fsGlobExcluded(path, exclude)) continue;
        if (!seen.has(path) && matchesGlob(path, pattern)) {
          seen.add(path.clone());
          yield path.clone();
        }
        if (
          e.isDirectory() &&
          (depth < 0 || level < depth) &&
          (dotted || !e.name.startsWith("."))
        ) {
          dirs.push(path);
          levels.push(level + 1);
        }
      }
    }
  }
}

@blocking
export function globSync(
  pattern: string | string[],
  options: GlobOptions = {},
): string[] {
  const patterns = typeof pattern === "string" ? [pattern] : pattern;
  const cwd = options.cwd ?? ".";
  const none: string[] = [];
  const exclude = options.exclude ?? none;
  let seen = new Set<string>();
  let out: string[] = [];
  for (const written of patterns) {
    let pattern = written;
    while (pattern.startsWith("./")) pattern = pattern.slice(2);
    const segments = pattern.split("/");
    let fixed: i64 = 0;
    while (
      fixed + 1 < (segments.length as i64) &&
      !__fsHasMagic(segments[fixed as usize])
    )
      fixed++;
    const root =
      fixed === 1 && segments[0] === ""
        ? "/"
        : segments.slice(0, fixed).join("/");
    const rest = segments.slice(fixed);
    const depth = rest.includes("**") ? -1 : (rest.length as i64);
    let dotted = false;
    for (const s of rest)
      if (s.startsWith(".") || s.includes("{.") || s.includes(",."))
        dotted = true;
    let dirs: string[] = [root];
    let levels: i64[] = [1];
    let next: usize = 0;
    while (next < dirs.length) {
      const dir = dirs[next].clone();
      const level = levels[next];
      next++;
      const onDisk =
        dir === "" ? cwd : isAbsolute(dir) ? dir : __fsUnder(cwd, dir);
      let entries: Dirent[] = [];
      try {
        entries = readdirSync(onDisk, {
          withFileTypes: true,
          recursive: false,
        });
      } catch {
        continue;
      }
      if (
        level === 1 &&
        dir !== "" &&
        rest.every((s) => s === "**") &&
        !seen.has(dir)
      ) {
        seen.add(dir.clone());
        out.push(dir);
      }
      for (const e of entries) {
        const path = __fsUnder(dir, e.name);
        if (__fsGlobExcluded(path, exclude)) continue;
        if (!seen.has(path) && matchesGlob(path, pattern)) {
          seen.add(path.clone());
          out.push(path.clone());
        }
        if (
          e.isDirectory() &&
          (depth < 0 || level < depth) &&
          (dotted || !e.name.startsWith("."))
        ) {
          dirs.push(path);
          levels.push(level + 1);
        }
      }
    }
  }
  return out;
}
