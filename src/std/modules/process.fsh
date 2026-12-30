declare function fsh_rt_argc(): i64;
declare function fsh_rt_arg(i: i64): Ptr<u8>;
declare function fsh_rt_getenv(name: Ptr<u8>): Ptr<u8>;
declare function fsh_rt_exit(code: i64): void;
declare function fsh_rt_exit_code_set(set: i64, code: i64): void;
declare function fsh_rt_exit_code_is_set(): i64;
declare function fsh_rt_exit_code(): i32;
declare function fsh_rt_os_platform(): Ptr<u8>;
declare function fsh_rt_os_arch(): Ptr<u8>;
declare function fsh_rt_signal_name(n: i64): Ptr<u8>;
declare function fsh_rt_signal_listen(n: i64): i64;
declare function fsh_rt_signal_count(n: i64): i64;
declare function fsh_rt_timeout_unref(id: i64): void;
declare function fsh_rt_kill(pid: i64, signal: i64): i64;
declare function getpid(): i32;
declare function fsh_rt_env_count(): i64;
declare function fsh_rt_env_at(i: i64): Ptr<u8>;
declare function fsh_rt_setenv(name: Ptr<u8>, value: Ptr<u8>): i64;
declare function fsh_rt_unsetenv(name: Ptr<u8>): i64;
// Given by a unit fishc writes into each build that reads process.build.
declare function fsh_build_version(): Ptr<u8>;
declare function fsh_build_commit(): Ptr<u8>;
declare function fsh_build_hash(): Ptr<u8>;
declare function fsh_build_time(): Ptr<u8>;

export function argv(): string[] {
  let all: string[] = [];
  const n = unsafe { fsh_rt_argc() };
  for (let i: i64 = 0; i < n; i++)
    all.push(unsafe { fromCString(fsh_rt_arg(i)) });
  return all;
}

export function env(name: string): string | null {
  const value = unsafe { fsh_rt_getenv(cString(name)) };
  if (unsafe { value.isNull() }) return null;
  return unsafe { fromCString(value) };
}

// As Node names them: "darwin" or "linux", and "arm64" or "x64", for the target built for.
export function platform(): string {
  return unsafe { fromCString(fsh_rt_os_platform()) };
}

export function arch(): string {
  return unsafe { fromCString(fsh_rt_os_arch()) };
}

// What built this binary: its package's version, the git commit it was built from, a SHA-256 of
// its compiled code, and its build time, which only SOURCE_DATE_EPOCH at build time gives, so two
// builds of the same source stay identical. A value the build had none of is empty.
export type BuildIdentity = {
  version: string;
  commit: string;
  hash: string;
  time: string | null;
};

export function build(): BuildIdentity {
  const time = unsafe { fromCString(fsh_build_time()) };
  return {
    version: unsafe { fromCString(fsh_build_version()) },
    commit: unsafe { fromCString(fsh_build_commit()) },
    hash: unsafe { fromCString(fsh_build_hash()) },
    time: time === "" ? null : time,
  };
}

// The running program's absolute path, which process.argv also starts with.
export function execPath(): string {
  return unsafe { fromCString(fsh_rt_arg(0)) };
}

declare function fsh_rt_cwd(): Ptr<u8>;
declare function fsh_rt_chdir(path: Ptr<u8>): i64;
declare function fsh_rt_errno_words(
  number: i64,
  code: MutPtr<u8>,
  codeSize: i64,
  text: MutPtr<u8>,
  textSize: i64,
): void;

export function cwd(): string {
  return unsafe { fromCString(fsh_rt_cwd()) };
}

// The working directory of every task and thread at once, as it is one per process. The
// error names the directory left and the one asked for, with path the one left.
export function chdir(directory: string): void throws IoError {
  const from = cwd();
  const result = unsafe { fsh_rt_chdir(cString(directory)) };
  if (result === 0) return;
  let code: u8[] = new Array(32).fill(0 as u8);
  let text: u8[] = new Array(200).fill(0 as u8);
  unsafe {
    fsh_rt_errno_words(-result, mutPtrOf(code[0]), 32, mutPtrOf(text[0]), 200);
  }
  const name = unsafe { fromCString(ptrOf(code[0])) };
  let e = new IoError(
    name +
      ": " +
      unsafe { fromCString(ptrOf(text[0])) } +
      ", chdir '" +
      from +
      "' -> '" +
      directory +
      "'",
  );
  e.code = name;
  e.syscall = "chdir";
  e.path = from;
  throw e;
}

