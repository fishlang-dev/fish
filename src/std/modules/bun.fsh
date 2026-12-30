import { statSync } from "std:fs";
import { dirname, resolve } from "std:path";
import {
  randomUUIDv7 as uuidV7,
  createHash,
  createHmac,
  Hash,
  Hmac,
  HashAlgorithm,
} from "std:crypto";
import { bytes as stdinBytes } from "stdin";

declare function fsh_rt_signal_name(n: i64): Ptr<u8>;
declare function usleep(microseconds: u32): i32;
declare function kill(pid: i32, signal: i32): i32;
declare function fsh_rt_spawn_release(handle: i64): void;
declare function fsh_rt_spawn_stdin(handle: i64): i64;
declare function fsh_rt_spawn_write(fd: i64, data: Ptr<u8>, length: i64): i64;
declare function fsh_rt_errno_words(
  number: i64,
  code: MutPtr<u8>,
  codeSize: i64,
  text: MutPtr<u8>,
  textSize: i64,
): void;
declare function close(fd: i32): i32;
declare function fsh_rt_stream_write(
  stream: i32,
  bytes: Ptr<u8>,
  length: i64,
): void;

// A file read when asked, by its path, or standard input's when name is null. Its calls take it
// over, so a temporary's, as in Bun.file(path).text(), outlives its statement.
export class BunFile {
  // Private, so only file() says which path one reads.
  #name: string | null;
  constructor(name: string | null) {
    this.#name = name;
  }

  get name(): string | null {
    return this.#name.clone();
  }

  async bytes(this: Own<this>): Promise<u8[]> throws IoError {
    const name = this.#name;
    if (name === null) return await stdinBytes();
    return await fileRead(name);
  }

  async text(this: Own<this>): Promise<string> throws IoError {
    const all = await this.bytes();
    return new TextDecoder().decode(all);
  }

  // Whether a regular file is there: a directory isn't one.
  async exists(this: Own<this>): Promise<boolean> {
    const name = this.#name;
    if (name === null) return true;
    try {
      return statSync(name).isFile();
    } catch (_e) {
      return false;
    }
  }
}

export function file(path: string): BunFile {
  return new BunFile(path);
}

export function stdin(): BunFile {
  return new BunFile(null);
}

// Writes a file whole, making the directories it is in, and gives how many bytes it wrote.
export async function write(
  destination: string,
  data: string | u8[],
): Promise<i64> throws IoError {
  const bytes =
    typeof data === "string" ? new TextEncoder().encode(data) : data;
  dirMake(dirname(destination), true, 511);
  const length = bytes.length as i64;
  await fileWrite(destination, bytes);
  return length;
}

export function env(name: string): string | null {
  return process.env[name];
}

// Bun.env written, deleted and spread, as process.env is.
export function __envSet(name: string, value: string): void {
  process.env[name] = value;
}

export function __envDelete(name: string): boolean {
  return delete process.env[name];
}

export function __envObject(): { [name: string]: string } {
  return { ...process.env };
}

export function argv(): string[] {
  return process.argv;
}

// The prelude's sleep, which this module's own name would hide.
async function sleeping(ms: i64): Promise<void> {
  await sleep(ms);
}

@blocking
export function sleepSync(ms: i64): void {
  let left = ms;
  while (left > 0) {
    const now = left < 1000 ? left : 1000;
    unsafe {
      usleep((now * 1000) as u32);
    }
    left = left - now;
  }
}

// crypto.randomUUIDv7, by Bun's name for it; Bun's encoding and timestamp arguments aren't taken.
export function randomUUIDv7(): string {
  return uuidV7();
}

// The Bun release whose API this subset follows, since a Fish program has no Bun of its own.
export function version(): string {
  return "1.4.3";
}

function runnable(path: string): boolean {
  try {
    pathAccess(path, 1);
    return statSync(path).isFile();
  } catch (_e) {
    return false;
  }
}

// The executable file a command names, as an absolute path: a path given with a slash, or the
// first on PATH.
export function which(command: string): string | null {
  return found(command, process.env.PATH ?? "");
}

