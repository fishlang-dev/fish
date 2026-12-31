// case: bun_global_values
// expect: 1.4.3 true true true
function main() {
  console.log(Bun.version, Bun.argv.length === process.argv.length, Bun.env.FISH_NOT_SET_ANYWHERE === null, Bun.env["PATH"] === process.env.PATH);
}
// case: bun_imports
// expect: true /bin/sh
import { which, env } from "bun";
import * as B from "bun";
function main() {
  console.log(env.FISH_NOT_SET_ANYWHERE === null, which("sh") === B.which("sh") ? "/bin/sh" : "differs");
}
// case: bun_file_text
// expect: 5 héllo true
async function main(): Promise<void> throws IoError {
  const dir = Bun.env.TMPDIR ?? "/tmp";
  const path = dir + "/fish-bun-file-text/x.txt";
  const n = await Bun.write(path, "héllo");
  const text = await Bun.file(path).text();
  const there = await Bun.file(path).exists();
  console.log(n - 1, text, there);
}
// case: bun_spawn_sync_env
// expect: bar 0 true
function main(): void throws IoError {
  const r = Bun.spawnSync(["sh", "-c", "printf \"$FOO\""], { env: { FOO: "bar" } });
  console.log(new TextDecoder().decode(r.stdout), r.exitCode, r.success);
}
// case: bun_unknown_member
// error: 'Bun.build' isn't in Fish's subset of Bun yet; it has 'file', 'stdin', 'write', 'env', 'argv', 'sleepSync', 'randomUUIDv7', 'version', 'which', 'spawnSync', '$', 'sleep', 'serve', 'spawn', 'hash', 'CryptoHasher', 'Glob', 'password'
function main() {
  Bun.build(["true"]);
}
// case: bun_env_write
// expect: set child
// expect: unset
function main(): void throws IoError {
  Bun.env.FISH_BUN_SET = "set";
  Bun.env.FISH_BUN_GONE = "x";
  delete Bun.env.FISH_BUN_GONE;
  const r = Bun.spawnSync(["sh", "-c", "printf \"$FISH_BUN_SET $FISH_BUN_CHILD$FISH_BUN_GONE\""], { env: { ...Bun.env, FISH_BUN_CHILD: "child" } });
  console.log(new TextDecoder().decode(r.stdout));
  console.log(Bun.env.FISH_BUN_CHILD ?? "unset");
}
// case: bun_spawn_exited_after_a_lost_race
// expect: first 0
// expect: second 1 0
// A child's exit awaited by the loser of a race is still seen by the next reader.
async function exitOf(exited: Promise<i64>, at: i64): Promise<i64> {
  const _code = await exited;
  return at;
}

