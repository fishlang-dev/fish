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
