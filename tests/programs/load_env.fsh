// case: load_env_typed
// env: LOADENV_PORT=8080
// env: LOADENV_HOST=example.com
// env: LOADENV_DEBUG=Yes
// env: LOADENV_RATIO=0.25
// env: LOADENV_OFFSET=-3
// expect: 8080 example.com true 0.25 -3 none null
import { loadEnv } from "std:env";
type Config = {
  LOADENV_PORT: u16;
  LOADENV_HOST: string;
  LOADENV_DEBUG: boolean;
  LOADENV_RATIO: f64;
  LOADENV_OFFSET: i32;
  LOADENV_NAME?: string;
  LOADENV_LIMIT: u32 | null;
};
function main() {
  const c = loadEnv<Config>();
  console.log(c.LOADENV_PORT, c.LOADENV_HOST, c.LOADENV_DEBUG, c.LOADENV_RATIO, c.LOADENV_OFFSET, c.LOADENV_NAME ?? "none", c.LOADENV_LIMIT);
}

// case: load_env_interface_async
// An async main reads it before any task starts, so it doesn't warn that it blocks.
// env: LOADENV_URL=postgres://db
// env: LOADENV_WORKERS=4
// expect: postgres://db 4
import { loadEnv } from "std:env";
interface Settings {
  LOADENV_URL: string;
  LOADENV_WORKERS: Option<u8>;
}
async function main(): Promise<void> {
  const s = loadEnv<Settings>();
  console.log(s.LOADENV_URL, s.LOADENV_WORKERS ?? 0);
}

// case: load_env_every_problem
// Every bad variable is reported at once, in the type's order, and the program ends with 1.
// env: LOADENV_PORT=99999
// env: LOADENV_DEBUG=maybe
// env: LOADENV_RATIO=fast
// env: LOADENV_LIMIT=-1
// stderr: error: invalid environment
// stderr:   LOADENV_PORT: expected an integer from 0 to 65535, got "99999"
// stderr:   LOADENV_HOST: missing
// stderr:   LOADENV_DEBUG: expected true or false, got "maybe"
// stderr:   LOADENV_RATIO: expected a number, got "fast"
// stderr:   LOADENV_LIMIT: expected an integer from 0 to 4294967295, got "-1"
// exit: 1
import { loadEnv } from "std:env";
type Config = { LOADENV_PORT: u16; LOADENV_HOST: string; LOADENV_DEBUG: boolean; LOADENV_RATIO: f64; LOADENV_LIMIT?: u32 };
function main() {
  const c = loadEnv<Config>();
  console.log("unreached", c.LOADENV_HOST);
}

// case: load_env_bad_field
// error: 'loadEnv<T>()' reads fields that are strings, booleans or numbers, or their Options
import { loadEnv } from "std:env";
function main() {
  const c = loadEnv<{ LOADENV_HOSTS: string[] }>();
}

// case: load_env_not_object
// error: 'loadEnv<T>()' reads an object type, an alias of one or an interface, written as its type argument
import { loadEnv } from "std:env";
function main() {
  const c = loadEnv<string>();
}

// case: load_env_no_type
// error: 'loadEnv' takes the type to read as its type argument, as in loadEnv<Config>()
import { loadEnv } from "std:env";
function main() {
  const c: { A: string } = loadEnv();
}

// case: load_env_arguments
// error: 'loadEnv<T>()' takes no arguments; it reads the process's environment and .env
import { loadEnv } from "std:env";
function main() {
  const c = loadEnv<{ A: string }>(".env.local");
}

// case: live_env_reload
// A reload is checked as at startup: a bad one is reported and the version in place kept, and a
// copy taken before a reload doesn't change.
// env: LIVEENV_PORT=8080
// env: LIVEENV_HOST=a.example
// expect: 8080 a.example
// expect: 0 9090 b.example 8080
// expect: 1 9090
// stderr: warning: environment not reloaded
// stderr:   LIVEENV_PORT: expected an integer from 0 to 65535, got "x"
import { liveEnv } from "std:env";
type Config = { LIVEENV_PORT: u16; LIVEENV_HOST: string };
function main() {
  const config = liveEnv<Config>();
  const before = config.get();
  console.log(before.LIVEENV_PORT, before.LIVEENV_HOST);
  process.env.LIVEENV_PORT = "9090";
  process.env.LIVEENV_HOST = "b.example";
  const problems = config.reload();
  const now = config.get();
  console.log(problems.length, now.LIVEENV_PORT, now.LIVEENV_HOST, before.LIVEENV_PORT);
  process.env.LIVEENV_PORT = "x";
  console.log(config.reload().length, config.get().LIVEENV_PORT);
}

// case: live_env_watch
// watch() reloads when .env changes, and on SIGHUP for a change .env doesn't show; a clone, as a
// handler holds, sees each reload.
// expect: a 1
// expect: b 1
// expect: c 2
import { liveEnv } from "std:env";
import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
type Config = { LIVEWATCH_NAME: string; LIVEWATCH_N: i64 };
async function main(): Promise<void> throws IoError {
  process.chdir(mkdtempSync(tmpdir() + "/live-env-"));
  writeFileSync(".env", "LIVEWATCH_NAME=a\nLIVEWATCH_N=1\n");
  const config = liveEnv<Config>();
  config.watch(10);
  const handler = config.clone();
  const first = handler.get();
  console.log(first.LIVEWATCH_NAME, first.LIVEWATCH_N);
  writeFileSync(".env", "LIVEWATCH_NAME=b\nLIVEWATCH_N=1\n");
  while (handler.get().LIVEWATCH_NAME === "a") await sleep(5);
  console.log(handler.get().LIVEWATCH_NAME, handler.get().LIVEWATCH_N);
  process.env.LIVEWATCH_NAME = "c";
  process.env.LIVEWATCH_N = "2";
  process.kill(process.pid, "SIGHUP");
  while (handler.get().LIVEWATCH_N === 1) await sleep(5);
  console.log(handler.get().LIVEWATCH_NAME, handler.get().LIVEWATCH_N);
}

// case: live_env_arguments
// error: 'liveEnv<T>()' takes no arguments; it reads the process's environment and .env
import { liveEnv } from "std:env";
function main() {
  const c = liveEnv<{ A: string }>(".env.local");
}