function found(command: string, path: string): string | null {
  if (command === "") return null;
  if (command.includes("/")) return runnable(command) ? resolve(command) : null;
  for (const dir of path.split(":")) {
    if (dir === "") continue;
    const at = resolve(dir, command);
    if (runnable(at)) return at;
  }
  return null;
}

export type SpawnStdio = "pipe" | "inherit" | "ignore";
export type SpawnOptions = {
  cwd?: string;
  env?: { [name: string]: string };
  stdin?: u8[] | "pipe" | "inherit" | "ignore";
  stdout?: SpawnStdio;
  stderr?: SpawnStdio;
};

export class SyncSubprocess {
  pid: i64;
  exitCode: i64 | null;
  signalCode: string | null;
  success: boolean;
  stdout: u8[];
  stderr: u8[];
  constructor(
    pid: i64,
    exitCode: i64 | null,
    signalCode: string | null,
    stdout: u8[],
    stderr: u8[],
  ) {
    this.pid = pid;
    this.exitCode = exitCode;
    this.signalCode = signalCode;
    this.success = exitCode === 0;
    this.stdout = stdout;
    this.stderr = stderr;
  }
}

// The runtime's two bits for a stream: piped, inherited or /dev/null.
function streamMode(given: SpawnStdio | null): i64 {
  if (given === null || given === "pipe") return 0;
  return given === "inherit" ? 1 : 2;
}

// Bun's TypeError for a string the C call would cut short, as an IoError with its code.
function nulFree(s: string, what: string): void throws IoError {
  if (!s.includes("\0")) return;
  let bad = new IoError(
    "The " +
      what +
      " must be a string without null bytes. Received " +
      JSON.stringify(s),
  );
  bad.code = "ERR_INVALID_ARG_VALUE";
  throw bad;
}

// What a spawn hands the runtime: the command's file, found on PATH unless it has a slash, its
// stdin's bytes, the runtime's flags and the environment's "K=V" pairs. stdin is options.stdin's
// unless given, and /dev/null when neither says; "pipe" pipes it with no bytes of its own.
function spawnPlan(
  cmd: Ref<string[]>,
  options: Ref<SpawnOptions>,
  stdin: "pipe" | "inherit" | "ignore" | null,
  out: SpawnStdio,
  err: SpawnStdio,
): [string, u8[], i64, string[]] throws IoError {
  if (cmd.length === 0) throw new IoError("cmd must not be empty");
  for (let i: usize = 0; i < cmd.length; i++)
    nulFree(cmd[i], "argument 'args[" + i + "]'");
  const command = cmd[0];
  let input: u8[] = [];
  // argv[0] travels in the arguments, so the command can be its path while keeping its name.
  let flags: i64 = 2 + 4 * streamMode(out) + 16 * streamMode(err) + 128 + 256;
  const given: Ref<u8[] | "pipe" | "inherit" | "ignore" | null> = options.stdin;
  if (stdin === "inherit") flags = flags - 1;
  else if (stdin === "pipe") flags = flags - 2;
  else if (stdin === null) {
    if (given === "inherit") flags = flags - 1;
    else if (given === "pipe") flags = flags - 2;
    else if (given !== null && given !== "ignore") {
      flags = flags - 2;
      input = given.clone();
    }
  }
  let pairs: string[] = [];
  let path = process.env.PATH ?? "";
  const env: Ref<{ [name: string]: string } | null> = options.env;
  if (env !== null) {
    flags = flags + 64;
    for (const [key, value] of Object.entries(env)) {
      nulFree(key, "property 'options.env['" + key + "']'");
      nulFree(value, "property 'options.env['" + key + "']'");
      if (key === "PATH") path = value;
      pairs.push(key + "=" + value);
    }
  }
  let file = command;
  if (!command.includes("/")) {
    const at = found(command, path);
    if (at === null) {
      let missing = new IoError(
        'Executable not found in $PATH: "' + command + '"',
      );
      missing.code = "ENOENT";
      missing.path = command;
      throw missing;
    }
    file = at;
  }
  return [file, input, flags, pairs];
}

