// Unit tests for std:postgres time limits (statement_timeout, lock_timeout,
// idle_in_transaction_session_timeout, per-query and per-transaction timeouts with CancelRequest
// and SET LOCAL) and slow-query logging through std:log.
import { spawnSync } from "std:child_process";
import { join } from "std:path";
import {
  fishc,
  read,
  removed,
  root,
  same,
  scratch,
  text,
  write,
} from "./support.fsh";

function buildProgram(dir: string, name: string, source: string): string {
  const srcPath = join(dir, name + ".fsh");
  const binPath = join(dir, name);
  write(srcPath, source);
  const run = fishc(dir, ["build", srcPath, "-o", binPath]);
  assert(
    run.code === 0,
    `building ${name} failed (exit ${run.code}):\n${run.err}`,
  );
  return binPath;
}

// Assembles src/std/modules/postgres.fsh as a standalone Fish module by shimming only the
// std-internal helpers (__tlsClient, __plainText, __shown, __traceQuery, __traceDone,
// fileReadSync, spawnBlocking) so tests exercise the live source directly.
function assemblePostgresModule(): string {
  let base = read(join(root(), "src", "std", "modules", "postgres.fsh"));
  // Strip std-internal imports (std:db, std:migrations, std:jobs) and PostgresQueue/Replication
  // sections that depend on them, while keeping Config, Conn, Pool, Transaction, timeouts,
  // CancelRequest, and slow-query logging verbatim from src/std/modules/postgres.fsh.
  base = base.replace(
    'import { DatabaseError, __numbered, type DbValue, type Dialect } from "std:db";\n',
    'import { DatabaseError, type DbValue, type Dialect } from "std:db";\n',
  );
  const migStart = base.indexOf("import {\n  __migrationOrder,");
  const migEnd = base.indexOf('} from "std:migrations";');
  if (migStart >= 0 && migEnd > migStart) {
    base =
      base.slice(0, migStart) +
      base.slice(migEnd + ('} from "std:migrations";'.length as i64));
  }
  const jobStart = base.indexOf("import {\n  __claimToken,");
  const jobEnd = base.indexOf('} from "std:jobs";');
  if (jobStart >= 0 && jobEnd > jobStart) {
    base =
      base.slice(0, jobStart) +
      base.slice(jobEnd + ('} from "std:jobs";'.length as i64));
  }
  const migrateStart = base.indexOf("  // Applies each migration");
  const dialectStart = base.indexOf("  // std:db's Database");
  if (migrateStart >= 0 && dialectStart > migrateStart) {
    base = base.slice(0, migrateStart) + base.slice(dialectStart);
  }
  const queueStart = base.indexOf("const PG_SCHEMA =");
  if (queueStart >= 0) {
    base = base.slice(0, queueStart);
  }
  base = base
    .replaceAll("__numbered(", "_testNumbered(")
    .replaceAll("__tlsClient(", "_testTlsClient(")
    .replaceAll("__plainText(", "_testPlainText(")
    .replaceAll("__shown(", "_testShown(")
    .replaceAll("__traceQuery(", "_testTraceQuery(")
    .replaceAll("__traceDone(", "_testTraceDone(")
    .replaceAll("fileReadSync(", "_testFileReadSync(")
    .replaceAll("spawnBlocking(", "_testSpawnBlocking(");
  const shims = `
function _testNumbered(sql: string): string {
  return sql;
}
function ident(name: string): string {
  return name
    .split(".")
    .map((part) => '"' + part.replaceAll('"', '""') + '"')
    .join(".");
}
async function _testTlsClient(
  _stream: Ref<TcpStream>,
  _host: string,
  _ca: string,
  _signal: AbortSignal,
): Promise<void> throws IoError | AbortError {}
function _testPlainText(
  _params: Ref<URLSearchParams>,
  _key: string,
  _hint: string,
): void {}
function _testShown(text: string): string {
  return JSON.stringify(text);
}
function _testTraceQuery(_kind: string, _sql: string): i64 {
  return 0;
}
function _testTraceDone(_id: i64, _err: string | null): void {}
function _testFileReadSync(_path: string): u8[] throws IoError {
  return [];
}
async function _testSpawnBlocking<T>(fn: () => T throws IoError): Promise<T> throws IoError {
  return fn();
}
`;
  return base + "\n" + shims;
}