// The whole environment, as Object.entries(process.env) and Object.keys(process.env) give it,
// which the loader turns into calls of these. An entry with no '=', or no name before it, isn't
// a variable.
export function __envEntries(): [string, string][] {
  let all: [string, string][] = [];
  const n = unsafe { fsh_rt_env_count() };
  for (let i: i64 = 0; i < n; i++) {
    const entry = unsafe { fromCString(fsh_rt_env_at(i)) };
    const at = entry.indexOf("=");
    if (at > 0) all.push([entry.slice(0, at), entry.slice(at + 1)]);
  }
  return all;
}

export function __envKeys(): string[] {
  let keys: string[] = [];
  for (const [k, _v] of __envEntries()) keys.push(k);
  return keys;
}

// `process.env.NAME = value` and `delete process.env.NAME`, which the loader turns into calls of
// these, for every thread at once under the runtime's lock. As in Node, a name the system refuses,
// empty or holding '=', changes nothing, and a NUL ends a name or value; delete gives true.
export function __envSet(name: string, value: string): void {
  unsafe {
    fsh_rt_setenv(cString(name), cString(value));
  }
}

export function __envDelete(name: string): boolean {
  unsafe {
    fsh_rt_unsetenv(cString(name));
  }
  return true;
}

// `...process.env` in an object literal: the environment as it is now, a dictionary, so a child's
// is written `{ ...process.env, NAME: value }`.
export function __envObject(): { [name: string]: string } {
  let all: { [name: string]: string } = {};
  for (const [k, v] of __envEntries()) all[k] = v;
  return all;
}

// A signal's number from its name, as "SIGHUP", or a number given as it is.
function signalNumberOf(signal: string | i64): i64 {
  if (typeof signal !== "string") return signal;
  for (let n: i64 = 1; n < 65; n++) {
    const named = unsafe {
      fsh_rt_signal_name(n).isNull() ? "" : fromCString(fsh_rt_signal_name(n))
    };
    if (named === signal) return n;
  }
  assert(false, "Unknown signal: " + signal);
  return 0;
}

// Counts a signal from now on, giving how many had arrived already.
function listened(n: i64): i64 {
  const before = unsafe { fsh_rt_signal_listen(n) };
  assert(before >= 0, "the signal " + String(n) + " can't be listened for");
  return before;
}

// Node's process.nextTick: callback runs once the code that queued it is done, before any
// microtask queued meanwhile and before timers, on the timer task as setTimeout's do.
export function nextTick(callback: () => void): void {
  const run: () => void = callback;
  __nextTick(run);
}

// Node's process.on: listener runs on every delivery of the signal from now on, which no longer
// ends the program, given the signal's number. It doesn't keep the program running. For "exit"
// and "beforeExit" it runs once at a normal end of main, beforeExit's first, given the exit code;
// exit's also at process.exit(). The listener is optional only so that an arrow written for it is
// stored, owning what it captures; none listens for nothing.
// ponytail: deliveries are seen by a 10 ms interval; wake it from the signal's thread if latency matters
export function on(signal: string | i64, listener?: (code: i64) => void): void {
  if (listener === undefined) return;
  const run: (code: i64) => void = listener;
  if (signal === "exit" || signal === "beforeExit") {
    exitHookSet(run, signal === "beforeExit");
    return;
  }
  const n = signalNumberOf(signal);
  const state = shared({ seen: new Atomic(listened(n)) });
  const id = setInterval(() => {
    const now = unsafe { fsh_rt_signal_count(n) };
    while (state.seen.load() < now) {
      state.seen.add(1);
      run(n);
    }
  }, 10);
  unsafe {
    fsh_rt_timeout_unref(id);
  }
}

// on and once given "exit" or "beforeExit" as a literal, which the loader links here: apart from
// them because their listener may run on the timers' thread, and an exit's only where the program
// exits.
export function __onExit(signal: string, listener?: (code: i64) => void): void {
  if (listener === undefined) return;
  exitHookSet(listener, signal === "beforeExit");
}

