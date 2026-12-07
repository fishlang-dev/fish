// case: os_imports
// expect: true true true true
import os from "node:os";
import { platform, availableParallelism as cpus } from "node:os";
function main() {
  const p = os.platform();
  console.log(p === "darwin" || p === "linux", platform() === p, cpus() === os.availableParallelism(), os.hostname().length > 0);
}
// case: os_global
// expect: true
function main() {
  console.log(os.tmpdir().length > 0);
}
// case: os_shadowed
// expect: mine local loop true
type Box = { platform: string };
function show(os: Box): string { return os.platform; }
function main() {
  const first = show({ platform: "mine" });
  let second = "";
  {
    const os: Box = { platform: "local" };
    second = os.platform;
  }
  let third = "";
  for (const os of [{ platform: "loop" }]) third = os.platform;
  console.log(first, second, third, os.platform().length > 0);
}
// case: os_own_name
// expect: user
const os = { platform: "user" };
function main() {
  console.log(os.platform);
}
// case: os_name_clash
// expect: mine true
function hostname(): string { return "mine"; }
function main() {
  console.log(hostname(), os.hostname().length > 0);
}
// case: os_unknown_member
// error: 'std:os' has no export named 'cpus'; it has 'hostname', 'tmpdir', 'constants', 'homedir', 'platform', 'availableParallelism', 'devNull', 'endianness', 'loadavg'
import os from "node:os";
function main() {
  console.log(os.cpus());
}
// case: os_unknown_import
// error: 'std:os' has no export named 'nope'
import { nope } from "os";
function main() {
  console.log(nope());
}
// case: os_with_macro
// expect: 1 true
macro function keep(input: Ast): Ast { return input; }
@keep function one(): i64 { return 1; }
function main() {
  console.log(one(), os.platform().length > 0);
}
// case: os_catch_and_for_scopes
// expect: true caught
// expect: local
type Box = { platform: string };
class Oops { message: string = "caught"; }
function fail(): i64 throws Oops { throw new Oops(); }
function main() {
  try {
    console.log(os.platform().length > 0, fail());
  } catch (os) {
    console.log(true, os.message);
  }
  for (let os: Box = { platform: "local" }; os.platform === "local"; os = { platform: "done" }) console.log(os.platform);
}
// case: os_constants_signals
// expect: 15 9 2 true
import { constants } from "node:os";
function main() {
  const found = Object.entries(constants.signals).find(([name]) => name === "SIGINT");
  console.log(constants.signals["SIGTERM"], os.constants.signals.SIGKILL, found === undefined ? 0 : found[1], constants.signals["SIGNOPE"] === undefined);
}
// case: os_helpers
// expect: /dev/null LE 3 true
// expect: 2 13 17 true true
import { constants, devNull, endianness, loadavg } from "node:os";
function main() {
  const load = loadavg();
  console.log(devNull, endianness(), load.length, load.every((n) => n >= 0));
  console.log(constants.errno["ENOENT"], os.constants.errno.EACCES, constants.errno["EEXIST"], constants.errno["ENOPE"] === undefined, Object.keys(constants.errno).length > 70);
}
// case: os_only_linux
// os: linux
// expect: linux
// Runs only on Linux; on macOS the runner lists it as skipped.
import { platform } from "node:os";
function main() {
  console.log(platform());
}
// case: os_only_darwin
// os: darwin
// expect: darwin
// Runs only on macOS; on Linux the runner lists it as skipped.
import { platform } from "node:os";
function main() {
  console.log(platform());
}
