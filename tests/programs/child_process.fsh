// std:child_process's sync calls: their timeout and stdio options.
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