// Node's process.once: listener runs on the next delivery only; an exit listener runs once anyway.
export function once(
  signal: string | i64,
  listener?: (code: i64) => void,
): void {
  if (listener === undefined) return;
  const run: (code: i64) => void = listener;
  if (signal === "exit" || signal === "beforeExit") {
    exitHookSet(run, signal === "beforeExit");
    return;
  }
  const n = signalNumberOf(signal);
  const seen = listened(n);
  const state = shared({ id: new Atomic(-1), done: new Atomic(false) });
  const held = state.clone();
  const id = setInterval(() => {
    if (held.done.load() || unsafe { fsh_rt_signal_count(n) } <= seen) return;
    held.done.store(true);
    clearInterval(held.id.load());
    run(n);
  }, 10);
  state.id.store(id);
  unsafe {
    fsh_rt_timeout_unref(id);
  }
}

// Each delivery of the signals named, by name, as they arrive. Listening starts at the call, not
// at the first next(), so a signal sent between the two isn't lost to its default action.
export function signals(...names: string[]): AsyncGenerator<string> {
  let numbers: i64[] = [];
  let seen: i64[] = [];
  for (const name of names) {
    const n = signalNumberOf(name);
    numbers.push(n);
    seen.push(listened(n));
  }
  return deliveries(names, numbers, seen);
}

async function* deliveries(
  names: string[],
  numbers: i64[],
  seen: i64[],
): AsyncGenerator<string> {
  while (true) {
    for (let i: usize = 0; i < numbers.length; i++) {
      const now = unsafe { fsh_rt_signal_count(numbers[i]) };
      while (seen[i] < now) {
        seen[i] = seen[i] + 1;
        yield names[i];
      }
    }
    await sleep(10);
  }
}

export function pid(): i64 {
  return unsafe { getpid() } as i64;
}

declare function fsh_rt_ppid(): i64;
declare function fsh_rt_performance_now(): f64;
declare function fsh_rt_memory_usage(out: MutPtr<i64>): void;
declare function fsh_rt_resource_usage(out: MutPtr<i64>): void;

export function ppid(): i64 {
  return unsafe { fsh_rt_ppid() };
}

// Seconds, with fractions, since the program started.
export function uptime(): f64 {
  return unsafe { fsh_rt_performance_now() } / 1000;
}

declare function fsh_rt_hrtime(): i64;

// Node's process.hrtime(): a monotonic clock as [seconds, nanoseconds], or the time since time, an
// earlier result, normalized as Node does so the nanoseconds never go negative.
export function hrtime(time?: [i64, i64]): [i64, i64] {
  const now = unsafe { fsh_rt_hrtime() };
  if (time === undefined) return [now / 1000000000, now % 1000000000];
  let seconds = now / 1000000000 - time[0];
  let nanoseconds = (now % 1000000000) - time[1];
  if (nanoseconds < 0) {
    seconds -= 1;
    nanoseconds += 1000000000;
  }
  return [seconds, nanoseconds];
}

// process.hrtime.bigint(), which the loader turns into a call of this: the same clock in nanoseconds.
export function __hrtimeBigint(): bigint {
  return BigInt(unsafe { fsh_rt_hrtime() });
}

// Node's process.memoryUsage(), in bytes. heapTotal and heapUsed are malloc's, Fish's only heap,
// and there are no external or ArrayBuffer bytes apart from it.
export function memoryUsage(): {
  rss: i64;
  heapTotal: i64;
  heapUsed: i64;
  external: i64;
  arrayBuffers: i64;
} {
  let out: i64[] = [0, 0, 0];
  unsafe {
    fsh_rt_memory_usage(mutPtrOf(out[0]));
  }
  return {
    rss: out[0],
    heapTotal: out[1],
    heapUsed: out[2],
    external: 0,
    arrayBuffers: 0,
  };
}

