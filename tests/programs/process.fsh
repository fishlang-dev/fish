// case: process_exit_nested
// expect: before
function stop() { process.exit(0); }
function main() {
  console.log("before");
  stop();
}
// case: process_exit_async
// expect: started
async function work(): Promise<void> {
  console.log("started");
  process.exit(0);
}
async function main(): Promise<void> {
  await work();
  console.log("never");
}
// case: process_imports
// expect: true true
import process from "node:process";
import { env } from "process";
function main() {
  console.log(process.argv.length >= 2, env("FISH_NOT_SET_ANYWHERE") === null);
}
// case: process_env_write
// Setting and deleting variables, by name and by key; a deleted one reads as absent and the whole
// environment lists the new one.
// expect: 1 two unset true true
function main() {
  process.env.FISH_SET_ONE = "1";
  const name = "FISH_SET_TWO";
  process.env[name] = "two";
  process.env.FISH_SET_GONE = "x";
  const gone = delete process.env.FISH_SET_GONE;
  console.log(process.env.FISH_SET_ONE, process.env[name], process.env.FISH_SET_GONE ?? "unset", gone, Object.keys(process.env).includes("FISH_SET_TWO"));
}
// case: process_env_child
// A child inherits what was set, and `{ ...process.env, NAME: value }` changes a variable for one
// child alone.
// expect: yes
// expect: yes child
// expect: unset
import { spawnSync } from "node:child_process";
function main() {
  process.env.FISH_INHERITED = "yes";
  const text = new TextDecoder();
  const plain = spawnSync("/bin/sh", ["-c", "echo $FISH_INHERITED"]);
  console.log(text.decode(plain.stdout).trim());
  const own = spawnSync("/bin/sh", ["-c", "echo $FISH_INHERITED $FISH_CHILD_ONLY"], { env: { ...process.env, FISH_CHILD_ONLY: "child" } });
  console.log(text.decode(own.stdout).trim());
  console.log(process.env.FISH_CHILD_ONLY ?? "unset");
}
// case: process_env_threads
// Writes on the blocking pool and reads here, at once, under the runtime's lock.
// expect: 2000 v1999
async function main(): Promise<void> {
  const writer = spawnBlocking(() => {
    for (let i = 0; i < 2000; i++) process.env.FISH_RACE = "v" + i;
  });
  let seen = 0;
  for (let i = 0; i < 2000; i++) if ((process.env.FISH_RACE ?? "v").startsWith("v")) seen++;
  await writer;
  console.log(seen, process.env.FISH_RACE ?? "unset");
}
// case: process_env_compound
// error: '+=' on 'process.env' isn't supported yet; set it with '='
function main() {
  process.env.X += "y";
}
// case: process_env_named_write
// error: setting 'env' isn't supported yet; set it through the module, as in 'process.env.NAME = value'
import { env } from "node:process";
function main() {
  env.X = "y";
}
// case: process_env_whole
// error: 'process.env' is read by key, as in 'process.env.HOME' or 'process.env[name]'
function main() {
  const all = process.env;
}
// case: process_exit_code_type
// error: is not assignable to parameter of type 'i64'
function main() {
  process.exit("1");
}
// case: process_unknown_member
// error: 'std:process' has no export named 'title'
import process from "node:process";
function main() {
  console.log(process.title);
}
// case: process_named_values
// expect: true true true
import { argv, env } from "node:process";
function count(argv: string[]): usize { return argv.length; }
function main() {
  const all = argv;
  console.log(all.length === argv.length, env.FISH_NOT_SET_ANYWHERE === null, count(["x"]) === 1);
}
// case: process_named_table_whole
// error: 'env' is read by key, as in 'env.HOME' or 'env[name]'
import { env } from "node:process";
function main() {
  const e = env;
}
// case: process_platform_arch
// expect: true true true true
import { platform } from "node:process";
function main() {
  const p = process.platform;
  const a = process.arch;
  console.log(p === "darwin" || p === "linux", a === "arm64" || a === "x64", platform === p, process.execPath === process.argv[0]);
}
// case: process_env_entries
// The runner sets FISH_LEAKS=1 in the environment it runs programs with.
// expect: 1 true true
function main() {
  const all = Object.entries(process.env);
  let leaks = "";
  for (const [k, v] of all) if (k === "FISH_LEAKS") leaks = v;
  const keys = Object.keys(process.env);
  console.log(leaks, keys.includes("FISH_LEAKS"), keys.length === all.length);
}
// case: process_signal_listeners
// A listener stops a signal ending the program, runs once per delivery, and doesn't keep the
// program running after main returns.
// expect: once
// expect: 3
// expect: kill() failed: ESRCH: No such process ESRCH kill
async function main(): Promise<void> throws IoError {
  const { promise: got, resolve } = Promise.withResolvers<string>();
  process.once("SIGUSR1", () => resolve("once"));
  const count = shared({ n: new Atomic(0) });
  const counting = count.clone();
  process.on("SIGUSR2", () => { counting.n.add(1); });
  process.kill(process.pid, "SIGUSR1");
  const first = await got;
  console.log(first);
  for (let i = 0; i < 3; i++) {
    process.kill(process.pid, "SIGUSR2");
    // Each delivery waits for its listener, as signals sent before one runs may arrive as one.
    while (count.n.load() < i + 1) await sleep(1);
  }
  console.log(count.n.load());
  try {
    process.kill(999999, 0);
  } catch (e) {
    console.log(e.message, e.code, e.syscall);
  }
}
// case: process_signals_generator
// expect: SIGHUP
// expect: SIGUSR1
import { signals } from "node:process";
async function main(): Promise<void> throws IoError {
  let seen = signals("SIGHUP", "SIGUSR1");
  process.kill(process.pid, "SIGHUP");
  const a = await seen.next();
  if (a.done === false) console.log(a.value);
  process.kill(process.pid, "SIGUSR1");
  const b = await seen.next();
  if (b.done === false) console.log(b.value);
}
// case: process_cwd_chdir
// expect: true true
// expect: true
// expect: ENOENT: no such file or directory, chdir '/' -> '/fish-no-such-dir' ENOENT chdir /
// The working directory is the process's, so path.resolve sees a change made by chdir.
import { mkdtempSync, realpathSync, rmSync } from "node:fs";
import { resolve } from "node:path";
function main(): void throws IoError {
  const start = process.cwd();
  const dir = realpathSync(mkdtempSync("/tmp/fish-cwd-"));
  process.chdir(dir);
  console.log(process.cwd() === dir, resolve("a") === dir + "/a");
  process.chdir("..");
  console.log(process.cwd() === realpathSync("/tmp"));
  process.chdir("/");
  try {
    process.chdir("/fish-no-such-dir");
  } catch (e) {
    console.log(e.message, e.code, e.syscall, e.path);
  }
  process.chdir(start);
  rmSync(dir, { recursive: true });
}
// case: process_stdout_write
// expect: ab c
// expect: true
function main() {
  process.stdout.write("a");
  process.stdout.write("b ");
  console.log("c");
  console.log(process.stdout.write(""));
}
// case: process_stderr_write
// stderr: one two
// stderr: three
function main() {
  process.stderr.write("one ");
  console.error("two");
  process.stderr.write("three\n");
}
// case: process_stdout_write_bytes
// expect: héllo
import { stdout } from "node:process";
function main() {
  const bytes: u8[] = new TextEncoder().encode("hé");
  stdout.write(bytes);
  process.stdout.write(Buffer.from("llo\n"));
}
// case: process_stdout_write_panic
// expect: kept
// panic: stop
function main() {
  process.stdout.write("kept\n");
  assert(false, "stop");
}
// case: process_stdout_write_task
// expect: from task
// expect: done
async function task(): Promise<void> {
  process.stdout.write("from ");
  process.stdout.write("task\n");
}
async function main(): Promise<void> {
  const t = spawn(task());
  await t;
  process.stdout.write("done\n");
}
// case: process_stdout_unsupported
// error: 'process.stdout.cork' isn't supported yet; Fish's streams have 'write(chunk)', 'isTTY', 'fd', 'columns', 'rows', 'getColorDepth', 'hasColors', 'getWindowSize', 'clearLine', 'clearScreenDown', 'cursorTo' and 'moveCursor'
function main() {
  process.stdout.cork();
}
// case: process_stream_is_tty
// expect: false
// expect: false
function main() {
  console.log(process.stdout.isTTY);
  console.log(process.stderr.isTTY);
}
// case: process_info
// expect: true true
// expect: true true
// expect: true true true 0 0
// expect: true true true true
// expect: true
function main() {
  console.log(process.ppid > 0, process.ppid !== process.pid);
  const up = process.uptime();
  console.log(up >= 0, up < 60);
  const m = process.memoryUsage();
  console.log(m.rss > 0, m.heapTotal >= m.heapUsed, m.heapUsed >= 0, m.external, m.arrayBuffers);
  const r = process.resourceUsage();
  console.log(r.maxRSS > 0, r.userCPUTime >= 0, r.systemCPUTime >= 0, r.minorPageFault > 0);
  let total: i64 = 0;
  for (let i = 0; i < 1000000; i++) total = total + i;
  console.log(process.uptime() >= up && total > 0);
}
// case: process_info_named
// expect: true true true
import { memoryUsage, ppid, resourceUsage, uptime } from "node:process";
function main() {
  const { rss } = memoryUsage();
  const { voluntaryContextSwitches } = resourceUsage();
  console.log(ppid > 0, rss > 0 && uptime() >= 0, voluntaryContextSwitches >= 0);
}
// case: process_resource_limits
// expect: true true
// expect: 64 true
// expect: 100 200
// expect: EPERM setrlimit
// expect: EINVAL
function main(): void throws IoError {
  const start = process.getResourceLimit("nofile");
  console.log(start.soft === start.hard || start.soft > 1024, start.soft <= start.hard);
  process.setResourceLimit("nofile", 64);
  const low = process.getResourceLimit("nofile");
  console.log(low.soft, low.hard === start.hard);
  process.setResourceLimit("nofile", 100, 200);
  const capped = process.getResourceLimit("nofile");
  console.log(capped.soft, capped.hard);
  try {
    process.setResourceLimit("nofile", 100, 300);
  } catch (e) {
    console.log(e.code, e.syscall);
  }
  try {
    process.setResourceLimit("cpu", 7200, 3600);
  } catch (e) {
    console.log(e.code);
  }
}
// case: process_resource_limits_named
// expect: true
import { getResourceLimit, setResourceLimit } from "node:process";
function main(): void throws IoError {
  setResourceLimit("cpu", 3600);
  const { soft, hard } = getResourceLimit("cpu");
  console.log(soft === 3600 && hard >= 3600);
}
// case: process_set_user_not_root
// The suite never runs as root, so initgroups refuses before anything changes.
// expect: EPERM initgroups
// expect: ERR_UNKNOWN_CREDENTIAL User identifier does not exist: no-such-fish-user
function main(): void {
  try {
    process.setUser("nobody");
    console.log("changed");
  } catch (e) {
    console.log(e.code, e.syscall);
  }
  try {
    process.setUser("no-such-fish-user");
  } catch (e) {
    console.log(e.code, e.message);
  }
}
// case: process_set_user_after_spawn
// A task besides main would run under a half-changed identity.
// panic: process.setUser must run before any other task is spawned
import { setUser } from "node:process";
async function main(): Promise<void> throws IoError {
  const h = spawn(async () => 1);
  setUser("nobody");
  console.log(await h);
}

