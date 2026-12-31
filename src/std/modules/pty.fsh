// Pseudo-terminal (PTY) child processes on macOS and Linux, imported as std:pty.
// Output is read asynchronously through the runtime's kqueue/epoll reactor without holding a
// blocking-pool thread, master descriptors are marked close-on-exec so they never leak to other
// children, kill targets the child's process group, and every descriptor is closed on drop.

declare function fsh_rt_pty_open(
  command: Ptr<u8>,
  argsBuf: Ptr<u8>,
  argsLen: i64,
  argc: i64,
  cwd: Ptr<u8>,
  envBuf: Ptr<u8>,
  envLen: i64,
  envc: i64,
  useEnv: i32,
  cols: i64,
  rows: i64,
  readChSlot: Ptr<u8>,
  writeChSlot: Ptr<u8>,
  outPid: MutPtr<i64>,
  errBuf: MutPtr<u8>,
  errCap: i64,
): i64;

declare function fsh_rt_pty_read(handle: i64, buf: MutPtr<u8>, cap: i64): i64;
declare function fsh_rt_pty_write(handle: i64, data: Ptr<u8>, len: i64): i64;
declare function fsh_rt_pty_resize(handle: i64, cols: i64, rows: i64): i64;
declare function fsh_rt_pty_kill(handle: i64, sig: i64): i64;
declare function fsh_rt_pty_try_wait(
  handle: i64,
  outCode: MutPtr<i64>,
  outSignal: MutPtr<i64>,
): i32;
declare function fsh_rt_pty_close(handle: i64): void;
declare function fsh_rt_pty_release(handle: i64): void;
declare function fsh_rt_signal_name(n: i64): Ptr<u8>;
declare function fsh_rt_errno_words(
  number: i64,
  code: MutPtr<u8>,
  codeSize: i64,
  text: MutPtr<u8>,
  textSize: i64,
): void;
declare function fsh_rt_os_platform(): Ptr<u8>;

export type PtyOptions = {
  cwd?: string;
  env?: { [name: string]: string };
  cols?: i64;
  rows?: i64;
};

export type PtyExit = {
  code: i64 | null;
  signal: string | null;
};

function ptySignalName(n: i64): string {
  return unsafe {
    fsh_rt_signal_name(n).isNull()
      ? "SIG" + n
      : fromCString(fsh_rt_signal_name(n))
  };
}

function ptySignalNumber(name: string): i64 throws IoError {
  for (let n: i64 = 1; n < 65; n++) {
    if (ptySignalName(n) === name) return n;
  }
  let err = new IoError("Unknown signal: " + name);
  err.code = "EINVAL";
  err.syscall = "kill";
  throw err;
}

function ptyErrnoError(errno: i64, syscall: string): IoError {
  let codeBuf: u8[] = new Array(32).fill(0 as u8);
  let textBuf: u8[] = new Array(200).fill(0 as u8);
  unsafe {
    fsh_rt_errno_words(
      errno,
      mutPtrOf(codeBuf[0]),
      32,
      mutPtrOf(textBuf[0]),
      200,
    );
  }
  const code = unsafe { fromCString(ptrOf(codeBuf[0])) };
  const text = unsafe { fromCString(ptrOf(textBuf[0])) };
  let err = new IoError(code + ": " + text + ", " + syscall);
  err.code = code;
  err.syscall = syscall;
  return err;
}

function ptyCheckNoNul(value: string, label: string): void throws IoError {
  if (value.includes("\0")) {
    let err = new IoError(label + " must not contain NUL bytes");
    err.code = "EINVAL";
    err.syscall = "openPty";
    throw err;
  }
}

function ptyEncodeCString(s: string): u8[] {
  let bytes = new TextEncoder().encode(s);
  bytes.push(0 as u8);
  return bytes;
}

function ptyPackStrings(items: Ref<string[]>): u8[] {
  let out: u8[] = [];
  const enc = new TextEncoder();
  for (const item of items) {
    const bytes = enc.encode(item);
    for (const b of bytes) out.push(b);
    out.push(0 as u8);
  }
  if (out.length === 0) out.push(0 as u8);
  return out;
}

class PtyState {
  handle: Atomic<i64>;
  pid: i64;
  readWake: Channel<i64>;
  writeWake: Channel<i64>;
  exitWake: Channel<i64>;
  closed: Atomic<boolean>;

  constructor(
    handle: i64,
    pid: i64,
    readWake: Channel<i64>,
    writeWake: Channel<i64>,
  ) {
    this.handle = new Atomic(handle);
    this.pid = pid;
    this.readWake = readWake;
    this.writeWake = writeWake;
    this.exitWake = new Channel<i64>(1);
    this.closed = new Atomic(false);
  }