// Node's process.resourceUsage(): CPU times in microseconds, maxRSS in kilobytes.
export function resourceUsage(): {
  userCPUTime: i64;
  systemCPUTime: i64;
  maxRSS: i64;
  sharedMemorySize: i64;
  unsharedDataSize: i64;
  unsharedStackSize: i64;
  minorPageFault: i64;
  majorPageFault: i64;
  swappedOut: i64;
  fsRead: i64;
  fsWrite: i64;
  ipcSent: i64;
  ipcReceived: i64;
  signalsCount: i64;
  voluntaryContextSwitches: i64;
  involuntaryContextSwitches: i64;
} {
  let r: i64[] = new Array(16).fill(0);
  unsafe {
    fsh_rt_resource_usage(mutPtrOf(r[0]));
  }
  return {
    userCPUTime: r[0],
    systemCPUTime: r[1],
    maxRSS: r[2],
    sharedMemorySize: r[3],
    unsharedDataSize: r[4],
    unsharedStackSize: r[5],
    minorPageFault: r[6],
    majorPageFault: r[7],
    swappedOut: r[8],
    fsRead: r[9],
    fsWrite: r[10],
    ipcSent: r[11],
    ipcReceived: r[12],
    signalsCount: r[13],
    voluntaryContextSwitches: r[14],
    involuntaryContextSwitches: r[15],
  };
}

declare function fsh_rt_get_rlimit(resource: i64, out: MutPtr<i64>): i64;
declare function fsh_rt_set_rlimit(resource: i64, soft: i64, hard: i64): i64;

// setrlimit's resources, as RLIMIT_ names them without the prefix.
export type ResourceName =
  | "core"
  | "cpu"
  | "data"
  | "fsize"
  | "nofile"
  | "stack"
  | "as"
  | "nproc"
  | "memlock";

const RESOURCE_NAMES: string[] = [
  "core",
  "cpu",
  "data",
  "fsize",
  "nofile",
  "stack",
  "as",
  "nproc",
  "memlock",
];

function rlimitError(errno: i64, syscall: string, resource: string): IoError {
  let code: u8[] = new Array(32).fill(0 as u8);
  let text: u8[] = new Array(200).fill(0 as u8);
  unsafe {
    fsh_rt_errno_words(errno, mutPtrOf(code[0]), 32, mutPtrOf(text[0]), 200);
  }
  const name = unsafe { fromCString(ptrOf(code[0])) };
  let e = new IoError(
    name +
      ": " +
      unsafe { fromCString(ptrOf(text[0])) } +
      ", " +
      syscall +
      " '" +
      resource +
      "'",
  );
  e.code = name;
  e.syscall = syscall;
  return e;
}

// A resource's soft and hard limits; unlimited is i64's largest value.
export function getResourceLimit(resource: ResourceName): {
  soft: i64;
  hard: i64;
} throws IoError {
  let out: i64[] = [0, 0];
  const failed = unsafe {
    fsh_rt_get_rlimit(RESOURCE_NAMES.indexOf(resource), mutPtrOf(out[0]))
  };
  if (failed !== 0) throw rlimitError(failed, "getrlimit", resource);
  return { soft: out[0], hard: out[1] };
}

// Sets a resource's soft limit, and its hard limit when given; only a privileged process may
// raise a hard limit, and the soft one can't exceed it. Unlimited is i64's largest value.
export function setResourceLimit(
  resource: ResourceName,
  soft: i64,
  hard?: i64,
): void throws IoError {
  const limit = hard ?? getResourceLimit(resource).hard;
  const failed = unsafe {
    fsh_rt_set_rlimit(RESOURCE_NAMES.indexOf(resource), soft, limit)
  };
  if (failed !== 0) throw rlimitError(failed, "setrlimit", resource);
}

declare function fsh_rt_set_user(name: Ptr<u8>, call: MutPtr<i64>): i64;

const SET_USER_CALLS: string[] = [
  "getpwnam_r",
  "initgroups",
  "setgid",
  "setuid",
];