// A signal's number, as kill() takes it, and its name, as a child's signalCode gives it.
function signalNumber(name: string): i64 {
  for (let n: i64 = 1; n < 65; n++) if (signalName(n) === name) return n;
  assert(false, "Unknown signal: " + name);
  return 0;
}

function signalName(n: i64): string {
  return unsafe {
    fsh_rt_signal_name(n).isNull()
      ? "SIG" + n
      : fromCString(fsh_rt_signal_name(n))
  };
}

// Runs a command to its end. stdin is /dev/null unless given, and stdout and stderr are piped
// unless asked otherwise; env, when given, is the child's whole environment, and its PATH, when
// it has one, is where the command is looked for.
@blocking
export function spawnSync(
  cmd: string[],
  options: SpawnOptions = {},
): SyncSubprocess throws IoError {
  const [file, input, flags, pairs] = spawnPlan(
    cmd,
    options,
    null,
    options.stdout ?? "pipe",
    options.stderr ?? "pipe",
  );
  const [pid, status, signo, stdout, stderr] = processSpawn(
    file,
    cmd,
    options.cwd ?? "",
    input,
    flags,
    pairs,
  );
  const signal = signo === 0 ? null : signalName(signo);
  return new SyncSubprocess(
    pid,
    status < 0 ? null : status,
    signal,
    stdout,
    stderr,
  );
}

// Bun.spawn's options this subset takes: stdio gives all three streams at once, in place of stdin,
// stdout and stderr, and detached starts the child in a process group of its own.
export type BunSpawnOptions = {
  cwd?: string;
  env?: { [name: string]: string };
  stdin?: u8[] | "pipe" | "inherit" | "ignore";
  stdout?: SpawnStdio;
  stderr?: SpawnStdio;
  stdio?: [SpawnStdio, SpawnStdio, SpawnStdio];
  detached?: boolean;
};

// How a child is doing, and the channels its exit code and output come through. The first of
// exited, stdout and stderr awaited claims the wait, which reads the child's output as it runs and
// frees the runtime's handle on it; a handle no wait claimed is released when the state is dropped.
// input is the write end of the child's stdin pipe, -1 when it has none or it was closed, and
// pending what was written to it and not yet sent; writing keeps one send at a time, and failed is
// the errno one ended with, until a caller is told.
class ChildState {
  readonly handle: i64;
  readonly claimed: Atomic<boolean> = new Atomic(false);
  readonly status: Atomic<i64> = new Atomic(-1);
  readonly signal: Atomic<i64> = new Atomic(0);
  readonly ended: Atomic<boolean> = new Atomic(false);
  readonly killed: Atomic<boolean> = new Atomic(false);
  readonly exit: Channel<i64> = new Channel<i64>(1);
  readonly out: Channel<string> = new Channel<string>(1);
  readonly err: Channel<string> = new Channel<string>(1);
  readonly input: Atomic<i64>;
  readonly pending: Lock<u8[]> = new Lock<u8[]>([]);
  readonly writing: Semaphore = new Semaphore(1);
  readonly failed: Atomic<i64> = new Atomic(0);
  constructor(handle: i64, input: i64) {
    this.handle = handle;
    this.input = new Atomic(input);
  }
  [Symbol.dispose](): void {
    const fd = this.input.exchange(-1);
    if (fd >= 0)
      unsafe {
        close(fd as i32);
      }
    if (!this.claimed.load())
      unsafe {
        fsh_rt_spawn_release(this.handle);
      }
  }
}

// A child's stdin when Bun.spawn was given stdin: "pipe", as Bun's FileSink: write keeps what it is
// given, flush sends what is kept, and end sends it and closes the pipe, so the child reads to its
// end. Unlike Bun's, flush and end are awaited, since they send on the blocking pool; they start
// reading the child's output first, so a child answering what it reads never waits on a full pipe.
// A sink for a child whose stdin wasn't piped, or one already ended, fails to send with EPIPE.
export class FileSink {
  #state: shared<ChildState>;

