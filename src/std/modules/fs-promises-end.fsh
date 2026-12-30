declare function fsh_rt_fd_hold(fd: i64): __FileDescriptor;
declare function fsh_rt_fd_of(held: Ref<__FileDescriptor>): i64;
declare function fsh_rt_fd_begin(held: Ref<__FileDescriptor>): i64;
declare function fsh_rt_fd_end(held: Ref<__FileDescriptor>): void;
declare function fsh_rt_fd_take(held: Ref<__FileDescriptor>): i64;
declare function fsh_rt_fd_seekable(fd: i64): i32;
declare function fsh_rt_fd_move(
  held: Ref<__FileDescriptor>,
  by: i64,
  from: i64,
): i64;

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

// What a handle's calls at its own position share, so one dropped while it waits takes nothing.
// queue holds a file's reads and a file's or a pipe's writes, made one at a time in the order they
// were asked for, though their callers have gone: one job makes them all, so none holds a thread
// to wait for another. A pipe's reads don't hold up its writes: what one reads lands here for
// whichever read asks next, bytes, none at its end, or the error, as do the bytes a reader gives
// back. One read is made at a time for all that wait, and whatever lands closes their channel.
type Place = {
  seekable: boolean;
  queue: Lock<{ jobs: (() => void)[]; running: boolean }>;
  writes: Lock<{ count: i64; waiting: Channel<boolean>[] }>;
  landed: Lock<{
    got: (u8[] | IoError)[];
    reading: boolean;
    arrived: Channel<boolean>;
  }>;
};

function placeOf(held: Ref<__FileDescriptor>): shared<Place> {
  return shared<Place>({
    seekable: unsafe { fsh_rt_fd_seekable(fsh_rt_fd_of(held)) } === 1,
    queue: new Lock<{ jobs: (() => void)[]; running: boolean }>({
      jobs: [],
      running: false,
    }),
    writes: new Lock<{ count: i64; waiting: Channel<boolean>[] }>({
      count: 0,
      waiting: [],
    }),
    landed: new Lock<{
      got: (u8[] | IoError)[];
      reading: boolean;
      arrived: Channel<boolean>;
    }>({ got: [], reading: false, arrived: new Channel<boolean>(1) }),
  });
}

// Queues a job; true when none is under way, so the caller is to spawn drained.
function queued(place: Ref<shared<Place>>, job: () => void): boolean {
  return place.queue.update((q) => {
    q.jobs.push(job);
    const first = !q.running;
    q.running = true;
    return first;
  });
}

// Runs the queued jobs on one thread of the blocking pool until none is left.
async function drained(place: shared<Place>): Promise<void> {
  await spawnBlocking(() => {
    while (true) {
      const jobs = place.queue.update((q) => {
        q.running = q.jobs.length > 0;
        return q.jobs.splice(0);
      });
      if (jobs.length === 0) return;
      for (const job of jobs) job();
    }
  });
}

// A write's descriptor from its call until writeEnd: it stays open and a close waits for it, though
// the caller has gone or the write's job hasn't started.
function writeBegin(
  held: Ref<__FileDescriptor>,
  place: Ref<shared<Place>>,
): i64 throws IoError {
  const fd = begin(held, "write");
  place.writes.update((w) => {
    w.count++;
  });
  return fd;
}

function writeEnd(
  held: Ref<__FileDescriptor>,
  place: Ref<shared<Place>>,
): void {
  unsafe {
    fsh_rt_fd_end(held);
  }
  const woken = place.writes.update((w): Channel<boolean>[] => {
    w.count--;
    return w.count === 0 ? w.waiting.splice(0) : [];
  });
  for (const w of woken) w.close();
}

// Up to n bytes from a position, -1 for the file's own.
function readNow(
  held: Ref<__FileDescriptor>,
  n: i64,
  position: i64,
): u8[] throws IoError {
  const fd = begin(held, "read");
  let bytes: u8[] = new Array(n).fill(0 as u8);
  try {
    const got = readInto(fd, bytes, 0, n, position);
    if (got < n) bytes.splice(got);
    return bytes;
  } finally {
    unsafe {
      fsh_rt_fd_end(held);
    }
  }
}