// Becomes user for good: its groups, its group id, then its user id, as a server started as root
// does once it has bound its port. Call it before anything else runs: once a task besides the
// caller has been spawned, or while a blocking job runs, it panics, since that code would run
// under a half-changed identity, and it panics too if root can still be regained afterwards. An
// unknown user throws, and so does a refused call: a process that isn't root gets EPERM from
// initgroups, before anything has changed.
export function setUser(user: string): void throws IoError {
  let call: i64[] = [0];
  const failed = user.includes("\0")
    ? -1
    : unsafe { fsh_rt_set_user(cString(user), mutPtrOf(call[0])) };
  if (failed === -1) {
    let e = new IoError("User identifier does not exist: " + user);
    e.code = "ERR_UNKNOWN_CREDENTIAL";
    throw e;
  }
  if (failed === -2)
    panic(
      "process.setUser must run before any other task is spawned or blocking work starts, so nothing runs under a half-changed identity",
    );
  if (failed === -3)
    panic(
      "process.setUser('" +
        user +
        "') left a way back to root; refusing to go on with privileges meant to be dropped",
    );
  if (failed !== 0)
    throw rlimitError(failed, SET_USER_CALLS[(call[0] + 1) as usize], user);
}

declare function fsh_rt_stream_write(
  stream: i32,
  bytes: Ptr<u8>,
  length: i64,
): void;
declare function fsh_rt_isatty(fd: i64): i64;
declare function fsh_rt_tty_size(
  fd: i64,
  cols: MutPtr<i64>,
  rows: MutPtr<i64>,
): i64;

function envLookup(
  vars: Ref<{ [name: string]: string } | undefined>,
  key: string,
): string | null {
  if (vars !== undefined) {
    for (const [k, v] of Object.entries(vars)) if (k === key) return v;
    return null;
  }
  return env(key);
}

// Node.js-compatible terminal color depth detection: 1 (2 colors), 4 (16), 8 (256), or 24 (16m).
function detectColorDepth(
  vars: Ref<{ [name: string]: string } | undefined>,
): i64 {
  const force = envLookup(vars, "FORCE_COLOR");
  if (force !== null) {
    if (force === "" || force === "1" || force === "true") return 4;
    if (force === "2") return 8;
    if (force === "3") return 24;
    return 1;
  }

  const disable = envLookup(vars, "NODE_DISABLE_COLORS");
  if (disable !== null && disable !== "") return 1;
  const noColor = envLookup(vars, "NO_COLOR");
  if (noColor !== null && noColor !== "") return 1;

  const term = envLookup(vars, "TERM");
  if (term === "dumb") return 1;

  const ci = envLookup(vars, "CI");
  if (ci !== null) {
    if (
      envLookup(vars, "GITHUB_ACTIONS") !== null ||
      envLookup(vars, "GITEA_ACTIONS") !== null ||
      envLookup(vars, "CIRCLECI") !== null
    )
      return 24;
    if (
      envLookup(vars, "TRAVIS") !== null ||
      envLookup(vars, "APPVEYOR") !== null ||
      envLookup(vars, "GITLAB_CI") !== null ||
      envLookup(vars, "BUILDKITE") !== null ||
      envLookup(vars, "DRONE") !== null ||
      envLookup(vars, "CI_NAME") === "codeship"
    )
      return 8;
    return 1;
  }

  const teamcity = envLookup(vars, "TEAMCITY_VERSION");
  if (teamcity !== null) {
    return /^(9\.(0*[1-9]\d*)\.|\d{2,}\.)/.test(teamcity) ? 4 : 1;
  }

  const colorterm = envLookup(vars, "COLORTERM");
  if (colorterm !== null) {
    const ct = colorterm.toLowerCase();
    if (ct === "truecolor" || ct === "24bit") return 24;
  }

  const termProgram = envLookup(vars, "TERM_PROGRAM");
  if (termProgram !== null) {
    if (
      termProgram === "Hyper" ||
      termProgram === "WezTerm" ||
      termProgram === "vscode"
    )
      return 24;
    if (termProgram === "iTerm.app") {
      const ver = envLookup(vars, "TERM_PROGRAM_VERSION") ?? "";
      const dot = ver.indexOf(".");
      const major = parseInt(dot >= 0 ? ver.slice(0, dot) : ver) ?? 0;
      return major >= 3 ? 24 : 8;
    }
    if (termProgram === "Apple_Terminal") return 8;
  }

  if (term !== null) {
    const lower = term.toLowerCase();
    if (
      lower === "xterm-direct" ||
      lower === "xterm-kitty" ||
      lower === "xterm-ghostty" ||
      lower === "alacritty" ||
      lower === "wezterm" ||
      lower === "foot" ||
      lower === "ghostty" ||
      lower === "kitty"
    )
      return 24;
    if (lower.endsWith("-256color") || lower.endsWith("-256") || lower.includes("256color"))
      return 8;
    if (
      lower.startsWith("xterm") ||
      lower.startsWith("screen") ||
      lower.startsWith("vt100") ||
      lower.startsWith("vt220") ||
      lower.startsWith("rxvt") ||
      lower.startsWith("tmux") ||
      lower.startsWith("st-") ||
      lower.startsWith("konsole") ||
      lower.startsWith("gnome") ||
      lower.startsWith("putty") ||
      lower.startsWith("eterm") ||
      lower.includes("color") ||
      lower.includes("ansi") ||
      lower === "cygwin" ||
      lower === "linux" ||
      lower === "fbterm"
    )
      return 4;
  }

  if (colorterm !== null && colorterm !== "") return 4;
  if (envLookup(vars, "TMUX") !== null) return 8;
  return 1;
}