const TEST_PROGRAM = `import { logger } from "std:log";
import {
  Pool,
  PostgresError,
  RowError,
  type PoolOptions,
} from "./live_postgres.fsh";

type StartupRecord = {
  connId: i64;
  params: string[];
};

type CancelRecord = {
  pid: i64;
  secret: i64;
};

type MockState = {
  connections: i64;
  startups: StartupRecord[];
  cancels: CancelRecord[];
  sqls: string[];
};

type MockServer = {
  state: Lock<MockState>;
  ids: Atomic<i64>;
  cancelChannel: Lock<Map<string, Channel<boolean>>>;
  ignoreCancel: Atomic<boolean>;
};

function add(out: Mut<u8[]>, more: Ref<u8[]>): void {
  for (const b of more) out.push(b);
}

function be(n: i64, width: i64): u8[] {
  let out: u8[] = [];
  for (let i: i64 = width - 1; i >= 0; i--) {
    out.push(((n >> (8 * i)) & 255) as u8);
  }
  return out;
}

function signed(b: Ref<u8[]>, at: i64, width: i64): i64 {
  let n: i64 = 0;
  for (let i: i64 = 0; i < width; i++) {
    n = (n << 8) | (b[(at + i) as usize] as i64);
  }
  const top: i64 = 1 << (8 * width - 1);
  return n >= top ? n - 2 * top : n;
}

function zero(b: Ref<u8[]>, from: i64): i64 {
  let i = from;
  while (i < (b.length as i64) && b[i as usize] !== 0) i++;
  return i;
}

function bytes(s: string): u8[] {
  return new TextEncoder().encode(s);
}

function decoded(b: Ref<u8[]>, from: i64, to: i64): string {
  return new TextDecoder().decode(b.slice(from, to));
}

function cstring(s: string): u8[] {
  let out = bytes(s);
  out.push(0);
  return out;
}

function pgMsg(kind: string, body: Ref<u8[]>): u8[] {
  let out: u8[] = [bytes(kind)[0]];
  add(out, be((body.length as i64) + 4, 4));
  add(out, body);
  return out;
}

function ready(status: string): u8[] {
  return pgMsg("Z", bytes(status));
}

function errResp(code: string, text: string): u8[] {
  return pgMsg("E", bytes("SERROR\\0VERROR\\0C" + code + "\\0M" + text + "\\0\\0"));
}

function twoRowResult(tag: string): u8[] {
  let out = pgMsg("1", []);
  add(out, pgMsg("2", []));
  let t = be(1, 2);
  add(t, cstring("n"));
  add(t, be(0, 4));
  add(t, be(0, 2));
  add(t, be(20, 4));
  add(t, be(-1, 2));
  add(t, be(-1, 4));
  add(t, be(0, 2));
  add(out, pgMsg("T", t));
  for (const val of ["10", "20"]) {
    let d = be(1, 2);
    const vb = bytes(val);
    add(d, be(vb.length as i64, 4));
    add(d, vb);
    add(out, pgMsg("D", d));
  }
  add(out, pgMsg("C", cstring(tag)));
  add(out, ready("I"));
  return out;
}

function tagResult(tag: string, txStatus: string): u8[] {
  let out = pgMsg("1", []);
  add(out, pgMsg("2", []));
  add(out, pgMsg("n", []));
  add(out, pgMsg("C", cstring(tag)));
  add(out, ready(txStatus));
  return out;
}

class MockSession {
  conn: TcpStream;
  server: shared<MockServer>;
  id: i64;
  pid: i64;
  secret: i64;
  buffer: u8[] = [];
  sql: string = "";
  inTx: boolean = false;
  failedTx: boolean = false;

  constructor(conn: TcpStream, server: shared<MockServer>, id: i64) {
    this.conn = conn;
    this.server = server;
    this.id = id;
    this.pid = 1000 + id;
    this.secret = 9000 + id * 17;
  }

  async take(this: Mut<this>, width: i64): Promise<u8[] | null> throws IoError | AbortError {
    while ((this.buffer.length as i64) < width) {
      const got = await this.conn.read(65536);
      if (got.length === 0) return null;
      add(this.buffer, got);
    }
    const out = this.buffer.slice(0, width);
    this.buffer.splice(0, width);
    return out;
  }

  async run(this: Mut<this>): Promise<void> {
    try {
      const head = await this.take(4);
      if (head === null) return;
      const body = await this.take(signed(head, 0, 4) - 4);
      if (body === null) return;
      const code = signed(body, 0, 4);
      if (code === 80877102) {
        const pid = signed(body, 4, 4);
        const secret = signed(body, 8, 4);
        this.server.state.update((s) => {
          s.cancels.push({ pid: pid, secret: secret });
        });
        if (!this.server.ignoreCancel.load()) {
          const key = String(pid) + ":" + String(secret);
          const ch = this.server.cancelChannel.update((m): Channel<boolean> | null => {
            return m.get(key) ?? null;
          });
          if (ch !== null) {
            ch.trySend(true);
          }
        }
        return;
      }
      const connId = this.server.ids.add(1) + 1;
      this.id = connId;
      this.pid = 1000 + connId;
      this.secret = 9000 + connId * 17;
      const fields = decoded(body, 4, body.length as i64).split("\\0");
      this.server.state.update((s) => {
        s.connections = connId;
        s.startups.push({ connId: connId, params: fields });
      });
      let out = pgMsg("R", be(0, 4));
      let k = be(this.pid, 4);
      add(k, be(this.secret, 4));
      add(out, pgMsg("K", k));
      add(out, ready("I"));
      await this.conn.write(out);

      while (true) {
        const mh = await this.take(5);
        if (mh === null) return;
        const mb = await this.take(signed(mh, 1, 4) - 4);
        if (mb === null) return;
        const kind = mh[0];
        if (kind === 80) {
          const nameEnd = zero(mb, 0);
          const sqlEnd = zero(mb, nameEnd + 1);
          this.sql = decoded(mb, nameEnd + 1, sqlEnd);
        } else if (kind === 83) {
          const q = this.sql.clone();
          this.server.state.update((s) => {
            s.sqls.push(q.clone());
          });
          if (q.startsWith("SLOW_CANCEL")) {
            const key = String(this.pid) + ":" + String(this.secret);
            const ch = new Channel<boolean>(1);
            const chCopy = ch.clone();
            this.server.cancelChannel.update((m) => {
              m.set(key.clone(), chCopy);
            });
            const got = await ch.receive();
            this.server.cancelChannel.update((m) => {
              m.delete(key);
            });
            if (got !== null) {
              let resp = pgMsg("1", []);
              add(resp, pgMsg("2", []));
              add(resp, errResp("57014", "canceling statement due to user request"));
              if (this.inTx) {
                this.failedTx = true;
                add(resp, ready("E"));
              } else {
                add(resp, ready("I"));
              }
              await this.conn.write(resp);
            }
          } else if (q.startsWith("SLOW_ROWS")) {
            await sleep(70);
            await this.conn.write(twoRowResult("SELECT 2"));
          } else if (q.startsWith("SLOW_UPDATE")) {
            await sleep(70);
            await this.conn.write(tagResult("UPDATE 3", this.inTx ? "T" : "I"));
          } else if (q.startsWith("FAST_ROWS")) {
            await this.conn.write(twoRowResult("SELECT 2"));
          } else {
            await this.conn.write(tagResult("SELECT 1", this.inTx ? "T" : "I"));
          }
        } else if (kind === 81) {
          const q = decoded(mb, 0, (mb.length as i64) - 1);
          this.server.state.update((s) => {
            s.sqls.push(q.clone());
          });
          if (q === "BEGIN") {
            this.inTx = true;
            this.failedTx = false;
            let resp = pgMsg("C", cstring("BEGIN"));
            add(resp, ready("T"));
            await this.conn.write(resp);
          } else if (q === "COMMIT") {
            const tag = this.failedTx ? "ROLLBACK" : "COMMIT";
            this.inTx = false;
            this.failedTx = false;
            let resp = pgMsg("C", cstring(tag));
            add(resp, ready("I"));
            await this.conn.write(resp);
          } else if (q === "ROLLBACK") {
            this.inTx = false;
            this.failedTx = false;
            let resp = pgMsg("C", cstring("ROLLBACK"));
            add(resp, ready("I"));
            await this.conn.write(resp);
          } else {
            let resp = pgMsg("C", cstring("SET"));
            add(resp, ready(this.inTx ? "T" : "I"));
            await this.conn.write(resp);
          }
        } else if (kind === 88) {
          return;
        }
      }
    } catch (_e) {
      return;
    }
  }
}

async function runSession(session: MockSession): Promise<void> {
  let s = session;
  await s.run();
}

async function acceptLoop(listener: TcpListener, server: shared<MockServer>, stop: AbortSignal): Promise<void> {
  while (!stop.aborted) {
    try {
      const conn = await listener.accept(stop.clone());
      spawn(runSession(new MockSession(conn, server.clone(), 0)));
    } catch (_e) {
      return;
    }
  }
}

function check(cond: boolean, msg: string): void {
  if (!cond) {
    console.log("FAIL: " + msg);
    process.exit(1);
  }
}

function paramValue(params: Ref<string[]>, key: string): string | null {
  for (let i: usize = 0; i + 1 < params.length; i += 2) {
    if (params[i] === key) return params[i + 1].clone();
  }
  return null;
}

async function expectTypeError(url: string, opts: PoolOptions | undefined, label: string): Promise<void> {
  let threw = false;
  try {
    const p = await Pool.connect(url, opts);
    await p.close();
  } catch (e) {
    if (e instanceof TypeError) threw = true;
    else check(false, label + ": expected TypeError, got " + e.name + ": " + e.message);
  }
  check(threw, label + ": expected TypeError to be thrown");
}

async function testValidation(baseUrl: string): Promise<void> {
  await expectTypeError(baseUrl + "?statement_timeout=-1", undefined, "negative statement_timeout");
  await expectTypeError(baseUrl + "?statement_timeout=100;DROP%20TABLE%20users", undefined, "injection statement_timeout");
  await expectTypeError(baseUrl + "?statement_timeout=100ms", undefined, "unit statement_timeout");
  await expectTypeError(baseUrl + "?statement_timeout=abc", undefined, "alpha statement_timeout");
  await expectTypeError(baseUrl + "?statement_timeout=2147483648", undefined, "overflow statement_timeout");
  await expectTypeError(baseUrl + "?lock_timeout=-5", undefined, "negative lock_timeout");
  await expectTypeError(baseUrl + "?lock_timeout=10;SELECT%201", undefined, "injection lock_timeout");
  await expectTypeError(baseUrl + "?idle_in_transaction_session_timeout=-1", undefined, "negative idle_in_tx");
  await expectTypeError(baseUrl + "?idle_in_transaction_session_timeout=10%27%20OR%20%271%27=%271", undefined, "injection idle_in_tx");
  await expectTypeError(baseUrl + "?slow_query_ms=-1", undefined, "negative slow_query_ms");
  await expectTypeError(baseUrl + "?slow_query_ms=10;DROP%20TABLE%20x", undefined, "injection slow_query_ms");
  await expectTypeError(baseUrl, { statementTimeoutMs: -1 }, "option negative statementTimeoutMs");
  await expectTypeError(baseUrl, { statementTimeoutMs: 2147483648 }, "option overflow statementTimeoutMs");
  await expectTypeError(baseUrl, { lockTimeoutMs: -2 }, "option negative lockTimeoutMs");
  await expectTypeError(baseUrl, { idleInTransactionSessionTimeoutMs: -3 }, "option negative idleInTx");
  await expectTypeError(baseUrl, { slowQueryMs: -1 }, "option negative slowQueryMs");
}

async function testStartupParams(baseUrl: string, server: shared<MockServer>): Promise<void> throws IoError | AbortError | TypeError | PostgresError {
  // 1. No timeouts configured -> none sent in startup packet.
  const p0 = await Pool.connect(baseUrl);
  await p0.close();
  let s0 = server.state.update((st) => st.startups[st.startups.length - 1].clone());
  check(paramValue(s0.params, "statement_timeout") === null, "default has no statement_timeout");
  check(paramValue(s0.params, "lock_timeout") === null, "default has no lock_timeout");
  check(paramValue(s0.params, "idle_in_transaction_session_timeout") === null, "default has no idle_in_tx");

  // 2. Configured via URL query parameters.
  const p1 = await Pool.connect(
    baseUrl + "?statement_timeout=1500&lock_timeout=400&idle_in_transaction_session_timeout=9000",
  );
  await p1.close();
  let s1 = server.state.update((st) => st.startups[st.startups.length - 1].clone());
  check(paramValue(s1.params, "statement_timeout") === "1500", "URL statement_timeout=1500");
  check(paramValue(s1.params, "lock_timeout") === "400", "URL lock_timeout=400");
  check(paramValue(s1.params, "idle_in_transaction_session_timeout") === "9000", "URL idle_in_tx=9000");

  // 3. Options override URL query parameters (including 0 disabling a URL timeout).
  const p2 = await Pool.connect(
    baseUrl + "?statement_timeout=1500&lock_timeout=400",
    {
      statementTimeoutMs: 750,
      lockTimeoutMs: 0,
      idleInTransactionSessionTimeoutMs: 3000,
    },
  );
  await p2.close();
  let s2 = server.state.update((st) => st.startups[st.startups.length - 1].clone());
  check(paramValue(s2.params, "statement_timeout") === "750", "options override statement_timeout=750");
  check(paramValue(s2.params, "lock_timeout") === null, "options lockTimeoutMs=0 omits lock_timeout");
  check(paramValue(s2.params, "idle_in_transaction_session_timeout") === "3000", "options idle_in_tx=3000");
}

async function testQueryTimeoutAndReuse(baseUrl: string, server: shared<MockServer>): Promise<void> throws IoError | AbortError | TypeError | PostgresError | RowError {
  const beforeConns = server.state.update((st) => st.connections);
  const beforeCancels = server.state.update((st) => st.cancels.length as i64);
  const pool = await Pool.connect(baseUrl + "?max=1");

  // Invalid per-query timeout throws IoError without breaking the connection.
  let badThrew = false;
  try {
    await pool.query<{ n: i64 }>("FAST_ROWS", [], { timeoutMs: -1 });
  } catch (e) {
    if (e instanceof IoError) badThrew = true;
  }
  check(badThrew, "negative per-query timeoutMs throws IoError");

  // Fast query with generous timeout succeeds with no cancel.
  const fastRows = await pool.query<{ n: i64 }>("FAST_ROWS", [], { timeoutMs: 5000 });
  check(fastRows.length === 2, "fast query returns 2 rows");

  // Slow query exceeds timeoutMs -> CancelRequest sent -> 57014 error returned -> connection reused.
  let cancelCode = "";
  try {
    await pool.query<{ n: i64 }>("SLOW_CANCEL_QUERY", [], { timeoutMs: 60 });
  } catch (e) {
    if (e instanceof PostgresError) cancelCode = e.code.clone();
  }
  check(cancelCode === "57014", "timed-out query throws PostgresError 57014, got: " + cancelCode);

  const afterCancels = server.state.update((st) => st.cancels.length as i64);
  check(afterCancels === beforeCancels + 1, "server received exactly one CancelRequest");

  // Subsequent query on max=1 pool must reuse the exact same connection.
  const afterRows = await pool.query<{ n: i64 }>("FAST_ROWS");
  check(afterRows.length === 2, "subsequent query after cancel succeeds");
  const afterConns = server.state.update((st) => st.connections);
  check(afterConns === beforeConns + 1, "pool reused the same connection after cancel (conns delta = " + String(afterConns - beforeConns) + ")");

  await pool.close();
}

async function testTxTimeoutsAndReuse(baseUrl: string, server: shared<MockServer>): Promise<void> throws IoError | AbortError | TypeError | PostgresError | RowError {
  const beforeConns = server.state.update((st) => st.connections);
  const pool = await Pool.connect(baseUrl + "?max=1");

  // Invalid begin options throw IoError.
  let badBegin = false;
  try {
    await pool.begin({ timeoutMs: -5 });
  } catch (e) {
    if (e instanceof IoError) badBegin = true;
  }
  check(badBegin, "negative begin timeoutMs throws IoError");

  // Explicit statementTimeoutMs + lockTimeoutMs emit SET LOCAL.
  const sqlStart = server.state.update((st) => st.sqls.length as i64);
  let tx1 = await pool.begin({ statementTimeoutMs: 250, lockTimeoutMs: 120 });
  const r1 = await tx1.query<{ n: i64 }>("FAST_ROWS");
  check(r1.length === 2, "tx1 query succeeded");
  await tx1.commit();
  const tx1Sqls = server.state.update((st) => st.sqls.slice(sqlStart, st.sqls.length as i64));
  check(tx1Sqls.includes("SET LOCAL statement_timeout = 250"), "tx1 ran SET LOCAL statement_timeout = 250");
  check(tx1Sqls.includes("SET LOCAL lock_timeout = 120"), "tx1 ran SET LOCAL lock_timeout = 120");

  // Transaction with timeoutMs cancels slow query on server and keeps connection usable after rollback.
  let tx2 = await pool.begin({ timeoutMs: 70 });
  let txCancelCode = "";
  try {
    await tx2.query<{ n: i64 }>("SLOW_CANCEL_TX");
  } catch (e) {
    if (e instanceof PostgresError) txCancelCode = e.code.clone();
  }
  check(txCancelCode === "57014", "tx2 timed-out query throws 57014");
  await tx2.rollback();

  // Transaction deadline already elapsed before second query throws 57014 immediately and stays reusable.
  let tx3 = await pool.begin({ timeoutMs: 40 });
  await sleep(60);
  let elapsedCode = "";
  try {
    await tx3.query<{ n: i64 }>("FAST_ROWS");
  } catch (e) {
    if (e instanceof PostgresError) elapsedCode = e.code.clone();
  }
  check(elapsedCode === "57014", "tx3 past deadline throws 57014");
  await tx3.rollback();

  // Verify the single connection in max=1 pool is still healthy and reused.
  const reuse = await pool.query<{ n: i64 }>("FAST_ROWS");
  check(reuse.length === 2, "pool query after tx timeouts succeeds");
  const afterConns = server.state.update((st) => st.connections);
  check(afterConns === beforeConns + 1, "pool reused single connection across all tx timeout tests");

  await pool.close();
}

async function testSlowQueryLogging(baseUrl: string): Promise<void> throws IoError | AbortError | TypeError | PostgresError | RowError {
  const pool = await Pool.connect(baseUrl, {
    slowQueryMs: 45,
    logger: logger("db.pg"),
  });

  // Fast query (< 45ms) must not be logged, even with sensitive parameters.
  await pool.query<{ n: i64 }>("FAST_ROWS_UNLOGGED", ["secret-fast-param", "tok_live_fast"]);

  // Slow SELECT (>= 45ms) must be logged with sql, durationMs, rowCount=2, and NEVER parameters.
  const rows = await pool.query<{ n: i64 }>("SLOW_ROWS_LOGGED", ["secret-alpha-value", "ssn-999-88-7777"]);
  check(rows.length === 2, "slow select returned 2 rows");

  // Slow UPDATE (>= 45ms) must be logged with rowCount=3 and NEVER parameters.
  const updated = await pool.execute("SLOW_UPDATE_LOGGED", ["secret-beta-value"]);
  check(updated === 3, "slow update affected 3 rows");

  // Slow query inside a transaction must also be logged without parameters.
  let tx = await pool.begin();
  const txRows = await tx.query<{ n: i64 }>("SLOW_ROWS_TX_LOGGED", ["secret-gamma-value"]);
  check(txRows.length === 2, "tx slow select returned 2 rows");
  await tx.commit();

  await pool.close();

  // URL slow_query_ms=0 logs fast queries with default "postgres" module and NEVER parameters.
  const poolZero = await Pool.connect(baseUrl + "?slow_query_ms=0");
  await poolZero.query<{ n: i64 }>("FAST_ROWS_ZERO_THRESHOLD", ["secret-zero-param"]);
  await poolZero.close();
}

async function main(): Promise<void> throws IoError | AbortError | TypeError | PostgresError | RowError {
  const server = shared<MockServer>({
    state: new Lock<MockState>({ connections: 0, startups: [], cancels: [], sqls: [] }),
    ids: new Atomic<i64>(0),
    cancelChannel: new Lock<Map<string, Channel<boolean>>>(new Map()),
    ignoreCancel: new Atomic<boolean>(false),
  });
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const stop = new AbortController();
  const loop = spawn(acceptLoop(listener, server.clone(), stop.signal.clone()));
  const baseUrl = "postgres://fish:secret@127.0.0.1:" + String(port) + "/db";

  const mode = process.argv.length > 2 ? process.argv[2] : "all";
  if (mode === "timeouts") {
    await testValidation(baseUrl);
    await testStartupParams(baseUrl, server.clone());
    await testQueryTimeoutAndReuse(baseUrl, server.clone());
    await testTxTimeoutsAndReuse(baseUrl, server.clone());
    console.log("TIMEOUTS_OK");
  } else if (mode === "slowlog") {
    await testSlowQueryLogging(baseUrl);
    console.log("SLOWLOG_OK");
  }

  stop.abort();
  await loop;
}
`;