// Puts what was read in its place, waking the reads that wait for it: last from a read, first
// from a reader giving back what it has no use for.
function land(
  place: Ref<shared<Place>>,
  got: u8[] | IoError,
  back: boolean,
): void {
  const next = new Channel<boolean>(1);
  const arrived = place.landed.update((l) => {
    const was = l.arrived.clone();
    if (back) l.got.unshift(got);
    else {
      l.got.push(got);
      l.reading = false;
    }
    l.arrived = next;
    return was;
  });
  arrived.close();
}

// Up to n bytes of what landed first, or its error.
function landedFirst(place: Ref<shared<Place>>, n: i64): u8[] | IoError | null {
  return place.landed.update((l): u8[] | IoError | null => {
    const first = l.got.shift();
    if (first === null || first instanceof IoError) return first;
    let bytes = first;
    if ((bytes.length as i64) > n) l.got.unshift(bytes.splice(n));
    return bytes;
  });
}

async function pipeRead(
  held: __FileDescriptor,
  place: shared<Place>,
  n: i64,
): Promise<void> {
  let got: u8[] | IoError = [];
  try {
    got = await spawnBlocking(() => readNow(held, n, -1));
  } catch (e) {
    got = e;
  }
  land(place, got, false);
}

// What a read gives: its bytes, none at the end, and a file's position after them, -1 when they
// aren't those before it.
type Next = { bytes: u8[]; end: i64 };

// A file's read as its caller and its job share it. The job moves the position only with the bytes
// it leaves here, and none once the caller has gone.
type Asked = { state: Lock<{ gone: boolean; got: (Next | IoError)[] }> };

function answered(asked: Ref<shared<Asked>>, r: Next | IoError): void {
  asked.state.update((s) => {
    s.got.push(r);
  });
}

function readOwn(
  held: Ref<__FileDescriptor>,
  place: Ref<shared<Place>>,
  n: i64,
  asked: Ref<shared<Asked>>,
): void throws IoError {
  while (!asked.state.update((s) => s.gone)) {
    const back = landedFirst(place, n);
    if (back !== null) {
      if (back instanceof IoError) throw back;
      const bytes = back;
      const rest = asked.state.update((s): u8[] => {
        if (s.gone) return bytes;
        s.got.push({ bytes, end: -1 });
        return [];
      });
      if (rest.length > 0) land(place, rest, true);
      return;
    }
    const from = unsafe { fsh_rt_fd_move(held, 0, -1) };
    if (from < 0) throw closed("read");
    const bytes = readNow(held, n, from);
    const by = bytes.length as i64;
    const at = asked.state.update((s): i64 => {
      if (s.gone) return -1;
      const to = unsafe { fsh_rt_fd_move(held, by, from) };
      if (to !== -2) s.got.push({ bytes, end: from + by });
      return to;
    });
    // -2: a reader gave bytes back meanwhile, so what was read isn't what comes next.
    if (at !== -2) return;
  }
}

// The caller's side of a file's read, which gives back what it had no chance to take.
class Asking {
  #asked: shared<Asked>;
  #held: __FileDescriptor;
  #place: shared<Place>;
  constructor(
    asked: shared<Asked>,
    held: __FileDescriptor,
    place: shared<Place>,
  ) {
    this.#asked = asked;
    this.#held = held;
    this.#place = place;
  }

  [Symbol.dispose](): void {
    const left = this.#asked.state.update((s) => {
      s.gone = true;
      return s.got.pop();
    });
    if (left !== null && !(left instanceof IoError))
      giveBack(this.#held, this.#place, left.bytes, left.end);
  }
}

