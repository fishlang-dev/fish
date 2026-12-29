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
// case: postgres_transactions
// expect: server: BEGIN
// expect: server: insert
// expect: server: COMMIT
// expect: committed 1
// expect: after commit: the transaction has ended; begin another with Pool.begin
// expect: server: BEGIN
// expect: server: insert
// expect: server: SAVEPOINT before_fail
// expect: server: fail
// expect: PostgresError 23505
// expect: server: ROLLBACK TO SAVEPOINT before_fail
// expect: TypeError: a savepoint's name is letters, digits and underscores, not starting with a digit, so 'x; drop table t' can't be one
// expect: server: ROLLBACK
// expect: server: BEGIN
// expect: server: fail
// expect: server: COMMIT
// expect: PostgresError 25P02 the transaction was rolled back rather than committed, as a statement in it failed
// expect: server: insert
// expect: pooled 1
// Pool.begin runs statements on one connection inside a transaction: commit makes them last, a
// savepoint undoes part of one, 'await using' rolls back one that didn't commit, and one a failed
// statement left failed refuses to commit. A stand-in server prints each statement and keeps the
// transaction status Postgres would.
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

// The text after a message's first NUL-terminated field, up to the next NUL: Parse's SQL.
function parsed(body: Ref<u8[]>): string {
  return new TextDecoder().decode(body).split("\0")[1].clone();
}

// The tag and the status after a simple query, from the status before it: I idle, T in a
// transaction, E in a failed one.
function simple(sql: Ref<string>, status: u8): [string, u8] {
  if (sql === "BEGIN") return ["BEGIN", 84];
  if (sql === "COMMIT") return [status === 69 ? "ROLLBACK" : "COMMIT", 73];
  if (sql === "ROLLBACK") return ["ROLLBACK", 73];
  if (sql.startsWith("ROLLBACK TO")) return ["ROLLBACK", 84];
  return [sql.split(" ")[0].clone(), status];
}

async function postgres(listener: TcpListener): Promise<void> {
  try {
    const conn = await listener.accept(AbortSignal.timeout(10000));
    let got: u8[] = [];
    let started = false;
    let status: u8 = 73;
    let failing = false;
    while (true) {
      const more = await conn.read(65536);
      if (more.length === 0) return;
      for (const b of more) got.push(b);
      let at: usize = 0;
      let reply: u8[] = [];
      while (true) {
        if (!started) {
          if (got.length < 4 || got.length < length(got, 0)) break;
          at = length(got, 0);
          started = true;
          for (const b of message(82, [0, 0, 0, 0])) reply.push(b);
          for (const b of message(90, [status])) reply.push(b);
          continue;
        }
        if (got.length < at + 5 || got.length < at + 1 + length(got, at + 1)) break;
        const kind = got[at];
        const body = got.slice((at + 5) as i64, (at + 1 + length(got, at + 1)) as i64);
        if (kind === 81) {
          const sql = new TextDecoder().decode(body.slice(0, (body.length as i64) - 1));
          console.log("server:", sql);
          const [tag, after] = simple(sql, status);
          status = after;
          for (const b of message(67, cstring(tag))) reply.push(b);
          for (const b of message(90, [status])) reply.push(b);
        } else if (kind === 80) {
          const sql = parsed(body);
          console.log("server:", sql);
          failing = sql === "fail";
        } else if (kind === 83) {
          if (failing) {
            let fields: u8[] = [83];
            for (const b of cstring("ERROR")) fields.push(b);
            fields.push(67);
            for (const b of cstring("23505")) fields.push(b);
            fields.push(77);
            for (const b of cstring("duplicate key value violates unique constraint")) fields.push(b);
            fields.push(0);
            for (const b of message(69, fields)) reply.push(b);
            if (status === 84) status = 69;
          } else for (const b of message(67, cstring("INSERT 0 1"))) reply.push(b);
          for (const b of message(90, [status])) reply.push(b);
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
  const url = "postgres://golden@127.0.0.1:" + String(listener.port) + "/golden?max=1";
  spawn(postgres(listener));
  const pool = await Pool.connect(url);
  {
    let tx = await pool.begin();
    const n = await tx.execute("insert", [1]);
    await tx.commit();
    console.log("committed", n);
    try {
      await tx.execute("insert", [2]);
    } catch (e) {
      console.log("after commit:", e.message);
    }
  }
  {
    await using tx = await pool.begin();
    await tx.execute("insert", [3]);
    await tx.savepoint("before_fail");
    try {
      await tx.execute("fail");
    } catch (e) {
      if (e instanceof PostgresError) console.log("PostgresError", e.code);
    }
    await tx.rollbackTo("before_fail");
    try {
      await tx.savepoint("x; drop table t");
    } catch (e) {
      console.log("TypeError:", e.message);
    }
  }
  {
    let tx = await pool.begin();
    try {
      await tx.execute("fail");
    } catch (_e) {}
    try {
      await tx.commit();
    } catch (e) {
      if (e instanceof PostgresError) console.log("PostgresError", e.code, e.message);
    }
  }
  const n = await pool.execute("insert", [4]);
  console.log("pooled", n);
}
// case: postgres_tls_refusals
// A Postgres server that refuses TLS (answering 'N' to SSLRequest) is rejected under both
// sslmode=require and sslmode=verify-full.
// expect: require refused true
// expect: verify-full refused true
// expect: ssl-requests 2
import { Pool } from "std:postgres";

async function fakeNoTls(listener: TcpListener, seen: shared<{ n: Atomic<i64> }>): Promise<void> {
  while (true) {
    try {
      const conn = await listener.accept();
      const s = seen.clone();
      spawn(async () => {
        try {
          const req = await conn.read(8);
          if (req.length === 8 && req[4] === 4 && req[5] === 210 && req[6] === 22 && req[7] === 47) {
            s.n.add(1);
            await conn.write([78 as u8]);
          }
          conn.shutdown("both");
        } catch (_e) {}
      });
    } catch (_e) {
      return;
    }
  }
}

async function main(): Promise<void> throws IoError {
  const seen = shared({ n: new Atomic(0) });
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  spawn(fakeNoTls(listener, seen.clone()));

  for (const mode of ["require", "verify-full"]) {
    let refused = false;
    try {
      const pool = await Pool.connect(`postgres://u:p@127.0.0.1:${port}/db?sslmode=${mode}`);
      await pool.close();
    } catch (e) {
      refused = e.message.includes("doesn't take TLS");
    }
    console.log(mode, "refused", refused);
  }
  console.log("ssl-requests", seen.n.load());
}