type SlowLogLine = {
  level: string;
  module: string;
  msg: string;
  sql: string;
  durationMs: i64;
  rowCount: i64;
};

test(
  "std:postgres validates timeouts, sends startup params, cancels timed-out queries/txs and reuses connections with zero leaks",
  () => {
    const dir = scratch("fish-pg-timeouts-");
    write(join(dir, "live_postgres.fsh"), assemblePostgresModule());
    const bin = buildProgram(dir, "pg_timeouts_test", TEST_PROGRAM);

    const run = spawnSync("env", ["FISH_LEAKS=1", bin, "timeouts"]);
    same(text(run.stderr), "", "timeouts test stderr");
    assert(
      run.status === 0,
      `timeouts test failed (exit ${run.status ?? -1}):\n${text(run.stdout)}\n${text(run.stderr)}`,
    );
    same(text(run.stdout), "TIMEOUTS_OK\n", "timeouts test stdout");
    removed(dir);
  },
  { timeout: 120_000 },
);

test(
  "std:postgres logs slow queries through std:log with sql, durationMs and rowCount and never logs parameters",
  () => {
    const dir = scratch("fish-pg-slowlog-");
    write(join(dir, "live_postgres.fsh"), assemblePostgresModule());
    const bin = buildProgram(dir, "pg_slowlog_test", TEST_PROGRAM);

    const run = spawnSync("env", [
      "FISH_LEAKS=1",
      "FISH_LOG=warn",
      "FISH_LOG_FORMAT=json",
      bin,
      "slowlog",
    ]);
    const stdout = text(run.stdout);
    const stderr = text(run.stderr);
    assert(
      run.status === 0,
      `slowlog test failed (exit ${run.status ?? -1}):\n${stdout}\n${stderr}`,
    );
    same(stdout, "SLOWLOG_OK\n", "slowlog test stdout");

    // Parameters must NEVER appear anywhere in stderr.
    const secrets: string[] = [
      "secret-fast-param",
      "tok_live_fast",
      "secret-alpha-value",
      "ssn-999-88-7777",
      "secret-beta-value",
      "secret-gamma-value",
      "secret-zero-param",
    ];
    for (const secret of secrets) {
      assert(
        !stderr.includes(secret),
        `parameter value '${secret}' leaked into slow-query log:\n${stderr}`,
      );
    }

    // Fast query below threshold must not be logged.
    assert(
      !stderr.includes("FAST_ROWS_UNLOGGED"),
      `fast query below slowQueryMs threshold should not be logged:\n${stderr}`,
    );

    const rawLines = stderr.trim().split("\n");
    assert(
      rawLines.length === 4,
      `expected 4 slow-query log lines, got ${rawLines.length}:\n${stderr}`,
    );

    let parsed: SlowLogLine[] = [];
    for (const line of rawLines) {
      try {
        parsed.push(JSON.parse<SlowLogLine>(line));
      } catch (e) {
        assert(false, `invalid JSON log line: ${line}\n${e.message}`);
      }
    }

    same(parsed[0].level, "warn", "entry 0 level");
    same(parsed[0].module, "db.pg", "entry 0 module");
    same(parsed[0].msg, "slow query", "entry 0 msg");
    same(parsed[0].sql, "SLOW_ROWS_LOGGED", "entry 0 sql");
    assert(parsed[0].durationMs >= 45, `entry 0 durationMs >= 45, got ${parsed[0].durationMs}`);
    assert(parsed[0].rowCount === 2, `entry 0 rowCount === 2, got ${parsed[0].rowCount}`);

    same(parsed[1].module, "db.pg", "entry 1 module");
    same(parsed[1].sql, "SLOW_UPDATE_LOGGED", "entry 1 sql");
    assert(parsed[1].durationMs >= 45, `entry 1 durationMs >= 45, got ${parsed[1].durationMs}`);
    assert(parsed[1].rowCount === 3, `entry 1 rowCount === 3, got ${parsed[1].rowCount}`);

    same(parsed[2].module, "db.pg", "entry 2 module");
    same(parsed[2].sql, "SLOW_ROWS_TX_LOGGED", "entry 2 sql");
    assert(parsed[2].durationMs >= 45, `entry 2 durationMs >= 45, got ${parsed[2].durationMs}`);
    assert(parsed[2].rowCount === 2, `entry 2 rowCount === 2, got ${parsed[2].rowCount}`);

    same(parsed[3].level, "warn", "entry 3 level");
    same(parsed[3].module, "postgres", "entry 3 default module");
    same(parsed[3].sql, "FAST_ROWS_ZERO_THRESHOLD", "entry 3 sql");
    assert(parsed[3].durationMs >= 0, `entry 3 durationMs >= 0, got ${parsed[3].durationMs}`);
    assert(parsed[3].rowCount === 2, `entry 3 rowCount === 2, got ${parsed[3].rowCount}`);

    removed(dir);
  },
  { timeout: 120_000 },
);
