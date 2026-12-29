// The postgres module against a scripted server speaking Postgres's wire protocol, a Fish program
// apart from std:postgres run as a child process in the background, and against a throwaway Postgres
// when one is installed. Each scripted server is told a scenario, writes its URL once it listens, and
// keeps what it saw on disk: the statements, its connection counts, and any protocol rule the client
// broke.
import { spawnSync } from "std:child_process";
import { existsSync, readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import {
  built,
  fishc,
  freePort,
  read,
  removed,
  root,
  same,
  scratch,
  text,
} from "./support.fsh";

function write(path: string, contents: string): void {
  try {
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function readTextFile(path: string): string {
  try {
    return readFileSync(path, "utf8");
  } catch (e) {
    assert(false, `can't read ${path}: ${e.message}`);
    return "";
  }
}

// Waits up to five seconds for `path` to exist.
function awaited(path: string): void {
  spawnSync("sh", [
    "-c",
    `n=0; while [ ! -e "$1" ] && [ $n -lt 100 ]; do sleep 0.05; n=$((n + 1)); done`,
    "sh",
    path,
  ]);
}

// Runs `binary` with `args`, FISH_LEAKS set; its stderr must be empty and its exit code 0.
function ran(binary: string, args: string[]): string {
  const run = spawnSync("env", ["FISH_LEAKS=1", binary, ...args]);
  same(text(run.stderr), "", `${binary}'s stderr`);
  assert(run.status === 0, `${binary} exited with ${run.status ?? -1}`);
  return text(run.stdout);
}

// Connects to the URL it's given and prints a row, or the error that stopped it.
function auth(): string {
  return `import { Pool, PostgresError } from "postgres";

async function main(): Promise<void> {
  try {
    const pool = await Pool.connect(process.argv[2]);
    const row = await pool.queryOne<{ who: string }>("select current_user as who");
    if (row !== null) console.log("connected as", row.who);
  } catch (e) {
    if (e instanceof PostgresError) console.log("PostgresError", e.code, e.message);
    else if (e instanceof IoError) console.log("IoError", e.message);
    else console.log("other", e.message);
  }
}
`;
}

// Every kind of value through one statement, then a server error, a broken connection, a failed
// transaction and an empty result, each followed by a statement that shows the pool went on.
function queries(): string {
  return `import { Pool, PostgresError, RowError, SqlValue } from "postgres";

type Row = { id: i64; name: string; note: string | null; ok: boolean; score: f64; small: i16; raw: u8[]; doc: Json; price: string };

async function main(): Promise<void> throws IoError | AbortError | TypeError | PostgresError | RowError {
  const pool = await Pool.connect(process.argv[2]);
  const bytes: u8[] = [0, 255];
  const params: SqlValue[] = [7, "it's", null, true, 2.5, bytes, new Date(0), 9007199254740993];
  const rows = await pool.query<Row>("select everything", params.clone());
  for (const r of rows) console.log(r.id, r.name, r.note, r.ok, r.score, r.small, r.raw, JSON.stringify(r.doc), r.price);
  try {
    await pool.execute("fail");
  } catch (e) {
    if (e instanceof PostgresError) console.log("PostgresError", e.code, e.message, e.detail, e.severity);
  }
  const updated = await pool.execute("update", [1]);
  console.log("updated", updated);
  try {
    await pool.execute("break");
  } catch (e) {
    if (e instanceof IoError) console.log("IoError", e.message);
  }
  try {
    await pool.execute("fail in transaction");
  } catch (e) {
    if (e instanceof PostgresError) console.log("PostgresError", e.code);
  }
  const after = await pool.execute("after");
  console.log("after", after);
  const none = await pool.queryOne<Row>("empty");
  console.log("none", none === null);
  try {
    await pool.query<{ id: i64; missing: string }>("select everything", params);
  } catch (e) {
    if (e instanceof RowError) console.log("RowError", e.message);
  }
}
`;
}

// Many tasks sharing one pool of the URL's size.
function concurrent(): string {
  return `import { Pool, PostgresError } from "postgres";

async function one(pool: Pool, i: i64): Promise<i64> {
  try {
    const row = await pool.queryOne<{ n: i64 }>("slow", [i]);
    return row === null ? -1 : row.n;
  } catch (e) {
    console.log("failed", e.message);
    return -1000;
  }
}

async function main(): Promise<void> throws IoError | AbortError | TypeError | PostgresError {
  const pool = await Pool.connect(process.argv[2]);
  let handles: JoinHandle<i64>[] = [];
  for (let i: i64 = 1; i <= 6; i++) handles.push(spawn(one(pool.clone(), i)));
  let sum: i64 = 0;
  while (handles.length > 0) {
    const h = handles.pop()!;
    const n = await h;
    sum += n;
  }
  console.log("sum", sum);
}
`;
}

// A COPY FROM STDIN, then a statement on the same connection.
function copy(): string {
  return `import { Pool, PostgresError } from "postgres";

async function main(): Promise<void> throws IoError | AbortError | TypeError | PostgresError {
  const pool = await Pool.connect(process.argv[2]);
  try {
    await pool.execute("copy");
  } catch (e) {
    if (e instanceof PostgresError) console.log("PostgresError", e.code, e.message);
  }
  const after = await pool.execute("after");
  console.log("after", after);
}
`;
}

// Listens on a channel until three notifications came, then notifies another.
function listen(): string {
  return `import { Pool, PostgresError } from "postgres";

async function main(): Promise<void> throws IoError | AbortError | TypeError | PostgresError {
  const pool = await Pool.connect(process.argv[2]);
  let n: i64 = 0;
  for await (const note of pool.listen("jobs \\"a\\"")) {
    console.log(note.channel, note.payload, note.processId);
    n++;
    if (n === 3) break;
  }
  await pool.notify("done", "all three");
}
`;
}

// The build's stderr and exit code for `entry` in `dir`.
function refusal(dir: string, entry: string): string {
  const run = fishc(dir, ["build", join(dir, entry), "-o", join(dir, "out")]);
  return `${run.code} ${run.err}`;
}

test(
  "a user file named like a std module gets no std allowances",
  () => {
    const dir = scratch("fish-postgres-");
    // std's TLS helper is std's alone, so a file only named like std's can't call it.
    const helper =
      'export async function secure(conn: Ref<TcpStream>): Promise<void> throws IoError | AbortError {\n  await __tlsClient(conn, "localhost", "", new AbortController().signal);\n}\n';
    const connect =
      'const conn = await TcpStream.connect("127.0.0.1", 1, new AbortController().signal);\n';
    write(join(dir, "node:helper.fsh"), helper);
    write(
      join(dir, "main.fsh"),
      `import { secure } from "./node:helper.fsh";\nasync function main(): Promise<void> throws IoError | AbortError {\n  ${connect}  await secure(conn);\n}\n`,
    );
    write(
      join(dir, "node:x.fsh"),
      `${helper}async function main(): Promise<void> throws IoError | AbortError {\n  ${connect}  await secure(conn);\n}\n`,
    );
    for (const entry of ["main.fsh", "node:x.fsh"]) {
      const err = refusal(dir, entry);
      assert(
        !err.startsWith("0 ") && /error\[E0401\]: .*'__tlsClient'/.test(err),
        `${entry} isn't refused with E0401 naming '__tlsClient':\n${err}`,
      );
    }
    removed(dir);
  },
  { timeout: 60_000 },
);

test(
  "a user file named like a std module can't reach std's internal functions",
  () => {
    const dir = scratch("fish-postgres-");
    const calls: [string, string][] = [
      ["fileReadSync", 'fileReadSync("x")'],
      ["fileRead", 'fileRead("x")'],
      ["shutdownSignal", "shutdownSignal()"],
    ];
    for (const [name, call] of calls) {
      write(
        join(dir, "node:x.fsh"),
        `function main() {\n  const v = ${call};\n  console.log(v);\n}\n`,
      );
      const err = refusal(dir, "node:x.fsh");
      assert(
        !err.startsWith("0 ") &&
          err.includes("error[E0401]") &&
          err.includes(`'${name}'`),
        `${call} isn't refused with E0401 naming '${name}':\n${err}`,
      );
    }
    removed(dir);
  },
  { timeout: 60_000 },
);

// The scripted server, tests/fixtures/postgres/fake.fsh, built with the fishc under test into `dir`.
function fakeServer(dir: string): string {
  return built(
    dir,
    "fake",
    read(join(root(), "tests", "fixtures", "postgres", "fake.fsh")),
  );
}

// What a scripted server saw: its connections, the most statements it answered at once, the
// statements, the first in full, each as its connection and SQL, and the SQL alone, and the rules
// the client broke.
type State = {
  connections: i64;
  mostBusy: i64;
  count: i64;
  first: string;
  order: string[];
  sqls: string[];
  problems: string[];
};

// A scripted server running in the background, in a directory of its own.
type Peer = { dir: string; url: string };

// Starts `server` with `auth` and the scenario `scenario`, exiting `closeAfter` milliseconds in when
// that isn't 0, so a client waiting on a server that sent all it will sees the connection close.
function started(
  server: string,
  auth: string,
  scenario: string,
  closeAfter: i64,
): Peer {
  const dir = scratch("fish-postgres-");
  spawnSync("sh", [
    "-c",
    `"$1" "$2" "$3" "$4" "$5" > /dev/null 2> "$2/peer.err" & echo $! > "$2/peer.pid"`,
    "sh",
    server,
    dir,
    auth,
    scenario,
    `${closeAfter}`,
  ]);
  awaited(join(dir, "url"));
  const url = existsSync(join(dir, "url"))
    ? readTextFile(join(dir, "url"))
    : "";
  assert(
    url !== "",
    `the scripted server never listened: ${existsSync(join(dir, "peer.err")) ? readTextFile(join(dir, "peer.err")) : ""}`,
  );
  return { dir, url };
}

// What the server has seen; it writes this before each reply, so a client that has exited has been
// seen whole. It must have seen the client break no rule.
function snapshot(peer: Ref<Peer>): State {
  let got: State = {
    connections: 0,
    mostBusy: 0,
    count: 0,
    first: "",
    order: [],
    sqls: [],
    problems: [],
  };
  try {
    got = JSON.parse<State>(readTextFile(join(peer.dir, "state.json")));
  } catch (e) {
    assert(
      false,
      `the scripted server's state: ${e.message}\n${readTextFile(join(peer.dir, "peer.err"))}`,
    );
  }
  assert(
    got.problems.length === 0,
    `the client broke the protocol:\n${got.problems.join("\n")}`,
  );
  return got;
}

// Stops the server, giving what it saw.
function stopped(peer: Ref<Peer>): State {
  const seen = snapshot(peer);
  spawnSync("sh", [
    "-c",
    `kill $(cat "$1/peer.pid") 2> /dev/null`,
    "sh",
    peer.dir,
  ]);
  same(
    readTextFile(join(peer.dir, "peer.err")),
    "",
    "the scripted server's stderr",
  );
  removed(peer.dir);
  return seen;
}

test(
  "trust, cleartext, MD5 and SCRAM-SHA-256 authenticate, and a wrong password is the server's error",
  () => {
    const tmp = scratch("fish-postgres-");
    const binary = built(tmp, "auth", auth());
    const server = fakeServer(tmp);
    for (const kind of ["trust", "cleartext", "md5", "scram"]) {
      const peer = started(server, kind, "who", 0);
      same(
        ran(binary, [peer.url]),
        "connected as fish\n",
        `${kind}'s connection`,
      );
      // The pool opened one connection, and ran its statement on it.
      const connections = snapshot(peer).connections;
      assert(connections === 1, `${kind}: ${connections} connections`);
      if (kind !== "trust")
        same(
          ran(binary, [peer.url.replace("p%40ss", "wrong")]),
          'PostgresError 28P01 password authentication failed for user "fish"\n',
          `${kind} with a wrong password`,
        );
      stopped(peer);
    }
    removed(tmp);
  },
  { timeout: 60_000 },
);

test(
  "a server that can't prove it knows the password is refused",
  () => {
    const tmp = scratch("fish-postgres-");
    const binary = built(tmp, "auth", auth());
    const peer = started(fakeServer(tmp), "scram", "forge", 0);
    same(
      ran(binary, [peer.url]),
      "IoError the Postgres server's SCRAM signature doesn't match: it may not know the password\n",
      "the client's output",
    );
    stopped(peer);
    removed(tmp);
  },
  { timeout: 60_000 },
);

test(
  "sslmode=require refuses a server without TLS",
  () => {
    const tmp = scratch("fish-postgres-");
    const binary = built(tmp, "auth", auth());
    const peer = started(fakeServer(tmp), "trust", "default", 0);
    same(
      ran(binary, [`${peer.url}?sslmode=require`]),
      "IoError the Postgres server doesn't take TLS connections, which sslmode=require asks for\n",
      "the client's output",
    );
    stopped(peer);
    removed(tmp);
  },
  { timeout: 60_000 },
);

test(
  "parameters travel apart from the SQL as text, rows read by column name, errors and broken connections",
  () => {
    const tmp = scratch("fish-postgres-");
    const binary = built(tmp, "queries", queries());
    const peer = started(fakeServer(tmp), "scram", "queries", 0);
    same(
      ran(binary, [peer.url]),
      [
        '7 it\'s null true 2.5 -3 [ 0, 255 ] {"a":[1,true]} 12.50',
        "9007199254740993  n false -0.125 32767 [] null 0",
        "PostgresError 22012 division by zero it was zero ERROR",
        "updated 3",
        "IoError the Postgres server closed the connection",
        "PostgresError 25P02",
        "after 1",
        "none true",
        "RowError the row has no column 'missing', which the type reads",
        "",
      ].join("\n"),
      "the client's output",
    );
    const state = stopped(peer);
    same(
      state.first,
      `{"conn":1,"sql":"select everything","params":["7","it's",null,"true","2.5","\\\\x00ff","1970-01-01T00:00:00.000Z","9007199254740993"]}`,
      "the first statement the server saw",
    );
    // The connection that broke was dropped and another opened; the failed transaction was rolled
    // back before its connection ran the next statement.
    same(
      JSON.stringify(state.order),
      JSON.stringify([
        "1: select everything",
        "1: fail",
        "1: update",
        "1: break",
        "2: fail in transaction",
        "2: ROLLBACK",
        "2: after",
        "2: empty",
        "2: select everything",
      ]),
      "the statements in order",
    );
    removed(tmp);
  },
  { timeout: 60_000 },
);

test(
  "callers wait their turn for the pool's max connections, which are reused",
  () => {
    const tmp = scratch("fish-postgres-");
    const binary = built(tmp, "concurrent", concurrent());
    const peer = started(fakeServer(tmp), "trust", "concurrent", 0);
    same(
      ran(binary, [`${peer.url}?max=2`]),
      "sum 210\n",
      "the client's output",
    );
    const state = stopped(peer);
    same(
      `${state.connections} ${state.mostBusy} ${state.count}`,
      "2 2 6",
      "the connections, the most busy at once and the statements",
    );
    removed(tmp);
  },
  { timeout: 60_000 },
);

// Where Postgres's binaries are: Homebrew's postgresql@17, else the directory of `initdb` on PATH.
function pgBin(): string {
  if (existsSync("/opt/homebrew/opt/postgresql@17/bin/initdb"))
    return "/opt/homebrew/opt/postgresql@17/bin";
  const found = text(
    spawnSync("sh", ["-c", "command -v initdb"]).stdout,
  ).trim();
  return found === "" ? "" : found.slice(0, found.lastIndexOf("/") as i64);
}

// Typed rows, errors, a transaction left open, many tasks on a small pool, a connection killed
// under it, and over TLS, the connection's encryption.
function real(): string {
  return `import { Pool, PostgresError, RowError, SqlValue } from "postgres";

type Item = { id: i64; name: string; price: string; tags: Json; note: string | null; small: i16; made: string };
type Count = { n: i64 };
type Copied = { id: i64; name: string; note: string | null; ok: boolean; tags: Json; extra?: string };
type CopiedBack = { id: i64; name: string; note: string | null; ok: boolean; tags: Json; extra: string | null };

// Rows into a table through COPY FROM STDIN and back out through COPY TO STDOUT, a break leaving
// the loop early, and a copy the server refuses, each followed by a statement on the pool.
async function copied(pool: Pool): Promise<void> throws IoError | AbortError | TypeError | PostgresError | RowError | JsonError {
  await pool.exec("create table copied (id int8 primary key, name text not null, note text, ok bool, tags jsonb, extra text default 'dflt')");
  let rows: Copied[] = [
    { id: 1, name: "tab\\there \\"q\\" back\\\\slash\\nnew", note: null, ok: true, tags: JSON.parse("[1, \\"a\\\\nb\\"]") },
    { id: 2, name: "ünï €", note: "n", ok: false, tags: JSON.parse("{\\"x\\": true}"), extra: "e" },
  ];
  for (let i: i64 = 3; i <= 3000; i++) rows.push({ id: i, name: "row " + String(i), note: null, ok: true, tags: null });
  console.log("copied", await pool.copyFrom("copied", rows));
  let seen: i64 = 0;
  for await (const r of pool.copyTo<CopiedBack>("select * from copied order by id")) {
    seen++;
    if (r.id <= 2) console.log(r.id, JSON.stringify(r.name), r.note, r.ok, JSON.stringify(r.tags), r.extra);
  }
  console.log("seen", seen);
  for await (const r of pool.copyTo<CopiedBack>("select * from copied order by id")) {
    if (r.id === 3) break;
  }
  try {
    await pool.copyFrom("missing", rows);
  } catch (e) {
    if (e instanceof PostgresError) console.log("PostgresError", e.code, e.message);
  }
  try {
    for await (const r of pool.copyTo<Count>("select 1 / (id - 2000) as n from copied order by id")) seen += r.n;
  } catch (e) {
    if (e instanceof PostgresError) console.log("PostgresError", e.code, e.message);
  }
  const count = await pool.queryOne<Count>("select count(*) as n from copied");
  if (count !== null) console.log("count", count.n);
}

async function slow(pool: Pool, i: i64): Promise<i64> {
  try {
    const row = await pool.queryOne<Count>("select $1::int8 * 2 as n, pg_sleep(0.05)::text as slept", [i]);
    return row === null ? -1 : row.n;
  } catch (e) {
    console.log("failed", e.message);
    return -1000;
  }
}

async function main(): Promise<void> throws IoError | AbortError | TypeError | PostgresError | RowError | JsonError {
  const pool = await Pool.connect(process.argv[2]);
  if (process.argv[3] === "copy") {
    await copied(pool);
    return;
  }
  if (process.argv[3] === "tls") {
    const tls = await pool.queryOne<{ ssl: boolean }>("select ssl from pg_stat_ssl where pid = pg_backend_pid()");
    if (tls !== null) console.log("ssl", tls.ssl);
    return;
  }
  await pool.execute("create table items (id int8 primary key, name text not null, price numeric, tags jsonb, note text, small int2, made timestamptz)");
  const params: SqlValue[] = [1, "pen's \\"best\\"", "1.25", "[1, 2]", null, 3, new Date(0)];
  const inserted = await pool.execute("insert into items values ($1, $2, $3::numeric, $4::jsonb, $5, $6, $7), (2, 'cup', 3.5, '{\\"x\\": true}', 'hi', -4, '2024-05-06 07:08:09+00')", params);
  console.log("inserted", inserted);
  const items = await pool.query<Item>("select *, 'more' as extra from items order by id");
  for (const it of items) console.log(it.id, it.name, it.price, JSON.stringify(it.tags), it.note, it.small, it.made);
  const none = await pool.queryOne<Item>("select * from items where id = $1", [99]);
  console.log("none", none === null);
  try {
    await pool.query<Item>("select id, null::text as name, price, tags, note, small, made from items");
  } catch (e) {
    if (e instanceof RowError) console.log("RowError", e.message);
  }
  try {
    await pool.execute("insert into items (id, name) values (1, 'again')");
  } catch (e) {
    if (e instanceof PostgresError) console.log("PostgresError", e.code, e.message, e.detail);
  }
  // A transaction a statement leaves open is rolled back before the connection is used again.
  await pool.execute("begin");
  const open = await pool.queryOne<Count>("select count(*) as n from pg_stat_activity where state like 'idle in transaction%'");
  if (open !== null) console.log("idle in transaction", open.n);
  let handles: JoinHandle<i64>[] = [];
  for (let i: i64 = 1; i <= 6; i++) handles.push(spawn(slow(pool.clone(), i)));
  let sum: i64 = 0;
  while (handles.length > 0) {
    const h = handles.pop()!;
    const n = await h;
    sum += n;
  }
  console.log("sum", sum);
  const conns = await pool.queryOne<Count>("select count(*) as n from pg_stat_activity where backend_type = 'client backend'");
  if (conns !== null) console.log("connections", conns.n);
  try {
    await pool.execute("select pg_terminate_backend(pg_backend_pid())");
  } catch (e) {
    if (e instanceof IoError) console.log("IoError", e.message);
  }
  const again = await pool.queryOne<Count>("select 1 as n");
  if (again !== null) console.log("again", again.n);
}
`;
}

// A throwaway Postgres: a cluster made in a temporary directory, on a free port, with SCRAM
// passwords and TLS from the test certificates, running `real()` with the URL plus `query` and
// `mode`, and stopped after. Never any other server. Postgres on macOS refuses to start with no
// locale in its environment, so it gets C when none is set. Gives the program's exit code, stderr and
// stdout, or "" when no Postgres is installed, which the test then reports as skipped. A script that
// printed nothing never ran, and fails the test.
function againstReal(query: string, mode: string): string {
  const bin = pgBin();
  if (bin === "") {
    skip("no initdb found, in /opt/homebrew/opt/postgresql@17/bin or on PATH");
  }
  const tmp = scratch("fish-postgres-");
  const binary = built(tmp, "real", real());
  write(join(tmp, "pw"), "pa ss+word\n");
  const fixtures = join(root(), "tests", "fixtures", "tls");
  const script = `tmp=$1 bin=$2 port=$3 fixtures=$4
dir="$tmp/cluster"
if [ ! -d "$dir" ]; then
  "$bin/initdb" -D "$dir" -U fish --auth=scram-sha-256 --pwfile="$tmp/pw" -E UTF8 --no-locale > "$tmp/initdb.log" 2>&1 || { echo "initdb failed: $(cat "$tmp/initdb.log")"; exit 1; }
  cp "$fixtures/server.pem" "$fixtures/server-key.pem" "$dir/" && chmod 600 "$dir/server-key.pem"
fi
LC_ALL=\${LC_ALL:-C} "$bin/pg_ctl" -D "$dir" -o "-p $port -k $tmp -c listen_addresses=127.0.0.1 -c ssl=on -c ssl_cert_file=server.pem -c ssl_key_file=server-key.pem -c timezone=UTC" -l "$tmp/postgres.log" -w start > /dev/null 2>&1 || { echo "pg_ctl start failed: $(cat "$tmp/postgres.log")"; exit 1; }
trap '"$bin/pg_ctl" -D "$dir" -m immediate stop > /dev/null 2>&1' EXIT
env FISH_LEAKS=1 "$5" "$6" "$7" 2> "$tmp/err" > "$tmp/out"
printf '%s\\n' "$? $(cat "$tmp/err")$(cat "$tmp/out")"`;
  let got = "";
  let status: i64 = -1;
  let stderr = "";
  for (let attempt = 0; attempt < 3; attempt++) {
    const port = freePort();
    const url = `postgres://fish:pa%20ss%2Bword@localhost:${port}/postgres${query}`;
    const run = spawnSync("sh", [
      "-c",
      script,
      "sh",
      tmp,
      bin,
      `${port}`,
      fixtures,
      binary,
      url,
      mode,
    ]);
    got = text(run.stdout);
    status = run.status ?? -1;
    stderr = text(run.stderr);
    if (
      status === 0 ||
      (!got.includes("Address already in use") &&
        !got.includes("could not bind"))
    )
      break;
  }
  removed(tmp);
  assert(
    got !== "",
    `the script running Postgres printed nothing, exiting with ${status}: ${stderr}`,
  );
  return got;
}

test(
  "a real Postgres: SCRAM, typed rows, errors, a small pool shared by many tasks, a killed connection",
  () => {
    const got = againstReal("?max=3", "");
    if (got === "") return;
    same(
      got,
      [
        "0 inserted 2",
        '1 pen\'s "best" 1.25 [1,2] null 3 1970-01-01 00:00:00+00',
        '2 cup 3.5 {"x":true} hi -4 2024-05-06 07:08:09+00',
        "none true",
        "RowError column 'name' is null, which its field can't hold; type it 'T | null'",
        'PostgresError 23505 duplicate key value violates unique constraint "items_pkey" Key (id)=(1) already exists.',
        "idle in transaction 0",
        "sum 42",
        "connections 3",
        "IoError the Postgres server closed the connection",
        "again 1",
        "",
      ].join("\n"),
      "the exit code, stderr and output",
    );
  },
  { timeout: 60_000 },
);

test(
  "a real Postgres: COPY FROM STDIN and TO STDOUT with escapes, nulls, JSON, an omitted field, a break and refusals",
  () => {
    const got = againstReal("?max=2", "copy");
    if (got === "") return;
    same(
      got,
      [
        "0 copied 3000",
        '1 "tab\\there \\"q\\" back\\\\slash\\nnew" null true [1,"a\\nb"] null',
        '2 "ünï €" n false {"x":true} e',
        "seen 3000",
        'PostgresError 42P01 relation "missing" does not exist',
        "PostgresError 22012 division by zero",
        "count 3000",
        "",
      ].join("\n"),
      "the exit code, stderr and output",
    );
  },
  { timeout: 60_000 },
);

// `s` as encodeURIComponent writes it, which Fish doesn't have yet: every UTF-8 byte but the
// unreserved ASCII ones as %XX.
function uriComponent(s: string): string {
  const keep =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()";
  let out = "";
  for (const b of new TextEncoder().encode(s)) {
    const c = String.fromCharCode(b as u16);
    const hex = "0123456789ABCDEF";
    out +=
      b < 128 && keep.includes(c)
        ? c
        : "%" + hex[(b >> 4) as usize] + hex[(b & 15) as usize];
  }
  return out;
}

test(
  "a real Postgres over TLS, its certificate verified against sslrootcert",
  () => {
    const ca = join(root(), "tests", "fixtures", "tls", "ca.pem");
    const got = againstReal(
      `?sslmode=require&sslrootcert=${uriComponent(ca)}`,
      "tls",
    );
    if (got === "") return;
    same(got, "0 ssl true\n", "the exit code, stderr and output");
  },
  { timeout: 60_000 },
);

// A server that misbehaves is refused with an error, never trusted, panicked on or waited on.
function hostile(mode: string, scenario: string, said: string): void {
  const tmp = scratch("fish-postgres-");
  const binary = built(tmp, "auth", auth());
  const peer = started(fakeServer(tmp), mode, scenario, 3000);
  same(ran(binary, [peer.url]), `${said}\n`, "the client's output");
  stopped(peer);
  removed(tmp);
}

test(
  "refused: a SCRAM nonce that doesn't extend the client's",
  () => {
    hostile(
      "scram",
      "nonce",
      "IoError the Postgres server sent a malformed SCRAM challenge",
    );
  },
  { timeout: 60_000 },
);

test(
  "refused: no SCRAM iterations",
  () => {
    hostile(
      "scram",
      "no-iterations",
      "IoError the Postgres server sent a malformed SCRAM challenge",
    );
  },
  { timeout: 60_000 },
);

test(
  "refused: too many SCRAM iterations",
  () => {
    hostile(
      "scram",
      "many-iterations",
      "IoError the Postgres server asks for 2147483647 SCRAM iterations, more than the 10000000 Fish allows, as hashing that many would hold a thread for minutes",
    );
  },
  { timeout: 60_000 },
);

test(
  "refused: a RowDescription shorter than its columns",
  () => {
    hostile(
      "trust",
      "short-description",
      "IoError the Postgres server sent a malformed message",
    );
  },
  { timeout: 60_000 },
);

test(
  "refused: a DataRow value longer than its body",
  () => {
    hostile(
      "trust",
      "long-value",
      "IoError the Postgres server sent a malformed message",
    );
  },
  { timeout: 60_000 },
);

test(
  "refused: a DataRow whose count isn't its columns'",
  () => {
    hostile(
      "trust",
      "wrong-count",
      "IoError the Postgres server sent a malformed message",
    );
  },
  { timeout: 60_000 },
);

test(
  "refused: a length under 4",
  () => {
    hostile(
      "trust",
      "short-length",
      "IoError the Postgres server sent a malformed message",
    );
  },
  { timeout: 60_000 },
);

test(
  "refused: a message over 1 GiB",
  () => {
    hostile(
      "trust",
      "huge",
      "IoError the Postgres server sent a message of 1073741830 bytes, more than the 1 GiB Postgres itself can send",
    );
  },
  { timeout: 60_000 },
);

test(
  "COPY FROM STDIN is answered with CopyFail, and the connection goes on",
  () => {
    const tmp = scratch("fish-postgres-");
    const binary = built(tmp, "copy", copy());
    const peer = started(fakeServer(tmp), "trust", "copy", 0);
    same(
      ran(binary, [peer.url]),
      "PostgresError 57014 COPY from stdin failed\nafter 0\n",
      "the client's output",
    );
    const state = stopped(peer);
    same(
      JSON.stringify(state.sqls),
      JSON.stringify([
        "copy",
        "CopyFail: COPY FROM STDIN isn't supported by Fish's postgres module",
        "after",
      ]),
      "the statements the server saw",
    );
    removed(tmp);
  },
  { timeout: 60_000 },
);

test(
  "listen yields notifications on a connection of its own, listening again after it breaks, and notify sends one",
  () => {
    const tmp = scratch("fish-postgres-");
    const binary = built(tmp, "listen", listen());
    const peer = started(fakeServer(tmp), "trust", "listen", 0);
    same(
      ran(binary, [peer.url]),
      "jobs one 4242\njobs two 4242\njobs three 4242\n",
      "the client's output",
    );
    const state = stopped(peer);
    same(
      JSON.stringify(state.order),
      JSON.stringify([
        '2: LISTEN "jobs ""a"""',
        '3: LISTEN "jobs ""a"""',
        "1: select pg_notify($1, $2)",
      ]),
      "the statements in order",
    );
    removed(tmp);
  },
  { timeout: 60_000 },
);