// process.stdout, process.stderr and tty.WriteStream: writes chunks directly to the descriptor
// without adding a newline, and exposes TTY detection, terminal dimensions, color depth and
// ANSI cursor control.
export class WriteStream {
  // Private, so code given standard output can't turn it to another descriptor.
  #fd: i32;
  constructor(fd: i64) {
    this.#fd = fd < 0 || fd > 2147483647 ? (-1 as i32) : (fd as i32);
  }

  get fd(): i32 {
    return this.#fd;
  }

  get isTTY(): boolean {
    if (this.#fd < 0) return false;
    return unsafe { fsh_rt_isatty(this.#fd as i64) } === 1;
  }

  get columns(): i64 | undefined {
    if (this.#fd < 0) return undefined;
    let cols: i64[] = [0];
    let rows: i64[] = [0];
    const ok = unsafe {
      fsh_rt_tty_size(this.#fd as i64, mutPtrOf(cols[0]), mutPtrOf(rows[0]))
    };
    return ok === 0 ? cols[0] : undefined;
  }

  get rows(): i64 | undefined {
    if (this.#fd < 0) return undefined;
    let cols: i64[] = [0];
    let rows: i64[] = [0];
    const ok = unsafe {
      fsh_rt_tty_size(this.#fd as i64, mutPtrOf(cols[0]), mutPtrOf(rows[0]))
    };
    return ok === 0 ? rows[0] : undefined;
  }

  getWindowSize(): [i64, i64] {
    if (this.#fd < 0) return [0, 0];
    let cols: i64[] = [0];
    let rows: i64[] = [0];
    const ok = unsafe {
      fsh_rt_tty_size(this.#fd as i64, mutPtrOf(cols[0]), mutPtrOf(rows[0]))
    };
    return ok === 0 ? [cols[0], rows[0]] : [0, 0];
  }

  getColorDepth(envVars?: { [name: string]: string }): i64 {
    return detectColorDepth(envVars);
  }

  hasColors(
    countOrEnv?: i64 | { [name: string]: string },
    envVars?: { [name: string]: string },
  ): boolean {
    let count: i64 = 16;
    let depth: i64 = 1;
    if (countOrEnv === undefined) {
      depth = detectColorDepth(envVars);
    } else if (typeof countOrEnv === "number") {
      count = countOrEnv;
      depth = detectColorDepth(envVars);
    } else {
      depth = detectColorDepth(countOrEnv);
    }
    if (count <= 2) return true;
    if (count <= 16) return depth >= 4;
    if (count <= 256) return depth >= 8;
    if (count <= 16777216) return depth >= 24;
    return false;
  }

  clearLine(dir: i64, callback?: () => void): boolean {
    const seq = dir < 0 ? "\x1b[1K" : dir > 0 ? "\x1b[0K" : "\x1b[2K";
    const ok = this.write(seq);
    if (callback !== undefined) callback();
    return ok;
  }

  clearScreenDown(callback?: () => void): boolean {
    const ok = this.write("\x1b[0J");
    if (callback !== undefined) callback();
    return ok;
  }

  cursorTo(
    x: i64,
    y?: i64 | null | (() => void),
    callback?: () => void,
  ): boolean {
    const col = x < 0 ? 0 : x > 2147483647 ? 2147483647 : x;
    if (typeof y === "function") {
      const ok = this.write(`\x1b[${col + 1}G`);
      y();
      return ok;
    }
    let seq = "";
    if (y === undefined || y === null) {
      seq = `\x1b[${col + 1}G`;
    } else {
      const row = y < 0 ? 0 : y > 2147483647 ? 2147483647 : y;
      seq = `\x1b[${row + 1};${col + 1}H`;
    }
    const ok = this.write(seq);
    if (callback !== undefined) callback();
    return ok;
  }

  moveCursor(dx: i64, dy: i64, callback?: () => void): boolean {
    const cx =
      dx < -2147483647 ? -2147483647 : dx > 2147483647 ? 2147483647 : dx;
    const cy =
      dy < -2147483647 ? -2147483647 : dy > 2147483647 ? 2147483647 : dy;
    let data = "";
    if (cx < 0) data += `\x1b[${-cx}D`;
    else if (cx > 0) data += `\x1b[${cx}C`;
    if (cy < 0) data += `\x1b[${-cy}A`;
    else if (cy > 0) data += `\x1b[${cy}B`;
    const ok = data === "" ? true : this.write(data);
    if (callback !== undefined) callback();
    return ok;
  }

  write(chunk: string | u8[]): boolean {
    if (this.#fd < 0) return false;
    if (typeof chunk === "string")
      streamWrite(this.#fd, new TextEncoder().encode(chunk));
    else streamWrite(this.#fd, chunk);
    return true;
  }
}

function streamWrite(fd: i32, bytes: Ref<u8[]>): void {
  if (bytes.length > 0)
    unsafe {
      fsh_rt_stream_write(fd, ptrOf(bytes[0]), bytes.length as i64);
    }
}

export function stdout(): WriteStream {
  return new WriteStream(1);
}

// process.stdin, of which Fish has its chunks as for await reads them: the bytes standard input
// has given since the last chunk, each read on the blocking pool.
export async function* stdin(): AsyncGenerator<u8[]> {
  while (true) {
    const chunk = await __stdinNext(2);
    if (chunk === null) return;
    yield chunk;
  }
}

export function stderr(): WriteStream {
  return new WriteStream(2);
}

// Node's process.kill: sends the signal, SIGTERM unless named; a failure is "kill() failed: <code>: <reason>".
export function kill(
  pid: i64,
  signal: string | i64 = "SIGTERM",
): boolean throws IoError {
  const failed = unsafe { fsh_rt_kill(pid, signalNumberOf(signal)) };
  if (failed === 0) return true;
  const code =
    failed === 3
      ? "ESRCH"
      : failed === 1
        ? "EPERM"
        : failed === 22
          ? "EINVAL"
          : "E" + String(failed);
  const text =
    failed === 3
      ? "No such process"
      : failed === 1
        ? "Operation not permitted"
        : "Invalid argument";
  let e = new IoError("kill() failed: " + code + ": " + text);
  e.code = code;
  e.syscall = "kill";
  throw e;
}

// Aborted by the first SIGINT or SIGTERM; a second exits at once with 130 or 143.
export function shutdown(): AbortSignal {
  return shutdownSignal();
}

// Node's process.exitCode: what a normal end of main, or exit() with no code, exits with. Reading
// it gives undefined until it is set; `process.exitCode = v`, which the loader turns into a call
// of __exitCodeSet, sets it, and undefined clears it.
export function exitCode(): i64 | undefined {
  if (unsafe { fsh_rt_exit_code_is_set() } === 0) return undefined;
  return unsafe { fsh_rt_exit_code() } as i64;
}

export function __exitCodeSet(code: i64 | undefined): void {
  unsafe {
    fsh_rt_exit_code_set(code === undefined ? 0 : 1, code ?? 0);
  }
}

export function exit(code: i64 = unsafe { fsh_rt_exit_code() } as i64): never {
  unsafe {
    fsh_rt_exit(code);
  }
  // The C call never returns.
  while (true) {}
}