// Bytes a reader has no use for, taken back by moving a file's position to before them, or, for a
// pipe or a file since read or written further, left for the next read.
function giveBack(
  held: Ref<__FileDescriptor>,
  place: Ref<shared<Place>>,
  bytes: u8[],
  end: i64,
): void {
  const n = bytes.length as i64;
  if (n === 0) return;
  if (end >= 0 && unsafe { fsh_rt_fd_move(held, -n, end) } !== -2) return;
  land(place, bytes, true);
}

async function fileNext(
  held: Ref<__FileDescriptor>,
  place: Ref<shared<Place>>,
  n: i64,
): Promise<Next> throws IoError {
  const asked = shared<Asked>({
    state: new Lock<{ gone: boolean; got: (Next | IoError)[] }>({
      gone: false,
      got: [],
    }),
  });
  const done = new Channel<boolean>(1);
  using _asking = new Asking(asked.clone(), held.clone(), place.clone());
  const jobHeld = held.clone();
  const jobPlace = place.clone();
  const jobAsked = asked.clone();
  const jobDone = done.clone();
  const first = queued(place, move () => {
    try {
      readOwn(jobHeld, jobPlace, n, jobAsked);
    } catch (e) {
      answered(jobAsked, e);
    }
    jobDone.close();
  });
  if (first) spawn(drained(place.clone()));
  await done.receive();
  const got = asked.state.update((s) => s.got.pop());
  if (got === null) throw closed("read");
  if (got instanceof IoError) throw got;
  return got;
}

// Up to n bytes from the handle's own position.
async function nextOf(
  held: Ref<__FileDescriptor>,
  place: Ref<shared<Place>>,
  n: i64,
): Promise<Next> throws IoError {
  if (place.seekable) return await fileNext(held, place, n);
  while (true) {
    const got = landedFirst(place, n);
    if (got !== null) {
      if (got instanceof IoError) throw got;
      return { bytes: got, end: -1 };
    }
    const [start, arrived] = place.landed.update(
      (l): [boolean, Channel<boolean> | null] => {
        if (l.got.length > 0) return [false, null];
        const first = !l.reading;
        l.reading = true;
        return [first, l.arrived.clone()];
      },
    );
    if (start) spawn(pipeRead(held.clone(), place.clone(), n));
    if (arrived !== null) await arrived.receive();
  }
}

// Queues a write at the handle's own position and gives what it returns.
async function wroteOwn(
  held: __FileDescriptor,
  place: shared<Place>,
  write: () => i64 throws IoError,
): Promise<i64> throws IoError {
  const answer = new Channel<i64 | IoError>(1);
  const answers = answer.clone();
  const jobPlace = place.clone();
  const first = queued(place, move () => {
    let r: i64 | IoError = 0;
    try {
      r = write();
    } catch (e) {
      r = e;
    }
    writeEnd(held, jobPlace);
    answers.trySend(r);
  });
  if (first) spawn(drained(place));
  const wrote = await answer.receive();
  if (wrote instanceof IoError) throw wrote;
  return wrote ?? 0;
}

// Bytes read ahead, those from used on given back to the handle when the reader stops before
// using them.
class Ahead {
  bytes: u8[] = [];
  used: i64 = 0;
  #held: __FileDescriptor;
  #place: shared<Place>;
  #end: i64 = -1;
  constructor(held: __FileDescriptor, place: shared<Place>) {
    this.#held = held;
    this.#place = place;
  }