// case: process_build_identity
// process.build names what built the binary: a hash of its code always, the commit when it was built
// in a git checkout, and a time only when SOURCE_DATE_EPOCH was set.
// expect: true true true
function main() {
  const b = process.build;
  console.log(/^[0-9a-f]{64}$/.test(b.hash), /^([0-9a-f]{40})?$/.test(b.commit), b.time === null || b.time!.endsWith("Z"));
}

// case: process_hrtime
// expect: true true
// expect: true true
// expect: true true
function main() {
  const start = process.hrtime();
  console.log(start[0] >= 0, start[1] >= 0 && start[1] < 1000000000);
  let total: i64 = 0;
  for (let i = 0; i < 1000000; i++) total = total + i;
  const [seconds, nanoseconds] = process.hrtime(start);
  console.log(seconds >= 0 && total > 0, nanoseconds >= 0 && nanoseconds < 1000000000);
  const a = process.hrtime.bigint();
  const b = process.hrtime.bigint();
  console.log(b >= a, a > 0n);
}

// case: process_hrtime_imported
// expect: true
import process from "node:process";
function main() {
  const before = process.hrtime.bigint();
  const [s, ns] = process.hrtime();
  console.log(BigInt(s) * 1000000000n + BigInt(ns) >= before);
}
// case: process_exit_code_set
// Setting the code doesn't end the program; a normal end of main exits with it.
// expect: unset
// expect: 3
// expect: after
// exit: 3
function main() {
  console.log(process.exitCode === undefined ? "unset" : "set");
  process.exitCode = 3;
  console.log(process.exitCode ?? -1);
  console.log("after");
}
// case: process_exit_code_async
// expect: done
// exit: 4
async function main(): Promise<void> {
  await Promise.resolve(0);
  process.exitCode = 4;
  console.log("done");
}
// case: process_exit_code_cleared
// Setting undefined clears it, so the program exits with 0.
// expect: -1
// exit: 0
function main() {
  process.exitCode = 9;
  process.exitCode = undefined;
  console.log(process.exitCode ?? -1);
}
// case: process_exit_code_exit
// process.exit() with no code exits with the code set.
// expect: before
// exit: 5
function stop() { process.exit(); }
function main() {
  process.exitCode = 5;
  console.log("before");
  stop();
  console.log("never");
}
// case: process_exit_code_main_returns
// A main returning a code gives its own.
// exit: 2
function main(): i32 {
  process.exitCode = 7;
  return 2;
}
// case: process_exit_code_named
// expect: 6
// exit: 6
import process, { exitCode } from "node:process";
function main() {
  process.exitCode = 6;
  console.log(exitCode ?? -1);
}
// case: process_exit_code_compound
// error: '+=' on 'process.exitCode' isn't supported yet; set it with '='
function main() {
  process.exitCode += 1;
}
// case: process_exit_hooks
// beforeExit's listeners run first, then exit's, in the order added, each once and given the code;
// each owns what it captured.
// expect: end of main
// expect: before 0 kept
// expect: exit 0 kept
// expect: exit again 0
// expect: once 0
function main() {
  const name = "kept";
  process.on("exit", (code) => console.log("exit", code, name));
  process.on("beforeExit", (code) => console.log("before", code, name));
  process.on("exit", (code) => console.log("exit again", code));
  process.once("exit", (code) => console.log("once", code));
  console.log("end of main");
}
// case: process_exit_hooks_code
// A listener sees process.exitCode and may change the code the process exits with.
// expect: exit 3 3
// exit: 4
function main() {
  process.on("exit", (code) => {
    console.log("exit", code, process.exitCode ?? -1);
    process.exitCode = 4;
  });
  process.exitCode = 3;
}
// case: process_exit_hooks_exit
// process.exit() runs exit's listeners with its code, not beforeExit's.
// expect: before exit
// expect: exit 2
// exit: 2
function stop() { process.exit(2); }
function main() {
  process.on("beforeExit", () => console.log("never"));
  process.on("exit", (code) => console.log("exit", code));
  console.log("before exit");
  stop();
}
// case: process_exit_hooks_exit_inside
// process.exit() inside a listener ends the process at once.
// expect: first
// exit: 7
function main() {
  process.on("exit", () => {
    console.log("first");
    process.exit(7);
  });
  process.on("exit", () => console.log("never"));
}
// case: process_exit_hooks_added
// A listener added by a listener runs in its turn.
// expect: before
// expect: added
function main() {
  process.on("beforeExit", () => {
    console.log("before");
    process.on("exit", () => console.log("added"));
  });
}
// case: process_exit_hooks_main_returns
// A main returning a code gives it to the listeners.
// expect: exit 5
// exit: 5
function main(): i32 {
  process.on("exit", (code) => console.log("exit", code));
  return 5;
}
// case: process_exit_hooks_async
// expect: done
// expect: exit 0
async function main(): Promise<void> {
  process.on("exit", (code) => console.log("exit", code));
  await Promise.resolve(0);
  console.log("done");
}
// case: process_exit_hooks_panic
// A panic is no normal exit, so no listener runs.
// panic: stop
function main() {
  process.on("exit", () => console.log("never"));
  panic("stop");
}
// case: process_async_signal_listeners
// An async listener runs as a task of its own with what it captured, once per delivery, each
// registration keeping its own.
// expect: end of main
// expect: first 1 kept cc
// expect: again 1 kept
class Named {
  constructor(public name: string) {}
}
async function main(): Promise<void> throws IoError {
  let n: i64 = 1;
  const began = shared({ n: new Atomic<i64>(0) });
  const [one, two] = [began.clone(), began.clone()];
  const word = "kept".slice(0);
  const held = new Named("c".repeat(2));
  process.once("SIGUSR1", async () => {
    one.n.add(1);
    await sleep(100);
    console.log("first", n, word, held.name);
  });
  const again = word.clone();
  process.on("SIGUSR1", async () => {
    two.n.add(1);
    await sleep(400);
    console.log("again", n, again);
  });
  process.kill(process.pid, "SIGUSR1");
  while (began.n.load() < 2) await sleep(1);
  console.log("end of main");
}
// case: process_async_signal_each_delivery
// expect: 1 SIGUSR1
// expect: 1 SIGUSR2
// expect: 2 SIGUSR1
// expect: 2 SIGUSR2
async function main(): Promise<void> throws IoError {
  const done = shared({ n: new Atomic<i64>(0) });
  const names: ("SIGUSR1" | "SIGUSR2")[] = ["SIGUSR1", "SIGUSR2"];
  const [one, two] = [done.clone(), done.clone()];
  process.on("SIGUSR1", async () => {
    await sleep(1);
    console.log(one.n.load() / 2 + 1, "SIGUSR1");
    one.n.add(1);
  });
  process.on("SIGUSR2", async () => {
    await sleep(1);
    console.log(two.n.load() / 2 + 1, "SIGUSR2");
    two.n.add(1);
  });
  for (let i: i64 = 0; i < 4; i++) {
    process.kill(process.pid, names[(i % 2) as usize]);
    while (done.n.load() < i + 1) await sleep(1);
  }
}
// case: process_async_signal_named_function
// expect: stopping
// exit: 3
async function stop(): Promise<void> {
  await sleep(1);
  console.log("stopping");
  process.exit(3);
}
async function main(): Promise<void> throws IoError {
  process.on("SIGTERM", stop);
  process.kill(process.pid, "SIGTERM");
  await sleep(5000);
  console.log("never");
}
// case: process_async_signal_throws
// error: this async function can throw 'Error', but nothing awaits it when it is given as '(code: i64) => void'; catch the error inside it with try/catch
async function main(): Promise<void> {
  process.on("SIGTERM", async () => {
    await sleep(1);
    throw new Error("lost");
  });
}
// case: process_async_exit_listeners
// What an async beforeExit listener starts runs to its end; an exit listener runs only to its first
// wait, as in Node.
// expect: end of main
// expect: before 0 kept
// expect: exit 4 kept
// exit: 4
async function main(): Promise<void> {
  const word = "kept".slice(0);
  process.on("beforeExit", async (code) => {
    await sleep(2);
    console.log("before", code, word);
    process.exitCode = 4;
  });
  process.on("exit", async (code) => {
    console.log("exit", code, word);
    await sleep(2);
    console.log("never", word);
  });
  console.log("end of main");
}
// case: process_exit_listener_long
// An async exit listener runs in full up to its first wait, however long it computes, and what it
// awaits without waiting is part of that.
// expect: main
// expect: first 30000000
// expect: second 30000000
// expect: after
// expect: in a callback 30000000
// expect: added 30000000
// exit: 7
async function save(name: string): Promise<void> {
  let sum = 0;
  while (sum < 30000000) {
    sum += 1;
  }
  console.log(name, sum);
}
function each(callback?: (name: string) => void): void {
  if (callback === undefined) return;
  const run: (name: string) => void = callback;
  run("in a callback");
}
async function main(): Promise<void> {
  process.on("exit", async () => {
    await save("first");
    await save("second");
    console.log("after");
    process.exitCode = 7;
    await sleep(1);
    console.log("never");
  });
  process.on("exit", () => {
    each(async (name) => {
      await save(name);
    });
    process.on("exit", async () => {
      await save("added");
    });
  });
  console.log("main");
}
// case: process_exit_listener_long_exit
// expect: main
// expect: saved 30000000
// expect: also 30000000
// exit: 3
async function save(name: string): Promise<void> {
  let sum = 0;
  while (sum < 30000000) {
    sum += 1;
  }
  console.log(name, sum);
}
async function main(): Promise<void> {
  process.on("exit", async () => {
    await save("saved");
  });
  process.on("exit", async () => {
    await save("also");
  });
  await sleep(1);
  console.log("main");
  process.exit(3);
}
// case: process_exit_listener_long_blocking
// process.exit() on a blocking thread runs its listeners there.
// expect: saved 30000000
// exit: 4
async function save(name: string): Promise<void> {
  let sum = 0;
  while (sum < 30000000) {
    sum += 1;
  }
  console.log(name, sum);
}
async function main(): Promise<void> {
  process.on("exit", async () => {
    await save("saved");
  });
  await spawnBlocking(() => {
    process.exit(4);
  });
}
// case: process_exit_listener_long_alone
// Nothing else runs while process.exit() runs its listeners, and neither the end of main nor another
// process.exit() cuts them short. What waits in one isn't gone on with.
// expect: first
// expect: busy
// expect: saved 30000000
// exit: 3
async function save(name: string): Promise<void> {
  let sum = 0;
  while (sum < 30000000) {
    sum += 1;
  }
  console.log(name, sum);
}
async function main(): Promise<void> {
  process.on("exit", async () => {
    console.log("first");
    await sleep(1);
    console.log("never");
  });
  process.on("exit", () => {
    const until = performance.now() + 600;
    while (performance.now() < until) {}
    console.log("busy");
  });
  process.on("exit", async () => {
    await save("saved");
  });
  spawn(async () => {
    await sleep(2);
    process.exit(3);
  });
  spawnBlocking(() => {
    const until = performance.now() + 300;
    while (performance.now() < until) {}
    process.exit(4);
  });
  const until = performance.now() + 300;
  while (performance.now() < until) {
    await sleep(0);
  }
}
// case: process_exit_listener_panics
// expect: listener 3
// expect: released
// A listener process.exit() runs that panics ends the program, its own drops run and the listeners
// left not.
class Held {
  [Symbol.dispose](): void {
    console.log("released");
  }
}
async function main(): Promise<void> {
  process.on("exit", (code) => {
    using held = new Held();
    console.log("listener", code);
    panic("in a listener");
  });
  process.on("exit", () => console.log("never"));
  await sleep(1);
  process.exit(3);
}
// panic: in a listener
// case: process_exit_listener_panics_sync_main
// expect: listener
function main(): void {
  process.on("exit", () => {
    console.log("listener");
    panic("in a listener");
  });
  process.exit(3);
}
// panic: in a listener
// case: process_exit_listener_panics_task
// expect: listener
// A spawned task's panic is otherwise kept for whoever joins it.
async function main(): Promise<void> {
  process.on("exit", () => {
    console.log("listener");
    panic("in a listener");
  });
  spawn(async () => {
    process.exit(3);
  });
  await sleep(100);
  console.log("never");
}
// panic: in a listener
// case: process_exit_listener_panics_blocking
// expect: listener
async function main(): Promise<void> {
  process.on("exit", () => {
    console.log("listener");
    panic("in a listener");
  });
  await spawnBlocking(() => {
    process.exit(3);
  });
}
// panic: in a listener
// case: process_exit_beside_a_held_lock
// expect: waiting
// exit: 3
// A second process.exit() under a lock the listener needs never lets it go, so the listener's wait
// is given up.
async function main(): Promise<void> {
  const total = shared<{ n: i64 }>({ n: 0 });
  const mine = total.clone();
  const began = shared({ n: new Atomic<i64>(0) });
  const seen = began.clone();
  process.on("exit", () => {
    seen.n.store(1);
    const until = performance.now() + 100;
    while (performance.now() < until) {}
    console.log("waiting");
    total.update((v) => {
      v.n += 1;
    });
    console.log("never");
  });
  spawnBlocking(() => {
    mine.update((v) => {
      v.n += 1;
      while (began.n.load() === 0) {}
      process.exit(4);
    });
  });
  await sleep(20);
  process.exit(3);
}
// case: process_exit_making_a_lazy_value
// expect: waiting
// panic: 'made' is read while its value is being made
// A listener that reads the lazy value whose making called process.exit() can't have it, and is
// told, as one taking a lock held then is.
function make(): i64 {
  if (process.argv.length < 100) process.exit(4);
  return 5;
}
const made = lazy(() => make());
async function main(): Promise<void> {
  process.on("exit", () => {
    console.log("waiting");
    console.log(made);
  });
  await sleep(1);
  console.log(made);
}
// case: process_exit_beside_a_slow_holder
// expect: waiting
// expect: saved 11
// exit: 3
// A thread that is only slow is waited for, though process.exit() was called under a lock too.
async function main(): Promise<void> {
  const total = shared<{ n: i64 }>({ n: 0 });
  const mine = total.clone();
  const other = shared<{ n: i64 }>({ n: 0 });
  process.on("exit", () => {
    console.log("waiting");
    total.update((v) => {
      v.n += 1;
      console.log("saved", v.n);
    });
  });
  spawnBlocking(() => {
    mine.update((v) => {
      const until = performance.now() + 2600;
      while (performance.now() < until) {}
      v.n += 10;
    });
  });
  await sleep(50);
  other.update((v) => {
    v.n = 1;
    process.exit(3);
  });
}
// case: process_exit_beside_a_slow_lazy_value
// expect: waiting
// expect: made 5
// exit: 3
function make(): i64 {
  const until = performance.now() + 2600;
  while (performance.now() < until) {}
  return 5;
}
const made = lazy(() => make());
async function main(): Promise<void> {
  const other = shared<{ n: i64 }>({ n: 0 });
  process.on("exit", () => {
    console.log("waiting");
    console.log("made", made);
  });
  spawnBlocking(() => {
    if (made < 0) console.log("never");
  });
  await sleep(50);
  other.update((v) => {
    v.n = 1;
    process.exit(3);
  });
}
// case: process_exit_beside_a_chain_of_waits
// expect: waiting
// exit: 3
// The thread holding what the listener needs itself waits for a lock a stopped thread holds.
const total = new RwLock<{ n: i64 }>({ n: 0 });
async function main(): Promise<void> {
  const first = shared<{ n: i64 }>({ n: 0 });
  const held = first.clone();
  const wanted = first.clone();
  const step = shared({ n: new Atomic<i64>(0) });
  const listening = step.clone();
  const reading = step.clone();
  process.on("exit", () => {
    listening.n.store(1);
    while (listening.n.load() < 3) {}
    console.log("waiting");
    total.update((v) => {
      v.n += 1;
    });
    console.log("never");
  });
  spawnBlocking(() => {
    held.update((v) => {
      v.n = 1;
      while (step.n.load() < 2) {}
      step.n.store(3);
      process.exit(4);
    });
  });
  spawnBlocking(() => {
    while (reading.n.load() < 1) {}
    total.read((_v) => {
      reading.n.store(2);
      wanted.update((v) => {
        v.n = 2;
      });
    });
  });
  await sleep(50);
  process.exit(3);
}
// case: process_exit_disposer_long
// A disposer run as the program ends, of a task still waiting or of a top-level value, has its async
// callbacks run in full up to their first wait too.
// expect: main
// expect: task 30000000
// expect: top 30000000
async function save(name: string): Promise<void> {
  let sum = 0;
  while (sum < 30000000) {
    sum += 1;
  }
  console.log(name, sum);
}
function start(callback?: () => void): void {
  if (callback === undefined) return;
  const run: () => void = callback;
  run();
}
class Held {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose](): void {
    const name = this.name.slice(0);
    start(async () => {
      await save(name);
    });
  }
}
const top = new Held("top");
async function main(): Promise<void> {
  spawn(async () => {
    using held = new Held("task");
    await sleep(100000);
    console.log(held.name, top.name);
  });
  await sleep(5);
  console.log("main");
}
// case: process_before_exit_main_returns
// expect: before 5
// expect: exit 6
// exit: 6
async function main(): Promise<i32> {
  process.on("beforeExit", (code) => {
    console.log("before", code);
    process.exitCode = 6;
  });
  process.on("exit", (code) => console.log("exit", code));
  await sleep(1);
  return 5;
}
// case: process_async_listeners_sync_main
// expect: main
// expect: before kept
// expect: before waited
// expect: exit kept
function main() {
  const word = "kept".slice(0);
  const other = word.slice(0);
  process.on("beforeExit", async () => {
    console.log("before", word);
    await sleep(1);
    console.log("before waited");
  });
  process.on("exit", async () => {
    console.log("exit", other);
    await sleep(1);
    console.log("never reached");
  });
  console.log("main");
}
// case: process_next_tick_async
// expect: end of main
// expect: ticked kept
async function main(): Promise<void> {
  const word = "kept".slice(0);
  process.nextTick(async () => {
    await sleep(1);
    console.log("ticked", word);
  });
  console.log("end of main");
}
// case: process_next_tick_passed_on
// expect: end of main
// expect: sync kept
// expect: ticked kept
function relay(f: () => void): void {
  process.nextTick(() => f());
}
async function main(): Promise<void> {
  const word = "kept".slice(0);
  const other = word.clone();
  relay(move () => console.log("sync", word));
  relay(async () => {
    await sleep(1);
    console.log("ticked", other);
  });
  console.log("end of main");
}
