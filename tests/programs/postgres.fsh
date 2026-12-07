// The postgres module's checks that need no server; tests/postgres.test.ts talks to servers.
// case: postgres_url_refusals
// expect: TypeError: the Postgres URL can't be read as a URL: Invalid URL
// expect: TypeError: a Postgres URL starts with postgres:// or postgresql://, not mysql:
// expect: TypeError: sslmode is 'disable', 'require' or 'verify-full', not 'prefer'
// expect: TypeError: max, the pool's size, is a whole number of at least 1, not '0'
// expect: TypeError: max, the pool's size, is a whole number of at least 1, not 'ten'
// expect: IoError: can't connect: Connection refused
// A URL Pool.connect can't use is a TypeError before any connection; the module is reached as
// the global postgres too.
async function attempt(url: string) {
  try {
    const _pool = await postgres.Pool.connect(url);
    console.log("connected");
  } catch (e) {
    if (e instanceof TypeError) console.log("TypeError:", e.message);
    else if (e instanceof IoError) console.log("IoError:", e.message);
    else console.log("other:", e.message);
  }
}

async function main(): Promise<void> throws IoError {
  let free: i64 = 0;
  {
    const closed = await TcpListener.bind("127.0.0.1", 0);
    free = closed.port;
  }
  await attempt("not a url");
  await attempt("mysql://localhost/db");
  await attempt("postgres://localhost/db?sslmode=prefer");
  await attempt("postgres://localhost/db?max=0");
  await attempt("postgres://localhost/db?max=ten");
  await attempt("postgres://u@127.0.0.1:" + String(free) + "/db");
}
// case: postgres_param_types
// error: type 'i32' is not assignable to type 'boolean | number | i64 | null | string | u8[] | Date'
// Parameters are i64, f64, boolean, string, bytes, a Date or null; a narrower integer is
// converted first.
import { Pool, PostgresError } from "postgres";

async function main(): Promise<void> throws IoError | AbortError | TypeError | PostgresError {
  const pool = await Pool.connect("postgres://localhost/db");
  const id: i32 = 3;
  await pool.execute("delete from t where id = $1", [id]);
}
// case: postgres_row_needs_json
// error: values of type 'Plain' can't be read from JSON: a class is read from JSON when it has '@derive(Json)'
// Rows are read into object types, or classes with @derive(Json).
import { Pool, PostgresError, RowError } from "postgres";

class Plain { x: i64 = 0; }

async function main(): Promise<void> throws IoError | AbortError | TypeError | PostgresError | RowError {
  const pool = await Pool.connect("postgres://localhost/db");
  const rows = await pool.query<Plain>("select 1 as x");
  console.log(rows.length);
}
// case: postgres_beside_the_http_library
// expect: 200 x 
import { Pool } from "postgres";
async function main() {
  const pools: Pool[] = [];
  const r = new Response("x");
  const body = await r.text();
  console.log(r.status, body, pools.length === 0 ? "" : "pooled");
}
// case: postgres_url_timeouts
// expect: TypeError: connect_timeout, how long connecting may take, is a whole number of seconds, not 'soon'
// expect: TypeError: idle_timeout, how long an unused connection is kept, is a whole number of seconds, not '-1'
// expect: IoError: ETIMEDOUT the Postgres server didn't finish connecting within connect_timeout's 1 second
// connect_timeout and idle_timeout are whole seconds; a server that takes the connection but never
// answers is given up on after connect_timeout's.
import { Pool } from "postgres";

async function attempt(url: string) {
  try {
    const _pool = await Pool.connect(url);
    console.log("connected");
  } catch (e) {
    if (e instanceof TypeError) console.log("TypeError:", e.message);
    else if (e instanceof IoError) console.log("IoError:", e.code, e.message);
    else console.log("other:", e.message);
  }
}

async function main(): Promise<void> throws IoError {
  await attempt("postgres://localhost/db?connect_timeout=soon");
  await attempt("postgres://localhost/db?idle_timeout=-1");
  const silent = await TcpListener.bind("127.0.0.1", 0);
  await attempt("postgres://u@127.0.0.1:" + String(silent.port) + "/db?connect_timeout=1");
}
// case: postgres_pool_close
// expect: application_name golden-app
// expect: inserted 1
// expect: terminated
// expect: IoError: the pool is closed; connect a new one with Pool.connect
// 'await using' a pool closes it at the end of the scope: its idle connection sends Terminate, and
// every clone refuses calls after. A stand-in server speaking just enough of Postgres's protocol
// reads the startup message's parameters and answers each Sync with a command tag.
import { Pool, PostgresError } from "postgres";

function message(kind: u8, body: u8[]): u8[] {
  const n = (body.length as i64) + 4;
  let out: u8[] = [kind, ((n >> 24) & 255) as u8, ((n >> 16) & 255) as u8, ((n >> 8) & 255) as u8, (n & 255) as u8];
  for (const b of body) out.push(b);
  return out;
}

function cstring(s: string): u8[] {
  let out = new TextEncoder().encode(s);
  out.push(0);
  return out;
}

function length(b: Ref<u8[]>, at: usize): usize {
  return (((b[at] as i64) << 24) | ((b[at + 1] as i64) << 16) | ((b[at + 2] as i64) << 8) | (b[at + 3] as i64)) as usize;
}

// The startup message's parameters, NUL-terminated names and values after its length and version.
function parameter(startup: Ref<u8[]>, name: string): string {
  const words = new TextDecoder().decode(startup.slice(8)).split("\0");
  for (let i: usize = 0; i + 1 < words.length; i += 2) if (words[i] === name) return words[i + 1].clone();
  return "";
}

async function postgres(listener: TcpListener): Promise<void> {
  try {
    const conn = await listener.accept(AbortSignal.timeout(10000));
    let got: u8[] = [];
    let started = false;
    while (true) {
      const more = await conn.read(65536);
      if (more.length === 0) {
        console.log("closed without terminating");
        return;
      }
      for (const b of more) got.push(b);
      let at: usize = 0;
      let reply: u8[] = [];
      while (true) {
        if (!started) {
          if (got.length < 4 || got.length < length(got, 0)) break;
          at = length(got, 0);
          started = true;
          console.log("application_name", parameter(got.slice(0, at as i64), "application_name"));
          for (const b of message(82, [0, 0, 0, 0])) reply.push(b);
          for (const b of message(90, [73])) reply.push(b);
          continue;
        }
        if (got.length < at + 5 || got.length < at + 1 + length(got, at + 1)) break;
        const kind = got[at];
        if (kind === 88) {
          console.log("terminated");
          return;
        }
        if (kind === 83) {
          for (const b of message(67, cstring("INSERT 0 1"))) reply.push(b);
          for (const b of message(90, [73])) reply.push(b);
        }
        at = at + 1 + length(got, at + 1);
      }
      got.splice(0, at as i64);
      if (reply.length > 0) await conn.write(reply);
    }
  } catch (e) {
    console.log("the stand-in server failed: " + e.message);
  }
}

async function main(): Promise<void> throws PostgresError | IoError | AbortError | TypeError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const url = "postgres://golden@127.0.0.1:" + String(listener.port) + "/golden?application_name=golden-app&idle_timeout=60";
  const server = spawn(postgres(listener));
  const pool = await Pool.connect(url);
  {
    await using scoped = pool.clone();
    const n = await scoped.execute("insert into t values ($1)", [1]);
    console.log("inserted", n);
  }
  await server;
  try {
    await pool.execute("insert into t values ($1)", [2]);
  } catch (e) {
    console.log(e instanceof IoError ? "IoError: " + e.message : "other: " + e.message);
  }
}