  // Adds the next chunk; false at the end.
  async more(this: Mut<this>): Promise<boolean> throws IoError {
    const next = await nextOf(this.#held, this.#place, CHUNK);
    for (const b of next.bytes) this.bytes.push(b);
    this.#end = next.end;
    return next.bytes.length > 0;
  }

  [Symbol.dispose](this: Mut<this>): void {
    const rest = this.bytes.splice(this.used);
    giveBack(this.#held, this.#place, rest, this.#end);
  }
}

// readableWebStream's chunks. A read failing part way panics, since a stream's generator can't
// throw yet.
async function* streamedChunks(
  held: __FileDescriptor,
  place: shared<Place>,
): AsyncGenerator<u8[]> {
  while (true) {
    let chunk: u8[] = [];
    try {
      const next = await nextOf(held, place, CHUNK);
      chunk = next.bytes;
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
  #place: shared<Place>;
  constructor(held: __FileDescriptor) {
    this.#place = placeOf(held);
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
    if (!readable(size, from, n, at)) return { bytesRead: 0 };
    // The read fills bytes of its own, since the buffer stays here, then lands in the buffer.
    let bytes: u8[] = [];
    if (at < 0) {
      const next = await nextOf(held, this.#place, n);
      bytes = next.bytes;
    } else bytes = await spawnBlocking(() => readNow(held, n, at));
    const got = bytes.length as i64;
    for (let i: i64 = 0; i < got; i++)
      buffer[(from + i) as usize] = bytes[i as usize];
    return { bytesRead: got };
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
    const at = typeof data === "string" ? second : position;
    const place = this.#place.clone();
    const fd = writeBegin(held, place);
    if ((at ?? -1) >= 0) {
      const wrote = await spawnBlocking(() => {
        try {
          if (typeof data === "string") return writeSync(fd, data, second);
          return writeSync(fd, data, second, length, position);
        } finally {
          writeEnd(held, place);
        }
      });
      return { bytesWritten: wrote };
    }
    const wrote = await wroteOwn(held, place, move (): i64 throws IoError => {
      if (typeof data === "string") return writeSync(fd, data);
      return writeSync(fd, data, second, length, null);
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
    using ahead = new Ahead(this.#held.clone(), this.#place.clone());
    while (true) {
      const more = await ahead.more();
      if (!more) return ahead.bytes.splice(0);
    }
  }

  // All of data, a string as UTF-8, written from the file's own position in as many writes as
  // that takes.
  async writeFile(data: string | u8[]): Promise<void> throws IoError {
    this.#open("write");
    const bytes =
      typeof data === "string" ? new TextEncoder().encode(data) : data;
    const held = this.#held.clone();
    const place = this.#place.clone();
    const fd = writeBegin(held, place);
    await wroteOwn(held, place, move (): i64 throws IoError => {
      const total = bytes.length as i64;
      let done: i64 = 0;
      while (done < total)
        done += writeSync(fd, bytes, done, total - done, null);
      return done;
    });
  }

  // The rest of the file from its own position as a stream of chunks, which leaves the handle
  // open when it ends.
  readableWebStream(): ReadableStream<u8[]> throws IoError {
    this.#open("read");
    return ReadableStream.from(
      streamedChunks(this.#held.clone(), this.#place.clone()),
    );
  }

  // Each line of the rest of the file without its "\n" or "\r\n", a last line with no newline
  // included, as readline gives them. A loop left early leaves the file after its last line.
  async *readLines(this: Ref<this>): AsyncGenerator<string> throws IoError {
    this.#open("read");
    using ahead = new Ahead(this.#held.clone(), this.#place.clone());
    while (true) {
      let at = ahead.bytes.length as i64;
      const more = await ahead.more();
      if (!more) break;
      for (; at < (ahead.bytes.length as i64); at++) {
        if (ahead.bytes[at as usize] !== (10 as u8)) continue;
        const line = lineOf(ahead.bytes.slice(ahead.used, at));
        ahead.used = at + 1;
        yield line;
      }
      ahead.bytes.splice(0, ahead.used);
      ahead.used = 0;
    }
    if (ahead.bytes.length === 0) return;
    const last = lineOf(ahead.bytes);
    ahead.used = ahead.bytes.length as i64;
    yield last;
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

  async utimes(
    atime: f64 | Date,
    mtime: f64 | Date,
  ): Promise<void> throws IoError {
    this.#open("futime");
    const a = seconds(atime);
    const m = seconds(mtime);
    __fspCheckTime(a);
    __fspCheckTime(m);
    const [asec, ansec] = __fspUtimeSpec(a);
    const [msec, mnsec] = __fspUtimeSpec(m);
    const held = this.#held.clone();
    await spawnBlocking(() => {
      const fd = begin(held, "futime");
      try {
        const ts: i64[] = [asec, ansec, msec, mnsec];
        const r = unsafe { futimens(fd as i32, ptrOf(ts[0])) };
        if (r < 0) throw __fspFailedFd("futime");
      } finally {
        unsafe {
          fsh_rt_fd_end(held);
        }
      }
    });
  }

  async chown(uid: i64, gid: i64): Promise<void> throws IoError {
    this.#open("fchown");
    if (uid < -1 || uid > 4294967295)
      throw __fspOutOfRange("uid", ">= -1 && <= 4294967295", uid);
    if (gid < -1 || gid > 4294967295)
      throw __fspOutOfRange("gid", ">= -1 && <= 4294967295", gid);
    const held = this.#held.clone();
    await spawnBlocking(() => {
      const fd = begin(held, "fchown");
      try {
        const owner = (uid as i32) as u32;
        const group = (gid as i32) as u32;
        const r = unsafe { fchown(fd as i32, owner, group) };
        if (r < 0) throw __fspFailedFd("fchown");
      } finally {
        unsafe {
          fsh_rt_fd_end(held);
        }
      }
    });
  }

  // Waits for the writes asked for before it, one stuck on a full pipe too. Closing a closed handle does nothing. With calls in
  // flight, the last of them closes the file as it finishes; later calls throw "file closed" at once.
  async close(): Promise<void> throws IoError {
    const fd = unsafe { fsh_rt_fd_take(this.#held) };
    if (fd >= 0) closeSync(fd);
    const written = new Channel<boolean>(1);
    const waiting = written.clone();
    const none = this.#place.writes.update((w) => {
      if (w.count > 0) w.waiting.push(waiting);
      return w.count === 0;
    });
    if (!none) await written.receive();
  }

  async [Symbol.asyncDispose](): Promise<void> throws IoError {
    await this.close();
  }

  [Symbol.dispose](): void {
    const fd = unsafe { fsh_rt_fd_take(this.#held) };
    if (fd >= 0) {
      try {
        closeSync(fd);
      } catch (_e) {}
    }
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

export async function mkdtemp(
  prefix: string,
  options: EncodingOptions | string | null = null,
): Promise<string> throws IoError {
  const enc = __fspExtractEncoding(options);
  const made = await spawnBlocking(() => dirTemp(prefix));
  return __fspEncodePath(made, enc);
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

export async function readlink(
  path: string,
  options: EncodingOptions | string | null = null,
): Promise<string> throws IoError {
  const enc = __fspExtractEncoding(options);
  const target = await spawnBlocking(() => pathReadLink(path));
  return __fspEncodePath(target, enc);
}

export async function realpath(
  path: string,
  options: EncodingOptions | string | null = null,
): Promise<string> throws IoError {
  const enc = __fspExtractEncoding(options);
  const resolved = await spawnBlocking(() => pathRealNative(path));
  return __fspEncodePath(resolved, enc);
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
  return watchChanges(
    handle,
    shared({ watcher: new Watcher(handle) }),
    options.signal ?? new AbortController().signal,
  );
}

// Closes a watcher once its iterator is dropped, however it was left. Shared, so the iterator can
// still be held in a Dyn, as a ReadableStream holds one.
class Watcher {
  #handle: i64;
  constructor(handle: i64) {
    this.#handle = handle;
  }
  [Symbol.dispose](this: Mut<this>): void {
    unsafe {
      fsh_rt_watch_close(this.#handle);
    }
  }
}

// A wait the iterator stops awaiting stays in its frame and is resumed by the next call, so racing
// next() against something else loses nothing.
async function* watchChanges(
  handle: i64,
  _watcher: shared<{ watcher: Watcher }>,
  signal: AbortSignal,
): AsyncGenerator<FileChangeInfo> {
  while (true) {
    let got: string | null = null;
    if (!signal.aborted)
      got = await Promise.race([
        watchWaited(handle),
        watchAborted(signal.clone()),
      ]);
    if (got === null) return;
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