  [Symbol.dispose](): void {
    this.closed.store(true);
    const h = this.handle.exchange(0);
    if (h !== 0) {
      unsafe {
        fsh_rt_pty_release(h);
      }
    }
    this.exitWake.close();
  }
}

async function ptyReadChunk(
  state: shared<PtyState>,
  max: i64,
): Promise<u8[]> throws IoError {
  const cap = max <= 0 ? 65536 : max;
  let buf: u8[] = new Array(cap).fill(0 as u8);
  while (true) {
    const h = state.handle.load();
    if (h === 0 || state.closed.load()) return [];
    const n = unsafe { fsh_rt_pty_read(h, mutPtrOf(buf[0]), cap) };
    if (n > 0) {
      if (n === cap) return buf;
      return buf.slice(0, n);
    }
    if (n === 0) {
      state.exitWake.trySend(1);
      return [];
    }
    if (n === -1) {
      const woken = await state.readWake.receive();
      if (woken === null) {
        state.exitWake.trySend(1);
        return [];
      }
      continue;
    }
    throw ptyErrnoError(-n - 1000, "read");
  }
}

async function* ptyOutputStream(state: shared<PtyState>): AsyncGenerator<u8[]> {
  while (true) {
    let chunk: u8[] = [];
    try {
      chunk = await ptyReadChunk(state.clone(), 65536);
    } catch (_e) {
      state.exitWake.trySend(1);
      return;
    }
    if (chunk.length === 0) return;
    yield chunk;
  }
}

async function ptyAwaitExit(state: shared<PtyState>): Promise<PtyExit> {
  let codeOut: i64[] = [-1];
  let sigOut: i64[] = [0];
  while (true) {
    const h = state.handle.load();
    if (h === 0) return { code: null, signal: null };
    const done = unsafe {
      fsh_rt_pty_try_wait(h, mutPtrOf(codeOut[0]), mutPtrOf(sigOut[0]))
    };
    if (done !== 0) {
      const code = codeOut[0]!;
      const sig = sigOut[0]!;
      return {
        code: code < 0 ? null : code,
        signal: sig === 0 ? null : ptySignalName(sig),
      };
    }
    await select([state.exitWake.receive(), sleep(10)]);
  }
}

export class Pty {
  readonly pid: i64;
  #state: shared<PtyState>;

  constructor(pid: i64, state: shared<PtyState>) {
    this.pid = pid;
    this.#state = state;
  }

