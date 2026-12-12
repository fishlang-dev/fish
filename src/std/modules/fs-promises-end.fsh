declare function fsh_rt_fd_hold(fd: i64): __FileDescriptor;
declare function fsh_rt_fd_of(held: Ref<__FileDescriptor>): i64;
declare function fsh_rt_fd_begin(held: Ref<__FileDescriptor>): i64;
declare function fsh_rt_fd_end(held: Ref<__FileDescriptor>): void;
declare function fsh_rt_fd_take(held: Ref<__FileDescriptor>): i64;

// The error for a call on a closed handle.
function closed(syscall: string): IoError {
  let e = new IoError("file closed");
  e.code = "EBADF";
  e.syscall = syscall;
  return e;
}

// A call's descriptor, held in flight until fsh_rt_fd_end, so a close from another task waits for
// the call rather than letting the number be reused under it.
function begin(
  held: Ref<__FileDescriptor>,
  syscall: string,
): i64 throws IoError {
  const fd = unsafe { fsh_rt_fd_begin(held) };
  if (fd < 0) throw closed(syscall);
  return fd;
}

// How much one of a handle's whole-file reads takes at a time.
const CHUNK: i64 = 65536;

// The next chunk from the file's own position, read on the blocking pool; empty at its end.
async function chunkOf(held: __FileDescriptor): Promise<u8[]> throws IoError {
  return await spawnBlocking(() => {
    const fd = begin(held, "read");
    let chunk: u8[] = new Array(CHUNK).fill(0 as u8);
    try {
      const got = readInto(fd, chunk, 0, CHUNK, -1);
      return chunk.slice(0, got);
    } finally {
      unsafe {
        fsh_rt_fd_end(held);
      }
    }
  });
}

// readableWebStream's chunks. A read failing part way panics, since a stream's generator can't
// throw yet.
async function* streamedChunks(held: __FileDescriptor): AsyncGenerator<u8[]> {
  while (true) {
    let chunk: u8[] = [];
    try {
      chunk = await chunkOf(held.clone());
    } catch (e) {
      assert(false, "reading a FileHandle's stream failed: " + e.message);
    }
    if (chunk.length === 0) return;
    yield chunk;
  }
}

// A line's text without its "\r" before the "\n", as readline's crlfDelay gives it.
function lineOf(bytes: Ref<u8[]>): string {
  const n = bytes.length as i64;
  const end = n > 0 && bytes[(n - 1) as usize] === (13 as u8) ? n - 1 : n;
  return new TextDecoder().decode(bytes.slice(0, end));
}

// An open file, from open(). Its calls run on the blocking pool; dropped without close, it still
// closes its file. Its descriptor is the handle's: closing it with closeSync, rather than through
// close(), leaves the handle to close whatever file reuses the number.
export class FileHandle {
  #held: __FileDescriptor;
  constructor(held: __FileDescriptor) {
    this.#held = held;
  }

