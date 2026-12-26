// std:child_process's calls: the sync ones' timeout and stdio options, and spawn's running child.
// case: child_process_timeout
// expect: null SIGTERM ETIMEDOUT spawnSync sleep ETIMEDOUT
// expect: 0 ok
// expect: execSync ETIMEDOUT
// expect: execFileSync ETIMEDOUT
// A child still running at its timeout is sent SIGTERM and the call fails with ETIMEDOUT, as
// Node's do; one done in time is untouched.
import { execFileSync, execSync, spawnSync } from "node:child_process";

function main(): void {
  const slow = spawnSync("sleep", ["5"], { timeout: 100 });
  console.log(slow.status, slow.signal, slow.error?.code, slow.error?.message);
  const quick = spawnSync("echo", ["ok"], { timeout: 5000 });
  console.log(quick.status, new TextDecoder().decode(quick.stdout).trim());
  try {
    execSync("sleep 5", { timeout: 100 });
  } catch (e) {
    console.log("execSync", e instanceof IoError ? e.code : "other");
  }
  try {
    execFileSync("sleep", ["5"], { timeout: 100, stdio: "inherit" });
  } catch (e) {
    console.log("execFileSync", e instanceof IoError ? e.code : "other");
  }
}
// case: child_process_stdio
// expect: 0 0 0
// expect: inherited
// expect: fed in
// expect: 0 0
// stdio: "ignore" sends all three streams to /dev/null and "inherit" gives the child this
// process's own, so its output is printed rather than captured; input still pipes stdin.
import { spawnSync } from "node:child_process";

function main(): void {
  const quiet = spawnSync("sh", ["-c", "echo out; echo err >&2"], { stdio: "ignore" });
  console.log(quiet.status, quiet.stdout.length, quiet.stderr.length);
  const loud = spawnSync("echo", ["inherited"], { stdio: "inherit" });
  const fed = spawnSync("cat", [], { stdio: "inherit", input: "fed in\n" });
  console.log(fed.status, loud.stdout.length + fed.stdout.length);
}
// case: child_process_spawn_stdin
// expect: true
// expect: got one
// expect: then two
// expect: 0
// spawn's child reads what its stdin is given while it runs; end sends the last chunk and closes
// the pipe.
import { spawn } from "node:child_process";

async function main(): Promise<void> throws IoError {
  const child = spawn("sh", ["-c", "read a; echo got $a; read b; echo then $b"]);
  const wrote = await child.stdin.write("one\n");
  console.log(wrote);
  await child.stdin.end("two\n");
  for await (const text of child.stdout) console.log(text.trim());
  const code = await child.exited;
  console.log(code);
}
// case: child_process_spawn_stdio
// expect: inherited
// expect: 3 null
// stdio "inherit" hands the child this process's streams; a child ended by a signal has exit code
// 128 and the signal's number, and no exitCode.
import { spawn } from "node:child_process";

async function main(): Promise<void> throws IoError {
  const loud = spawn("echo", ["inherited"], { stdio: "inherit" });
  const _done = await loud.exited;
  const slow = spawn("sleep", ["5"], { stdio: ["pipe", "ignore", "ignore"] });
  const _sent = slow.kill("SIGQUIT");
  const code = await slow.exited;
  console.log(code - 128, slow.exitCode);
}
// case: child_process_spawn_sync_busy_program
// os: linux
// expect: ETXTBSY true
// Linux doesn't start a program some process has open for writing, as Node's error names it.
import { spawnSync } from "node:child_process";
import { chmodSync, closeSync, copyFileSync, mkdtempSync, openSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

function main(): void throws IoError {
  const busy = join(mkdtempSync(join(tmpdir(), "fish-busy-")), "true");
  copyFileSync("/bin/true", busy);
  chmodSync(busy, 0o755);
  const fd = openSync(busy, "r+");
  const ran = spawnSync(busy, []);
  const error = ran.error;
  if (error === undefined) console.log("ran", ran.status);
  else console.log(error.code, error.message.includes("ETXTBSY"));
  closeSync(fd);
}