  get output(): AsyncGenerator<u8[]> {
    return ptyOutputStream(this.#state.clone());
  }

  async *[Symbol.asyncIterator](): AsyncGenerator<u8[]> {
    for await (const chunk of ptyOutputStream(this.#state.clone())) {
      yield chunk;
    }
  }

  async read(max: i64 = 65536): Promise<u8[]> throws IoError {
    return await ptyReadChunk(this.#state.clone(), max);
  }

  async write(data: u8[] | string): Promise<i64> throws IoError {
    const bytes =
      typeof data === "string" ? new TextEncoder().encode(data) : data;
    const total = bytes.length as i64;
    if (total === 0) return 0;
    let offset: i64 = 0;
    while (offset < total) {
      const h = this.#state.handle.load();
      if (h === 0 || this.#state.closed.load()) {
        let err = new IoError("EBADF: bad file descriptor, write");
        err.code = "EBADF";
        err.syscall = "write";
        throw err;
      }
      const n = unsafe {
        fsh_rt_pty_write(h, ptrOf(bytes[offset as usize]), total - offset)
      };
      if (n > 0) {
        offset += n;
        continue;
      }
      if (n === 0) {
        let err = new IoError("EIO: i/o error, write");
        err.code = "EIO";
        err.syscall = "write";
        throw err;
      }
      if (n === -1) {
        const woken = await this.#state.writeWake.receive();
        if (woken === null) {
          let err = new IoError("EBADF: bad file descriptor, write");
          err.code = "EBADF";
          err.syscall = "write";
          throw err;
        }
        continue;
      }
      throw ptyErrnoError(-n - 1000, "write");
    }
    return total;
  }

  resize(cols: i64, rows: i64): void throws IoError {
    if (cols < 1 || rows < 1 || cols > 65535 || rows > 65535) {
      let err = new IoError("EINVAL: invalid terminal size, ioctl");
      err.code = "EINVAL";
      err.syscall = "ioctl";
      throw err;
    }
    const h = this.#state.handle.load();
    if (h === 0 || this.#state.closed.load()) {
      let err = new IoError("EBADF: bad file descriptor, ioctl");
      err.code = "EBADF";
      err.syscall = "ioctl";
      throw err;
    }
    const rc = unsafe { fsh_rt_pty_resize(h, cols, rows) };
    if (rc !== 0) throw ptyErrnoError(rc, "ioctl");
  }

  kill(signal: string | i64 = "SIGTERM"): void throws IoError {
    const signo = typeof signal === "string" ? ptySignalNumber(signal) : signal;
    const h = this.#state.handle.load();
    if (h === 0) return;
    const rc = unsafe { fsh_rt_pty_kill(h, signo) };
    this.#state.exitWake.trySend(1);
    if (rc !== 0) throw ptyErrnoError(rc, "kill");
  }

  get exited(): Promise<PtyExit> {
    return ptyAwaitExit(this.#state.clone());
  }

  get closed(): boolean {
    return this.#state.closed.load();
  }

  close(): void {
    this.#state.closed.store(true);
    const h = this.#state.handle.load();
    if (h !== 0) {
      unsafe {
        fsh_rt_pty_close(h);
      }
    }
    this.#state.exitWake.trySend(1);
  }

  [Symbol.dispose](): void {
    this.close();
  }
}

export function openPty(
  command: string,
  args: string[] = [],
  options: PtyOptions = {},
): Pty throws IoError {
  const platform = unsafe { fromCString(fsh_rt_os_platform()) };
  if (platform === "win32") {
    let err = new IoError("std:pty is not supported on Windows");
    err.code = "ENOTSUP";
    err.syscall = "openPty";
    throw err;
  }

  if (command === "") {
    let err = new IoError("EINVAL: command must not be empty, openPty");
    err.code = "EINVAL";
    err.syscall = "openPty";
    throw err;
  }
  ptyCheckNoNul(command, "command");

  for (const arg of args) ptyCheckNoNul(arg, "args");

  const cwd = options.cwd ?? "";
  ptyCheckNoNul(cwd, "options.cwd");

  const cols = options.cols ?? 80;
  const rows = options.rows ?? 24;
  if (cols < 1 || rows < 1 || cols > 65535 || rows > 65535) {
    let err = new IoError("EINVAL: invalid terminal size, openPty");
    err.code = "EINVAL";
    err.syscall = "openPty";
    throw err;
  }

  let envPairs: string[] = [];
  let useEnv: i32 = 0;
  const env: Ref<{ [name: string]: string } | null> = options.env;
  if (env !== null) {
    useEnv = 1;
    for (const [k, v] of Object.entries(env)) {
      ptyCheckNoNul(k, "options.env key");
      ptyCheckNoNul(v, "options.env value");
      if (k.includes("=")) {
        let err = new IoError("options.env key must not contain '='");
        err.code = "EINVAL";
        err.syscall = "openPty";
        throw err;
      }
      envPairs.push(k + "=" + v);
    }
  }

  const cmdBytes = ptyEncodeCString(command);
  const argsPacked = ptyPackStrings(args);
  const cwdBytes = ptyEncodeCString(cwd);
  const envPacked = ptyPackStrings(envPairs);

  const readWake = new Channel<i64>(1);
  const writeWake = new Channel<i64>(1);
  let pidOut: i64[] = [0];
  let errBuf: u8[] = new Array(256).fill(0 as u8);

  const handle = unsafe {
    fsh_rt_pty_open(
      ptrOf(cmdBytes[0]),
      ptrOf(argsPacked[0]),
      argsPacked.length as i64,
      args.length as i64,
      ptrOf(cwdBytes[0]),
      ptrOf(envPacked[0]),
      envPacked.length as i64,
      envPairs.length as i64,
      useEnv,
      cols,
      rows,
      ptrOf(readWake) as Ptr<u8>,
      ptrOf(writeWake) as Ptr<u8>,
      mutPtrOf(pidOut[0]),
      mutPtrOf(errBuf[0]),
      256,
    )
  };

  if (handle === 0) {
    const msg = unsafe { fromCString(ptrOf(errBuf[0])) };
    let err = new IoError(msg !== "" ? msg : "openPty failed");
    const colon = msg.indexOf(":");
    if (colon > 0) err.code = msg.slice(0, colon);
    err.syscall = "openPty";
    throw err;
  }

  const pid = pidOut[0]!;
  const state = shared(new PtyState(handle, pid, readWake, writeWake));
  return new Pty(pid, state);
}