  constructor(state: shared<ChildState>) {
    this.#state = state;
  }

  // Keeps the chunk, a string as UTF-8, to send, and gives its length in bytes.
  write(chunk: string | u8[]): i64 {
    const bytes =
      typeof chunk === "string" ? new TextEncoder().encode(chunk) : chunk;
    const n = bytes.length as i64;
    this.#state.pending.update((p) => {
      for (const b of bytes) p.push(b);
    });
    return n;
  }

  // Sends what write kept, giving how many bytes that was.
  async flush(): Promise<i64> throws IoError {
    return await sinkSend(this.#state.clone(), false);
  }

  // Sends what write kept and closes the child's stdin, giving how many bytes were sent.
  async end(): Promise<i64> throws IoError {
    return await sinkSend(this.#state.clone(), true);
  }
}

// Sends from a task of its own, which holds its turn and the pipe until the write is done: a
// caller that stops waiting leaves no write behind for a later send or close to overtake, and its
// error to the next one.
async function sinkSend(
  state: shared<ChildState>,
  closing: boolean,
): Promise<i64> throws IoError {
  if (!state.claimed.exchange(true)) spawn(childWaited(state.clone()));
  const n = await spawn(sinkSent(state.clone(), closing));
  if (n >= 0) return n;
  state.failed.store(0);
  throw sinkError(-n);
}

// How many bytes were sent, or the errno below 0.
async function sinkSent(
  state: shared<ChildState>,
  closing: boolean,
): Promise<i64> {
  const _turn = await state.writing.acquire();
  const before = state.failed.load();
  if (before !== 0) return -before;
  const bytes = state.pending.update((p): u8[] => p.splice(0));
  const fd = state.input.load();
  const n = bytes.length as i64;
  if (n > 0) {
    if (fd < 0) return -32;
    const failed = await spawnBlocking(
      () => unsafe { fsh_rt_spawn_write(fd, ptrOf(bytes[0]), n) },
    );
    if (failed !== 0) {
      state.failed.store(failed);
      return -failed;
    }
  }
  if (closing) {
    const open = state.input.exchange(-1);
    if (open >= 0)
      unsafe {
        close(open as i32);
      }
  }
  return n;
}

// The error a send to a child's stdin ended with, from its errno, as Node words a write's.
function sinkError(errno: i64): IoError {
  let code: u8[] = new Array(32).fill(0 as u8);
  let text: u8[] = new Array(200).fill(0 as u8);
  unsafe {
    fsh_rt_errno_words(errno, mutPtrOf(code[0]), 32, mutPtrOf(text[0]), 200);
  }
  const name = unsafe { fromCString(ptrOf(code[0])) };
  let e = new IoError(
    name + ": " + unsafe { fromCString(ptrOf(text[0])) } + ", write",
  );
  e.code = name;
  e.syscall = "write";
  return e;
}

// A child Bun.spawn started, running beside the program. Unlike Bun's, its stdout and stderr are
// given whole as text once it ends, each to the first reader, and nothing reads them or waits for
// it until one of exited, stdout and stderr is awaited; exited can be awaited any number of times.
export class Subprocess {
  readonly pid: i64;
  // The child's stdin, to write to while it runs, when it was started with stdin: "pipe".
  readonly stdin: FileSink;
  #state: shared<ChildState>;

  constructor(pid: i64, state: shared<ChildState>) {
    this.pid = pid;
    this.stdin = new FileSink(state.clone());
    this.#state = state;
  }

  // The child's exit code, or 128 and the signal that ended it, as Bun gives it.
  get exited(): Promise<i64> {
    return childExited(this.#state.clone());
  }

  get exitCode(): i64 | null {
    const status = this.#state.status.load();
    return this.#state.ended.load() && status >= 0 ? status : null;
  }

  get signalCode(): string | null {
    const n = this.#state.signal.load();
    return n === 0 ? null : signalName(n);
  }

  get killed(): boolean {
    return this.#state.killed.load();
  }

  // What the child wrote, for new Response(child.stdout).text(); nothing when it wasn't piped.
  get stdout(): Dyn<AsyncGenerator<string>> {
    return childText(this.#state.clone(), false);
  }

  get stderr(): Dyn<AsyncGenerator<string>> {
    return childText(this.#state.clone(), true);
  }

  // Sends the child a signal, SIGTERM unless named, unless it has already ended.
  kill(signal: string | i64 = "SIGTERM"): void {
    if (this.#state.ended.load()) return;
    const n = typeof signal === "string" ? signalNumber(signal) : signal;
    if (unsafe { kill(this.pid as i32, n as i32) } === 0)
      this.#state.killed.store(true);
  }
}

// The exit code, put back for the next reader once taken. The first reader starts the wait as a
// task of its own, so a reader dropped while waiting, as the loser of a race is, leaves it running
// for the readers after it.
async function childExited(state: shared<ChildState>): Promise<i64> {
  if (!state.claimed.exchange(true)) spawn(childWaited(state.clone()));
  while (true) {
    const code = await state.exit.receive();
    if (code !== null) {
      await state.exit.send(code);
      return code;
    }
  }
}

async function* childText(
  state: shared<ChildState>,
  err: boolean,
): AsyncGenerator<string> {
  if (!state.claimed.exchange(true)) spawn(childWaited(state.clone()));
  let text: string | null = null;
  if (err) text = await state.err.receive();
  else text = await state.out.receive();
  if (text !== null && text !== "") yield text;
}

// Waits for a child on the blocking pool, records how it ended, and hands its output on.
async function childWaited(state: shared<ChildState>): Promise<void> {
  const handle = state.handle;
  let code: i64 = 1;
  let stdout = "";
  let stderr = "";
  try {
    const [_pid, status, signo, outBytes, errBytes] = await spawnBlocking(() =>
      processFinish(handle),
    );
    state.status.store(status);
    state.signal.store(signo);
    code = status >= 0 ? status : 128 + signo;
    stdout = new TextDecoder().decode(outBytes);
    stderr = new TextDecoder().decode(errBytes);
  } catch (_e) {
    state.status.store(-1);
  }
  state.ended.store(true);
  await state.out.send(stdout);
  await state.err.send(stderr);
  await state.exit.send(code);
}

// Starts a command and gives the running child at once. stdin is /dev/null, stdout piped and
// stderr inherited unless asked otherwise, as Bun has them; a piped stdin is the child's FileSink.
function spawning(
  cmd: string[],
  options: BunSpawnOptions = {},
): Subprocess throws IoError {
  const stdio = options.stdio;
  const [file, input, flags, pairs] =
    stdio === null
      ? spawnPlan(
          cmd,
          options,
          null,
          options.stdout ?? "pipe",
          options.stderr ?? "inherit",
        )
      : spawnPlan(cmd, options, stdio[0], stdio[1], stdio[2]);
  const group: i64 = options.detached === true ? 1024 : 0;
  const [pid, handle, _signo, _out, _err] = processSpawn(
    file,
    cmd,
    options.cwd ?? "",
    input,
    flags + 512 + group,
    pairs,
  );
  const piped = stdio === null ? options.stdin === "pipe" : stdio[0] === "pipe";
  const fd: i64 = piped ? unsafe { fsh_rt_spawn_stdin(handle) } : -1;
  const state = shared(new ChildState(handle, fd));
  return new Subprocess(pid, state);
}

// Bun.serve's options this subset takes. fetch is async, and the port 3000 unless given.
export type BunServeOptions = {
  port?: i64;
  hostname?: string;
  unix?: string;
  tls?: { cert: string; key: string };
  signal?: AbortSignal;
  fetch: (req: Request) => Promise<Response>;
};

// Serves until the signal, or the first SIGINT or SIGTERM, stops it: unlike Bun's, it is awaited,
// or spawned to run beside the rest of the program, and gives no Server.
async function serving(options: BunServeOptions): Promise<void> throws IoError {
  const unix = options.unix;
  const port = unix === null ? (options.port ?? 3000) : options.port;
  const server = await serve(
    {
      port,
      hostname: options.hostname,
      unix,
      tls: options.tls,
      signal: options.signal,
    },
    options.fetch,
  );
  await server.finished;
}

// A value '$' passes as an argument: an array as one argument each. A number is an i64, since a
// union holding f64 too couldn't tell the two apart.
export type ShellValue = string | i64 | boolean | string[];

type ShellWord = { parts: string[]; values: usize[] };

const SHELL_SPECIAL = "|&;<>()$`*?[]{}";

function shellRefused(what: string): void {
  assert(
    false,
    "'$' runs one command with its arguments, and " +
      what +
      " isn't supported yet; quote it to pass it as text",
  );
}

// The template's words, each its texts with the values between them, split at unquoted
// whitespace with single and double quotes and backslashes read as a POSIX shell reads them.
function shellWords(strings: string[]): ShellWord[] {
  let words: ShellWord[] = [];
  let parts: string[] = [""];
  let values: usize[] = [];
  let open = false;
  let quote = "";
  for (let i = 0; i < strings.length; i++) {
    if (i > 0) {
      values.push(i - 1);
      parts.push("");
      open = true;
    }
    const s = strings[i];
    let j = 0;
    while (j < s.length) {
      const c = s[j];
      const last = parts.length - 1;
      if (quote === "'") {
        if (c === "'") quote = "";
        else parts[last] = parts[last] + c;
      } else if (quote === '"') {
        if (c === '"') quote = "";
        else if (c === "\\" && j + 1 < s.length && '"\\$`'.includes(s[j + 1])) {
          j++;
          parts[last] = parts[last] + s[j];
        } else if (c === "$" || c === "`")
          shellRefused("'" + c + "' inside double quotes");
        else parts[last] = parts[last] + c;
      } else if (c === " " || c === "\t" || c === "\n") {
        if (open) {
          words.push({ parts, values });
          parts = [""];
          values = [];
          open = false;
        }
      } else if (c === "'" || c === '"') {
        quote = c;
        open = true;
      } else if (c === "\\") {
        j++;
        if (j < s.length && s[j] !== "\n") {
          parts[last] = parts[last] + s[j];
          open = true;
        }
      } else if (SHELL_SPECIAL.includes(c) || (c === "~" && !open))
        shellRefused("an unquoted '" + c + "'");
      else {
        parts[last] = parts[last] + c;
        open = true;
      }
      j++;
    }
  }
  if (quote !== "") shellRefused("an unclosed " + quote);
  if (open) words.push({ parts, values });
  if (words.length === 0) shellRefused("an empty command");
  return words;
}

// The arguments the words give with these values. A word that is only an empty array gives none.
function shellArgs(
  words: Ref<ShellWord[]>,
  values: Ref<ShellValue[]>,
): string[] {
  let args: string[] = [];
  for (const w of words) {
    let arg = w.parts[0];
    let some = arg !== "";
    for (let k = 0; k < w.values.length; k++) {
      const v: Ref<ShellValue> = values[w.values[k]];
      if (Array.isArray(v)) {
        for (let n = 0; n < v.length; n++) {
          if (n > 0) args.push(arg);
          arg = n === 0 ? arg + v[n] : v[n].clone();
          some = true;
        }
      } else {
        // Each member on its own, as '+' takes no union.
        if (typeof v === "string") arg = arg + v;
        else if (typeof v === "boolean") arg = arg + v;
        else arg = arg + v;
        some = true;
      }
      const next = w.parts[k + 1];
      arg = arg + next;
      if (next !== "") some = true;
    }
    if (some) args.push(arg);
  }
  return args;
}

// What a command gave: its output, kept whole, and how it exited.
export class ShellOutput {
  stdout: u8[];
  stderr: u8[];
  exitCode: i64;
  constructor(stdout: u8[], stderr: u8[], exitCode: i64) {
    this.stdout = stdout;
    this.stderr = stderr;
    this.exitCode = exitCode;
  }

  text(): string {
    return new TextDecoder().decode(this.stdout);
  }
}

// A command that exited with a code other than 0, as Bun's ShellError.
export class ShellError extends Error {
  stdout: u8[];
  stderr: u8[];
  exitCode: i64;
  constructor(stdout: u8[], stderr: u8[], exitCode: i64) {
    super("Failed with exit code " + exitCode);
    this.name = "ShellError";
    this.stdout = stdout;
    this.stderr = stderr;
    this.exitCode = exitCode;
  }

  text(): string {
    return new TextDecoder().decode(this.stdout);
  }
}

// A command '$' parsed, run when awaited or read. Its output also goes on to this process's own
// unless quiet, once the command ends, and an exit code other than 0 throws unless nothrow.
export class ShellPromise {
  args: string[];
  directory: string | null = null;
  variables: { [name: string]: string } | null = null;
  silent: boolean = false;
  throwing: boolean = true;
  constructor(args: string[]) {
    this.args = args;
  }

  quiet(this: Own<this>): ShellPromise {
    let me = this;
    me.silent = true;
    return me;
  }

  nothrow(this: Own<this>): ShellPromise {
    let me = this;
    me.throwing = false;
    return me;
  }

  throws(this: Own<this>, shouldThrow: boolean): ShellPromise {
    let me = this;
    me.throwing = shouldThrow;
    return me;
  }

  cwd(this: Own<this>, directory: string): ShellPromise {
    let me = this;
    me.directory = directory;
    return me;
  }

  // The command's whole environment, in place of this process's.
  env(this: Own<this>, variables: { [name: string]: string }): ShellPromise {
    let me = this;
    me.variables = variables;
    return me;
  }

  async __awaited(this: Own<this>): Promise<ShellOutput> throws ShellError {
    const args = this.args;
    const cwd = this.directory;
    const env = this.variables;
    const r = await spawnBlocking(() => shellRun(args, cwd, env));
    if (!this.silent) {
      if (r.stdout.length > 0)
        unsafe {
          fsh_rt_stream_write(1, ptrOf(r.stdout[0]), r.stdout.length as i64);
        }
      if (r.stderr.length > 0)
        unsafe {
          fsh_rt_stream_write(2, ptrOf(r.stderr[0]), r.stderr.length as i64);
        }
    }
    if (r.exitCode !== 0 && this.throwing)
      throw new ShellError(r.stdout, r.stderr, r.exitCode);
    return r;
  }

  // What the command wrote to stdout, as text; quiet.
  async text(this: Own<this>): Promise<string> throws ShellError {
    let me = this;
    me.silent = true;
    const out = await me.__awaited();
    return out.text();
  }

  async json<T>(this: Own<this>): Promise<T> throws ShellError | JsonError {
    const text = await this.text();
    return JSON.parse<T>(text);
  }
}

// Runs a command to its end, a command that can't start giving exit code 1 and why on stderr,
// as Bun's shell does.
@blocking
function shellRun(
  args: string[],
  cwd: string | null,
  env: { [name: string]: string } | null,
): ShellOutput {
  try {
    const r =
      env === null
        ? spawnSync(args, { cwd: cwd ?? undefined })
        : spawnSync(args, { cwd: cwd ?? undefined, env });
    const code = r.exitCode ?? 128 + signalNumber(r.signalCode ?? "SIGKILL");
    return new ShellOutput(r.stdout, r.stderr, code);
  } catch (e) {
    const why =
      e.code === "ENOENT" && e.path !== null
        ? "command not found: " + e.path
        : e.message;
    return new ShellOutput(
      [],
      new TextEncoder().encode("bun: " + why + "\n"),
      1,
    );
  }
}

// Runs a command parsed from the template, without a shell: each interpolated value is one
// argument, or one each for an array's elements, however it is spelled.
export function $(
  comptime strings: TemplateStringsArray,
  ...values: ShellValue[]
): ShellPromise {
  return new ShellPromise(shellArgs(comptime shellWords(strings), values));
}

export { sleeping as sleep, serving as serve, spawning as spawn };

declare function fsh_rt_crc32(crc: i64, data: Ptr<u8>, length: i64): i64;
declare function fsh_rt_xxhash32(seed: i64, data: Ptr<u8>, length: i64): i64;
declare function fsh_rt_xxhash64(seed: u64, data: Ptr<u8>, length: i64): u64;

// The bytes and their count, with one byte standing in for none, since a pointer is taken to an
// element.
function hashBytes(data: string | u8[]): [u8[], i64] {
  const b = typeof data === "string" ? new TextEncoder().encode(data) : data;
  const n = b.length as i64;
  return [n === 0 ? [0 as u8] : b, n];
}

// Bun.hash's fast non-cryptographic hashes of a string's UTF-8 bytes or the bytes given. Seeds wrap
// to the hash's width, as Bun's do. Bun.hash(data) itself, wyhash, isn't here.
export class BunHash {
  crc32(data: string | u8[], seed: i64 = 0): i64 {
    const [b, n] = hashBytes(data);
    return unsafe { fsh_rt_crc32(seed & 0xffffffff, ptrOf(b[0]), n) };
  }

  xxHash32(data: string | u8[], seed: i64 = 0): i64 {
    const [b, n] = hashBytes(data);
    return unsafe { fsh_rt_xxhash32(seed & 0xffffffff, ptrOf(b[0]), n) };
  }

  xxHash64(data: string | u8[], seed: i64 | bigint = 0): bigint {
    const [b, n] = hashBytes(data);
    const s: u64 = typeof seed === "bigint" ? (seed as u64) : (seed as u64);
    return BigInt(unsafe { fsh_rt_xxhash64(s, ptrOf(b[0]), n) });
  }
}

const hashing = new BunHash();
export { hashing as hash };

// Bun's incremental hasher over std:crypto's hashes, an HMAC when given a key. Unlike Bun's, digest
// leaves it as it was, so it can be fed more and digested again.
class CryptoHasher {
  readonly algorithm: HashAlgorithm;
  readonly byteLength: i64;
  #hash: Hash | null;
  #hmac: Hmac | null;

  constructor(algorithm: HashAlgorithm, key?: string | u8[]) {
    this.algorithm = algorithm;
    this.byteLength =
      algorithm === "sha1"
        ? 20
        : algorithm === "sha256"
          ? 32
          : algorithm === "sha384"
            ? 48
            : 64;
    this.#hash = key === undefined ? createHash(algorithm) : null;
    this.#hmac = key === undefined ? null : createHmac(algorithm, key);
  }

  update(this: Mut<this>, data: string | u8[]): Mut<this> {
    if (this.#hash !== null) this.#hash.update(data);
    else if (this.#hmac !== null) this.#hmac.update(data);
    return this;
  }

  digest(): Buffer;
  digest(encoding: "hex" | "base64" | "base64url"): string;
  digest(encoding?: "hex" | "base64" | "base64url"): Buffer | string {
    const e = encoding;
    if (this.#hash !== null) {
      if (e === null) return this.#hash.digest();
      return this.#hash.digest(e);
    }
    if (this.#hmac !== null) {
      if (e === null) return this.#hmac.digest();
      return this.#hmac.digest(e);
    }
    panic("CryptoHasher has neither hash nor hmac");
  }

  copy(): CryptoHasher {
    let c = new CryptoHasher(this.algorithm);
    if (this.#hash !== null) {
      c.#hash = this.#hash.copy();
      c.#hmac = null;
    } else if (this.#hmac !== null) {
      c.#hash = null;
      c.#hmac = this.#hmac.copy();
    }
    return c;
  }

  static hash(algorithm: HashAlgorithm, data: string | u8[]): Buffer;
  static hash(
    algorithm: HashAlgorithm,
    data: string | u8[],
    encoding: "hex" | "base64" | "base64url",
  ): string;
  static hash(
    algorithm: HashAlgorithm,
    data: string | u8[],
    encoding?: "hex" | "base64" | "base64url",
  ): Buffer | string {
    let h = new CryptoHasher(algorithm);
    h.update(data);
    const e = encoding;
    if (e === null) return h.digest();
    return h.digest(e);
  }
}

export { CryptoHasher };