async function main(): Promise<void> throws IoError {
  const a = Bun.spawn(["sleep", "0.1"], { stdout: "ignore", stderr: "ignore" });
  const b = Bun.spawn(["sleep", "0.4"], { stdout: "ignore", stderr: "ignore" });
  const first = await Promise.race([exitOf(a.exited, 0), exitOf(b.exited, 1)]);
  console.log("first", first);
  const second = await Promise.race([exitOf(b.exited, 1)]);
  const code = await b.exited;
  console.log("second", second, code);
}
// case: bun_spawn_exited_with_a_background_grandchild
// expect: 0 promptly "out\n"
// A child's exit is seen when the child ends, though a process it left in the background still
// holds its pipes, and what it wrote before then is kept.
async function main(): Promise<void> throws IoError {
  const start = Date.now();
  const child = Bun.spawn(["sh", "-c", "echo out; sleep 5 &"], { stdout: "pipe", stderr: "pipe" });
  const code = await child.exited;
  const took = Date.now() - start;
  const o = new Response(child.stdout);
  const out = await o.text();
  console.log(code, took < 3000 ? "promptly" : "late", JSON.stringify(out));
}
// case: bun_shell_values_one_argument_each
// expect: [a b; rm -rf /] [3] [x-y] [m] [n] [it's] [say 'hi']
// Each value is one argument, however it is spelled; an array gives one each.
import { $, ShellError } from "bun";
async function main(): Promise<void> throws ShellError {
  const name = "a b; rm -rf /";
  const count = 3;
  const words = ["m", "n"];
  const out = await $`printf "[%s] " ${name} ${count} x-${"y"} ${words} "it's" 'say '"'hi'"`.text();
  console.log(out.trimEnd());
}
// case: bun_shell_await_output
// expect: hello
// expect: 0 6
// The output goes on to this process's unless quiet.
import { $, ShellError } from "bun";
async function main(): Promise<void> throws ShellError {
  const out = await $`echo hello`;
  const quiet = await $`echo hello`.quiet();
  console.log(out.exitCode, quiet.stdout.length);
}
// case: bun_shell_error
// expect: caught 3 Failed with exit code 3 boom
// expect: nothrow 1
// expect: 1 bun: command not found: fish-no-such-command
import { $, ShellError } from "bun";
async function main(): Promise<void> throws ShellError {
  try {
    await $`sh -c ${"echo boom >&2; exit 3"}`.quiet();
  } catch (e) {
    console.log("caught", e.exitCode, e.message, new TextDecoder().decode(e.stderr).trim());
  }
  const r = await $`false`.nothrow();
  console.log("nothrow", r.exitCode);
  const missing = await $`fish-no-such-command`.nothrow().quiet();
  console.log(missing.exitCode, new TextDecoder().decode(missing.stderr).trim());
}
// case: bun_shell_cwd_env_json
// expect: / bar 2
import { $, ShellError } from "bun";
async function main(): Promise<void> throws ShellError | JsonError {
  const dir = await $`pwd`.cwd("/").text();
  const foo = await $`sh -c ${"printf \"$FOO\""}`.env({ FOO: "bar" }).text();
  const list = await $`echo ${"[1,2]"}`.json<i64[]>();
  console.log(dir.trim(), foo, list.length);
}
// case: bun_shell_pipe_refused
// error: '$' runs one command with its arguments, and an unquoted '|' isn't supported yet
import { $, ShellError } from "bun";
async function main(): Promise<void> throws ShellError {
  await $`ls | wc -l`;
}
// case: bun_hash
// expect: 3421780262 3310005809 5
// expect: 46947589 852579327 3443684653 2734421017
// expect: 17241709254077376921n 103598618232108297n 6972758980737027682n 6972758980737027682n 5717453280058220844n
// expect: true
import * as B from "bun";
function main() {
  const big = "a".repeat(1000);
  console.log(Bun.hash.crc32("123456789"), Bun.hash.crc32("a", -1), Bun.hash.crc32("", 5));
  console.log(Bun.hash.xxHash32(""), Bun.hash.xxHash32("abc"), Bun.hash.xxHash32("a", -1), Bun.hash.xxHash32(new TextEncoder().encode(big), 7));
  console.log(Bun.hash.xxHash64(""), Bun.hash.xxHash64("abc", 12345), Bun.hash.xxHash64("a", -1), Bun.hash.xxHash64("a", -1n), Bun.hash.xxHash64(big, 7n));
  console.log(B.hash.xxHash64("abc") === Bun.hash.xxHash64("abc"));
}
// case: bun_spawn_stdin_pipe
// expect: 12 4 hello world
// expect: bye
// expect: 0
// A child started with stdin: "pipe" reads what is written to it while it runs: flush sends what
// write kept, and end sends the rest and closes the pipe.
async function main(): Promise<void> throws IoError {
  const proc = Bun.spawn(["cat"], { stdin: "pipe" });
  proc.stdin.write("hello ");
  proc.stdin.write(new TextEncoder().encode("world\n"));
  const flushed = await proc.stdin.flush();
  proc.stdin.write("bye\n");
  const ended = await proc.stdin.end();
  const response = new Response(proc.stdout);
  const out = await response.text();
  console.log(flushed, ended, out.trim());
  const code = await proc.exited;
  console.log(code);
}
// case: bun_spawn_stdin_answered_line_by_line
// expect: got one
// expect: got two
// A child answering each line it reads is written to again after it answers, the pipe still open.
async function main(): Promise<void> throws IoError {
  const proc = Bun.spawn(["sh", "-c", "while read line; do echo got $line; done"], { stdio: ["pipe", "pipe", "inherit"] });
  proc.stdin.write("one\n");
  const _first = await proc.stdin.flush();
  await sleep(50);
  proc.stdin.write("two\n");
  const _rest = await proc.stdin.end();
  const response = new Response(proc.stdout);
  const out = await response.text();
  console.log(out.trim());
}
// case: bun_spawn_stdin_more_than_a_pipe_holds
// expect: 1000000 1000000
// A child writing back as much as it is given, more than a pipe holds, doesn't stall the send:
// its output is read while the input goes in.
async function main(): Promise<void> throws IoError {
  const proc = Bun.spawn(["cat"], { stdin: "pipe" });
  let chunk = "";
  for (let i = 0; i < 1000; i++) chunk += "0123456789";
  for (let i = 0; i < 100; i++) proc.stdin.write(chunk);
  const sent = await proc.stdin.end();
  const response = new Response(proc.stdout);
  const out = await response.text();
  console.log(sent, out.length);
}
// case: bun_spawn_stdin_flush_cancelled
// expect: flush: gave up
// expect: flush: flushed
// expect: abc
// expect: flush: gave up
// expect: 1000000
// A flush a caller stops waiting for part way, as one losing a race with a timeout is, keeps its
// turn until its bytes are in the pipe, so a later flush doesn't mix with it nor end cut it short.
import { spawn as run, Subprocess } from "bun";

async function late(ms: i64): Promise<string> {
  await sleep(ms);
  return "gave up";
}

async function flushed(child: Ref<Subprocess>): Promise<string> {
  try {
    await child.stdin.flush();
    return "flushed";
  } catch (e) {
    return e.message;
  }
}