  // The descriptor, or -1 once closed.
  get fd(): i64 {
    return unsafe { fsh_rt_fd_of(this.#held) };
  }

  // The error for a closed handle, before a call's arguments are looked at.
  #open(syscall: string): void throws IoError {
    if (this.fd < 0) throw closed(syscall);
  }

  // What's read lands at offset; a null or -1 position reads from the file's own.
  async read(
    buffer: Mut<u8[]>,
    offset?: i64 | null,
    length?: i64 | null,
    position?: i64 | null,
  ): Promise<{ bytesRead: i64 }> throws IoError {
    this.#open("read");
    const held = this.#held.clone();
    const size = buffer.length as i64;
    const from = offset ?? 0;
    if (from < 0 || from > SAFE)
      throw outOfRange("offset", ">= 0 && <= 9007199254740991", from);
    const n = length ?? size - from;
    const at = position ?? -1;
    // The read fills a copy of its own, since the buffer stays here, then lands in the buffer.
    const done = await spawnBlocking(() => {
      const fd = begin(held, "read");
      let copy: u8[] = new Array(size).fill(0 as u8);
      try {
        const got = readInto(fd, copy, from, n, at);
        return { got, copy };
      } finally {
        unsafe {
          fsh_rt_fd_end(held);
        }
      }
    });
    for (let i = from; i < from + done.got; i++)
      buffer[i as usize] = done.copy[i as usize];
    return { bytesRead: done.got };
  }

  // write(buffer, offset?, length?, position?), or write(text, position?, encoding?) for a
  // string's UTF-8, the arguments read by what is given; a null position writes at the
  // file's own. The bytes are taken, as the write runs on the blocking pool; one signature, since
  // async methods can't be overloaded yet.
  async write(
    data: string | u8[],
    second?: i64 | null,
    third?: i64 | "utf8" | "utf-8" | null,
    position?: i64 | null,
  ): Promise<{ bytesWritten: i64 }> throws IoError {
    this.#open("write");
    if (typeof data !== "string" && data.length === 0)
      return { bytesWritten: 0 };
    const held = this.#held.clone();
    const length = typeof third === "number" ? third : null;
    const wrote = await spawnBlocking(() => {
      const fd = begin(held, "write");
      try {
        if (typeof data === "string") return writeSync(fd, data, second);
        return writeSync(fd, data, second, length, position);
      } finally {
        unsafe {
          fsh_rt_fd_end(held);
        }
      }
    });
    return { bytesWritten: wrote };
  }

  async stat(): Promise<Stats> throws IoError {
    this.#open("fstat");
    const held = this.#held.clone();
    return await spawnBlocking(() => {
      const fd = begin(held, "fstat");
      try {
        return fstatSync(fd);
      } finally {
        unsafe {
          fsh_rt_fd_end(held);
        }
      }
    });
  }

  async truncate(len: i64 = 0): Promise<void> throws IoError {
    this.#open("ftruncate");
    const held = this.#held.clone();
    await spawnBlocking(() => {
      const fd = begin(held, "ftruncate");
      try {
        ftruncateSync(fd, len);
      } finally {
        unsafe {
          fsh_rt_fd_end(held);
        }
      }
    });
  }

  async sync(): Promise<void> throws IoError {
    this.#open("fsync");
    const held = this.#held.clone();
    await spawnBlocking(() => {
      const fd = begin(held, "fsync");
      try {
        fsyncSync(fd);
      } finally {
        unsafe {
          fsh_rt_fd_end(held);
        }
      }
    });
  }

  async datasync(): Promise<void> throws IoError {
    this.#open("fdatasync");
    const held = this.#held.clone();
    await spawnBlocking(() => {
      const fd = begin(held, "fdatasync");
      try {
        fdatasyncSync(fd);
      } finally {
        unsafe {
          fsh_rt_fd_end(held);
        }
      }
    });
  }

  // The rest of the file from its own position, as bytes. No encoding is taken, since an async
  // method can't be overloaded yet to give a string for one: decode the bytes with TextDecoder.
  async readFile(): Promise<u8[]> throws IoError {
    this.#open("read");
    const held = this.#held.clone();
    let all: u8[] = [];
    while (true) {
      const chunk = await chunkOf(held.clone());
      if (chunk.length === 0) return all;
      for (const b of chunk) all.push(b);
    }
  }

  // All of data, a string as UTF-8, written from the file's own position in as many writes as
  // that takes.
  async writeFile(data: string | u8[]): Promise<void> throws IoError {
    this.#open("write");
    const bytes =
      typeof data === "string" ? new TextEncoder().encode(data) : data;
    const held = this.#held.clone();
    await spawnBlocking(() => {
      const fd = begin(held, "write");
      try {
        const total = bytes.length as i64;
        let done: i64 = 0;
        while (done < total)
          done += writeSync(fd, bytes, done, total - done, null);
      } finally {
        unsafe {
          fsh_rt_fd_end(held);
        }
      }
    });
  }

  // The rest of the file from its own position as a stream of chunks, which leaves the handle
  // open when it ends.
  readableWebStream(): ReadableStream<u8[]> throws IoError {
    this.#open("read");
    return ReadableStream.from(streamedChunks(this.#held.clone()));
  }

  // Each line of the rest of the file without its "\n" or "\r\n", a last line with no newline
  // included, as readline gives them.
  async *readLines(this: Ref<this>): AsyncGenerator<string> throws IoError {
    this.#open("read");
    const held = this.#held.clone();
    let pending: u8[] = [];
    while (true) {
      const chunk = await chunkOf(held.clone());
      if (chunk.length === 0) break;
      for (const b of chunk) {
        if (b !== (10 as u8)) {
          pending.push(b);
          continue;
        }
        yield lineOf(pending);
        pending = [];
      }
    }
    if (pending.length > 0) yield lineOf(pending);
  }

  async chmod(mode: i64): Promise<void> throws IoError {
    this.#open("fchmod");
    const held = this.#held.clone();
    await spawnBlocking(() => {
      const fd = begin(held, "fchmod");
      try {
        fchmodSync(fd, mode);
      } finally {
        unsafe {
          fsh_rt_fd_end(held);
        }
      }
    });
  }

  // Closing a closed handle does nothing. With calls in flight, the last of them
  // closes the file as it finishes; later calls throw "file closed" at once.
  async close(): Promise<void> throws IoError {
    const fd = unsafe { fsh_rt_fd_take(this.#held) };
    if (fd >= 0) closeSync(fd);
  }
}

// The string flags, as "r" or "a+", or a number given to open as it is. The handle is made in
// the same job as the descriptor, so a caller that stops waiting still has it closed.
export async function open(
  path: string,
  flags: string | i64 = "r",
  mode: i64 = 0o666,
): Promise<FileHandle> throws IoError {
  return await spawnBlocking(() => {
    const fd = openSync(path, flags, mode);
    return new FileHandle(unsafe { fsh_rt_fd_hold(fd) });
  });
}

export async function mkdtemp(prefix: string): Promise<string> throws IoError {
  return await spawnBlocking(() => dirTemp(prefix));
}

// A temporary directory from mkdtempDisposable, removed with all it holds at the end of an
// `await using` scope. Dropped otherwise, as by a panic, it is removed there and then, a failure
// to remove it ignored, since a drop can't throw.
export class AsyncTempPath {
  readonly path: string;
  #removed: boolean = false;
  constructor(path: string) {
    this.path = path;
  }

  async remove(this: Mut<this>): Promise<void> throws IoError {
    if (this.#removed) return;
    const path = this.path;
    await spawnBlocking(() => pathRemove(path, true, true));
    this.#removed = true;
  }

  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> throws IoError {
    await this.remove();
  }

  [Symbol.dispose](this: Mut<this>): void {
    if (this.#removed) return;
    try {
      pathRemove(this.path, true, true);
    } catch (_e) {}
  }
}

export async function mkdtempDisposable(
  prefix: string,
): Promise<AsyncTempPath> throws IoError {
  const path = await mkdtemp(prefix);
  return new AsyncTempPath(path);
}

export const constants = new FsConstants();

export async function access(
  path: string,
  mode: i64 = 0,
): Promise<void> throws IoError {
  await spawnBlocking(() => pathAccess(path, mode));
}

// A time as utimes takes it: a Date's seconds, and a
// negative finite number now; NaN and the infinities pass on to be refused.
function seconds(time: f64 | Date): f64 {
  if (time instanceof Date) return (time.getTime() as f64) / 1000;
  return time < 0 && time - time === 0 ? (Date.now() as f64) / 1000 : time;
}

export async function utimes(
  path: string,
  atime: f64 | Date,
  mtime: f64 | Date,
): Promise<void> throws IoError {
  const [a, m] = [seconds(atime), seconds(mtime)];
  await spawnBlocking(() => pathUtimes(path, a, m, true));
}

export async function lutimes(
  path: string,
  atime: f64 | Date,
  mtime: f64 | Date,
): Promise<void> throws IoError {
  const [a, m] = [seconds(atime), seconds(mtime)];
  await spawnBlocking(() => pathUtimes(path, a, m, false));
}

export async function chmod(
  path: string,
  mode: i64 | string,
): Promise<void> throws IoError {
  await spawnBlocking(() => chmodSync(path, mode));
}

export async function symlink(
  target: string,
  path: string,
  _type: "dir" | "file" | "junction" | null = null,
): Promise<void> throws IoError {
  await spawnBlocking(() => pathLink(target, path, true));
}

export async function link(
  existingPath: string,
  newPath: string,
): Promise<void> throws IoError {
  await spawnBlocking(() => pathLink(existingPath, newPath, false));
}

export async function readlink(path: string): Promise<string> throws IoError {
  return await spawnBlocking(() => pathReadLink(path));
}

export async function realpath(path: string): Promise<string> throws IoError {
  return await spawnBlocking(() => pathRealNative(path));
}

export type FileChangeInfo = {
  eventType: "rename" | "change";
  filename: string | null;
};

declare function fsh_rt_watch_open(path: Ptr<u8>, recursive: i64): i64;
declare function fsh_rt_watch_hold(handle: i64): void;
declare function fsh_rt_watch_wait(
  handle: i64,
  out: MutPtr<u8>,
  size: i64,
): i64;
declare function fsh_rt_watch_close(handle: i64): void;

// Changes under a path as they happen. The watcher starts here, so a
// missing path throws at the call. Where an iterator throws an AbortError once
// the signal aborts, this one ends: a generator that throws has a type no parameter can name, so
// it couldn't be handed to a function that races its next() against a timer.
export function watch(
  path: string,
  options: { recursive?: boolean; signal?: AbortSignal } = {},
): AsyncGenerator<FileChangeInfo> throws IoError {
  if (path.includes("\0"))
    throw invalid(
      "The argument 'path' must be a string, Uint8Array, or URL without null bytes. Received \"" +
        path.replaceAll("\0", "\\u0000") +
        '"',
    );
  const handle = unsafe {
    fsh_rt_watch_open(cString(path), options.recursive === true ? 1 : 0)
  };
  if (handle < 0) throw failed(handle, "watch", path);
  return watchChanges(handle, options.signal ?? new AbortController().signal);
}

// A wait the iterator stops awaiting stays in its frame and is resumed by the next call, so racing
// next() against something else loses nothing.
async function* watchChanges(
  handle: i64,
  signal: AbortSignal,
): AsyncGenerator<FileChangeInfo> {
  while (true) {
    let got: string | null = null;
    if (!signal.aborted)
      got = await Promise.race([
        watchWaited(handle),
        watchAborted(signal.clone()),
      ]);
    if (got === null) {
      unsafe {
        fsh_rt_watch_close(handle);
      }
      return;
    }
    for (const line of got.split("\0")) {
      if (line === "") continue;
      const eventType: "rename" | "change" = line.startsWith("c")
        ? "change"
        : "rename";
      yield { eventType, filename: line.slice(1) };
    }
  }
}

// The hold comes before the job reaches the pool, so a close racing it can't free the watcher first.
async function watchWaited(handle: i64): Promise<string | null> {
  unsafe {
    fsh_rt_watch_hold(handle);
  }
  const got = await spawnBlocking(() => {
    let out: u8[] = new Array(65536).fill(0 as u8);
    const n = unsafe { fsh_rt_watch_wait(handle, mutPtrOf(out[0]), 65536) };
    return new TextDecoder().decode(out.slice(0, n));
  });
  return got === "" ? null : got;
}

async function watchAborted(signal: AbortSignal): Promise<string | null> {
  while (!signal.aborted) {
    try {
      await sleep(86400000, signal.clone());
    } catch (_e) {}
  }
  return null;
}

// Node's fsPromises.glob: the paths matching any of the patterns, each once, as path.matchesGlob
// reads a pattern. They are relative to cwd unless the pattern is absolute, and a match is yielded
// as its directory is read, so the order is the walk's. A directory matching an exclude pattern is
// neither yielded nor read. A directory that can't be read is passed over, as Node passes it, and
// links to directories aren't followed.
export function glob(
  pattern: string | string[],
  options: { cwd?: string; exclude?: string[] } = {},
): AsyncGenerator<string> {
  const patterns = typeof pattern === "string" ? [pattern] : pattern;
  const none: string[] = [];
  return globbed(patterns, options.cwd ?? ".", options.exclude ?? none);
}

async function* globbed(
  patterns: string[],
  cwd: string,
  exclude: string[],
): AsyncGenerator<string> {
  let seen = new Set<string>();
  for (const written of patterns) {
    let pattern = written;
    while (pattern.startsWith("./")) pattern = pattern.slice(2);
    const segments = pattern.split("/");
    // The walk starts below the segments with no wildcard, and goes no deeper than the pattern
    // unless it has a '**'.
    let fixed: i64 = 0;
    while (
      fixed + 1 < (segments.length as i64) &&
      !hasMagic(segments[fixed as usize])
    )
      fixed++;
    const root =
      fixed === 1 && segments[0] === ""
        ? "/"
        : segments.slice(0, fixed).join("/");
    const rest = segments.slice(fixed);
    const depth = rest.includes("**") ? -1 : (rest.length as i64);
    // A wildcard never matches a name starting with '.', so only a pattern writing one reads such a directory.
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
      const onDisk = dir === "" ? cwd : isAbsolute(dir) ? dir : under(cwd, dir);
      let entries: Dirent[] = [];
      try {
        entries = await spawnBlocking(() => direntsIn(onDisk, false));
      } catch {
        continue;
      }
      // 'src/**' matches src itself, as Node's glob gives it.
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
        const path = under(dir, e.name);
        if (globExcluded(path, exclude)) continue;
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

function hasMagic(segment: string): boolean {
  return (
    segment.includes("*") ||
    segment.includes("?") ||
    segment.includes("[") ||
    segment.includes("{")
  );
}

function under(dir: string, name: string): string {
  if (dir === "") return name;
  return dir.endsWith("/") ? dir + name : dir + "/" + name;
}

function globExcluded(path: string, exclude: Ref<string[]>): boolean {
  for (const x of exclude) if (matchesGlob(path, x)) return true;
  return false;
}