async function main(): Promise<void> throws IoError {
  const runs = run(["sh", "-c", "sleep 0.4; tr -s a-z"], { stdin: "pipe", stdout: "pipe" });
  runs.stdin.write("a".repeat(1000000));
  console.log("flush:", await Promise.race([flushed(runs), late(50)]));
  runs.stdin.write("b".repeat(1000000));
  console.log("flush:", await flushed(runs));
  runs.stdin.write("c");
  await runs.stdin.end();
  for await (const text of runs.stdout) console.log(text);

  const count = run(["sh", "-c", "sleep 0.4; wc -c"], { stdin: "pipe", stdout: "pipe" });
  count.stdin.write("a".repeat(1000000));
  console.log("flush:", await Promise.race([flushed(count), late(50)]));
  await count.stdin.end();
  for await (const text of count.stdout) console.log(text.trim());
}
// case: bun_spawn_stdin_closed
// expect: EPIPE
// expect: EPIPE
// A send to a child that has ended, or whose stdin wasn't piped, fails with EPIPE rather than
// ending the program with SIGPIPE.
async function main(): Promise<void> throws IoError {
  const ended = Bun.spawn(["true"], { stdin: "pipe" });
  const _code = await ended.exited;
  ended.stdin.write("x".repeat(100000));
  try {
    const _n = await ended.stdin.flush();
  } catch (e) {
    console.log(e.code);
  }
  const unpiped = Bun.spawn(["true"]);
  unpiped.stdin.write("x");
  try {
    const _n = await unpiped.stdin.end();
  } catch (e) {
    console.log(e.code);
  }
}
// case: bun_crypto_hasher
// expect: b94d27b9934d3e08a52e52d7da7dabfac484efe37a5380ee9088f7ace2efcde9 sha256 32
// expect: true true
// expect: a9993e364706816aba3e25717850c26c9cd0d89d 64
// expect: f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8
// expect: ywB1P0WjXou1oD1pmsZQBycsMqsO3tFjGotgWkP_W-2AhgcroefMI1i67KE0yCWn
// expect: 20
function main() {
  let h = new Bun.CryptoHasher("sha256");
  h.update("hello ").update("world");
  console.log(h.digest("hex"), h.algorithm, h.byteLength);
  let c = h.copy();
  c.update("!");
  console.log(
    c.digest("hex") === Bun.CryptoHasher.hash("sha256", "hello world!", "hex"),
    h.digest("hex") === Bun.CryptoHasher.hash("sha256", "hello world", "hex"),
  );
  console.log(
    Bun.CryptoHasher.hash("sha1", "abc", "hex"),
    Bun.CryptoHasher.hash("sha512", "").length,
  );
  const mac = new Bun.CryptoHasher("sha256", "key")
    .update("The quick brown fox jumps over the lazy dog")
    .digest("hex");
  console.log(mac);
  console.log(
    new Bun.CryptoHasher("sha384")
      .update(new TextEncoder().encode("abc"))
      .digest("base64url"),
  );
  const bytes: Buffer = new Bun.CryptoHasher("sha1").digest();
  console.log(bytes.length);
}

// case: bun_spawn_stdin_flush_that_lost_a_race
// expect: timeout
// expect: 0 [for the child]
// A send whose caller stopped waiting is still made, before the pipe closes.
declare function usleep(us: u32): i32;
async function late(): Promise<i64> {
  await sleep(20);
  return -1;
}

async function main(): Promise<void> throws IoError {
  const child = Bun.spawn(["cat"], { stdin: "pipe" });
  // Every thread of the blocking pool is kept busy, so the send waits for one.
  for (let i = 0; i < 520; i++)
    spawn(
      (async () => {
        await spawnBlocking(() => unsafe { usleep(300000) });
      })(),
    );
  await sleep(50);
  child.stdin.write("for the child");
  const sent = await Promise.race([child.stdin.flush(), late()]);
  console.log(sent === -1 ? "timeout" : "sent");
  const last = await child.stdin.end();
  const reply = new Response(child.stdout);
  const out = await reply.text();
  console.log(last, `[${out}]`);
}
// case: bun_spawn_stdin_error_after_a_lost_race
// expect: timeout
// expect: EPIPE: broken pipe, write
// expect: 0
// The error of a send whose caller stopped waiting is the next one's.
async function late(): Promise<i64> {
  return -1;
}

async function main(): Promise<void> throws IoError {
  const child = Bun.spawn(["sleep", "0.05"], { stdin: "pipe" });
  // More than a pipe holds, so the send is still under way when the child ends.
  child.stdin.write("x".repeat(1000000));
  const sent = await Promise.race([child.stdin.flush(), late()]);
  console.log(sent === -1 ? "timeout" : "sent");
  const _code = await child.exited;
  try {
    const n = await child.stdin.flush();
    console.log("sent", n);
  } catch (e) {
    console.log(e.message);
  }
  const last = await child.stdin.end();
  console.log(last);
}
