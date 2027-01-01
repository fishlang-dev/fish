import { take } from "std:mem";
import { logger, type Logger } from "std:log";
import type { CompiledQuery } from "std:query";
import { DatabaseError, __numbered, type DbValue, type Dialect } from "std:db";
import {
  __migrationOrder,
  __migrationScript,
  type Migration,
  type MigrationError,
} from "std:migrations";
import {
  __claimToken,
  __clampListLimit,
  __jobSettings,
  __jobState,
  __nextCronSlot,
  __queueSettings,
  __repeatSlotKey,
  __resolvedRepeatKey,
  __retryDelay,
  __LEASE_LAPSED,
  type __RawJobRow,
  type DeadJob,
  type EnqueueOptions,
  type Job,
  type JobSettings,
  type JobSummary,
  type QueueOptions,
  type QueueSettings,
  type RepeatOptions,
} from "std:jobs";
declare function fsh_rt_crypto_digest(
  which: i64,
  key: Ptr<u8>,
  keyLength: i64,
  data: Ptr<u8>,
  length: i64,
  rounds: i64,
  out: MutPtr<u8>,
): i64;
declare function fsh_rt_crypto_missing(): Ptr<u8>;
declare function fsh_rt_random_fill(at: MutPtr<u8>, count: usize): void;

// A value a query's $1, $2 and the rest can take, sent as text: bytes as bytea's hex form, a Date
// as its ISO string.
export type SqlValue = null | boolean | i64 | f64 | string | u8[] | Date;

// What the server said went wrong: SQLSTATE's five-character code, its message, and its detail
// when it gave one.
export class PostgresError extends Error {
  code: string;
  detail: string | null;
  severity: string;
  constructor(
    message: string,
    code: string,
    detail: string | null,
    severity: string,
  ) {
    super(message);
    this.name = "PostgresError";
    this.code = code;
    this.detail = detail;
    this.severity = severity;
  }
}

// A row that can't be read as the type asked for: a column it needs is missing, null where the
// field can't be, or of another type.
export class RowError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "RowError";
  }
}

// Raised by withLock when wait is false and another session already holds the advisory lock.
export class LockBusyError extends Error {
  lockName: string;
  constructor(message: string, lockName: string) {
    super(message);
    this.name = "LockBusyError";
    this.lockName = lockName;
  }
}

// Options for Postgres session advisory locks (withLock and tryWithLock).
// wait defaults to true (blocking on pg_advisory_lock); false uses pg_try_advisory_lock.
// timeoutMs bounds how long lock acquisition waits (0 or omitted means no limit).
// signal cancels waiting for the lock and aborts the signal passed to fn.
export type LockOptions = {
  wait?: boolean;
  timeoutMs?: i64;
  signal?: AbortSignal;
};

// Options for Pool.connect, overriding URL query parameters when given.
// Timeouts are whole milliseconds (0 means no limit). slowQueryMs logs queries
// whose duration meets or exceeds it via std:log (omitted disables logging).
export type PoolOptions = {
  statementTimeoutMs?: i64;
  lockTimeoutMs?: i64;
  idleInTransactionSessionTimeoutMs?: i64;
  slowQueryMs?: i64;
  logger?: Logger;
};

export type ConnectOptions = PoolOptions;

// Per-query options for Pool and Transaction query/execute/exec methods.
export type QueryOptions = {
  timeoutMs?: i64;
};

// Options for Pool.listen: an AbortSignal ends listening and closes its dedicated connection.
export type ListenOptions = {
  signal?: AbortSignal;
};

// Per-transaction options for Pool.begin.
export type TransactionOptions = {
  timeoutMs?: i64;
  statementTimeoutMs?: i64;
  lockTimeoutMs?: i64;
};

// What a URL and PoolOptions ask for; ca is PEM certificates to trust in place of the system's,
// from sslrootcert. connectTimeout and idleTimeout are seconds, 0 for none; applicationName is ""
// when not given. Session timeouts are milliseconds, 0 for none; slowQueryMs is -1 when disabled.
type Config = {
  host: string;
  port: i64;
  user: string;
  password: string;
  database: string;
  tls: boolean;
  ca: string;
  max: i64;
  connectTimeout: i64;
  applicationName: string;
  idleTimeout: i64;
  replication: boolean;
  statementTimeoutMs: i64;
  lockTimeoutMs: i64;
  idleInTransactionSessionTimeoutMs: i64;
  slowQueryMs: i64;
  logModule: string;
};

// One message from the server: its type byte and its body.
type Message = { kind: u8; body: u8[] };

// What a statement gave back: its columns' names and type OIDs, each row's values as the server's
// text, null for SQL's NULL, and the command's tag.
type Outcome = {
  names: string[];
  types: i64[];
  rows: (u8[] | null)[][];
  tag: string;
};

function put32(out: Mut<u8[]>, n: i64) {
  out.push(((n >> 24) & 255) as u8);
  out.push(((n >> 16) & 255) as u8);
  out.push(((n >> 8) & 255) as u8);
  out.push((n & 255) as u8);
}

function put16(out: Mut<u8[]>, n: i64) {
  out.push(((n >> 8) & 255) as u8);
  out.push((n & 255) as u8);
}

function putText(out: Mut<u8[]>, s: string) {
  for (const b of new TextEncoder().encode(s)) out.push(b);
}

function putCString(out: Mut<u8[]>, s: string) {
  putText(out, s);
  out.push(0);
}

function constantTimeEqual(a: string, b: string): boolean {
  const ab = new TextEncoder().encode(a);
  const bb = new TextEncoder().encode(b);
  if (ab.length !== bb.length) return false;
  let diff: u8 = 0 as u8;
  for (let i: usize = 0; i < ab.length; i++) diff = diff | (ab[i] ^ bb[i]);
  return diff === (0 as u8);
}

// A message of kind, or the untyped startup ones when kind is 0, with its length in front.
function framed(kind: u8, body: Ref<u8[]>): u8[] {
  let out: u8[] = [];
  if (kind !== 0) out.push(kind);
  put32(out, (body.length as i64) + 4);
  for (const b of body) out.push(b);
  return out;
}

function get32(bytes: Ref<u8[]>, at: i64): i64 {
  const i = at as usize;
  const n =
    ((bytes[i] as i64) << 24) |
    ((bytes[i + 1] as i64) << 16) |
    ((bytes[i + 2] as i64) << 8) |
    (bytes[i + 3] as i64);
  return n >= 2147483648 ? n - 4294967296 : n;
}

function get16(bytes: Ref<u8[]>, at: i64): i64 {
  const i = at as usize;
  return ((bytes[i] as i64) << 8) | (bytes[i + 1] as i64);
}

// The NUL-terminated string starting at an index, and where the next field starts.
function getCString(bytes: Ref<u8[]>, at: i64): [string, i64] {
  let end = at;
  while (end < (bytes.length as i64) && bytes[end as usize] !== 0) end++;
  return [new TextDecoder().decode(bytes.slice(at, end)), end + 1];
}

// An ErrorResponse's fields as the error it reports.
function serverError(body: Ref<u8[]>): PostgresError {
  let at: i64 = 0;
  let code = "";
  let message = "";
  let severity = "";
  let detail: string | null = null;
  while (at < (body.length as i64) && body[at as usize] !== 0) {
    const field = body[at as usize];
    const [value, next] = getCString(body, at + 1);
    if (field === 67) code = value;
    else if (field === 77) message = value;
    else if (field === 86) severity = value;
    else if (field === 68) detail = value;
    at = next;
  }
  return new PostgresError(message, code, detail, severity);
}

function digest(
  which: i64,
  key: Ref<u8[]>,
  data: Ref<u8[]>,
  rounds: i64,
): u8[] throws IoError {
  // A pointer is taken to an element, so an empty input is passed as one byte of length 0.
  const k: u8[] = key.length === 0 ? [0 as u8] : key.clone();
  const d: u8[] = data.length === 0 ? [0 as u8] : data.clone();
  let out: u8[] = new Array(32).fill(0 as u8);
  const ok = unsafe {
    fsh_rt_crypto_digest(
      which,
      ptrOf(k[0]),
      key.length as i64,
      ptrOf(d[0]),
      data.length as i64,
      rounds,
      mutPtrOf(out[0]),
    )
  };
  if (ok !== 1) {
    const why = unsafe { fromCString(fsh_rt_crypto_missing()) };
    throw new IoError(
      why.length > 0
        ? "Postgres's password authentication hashes with OpenSSL: " + why
        : "OpenSSL couldn't hash the password for Postgres's authentication",
    );
  }
  return which === 3 ? out.slice(0, 16) : out;
}

function hmac(key: Ref<u8[]>, data: string): u8[] throws IoError {
  return digest(1, key, new TextEncoder().encode(data), 0);
}

// Throws unless what a message's body holds is what its type promises.
function wellFormed(ok: boolean): void throws IoError {
  if (!ok) throw new IoError("the Postgres server sent a malformed message");
}

class Conn {
  stream: TcpStream;
  // What has been read and not yet taken, from start on.
  buffer: u8[] = [];
  start: i64 = 0;
  // The transaction status of the last ReadyForQuery: idle, in a transaction, or in a failed one.
  status: u8 = 73;
  // When it last went back to the pool's idle ones, in milliseconds since the epoch.
  idleSince: i64 = 0;
  // While it is being opened or running a timed query, the signal its reads stop at.
  opening: AbortSignal[] = [];
  // Whether next gives NotificationResponses, which a connection that hasn't run LISTEN passes over.
  listening: boolean = false;
  // Backend process ID and secret key from BackendKeyData, used by CancelRequest.
  backendPid: i64 = 0;
  backendSecret: i64 = 0;

  constructor(stream: TcpStream) {
    this.stream = stream;
  }

  async send(
    this: Ref<this>,
    bytes: u8[],
  ): Promise<void> throws IoError | AbortError {
    await this.stream.write(bytes);
  }

  // The next message, past the notices and parameter changes the server sends whenever it likes.
  async next(this: Mut<this>): Promise<Message> throws IoError | AbortError {
    while (true) {
      while (!this.whole()) {
        if (this.start > 0) {
          this.buffer.splice(0, this.start);
          this.start = 0;
        }
        let got: u8[] = [];
        if (this.opening.length > 0)
          got = await this.stream.read(65536, this.opening[0]!.clone());
        else got = await this.stream.read(65536);
        if (got.length === 0)
          throw new IoError("the Postgres server closed the connection");
        for (const b of got) this.buffer.push(b);
      }
      const at = this.start;
      const length = get32(this.buffer, at + 1);
      const kind = this.buffer[at as usize];
      this.start = at + 1 + length;
      if (kind === 78 || kind === 83 || (kind === 65 && !this.listening))
        continue;
      return { kind: kind, body: this.buffer.slice(at + 5, at + 1 + length) };
    }
  }

  // Whether the buffer holds a whole message from start.
  whole(this: Ref<this>): boolean throws IoError {
    const held = (this.buffer.length as i64) - this.start;
    if (held < 5) return false;
    const length = get32(this.buffer, this.start + 1);
    if (length < 4)
      throw new IoError("the Postgres server sent a malformed message");
    // Postgres builds no message past MaxAllocSize, 1 GiB, so a longer one isn't Postgres's.
    if (length > 1073741824)
      throw new IoError(
        "the Postgres server sent a message of " +
          String(length + 1) +
          " bytes, more than the 1 GiB Postgres itself can send",
      );
    return held >= 1 + length;
  }

  // A connection made and authenticated, within connect_timeout's seconds when the URL gives them.
  static async open(
    config: Ref<Config>,
  ): Promise<Conn> throws PostgresError | IoError | AbortError {
    if (config.connectTimeout <= 0)
      return await Conn.opened(config, new AbortController().signal);
    try {
      return await Conn.opened(
        config,
        AbortSignal.timeout(config.connectTimeout * 1000),
      );
    } catch (e) {
      if (!(e instanceof AbortError)) throw e;
      let late = new IoError(
        "the Postgres server didn't finish connecting within connect_timeout's " +
          String(config.connectTimeout) +
          (config.connectTimeout === 1 ? " second" : " seconds"),
      );
      late.code = "ETIMEDOUT";
      throw late;
    }
  }

  static async opened(
    config: Ref<Config>,
    signal: AbortSignal,
  ): Promise<Conn> throws PostgresError | IoError | AbortError {
    const stream = await TcpStream.connect(
      config.host,
      config.port,
      signal.clone(),
    );
    if (config.tls) {
      let request: u8[] = [];
      put32(request, 80877103);
      await stream.write(framed(0, request), signal.clone());
      const answer = await stream.read(1, signal.clone());
      if (answer.length === 0 || answer[0] !== 83)
        throw new IoError(
          "the Postgres server doesn't take TLS connections, which sslmode=require asks for",
        );
      await __tlsClient(stream, config.host, config.ca, signal.clone());
    }
    let conn = new Conn(stream);
    conn.opening.push(signal);
    let start: u8[] = [];
    put32(start, 196608);
    putCString(start, "user");
    putCString(start, config.user);
    putCString(start, "database");
    putCString(start, config.database);
    putCString(start, "client_encoding");
    putCString(start, "UTF8");
    if (config.applicationName.length > 0) {
      putCString(start, "application_name");
      putCString(start, config.applicationName);
    }
    if (config.statementTimeoutMs > 0) {
      putCString(start, "statement_timeout");
      putCString(start, String(config.statementTimeoutMs));
    }
    if (config.lockTimeoutMs > 0) {
      putCString(start, "lock_timeout");
      putCString(start, String(config.lockTimeoutMs));
    }
    if (config.idleInTransactionSessionTimeoutMs > 0) {
      putCString(start, "idle_in_transaction_session_timeout");
      putCString(start, String(config.idleInTransactionSessionTimeoutMs));
    }
    // A walsender for logical replication that also runs SQL, as Replication uses.
    if (config.replication) {
      putCString(start, "replication");
      putCString(start, "database");
    }
    start.push(0);
    await conn.send(framed(0, start));
    await conn.authenticate(config);
    while (true) {
      const m = await conn.next();
      if (m.kind === 75) {
        wellFormed(m.body.length === 8);
        conn.backendPid = get32(m.body, 0);
        conn.backendSecret = get32(m.body, 4);
      } else if (m.kind === 90) {
        wellFormed(m.body.length === 1);
        conn.status = m.body[0];
        conn.opening.pop();
        return conn;
      } else if (m.kind === 69) throw serverError(m.body);
    }
  }

  async authenticate(
    this: Mut<this>,
    config: Ref<Config>,
  ): Promise<void> throws PostgresError | IoError | AbortError {
    while (true) {
      const m = await this.next();
      if (m.kind === 69) throw serverError(m.body);
      if (m.kind !== 82)
        throw new IoError(
          "the Postgres server sent an unexpected message while authenticating",
        );
      wellFormed(m.body.length >= 4);
      const code = get32(m.body, 0);
      if (code === 0) return;
      if (code === 3) await this.password(config.password);
      else if (code === 5) {
        wellFormed(m.body.length >= 8);
        const none: u8[] = [];
        const inner = digest(
          3,
          none,
          new TextEncoder().encode(config.password + config.user),
          0,
        ).toHex();
        let salted = new TextEncoder().encode(inner);
        for (const b of m.body.slice(4, 8)) salted.push(b);
        await this.password("md5" + digest(3, none, salted, 0).toHex());
      } else if (code === 10) {
        await this.scram(config.password, m.body);
        return;
      } else
        throw new IoError(
          "the Postgres server asked for an authentication method Fish doesn't support (code " +
            String(code) +
            ")",
        );
    }
  }

  // Tells the server the connection is ending, as libpq's PQfinish does; dropping it then closes the
  // socket. A server already gone is no failure here.
  async terminate(this: Ref<this>): Promise<void> {
    const none: u8[] = [];
    try {
      await this.send(framed(88, none));
    } catch (_e) {}
  }

  async password(
    this: Ref<this>,
    text: string,
  ): Promise<void> throws IoError | AbortError {
    let body: u8[] = [];
    putCString(body, text);
    await this.send(framed(112, body));
  }

  // SCRAM-SHA-256, RFC 5802 and 7677, without channel binding.
  async scram(
    this: Mut<this>,
    password: string,
    offer: u8[],
  ): Promise<void> throws PostgresError | IoError | AbortError {
    let mechanisms: string[] = [];
    let at: i64 = 4;
    while (at < (offer.length as i64) && offer[at as usize] !== 0) {
      const [name, next] = getCString(offer, at);
      mechanisms.push(name);
      at = next;
    }
    if (!mechanisms.includes("SCRAM-SHA-256"))
      throw new IoError(
        "the Postgres server offers no SASL mechanism Fish supports, only " +
          mechanisms.join(", "),
      );
    let random: u8[] = new Array(18).fill(0 as u8);
    unsafe {
      fsh_rt_random_fill(mutPtrOf(random[0]), 18);
    }
    const nonce = random.toBase64();
    const first = "n=,r=" + nonce;
    let initial: u8[] = [];
    putCString(initial, "SCRAM-SHA-256");
    const firstBytes = new TextEncoder().encode("n,," + first);
    put32(initial, firstBytes.length as i64);
    for (const b of firstBytes) initial.push(b);
    await this.send(framed(112, initial));

    const challenge = await this.saslStep(11);
    let serverNonce = "";
    let salt = "";
    let roundsText = "";
    let rounds: i64 = 0;
    for (const part of challenge.split(",")) {
      if (part.startsWith("r=")) serverNonce = part.slice(2);
      else if (part.startsWith("s=")) salt = part.slice(2);
      else if (part.startsWith("i=")) roundsText = part.slice(2);
    }
    let roundsValid = roundsText.length > 0;
    for (let i: usize = 0; roundsValid && i < roundsText.length; i++) {
      const c = roundsText.charCodeAt(i) as i64;
      if (c < 48 || c > 57) roundsValid = false;
    }
    if (roundsValid) rounds = parseInt(roundsText) ?? 0;
    let saltBytes: u8[] = [];
    try {
      saltBytes = u8.fromBase64(salt);
    } catch (e) {
      saltBytes = [];
    }
    if (
      !serverNonce.startsWith(nonce) ||
      serverNonce.length <= nonce.length ||
      saltBytes.length === 0 ||
      rounds <= 0
    )
      throw new IoError("the Postgres server sent a malformed SCRAM challenge");
    // Postgres's default is 4096. Ten million is far above any server's setting yet still under a
    // second of hashing; a count near INT_MAX would hold a worker thread for minutes, uncancellably.
    if (rounds > 10000000)
      throw new IoError(
        "the Postgres server asks for " +
          String(rounds) +
          " SCRAM iterations, more than the 10000000 Fish allows, as hashing that many would hold a thread for minutes",
      );
    const salted = digest(
      2,
      new TextEncoder().encode(password),
      saltBytes,
      rounds,
    );
    const clientKey = hmac(salted, "Client Key");
    const none: u8[] = [];
    const storedKey = digest(0, none, clientKey, 0);
    const final = "c=biws,r=" + serverNonce;
    const message = first + "," + challenge + "," + final;
    const signature = hmac(storedKey, message);
    let proof: u8[] = [];
    for (let i: usize = 0; i < 32; i++) proof.push(clientKey[i] ^ signature[i]);
    let response: u8[] = [];
    putText(response, final + ",p=" + proof.toBase64());
    await this.send(framed(112, response));

    const verdict = await this.saslStep(12);
    const expected =
      "v=" + hmac(hmac(salted, "Server Key"), message).toBase64();
    if (!constantTimeEqual(verdict.split(",")[0], expected))
      throw new IoError(
        "the Postgres server's SCRAM signature doesn't match: it may not know the password",
      );
    const done = await this.next();
    if (done.kind === 69) throw serverError(done.body);
    if (done.kind !== 82 || done.body.length < 4 || get32(done.body, 0) !== 0)
      throw new IoError(
        "the Postgres server didn't finish SCRAM authentication",
      );
  }

  // The data of the SASL message of the code expected.
  async saslStep(
    this: Mut<this>,
    code: i64,
  ): Promise<string> throws PostgresError | IoError | AbortError {
    const m = await this.next();
    if (m.kind === 69) throw serverError(m.body);
    if (m.kind !== 82 || m.body.length < 4 || get32(m.body, 0) !== code)
      throw new IoError(
        "the Postgres server sent an unexpected message during SCRAM authentication",
      );
    return new TextDecoder().decode(m.body.slice(4, m.body.length as i64));
  }

  // Runs sql with params through Parse, Bind, Describe, Execute and Sync, reading every reply up
  // to ReadyForQuery, so the connection is ready for the next even when the server refused it.
  async run(
    this: Mut<this>,
    sql: string,
    params: Ref<SqlValue[]>,
  ): Promise<Outcome | PostgresError> throws IoError | AbortError {
    let out: u8[] = [];
    let parse: u8[] = [];
    putCString(parse, "");
    putCString(parse, sql);
    put16(parse, 0);
    for (const b of framed(80, parse)) out.push(b);
    if ((params.length as i64) > 65535)
      throw new IoError(
        "Postgres Bind allows at most 65535 parameters, not " +
          String(params.length),
      );
    let bind: u8[] = [];
    putCString(bind, "");
    putCString(bind, "");
    put16(bind, 0);
    put16(bind, params.length as i64);
    for (const p of params) {
      const text = sqlText(p);
      if (text === null) put32(bind, -1);
      else {
        const bytes = new TextEncoder().encode(text);
        put32(bind, bytes.length as i64);
        for (const b of bytes) bind.push(b);
      }
    }
    put16(bind, 0);
    for (const b of framed(66, bind)) out.push(b);
    let describe: u8[] = [80, 0];
    for (const b of framed(68, describe)) out.push(b);
    let execute: u8[] = [0];
    put32(execute, 0);
    for (const b of framed(69, execute)) out.push(b);
    const sync: u8[] = [];
    for (const b of framed(83, sync)) out.push(b);
    await this.send(out);
    return await this.replies();
  }

  // The columns sql would give, with no rows, through Parse, Describe and Sync, not running it.
  async described(
    this: Mut<this>,
    sql: string,
  ): Promise<Outcome | PostgresError> throws IoError | AbortError {
    let out: u8[] = [];
    let parse: u8[] = [];
    putCString(parse, "");
    putCString(parse, sql);
    put16(parse, 0);
    for (const b of framed(80, parse)) out.push(b);
    let describe: u8[] = [83, 0];
    for (const b of framed(68, describe)) out.push(b);
    const sync: u8[] = [];
    for (const b of framed(83, sync)) out.push(b);
    await this.send(out);
    return await this.replies();
  }

  // Sends sql, a COPY, as a simple Query, and reads up to the server's CopyInResponse or
  // CopyOutResponse, giving null, or to ReadyForQuery when it refused, giving its error.
  async copying(
    this: Mut<this>,
    sql: string,
  ): Promise<PostgresError | null> throws IoError | AbortError {
    let body: u8[] = [];
    putCString(body, sql);
    await this.send(framed(81, body));
    let failed: PostgresError | null = null;
    while (true) {
      const m = await this.next();
      if (m.kind === 71 || m.kind === 72) return null;
      if (m.kind === 69) failed = serverError(m.body);
      else if (m.kind === 90) {
        wellFormed(m.body.length === 1);
        this.status = m.body[0];
        const refused = failed;
        if (refused !== null) return refused;
        return new PostgresError(
          "the server ended the COPY before starting it",
          "08P01",
          null,
          "ERROR",
        );
      }
    }
  }

  // Every reply up to ReadyForQuery, its rows and tag, or the error the server gave.
  async replies(
    this: Mut<this>,
  ): Promise<Outcome | PostgresError> throws IoError | AbortError {
    let outcome: Outcome = { names: [], types: [], rows: [], tag: "" };
    let failed: PostgresError | null = null;
    while (true) {
      const m = await this.next();
      if (m.kind === 90) {
        wellFormed(m.body.length === 1);
        this.status = m.body[0];
        const refused = failed;
        if (refused !== null) return refused;
        return outcome;
      }
      if (m.kind === 69) failed = serverError(m.body);
      else if (m.kind === 84) {
        const size = m.body.length as i64;
        wellFormed(size >= 2);
        const count = get16(m.body, 0);
        let at: i64 = 2;
        for (let i: i64 = 0; i < count; i++) {
          const [name, next] = getCString(m.body, at);
          wellFormed(next + 18 <= size);
          outcome.names.push(name);
          outcome.types.push(get32(m.body, next + 6));
          at = next + 18;
        }
      } else if (m.kind === 68) {
        const size = m.body.length as i64;
        wellFormed(
          size >= 2 && get16(m.body, 0) === (outcome.names.length as i64),
        );
        let at: i64 = 2;
        let row: (u8[] | null)[] = [];
        for (let i: usize = 0; i < outcome.names.length; i++) {
          wellFormed(at + 4 <= size);
          const length = get32(m.body, at);
          at += 4;
          if (length < 0) row.push(null);
          else {
            wellFormed(at + length <= size);
            row.push(m.body.slice(at, at + length));
            at += length;
          }
        }
        outcome.rows.push(row);
      } else if (m.kind === 67) {
        const [tag, _] = getCString(m.body, 0);
        outcome.tag = tag;
      } else if (m.kind === 71) {
        // COPY FROM STDIN waits for data no query gives, so it is refused, and the server goes on.
        let body: u8[] = [];
        putCString(
          body,
          "COPY FROM STDIN isn't supported by Fish's postgres module",
        );
        await this.send(framed(102, body));
      }
    }
  }

  // Runs sql, which may hold many statements, as one simple Query, reading every reply up to
  // ReadyForQuery. Postgres runs them in one transaction unless they begin their own, and stops
  // at the first that fails.
  async simple(
    this: Mut<this>,
    sql: string,
  ): Promise<Outcome | PostgresError> throws IoError | AbortError {
    let body: u8[] = [];
    putCString(body, sql);
    await this.send(framed(81, body));
    let failed: PostgresError | null = null;
    let tag = "";
    while (true) {
      const m = await this.next();
      if (m.kind === 90) {
        wellFormed(m.body.length === 1);
        this.status = m.body[0];
        const refused = failed;
        if (refused !== null) return refused;
        return { names: [], types: [], rows: [], tag: tag };
      }
      if (m.kind === 69) failed = serverError(m.body);
      else if (m.kind === 67) {
        const [last, _] = getCString(m.body, 0);
        tag = last;
      } else if (m.kind === 71) {
        let refusal: u8[] = [];
        putCString(
          refusal,
          "COPY FROM STDIN isn't supported by Fish's postgres module",
        );
        await this.send(framed(102, refusal));
      }
    }
  }

  // Ends a transaction left open, or failed, by a statement run on the pool.
  async rollback(this: Mut<this>): Promise<void> throws IoError | AbortError {
    await this.simple("ROLLBACK");
  }
}

// A parameter as the text Postgres reads it from, or null for SQL's NULL.
function sqlText(p: Ref<SqlValue>): string | null {
  if (p === null) return null;
  if (typeof p === "boolean") return p ? "true" : "false";
  if (typeof p === "string") return p;
  if (typeof p === "number") {
    // An i64 or an f64, which JSON writes as they are, but for the floats it has no number for.
    const text = JSON.stringify(p);
    if (text !== "null") return text;
    const infinity: f64 = 1e300 * 1e300;
    return p === infinity ? "Infinity" : p === -infinity ? "-Infinity" : "NaN";
  }
  if (p instanceof Date) return p.toISOString();
  return "\\x" + p.toHex();
}

// A column's text as the JSON a row is read through, by its type's OID.
function columnJson(type: i64, value: Ref<u8[] | null>): string {
  if (value === null) return "null";
  const text = new TextDecoder().decode(value);
  if (type === 16) return text === "t" ? "true" : "false";
  if (type === 20 || type === 21 || type === 23 || type === 26) return text;
  if (type === 700 || type === 701)
    return text === "NaN" || text.endsWith("Infinity")
      ? JSON.stringify(text)
      : text;
  if (type === 114 || type === 3802) return text;
  if (type === 17) {
    try {
      return JSON.stringify(u8.fromHex(text.slice(2)));
    } catch (e) {
      return JSON.stringify(text);
    }
  }
  return JSON.stringify(text);
}

function rowsAs<T>(outcome: Ref<Outcome>): T[] throws RowError {
  let rows: T[] = [];
  for (const row of outcome.rows) rows.push(rowAs<T>(outcome, row));
  return rows;
}

function rowAs<T>(
  outcome: Ref<Outcome>,
  row: Ref<(u8[] | null)[]>,
): T throws RowError {
  const json = rowJson(outcome, row);
  try {
    return JSON.parse<T>(json);
  } catch (e) {
    throw new RowError(rowMessage(e.message, outcome.names, row));
  }
}

// A row as JSON.stringify wrote it, its members' names and each value's JSON text, in order.
function members(json: string): Map<string, string> throws TypeError {
  const bytes = new TextEncoder().encode(json);
  const size = bytes.length as i64;
  if (size < 2 || bytes[0] !== 123)
    throw new TypeError(
      "copyFrom's rows are objects, a column per field, not " + json,
    );
  let out = new Map<string, string>();
  let at: i64 = 1;
  while (at < size - 1) {
    const keyEnd = jsonEnd(bytes, at);
    const valueEnd = jsonEnd(bytes, keyEnd + 1);
    out.set(
      jsonString(new TextDecoder().decode(bytes.slice(at, keyEnd))),
      new TextDecoder().decode(bytes.slice(keyEnd + 1, valueEnd)),
    );
    at = valueEnd + 1;
  }
  return out;
}

// Where the JSON value starting at an index ends: the ',' or ':' after it, or its container's end.
function jsonEnd(bytes: Ref<u8[]>, at: i64): i64 {
  const size = bytes.length as i64;
  let depth: i64 = 0;
  let i = at;
  while (i < size) {
    const b = bytes[i as usize];
    if (b === 34) {
      i++;
      while (i < size && bytes[i as usize] !== 34) {
        if (bytes[i as usize] === 92) i++;
        i++;
      }
    } else if (b === 91 || b === 123) depth++;
    else if (depth === 0 && (b === 44 || b === 58 || b === 93 || b === 125))
      return i;
    else if (b === 93 || b === 125) depth--;
    i++;
  }
  return i;
}

function jsonString(text: string): string {
  try {
    return JSON.parse<string>(text);
  } catch (_e) {
    return text;
  }
}

// A member's JSON value as COPY's text format writes it: null as \N, a boolean as t or f, a
// string as itself, and a number, array or object as its JSON, with backslash, tab, newline and
// carriage return escaped.
function copyField(raw: Ref<string>): string {
  if (raw === "null") return "\\N";
  if (raw === "true") return "t";
  if (raw === "false") return "f";
  const text = raw.startsWith('"') ? jsonString(raw.clone()) : raw.clone();
  return text
    .replaceAll("\\", "\\\\")
    .replaceAll("\t", "\\t")
    .replaceAll("\n", "\\n")
    .replaceAll("\r", "\\r");
}

// A CopyData row of COPY's text format as its columns' values, unescaped, null for \N.
function copyRow(
  body: Ref<u8[]>,
  count: usize,
): (u8[] | null)[] throws IoError {
  let size = body.length as i64;
  if (size > 0 && body[(size - 1) as usize] === 10) size--;
  let row: (u8[] | null)[] = [];
  let start: i64 = 0;
  for (let i: i64 = 0; i <= size; i++) {
    if (i < size && body[i as usize] !== 9) continue;
    if (
      i - start === 2 &&
      body[start as usize] === 92 &&
      body[(start + 1) as usize] === 78
    )
      row.push(null);
    else row.push(unescaped(body, start, i));
    start = i + 1;
  }
  wellFormed(row.length === count);
  return row;
}

function unescaped(body: Ref<u8[]>, from: i64, to: i64): u8[] {
  let out: u8[] = [];
  let i = from;
  while (i < to) {
    const b = body[i as usize];
    if (b === 92 && i + 1 < to) {
      i++;
      out.push(escapedByte(body[i as usize]));
    } else out.push(b);
    i++;
  }
  return out;
}

// What the byte after a backslash stands for in COPY's text format.
function escapedByte(c: u8): u8 {
  if (c === 110) return 10;
  if (c === 116) return 9;
  if (c === 114) return 13;
  if (c === 98) return 8;
  if (c === 102) return 12;
  if (c === 118) return 11;
  return c;
}

// A row as the JSON object it is read through, its columns by name.
function rowJson(outcome: Ref<Outcome>, row: Ref<(u8[] | null)[]>): string {
  let json = "{";
  for (let i: usize = 0; i < outcome.names.length; i++) {
    if (i > 0) json += ",";
    json +=
      JSON.stringify(outcome.names[i]) +
      ":" +
      columnJson(outcome.types[i], row[i]);
  }
  return json + "}";
}

// std:db's values as this module's, which also take a Date.
function widened(params: Ref<DbValue[]>): SqlValue[] {
  let out: SqlValue[] = [];
  for (const p of params) out.push(p.clone());
  return out;
}

// A failure as std:db's Database gives it: the server's error as a DatabaseError, an abort as an
// IoError coded ABORT_ERR.
function asDatabaseError(
  e: PostgresError | IoError | AbortError,
): DatabaseError | IoError {
  if (e instanceof PostgresError) return new DatabaseError(e.message, e.code);
  if (e instanceof IoError) return e;
  let aborted = new IoError(e.message);
  aborted.code = "ABORT_ERR";
  return aborted;
}

// A JSON reading error put in terms of columns: "missing field 'x' at $" is column x missing,
// and "... at $.x" is about column x, which may be a null its field can't hold.
function rowMessage(
  message: string,
  names: Ref<string[]>,
  row: Ref<(u8[] | null)[]>,
): string {
  if (message.startsWith("missing field ")) {
    const end = message.lastIndexOf(" at ");
    return (
      "the row has no column " +
      message.slice("missing field ".length as i64, end) +
      ", which the type reads"
    );
  }
  const at = message.indexOf(" at $.");
  if (at < 0) return "the row can't be read: " + message;
  const column = message.slice(at + 6);
  const i = names.indexOf(column);
  if (i >= 0 && row[i as usize] === null)
    return (
      "column '" +
      column +
      "' is null, which its field can't hold; type it 'T | null'"
    );
  return "column '" + column + "': " + message.slice(0, at);
}

// The affected-row count at the end of a command tag, as in "UPDATE 3", or 0.
function affected(tag: string): i64 {
  const parts = tag.split(" ");
  return parseInt(parts[parts.length - 1]) ?? 0;
}

// A URL's percent-encoded user, password or database name, decoded as a query's values are, but
// for '+', which stays itself.
function decoded(text: string): string {
  return new URLSearchParams("v=" + text.replaceAll("+", "%2B")).get("v") ?? "";
}

const MAX_TIMEOUT_MS: i64 = 2147483647;

type SlowQueryLog = {
  sql: string;
  durationMs: i64;
  rowCount: i64;
};

type TimeoutFlag = {
  done: Atomic<boolean>;
  timedOut: Atomic<boolean>;
};

// A URL option's whole number of milliseconds, 0 when it isn't given; 0 means no limit.
function urlMillis(text: string | null, what: string): i64 throws TypeError {
  if (text === null) return 0;
  const n = /^[0-9]+$/.test(text) ? parseInt(text) : null;
  if (n === null || n < 0 || n > MAX_TIMEOUT_MS)
    throw new TypeError(
      what +
        ", is a whole number of milliseconds between 0 and " +
        String(MAX_TIMEOUT_MS) +
        ", not " +
        __shown(text),
    );
  return n;
}

// A URL slow_query_ms value, or -1 when omitted (disabled).
function urlSlowQueryMs(text: string | null): i64 throws TypeError {
  if (text === null) return -1;
  const n = /^[0-9]+$/.test(text) ? parseInt(text) : null;
  if (n === null || n < 0)
    throw new TypeError(
      "slow_query_ms, the slow-query log threshold, is a non-negative whole number of milliseconds, not " +
        __shown(text),
    );
  return n;
}

function optionMillis(value: i64, what: string): i64 throws TypeError {
  if (value < 0 || value > MAX_TIMEOUT_MS)
    throw new TypeError(
      what +
        ", is a whole number of milliseconds between 0 and " +
        String(MAX_TIMEOUT_MS) +
        ", not " +
        String(value),
    );
  return value;
}

function validateQueryTimeout(
  value: i64 | undefined,
  what: string,
): i64 throws IoError {
  if (value === undefined) return 0;
  if (value < 0 || value > MAX_TIMEOUT_MS)
    throw new IoError(
      what +
        " must be a whole number of milliseconds between 0 and " +
        String(MAX_TIMEOUT_MS) +
        ", not " +
        String(value),
    );
  return value;
}

// Logs a query whose duration meets or exceeds config.slowQueryMs via std:log.
// Only SQL, durationMs and rowCount are recorded; parameter values are never logged.
function logSlowQuery(
  config: Ref<Config>,
  sql: string,
  startedAt: i64,
  rowCount: i64,
): void {
  if (config.slowQueryMs < 0) return;
  const elapsed = Date.now() - startedAt;
  const durationMs: i64 = elapsed < 0 ? 0 : elapsed;
  if (durationMs < config.slowQueryMs) return;
  const entry: SlowQueryLog = {
    sql: sql,
    durationMs: durationMs,
    rowCount: rowCount,
  };
  logger(config.logModule.clone()).warn("slow query", entry);
}

// Sends a Postgres CancelRequest on a fresh TCP connection to cancel the query running on
// backend (pid, secret). Errors are ignored because the caller handles any timeout or disconnect.
async function sendCancel(
  host: string,
  port: i64,
  pid: i64,
  secret: i64,
): Promise<void> {
  if (pid === 0) return;
  try {
    const signal = AbortSignal.timeout(5000);
    const stream = await TcpStream.connect(host, port, signal.clone());
    let body: u8[] = [];
    put32(body, 80877102);
    put32(body, pid);
    put32(body, secret);
    await stream.write(framed(0, body), signal);
  } catch (_e) {}
}

// Watches an in-flight query's deadline: sends CancelRequest when timeoutMs elapses, then gives
// the server a grace window to reply with ErrorResponse (57014) + ReadyForQuery before aborting
// the read.
async function watchTimeout(
  timeoutMs: i64,
  host: string,
  port: i64,
  pid: i64,
  secret: i64,
  stop: AbortSignal,
  readAbort: AbortController,
  flag: shared<TimeoutFlag>,
): Promise<void> {
  try {
    await sleep(timeoutMs, stop.clone());
  } catch (_e) {
    return;
  }
  if (flag.done.load()) return;
  flag.timedOut.store(true);
  if (pid === 0) {
    readAbort.abort();
    return;
  }
  await sendCancel(host, port, pid, secret);
  if (flag.done.load()) return;
  try {
    await sleep(5000, stop);
  } catch (_e) {
    return;
  }
  if (!flag.done.load()) readAbort.abort();
}

// Runs sql on conn, cancelling it on the server via CancelRequest if timeoutMs > 0 elapses.
async function runTimed(
  conn: Mut<Conn>,
  config: Ref<Config>,
  sql: string,
  params: Ref<SqlValue[]>,
  simple: boolean,
  timeoutMs: i64,
): Promise<Outcome | PostgresError> throws IoError | AbortError {
  if (timeoutMs <= 0) {
    if (simple) return await conn.simple(sql);
    return await conn.run(sql, params);
  }
  const stop = new AbortController();
  const readAbort = new AbortController();
  conn.opening.push(readAbort.signal.clone());
  const flag = shared<TimeoutFlag>({
    done: new Atomic(false),
    timedOut: new Atomic(false),
  });
  const watcher = spawn(
    watchTimeout(
      timeoutMs,
      config.host.clone(),
      config.port,
      conn.backendPid,
      conn.backendSecret,
      stop.signal.clone(),
      readAbort,
      flag.clone(),
    ),
  );
  try {
    let result: Outcome | PostgresError;
    if (simple) result = await conn.simple(sql);
    else result = await conn.run(sql, params);
    flag.done.store(true);
    stop.abort();
    conn.opening.pop();
    await watcher;
    return result;
  } catch (e) {
    flag.done.store(true);
    stop.abort();
    conn.opening.pop();
    await watcher;
    if (e instanceof AbortError && flag.timedOut.load()) {
      let late = new IoError(
        "the Postgres query exceeded its " +
          String(timeoutMs) +
          "ms timeout and the server did not finish canceling it",
      );
      late.code = "ETIMEDOUT";
      throw late;
    }
    throw e;
  }
}

// A postgres:// URL read as what to connect to and how: user, password, host, port and database,
// then sslmode, sslrootcert, max, the pool's size, connect_timeout, application_name,
// idle_timeout, statement_timeout, lock_timeout, idle_in_transaction_session_timeout and
// slow_query_ms from its query, with PoolOptions overriding when given.
async function config(
  url: string,
  options?: PoolOptions,
): Promise<Config> throws TypeError | IoError {
  let u = new URL("postgres://localhost");
  try {
    u = new URL(url);
  } catch (e) {
    // The URL itself isn't repeated, as it may hold a password.
    throw new TypeError(
      "the Postgres URL can't be read as a URL: " + e.message,
    );
  }
  if (u.protocol !== "postgres:" && u.protocol !== "postgresql:")
    throw new TypeError(
      "a Postgres URL starts with postgres:// or postgresql://, not " +
        u.protocol,
    );
  const port = u.port.length === 0 ? 5432 : (parseInt(u.port) ?? 5432);
  const user = decoded(u.username);
  const password = decoded(u.password);
  const database = decoded(
    u.pathname.startsWith("/") ? u.pathname.slice(1) : u.pathname,
  );
  const sslmode = u.searchParams.get("sslmode") ?? "disable";
  if (
    sslmode !== "disable" &&
    sslmode !== "require" &&
    sslmode !== "verify-full"
  )
    throw new TypeError(
      "sslmode is 'disable', 'require' or 'verify-full', not " +
        __shown(sslmode),
    );
  if (sslmode === "disable")
    __plainText(u.searchParams, "sslmode", "sslmode=require");
  const root = u.searchParams.get("sslrootcert");
  let ca = "";
  if (root !== null) {
    const bytes = await spawnBlocking(() => fileReadSync(root));
    ca = new TextDecoder().decode(bytes);
  }
  const maxText = u.searchParams.get("max") ?? "10";
  const max = parseInt(maxText) ?? 0;
  if (max < 1)
    throw new TypeError(
      "max, the pool's size, is a whole number of at least 1, not " +
        __shown(maxText),
    );
  const connectTimeout = seconds(
    u.searchParams.get("connect_timeout"),
    "connect_timeout, how long connecting may take",
  );
  const idleTimeout = seconds(
    u.searchParams.get("idle_timeout"),
    "idle_timeout, how long an unused connection is kept",
  );
  let statementTimeoutMs = urlMillis(
    u.searchParams.get("statement_timeout"),
    "statement_timeout, how long a statement may run",
  );
  let lockTimeoutMs = urlMillis(
    u.searchParams.get("lock_timeout"),
    "lock_timeout, how long waiting for a lock may take",
  );
  let idleInTransactionSessionTimeoutMs = urlMillis(
    u.searchParams.get("idle_in_transaction_session_timeout"),
    "idle_in_transaction_session_timeout, how long an idle transaction may stay open",
  );
  let slowQueryMs = urlSlowQueryMs(u.searchParams.get("slow_query_ms"));
  let logModule = "postgres";
  if (options !== undefined) {
    if (options.statementTimeoutMs !== undefined) {
      statementTimeoutMs = optionMillis(
        options.statementTimeoutMs,
        "statementTimeoutMs, how long a statement may run",
      );
    }
    if (options.lockTimeoutMs !== undefined) {
      lockTimeoutMs = optionMillis(
        options.lockTimeoutMs,
        "lockTimeoutMs, how long waiting for a lock may take",
      );
    }
    if (options.idleInTransactionSessionTimeoutMs !== undefined) {
      idleInTransactionSessionTimeoutMs = optionMillis(
        options.idleInTransactionSessionTimeoutMs,
        "idleInTransactionSessionTimeoutMs, how long an idle transaction may stay open",
      );
    }
    if (options.slowQueryMs !== undefined) {
      if (options.slowQueryMs < 0)
        throw new TypeError(
          "slowQueryMs, the slow-query log threshold, is a non-negative whole number of milliseconds, not " +
            String(options.slowQueryMs),
        );
      slowQueryMs = options.slowQueryMs;
    }
    if (options.logger !== undefined) {
      logModule = options.logger.module.clone();
    }
  }
  const applicationName = u.searchParams.get("application_name") ?? "";
  const host = u.hostname.startsWith("[")
    ? u.hostname.slice(1, (u.hostname.length as i64) - 1)
    : u.hostname;
  return {
    host: host.length === 0 ? "localhost" : host,
    port: port,
    user: user,
    password: password,
    database: database.length === 0 ? user : database,
    tls: sslmode !== "disable",
    ca: ca,
    max: max,
    connectTimeout: connectTimeout,
    applicationName: applicationName,
    idleTimeout: idleTimeout,
    replication: false,
    statementTimeoutMs: statementTimeoutMs,
    lockTimeoutMs: lockTimeoutMs,
    idleInTransactionSessionTimeoutMs: idleInTransactionSessionTimeoutMs,
    slowQueryMs: slowQueryMs,
    logModule: logModule,
  };
}

// A URL option's whole number of seconds, 0 when it isn't given; 0 means no limit, as libpq reads it.
function seconds(text: string | null, what: string): i64 throws TypeError {
  if (text === null) return 0;
  const n = /^[0-9]+$/.test(text) ? parseInt(text) : null;
  if (n === null)
    throw new TypeError(
      what + ", is a whole number of seconds, not " + __shown(text),
    );
  return n;
}

type Shared = { gate: Semaphore; idle: Lock<Conn[]>; closed: Atomic<boolean> };

// Ends every idle connection of a pool.
async function drain(state: Ref<shared<Shared>>): Promise<void> {
  const conns = state.idle.update((cs) => cs.splice(0, cs.length as i64));
  for (const c of conns) await c.terminate();
}

// Connections to one server, at most max of them, each running one statement at a time. A caller
// takes an idle one or opens one, and waits in turn when all max are busy; a connection that breaks
// is dropped, and the next caller opens a new one. Clones share the connections. A connection idle
// longer than the URL's idle_timeout is ended when the pool next looks for one, not on a timer.
export class Pool {
  private config: Config;
  private state: shared<Shared>;

  private constructor(config: Config, state: shared<Shared>) {
    this.config = config;
    this.state = state;
  }

  // A pool for the server url names, with one connection opened now, so a wrong address or
  // password fails here.
  static async connect(
    url: string,
    options?: PoolOptions,
  ): Promise<Pool> throws PostgresError | IoError | AbortError | TypeError {
    const c = await config(url, options);
    let conn = await Conn.open(c);
    conn.idleSince = Date.now();
    const idle: Conn[] = [conn];
    const gate = new Semaphore(c.max);
    return new Pool(
      c,
      shared<Shared>({
        gate: gate,
        idle: new Lock<Conn[]>(idle),
        closed: new Atomic(false),
      }),
    );
  }

  // Ends the pool for every clone: its idle connections are told so and closed now, and one busy
  // with a statement once that statement is done. A call after this throws.
  async close(this: Ref<this>): Promise<void> {
    this.state.closed.store(true);
    await drain(this.state);
  }

  // What 'await using' a pool awaits at the end of its scope: close().
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {
    await this.close();
  }

  // The rows sql gives, each read by column name into a T.
  async query<T>(
    this: Ref<this>,
    sql: string,
    params: SqlValue[] = [],
    options?: QueryOptions,
  ): Promise<T[]> throws PostgresError | RowError | IoError | AbortError {
    const outcome = await this.run(sql, params, false, options);
    return rowsAs<T>(outcome);
  }

  // The rows a query std:query compiled gives, typed by what it selected.
  async executeQuery<T>(
    this: Ref<this>,
    q: Ref<CompiledQuery<T>>,
    options?: QueryOptions,
  ): Promise<T[]> throws PostgresError | RowError | IoError | AbortError {
    let params: SqlValue[] = [];
    for (const p of q.parameters) params.push(p.clone());
    return await this.query<T>(q.sql, params, options);
  }

  // The first row sql gives as a T, or null when it gives none.
  async queryOne<T>(
    this: Ref<this>,
    sql: string,
    params: SqlValue[] = [],
    options?: QueryOptions,
  ): Promise<T | null> throws PostgresError | RowError | IoError | AbortError {
    let rows = await this.query<T>(sql, params, options);
    let first = rows.splice(0, 1);
    return first.pop();
  }

  // How many rows sql inserted, updated, deleted or gave.
  async execute(
    this: Ref<this>,
    sql: string,
    params: SqlValue[] = [],
    options?: QueryOptions,
  ): Promise<i64> throws PostgresError | IoError | AbortError {
    const outcome = await this.run(sql, params, false, options);
    return affected(outcome.tag);
  }

  // Runs every statement in sql in order on one connection, as one simple Query with no
  // parameters, stopping at the first that fails. Unless sql begins a transaction of its own,
  // Postgres runs them all in one, so a failure undoes those before it.
  async exec(
    this: Ref<this>,
    sql: string,
    options?: QueryOptions,
  ): Promise<void> throws PostgresError | IoError | AbortError {
    const none: SqlValue[] = [];
    await this.run(sql, none, true, options);
  }

  // Applies each migration the table fish_migrations doesn't record, made when it is missing, in
  // version order, each in a transaction of its own that records it, and gives the names
  // applied. A migration that fails is rolled back, with its record, and thrown, its message
  // naming it; one another process applied first is passed over.
  async migrate(
    this: Ref<this>,
    migrations: Ref<Migration[]>,
  ): Promise<string[]> throws
    PostgresError | RowError | IoError | AbortError | MigrationError {
    const order = __migrationOrder(migrations);
    await this.exec(
      "CREATE TABLE IF NOT EXISTS fish_migrations (version BIGINT PRIMARY KEY, name TEXT NOT NULL, applied_at TIMESTAMPTZ NOT NULL DEFAULT now())",
    );
    const recorded = await this.query<{ version: i64 }>(
      "SELECT version FROM fish_migrations",
    );
    let applied: string[] = [];
    for (const m of order) {
      if (recorded.some((r) => r.version === m.version)) continue;
      try {
        await this.exec(__migrationScript("BEGIN", m));
        applied.push(m.name.clone());
      } catch (e) {
        if (!(e instanceof PostgresError)) throw e;
        const raced = await this.query<{ version: i64 }>(
          "SELECT version FROM fish_migrations WHERE version = " +
            String(m.version),
        );
        if (raced.length > 0) continue;
        throw new PostgresError(
          "the migration '" + m.name + "' failed: " + e.message,
          e.code.clone(),
          e.detail === null ? null : e.detail!.clone(),
          e.severity.clone(),
        );
      }
    }
    return applied;
  }

  // std:db's Database, whose query, queryOne, execute and exec call these, the error as a value.
  // Its ? placeholders are numbered $1, $2 and on.
  dialect(): Dialect {
    return "postgres";
  }

  async rowsJson(
    this: Ref<this>,
    sql: string,
    params: DbValue[],
  ): Promise<string[] | DatabaseError | IoError> {
    const values = widened(params);
    try {
      const outcome = await this.run(__numbered(sql), values);
      let rows: string[] = [];
      for (const row of outcome.rows) rows.push(rowJson(outcome, row));
      return rows;
    } catch (e) {
      return asDatabaseError(e);
    }
  }

  async changes(
    this: Ref<this>,
    sql: string,
    params: DbValue[],
  ): Promise<i64 | DatabaseError | IoError> {
    const values = widened(params);
    try {
      const outcome = await this.run(__numbered(sql), values);
      return affected(outcome.tag);
    } catch (e) {
      return asDatabaseError(e);
    }
  }

  async script(
    this: Ref<this>,
    sql: string,
  ): Promise<DatabaseError | IoError | null> {
    try {
      await this.exec(sql);
      return null;
    } catch (e) {
      return asDatabaseError(e);
    }
  }

  private async run(
    this: Ref<this>,
    sql: string,
    params: Ref<SqlValue[]>,
    simple: boolean = false,
    options?: QueryOptions,
  ): Promise<Outcome> throws PostgresError | IoError | AbortError {
    const timeoutMs = validateQueryTimeout(options?.timeoutMs, "timeoutMs");
    let traced = __traceQuery("postgresql", sql.clone());
    try {
      const out = await this.exchange(sql, params, simple, timeoutMs);
      __traceDone(traced, null);
      return out;
    } catch (e) {
      __traceDone(traced, e.message);
      throw e;
    }
  }

  private async exchange(
    this: Ref<this>,
    sql: string,
    params: Ref<SqlValue[]>,
    simple: boolean,
    timeoutMs: i64,
  ): Promise<Outcome> throws PostgresError | IoError | AbortError {
    const state = this.state.clone();
    const _permit = await state.gate.acquire();
    if (state.closed.load()) throw new IoError(CLOSED);
    let conn = await taken(state, this.config);
    const startedAt = Date.now();
    let result: Outcome | PostgresError;
    try {
      result = await runTimed(
        conn,
        this.config,
        sql,
        params,
        simple,
        timeoutMs,
      );
    } catch (e) {
      logSlowQuery(this.config, sql, startedAt, 0);
      throw e;
    }
    await returned(state, conn);
    if (result instanceof PostgresError) {
      logSlowQuery(this.config, sql, startedAt, 0);
      throw result;
    }
    const count: i64 =
      result.rows.length > 0
        ? (result.rows.length as i64)
        : affected(result.tag);
    logSlowQuery(this.config, sql, startedAt, count);
    return result;
  }

  // The notifications sent on channel, read on a connection of its own outside the pool's max,
  // until the loop leaves or options.signal aborts. A connection that breaks is opened again and
  // listens again, what was sent meanwhile being lost as it is for any Postgres listener; after a
  // minute of failed attempts the last failure is thrown, and a pool closed meanwhile ends the loop
  // instead.
  async *listen(
    this: Ref<this>,
    channel: string,
    options: ListenOptions = {},
  ): AsyncGenerator<Notification> throws PostgresError | IoError | AbortError {
    const signal = options.signal ?? null;
    if (signal !== null && signal.aborted) return;
    if (this.state.closed.load()) throw new IoError(CLOSED);
    let conn = await listening(this.config, channel);
    if (signal !== null) conn.opening.push(signal.clone());
    while (true) {
      if (signal !== null && signal.aborted) {
        await conn.terminate();
        return;
      }
      let m: Message = { kind: 0, body: [] };
      let broken = false;
      try {
        m = await conn.next();
      } catch (e) {
        if (e instanceof AbortError && signal !== null && signal.aborted) {
          await conn.terminate();
          return;
        }
        if (!(e instanceof IoError)) throw e;
        broken = true;
      }
      // With no statement running, an ErrorResponse is the server ending the connection, as a
      // shutdown or pg_terminate_backend does.
      if (broken || m.kind === 69) {
        const again = await relistened(
          this.config,
          this.state,
          channel,
          signal !== null ? signal.clone() : null,
        );
        if (again === null) return;
        conn = again;
        if (signal !== null) conn.opening.push(signal.clone());
      } else if (m.kind === 65) yield notification(m.body);
    }
  }

  // Sends payload to every connection listening on channel, once the statement's transaction
  // commits, as pg_notify does.
  async notify(
    this: Ref<this>,
    channel: string,
    payload: string = "",
  ): Promise<void> throws PostgresError | IoError | AbortError {
    const params: SqlValue[] = [channel, payload];
    await this.run("select pg_notify($1, $2)", params);
  }

  // Loads rows into table in bulk through COPY FROM STDIN in the text format, a column per field by
  // its name, and gives how many were copied. A field a row leaves out, as an optional one may, is
  // NULL in that row; an array or object field is written as its JSON, for a json or jsonb column.
  // A table named with its schema, as in app.items, has each part quoted.
  async copyFrom<T>(
    this: Ref<this>,
    table: string,
    rows: Ref<T[]>,
  ): Promise<i64> throws PostgresError | IoError | AbortError | TypeError {
    let columns: string[] = [];
    for (const row of rows) {
      for (const name of members(JSON.stringify(row)).keys()) {
        if (!columns.includes(name)) columns.push(name);
      }
    }
    if (columns.length === 0) return 0;
    const sql =
      "COPY " +
      ident(table) +
      " (" +
      columns.map((c) => '"' + c.replaceAll('"', '""') + '"').join(", ") +
      ") FROM STDIN";
    let traced = __traceQuery("postgresql", sql.clone());
    const state = this.state.clone();
    const _permit = await state.gate.acquire();
    try {
      if (state.closed.load()) throw new IoError(CLOSED);
      let conn = await taken(state, this.config);
      const refused = await conn.copying(sql);
      if (refused !== null) {
        await returned(state, conn);
        throw refused;
      }
      let chunk: u8[] = [];
      for (const row of rows) {
        const fields = members(JSON.stringify(row));
        let line = "";
        for (let i: usize = 0; i < columns.length; i++) {
          if (i > 0) line += "\t";
          const raw = fields.get(columns[i]);
          line += raw === null ? "\\N" : copyField(raw);
        }
        putText(chunk, line + "\n");
        if (chunk.length >= 65536) {
          await conn.send(framed(100, chunk));
          chunk = [];
        }
      }
      if (chunk.length > 0) await conn.send(framed(100, chunk));
      const done: u8[] = [];
      await conn.send(framed(99, done));
      const result = await conn.replies();
      await returned(state, conn);
      if (result instanceof PostgresError) throw result;
      __traceDone(traced, null);
      return affected(result.tag);
    } catch (e) {
      __traceDone(traced, e.message);
      throw e;
    }
  }

  // The rows sql gives through COPY (sql) TO STDOUT in the text format, each read into a T by
  // column name as query reads rows, as the server streams them, so a large result is never held
  // whole. sql is described first for its columns' names and types, and takes no parameters, as
  // COPY doesn't. It holds one of the pool's connections until the loop ends; leaving early, as a
  // break out of 'for await' does, closes that connection.
  async *copyTo<T>(
    this: Ref<this>,
    sql: string,
  ): AsyncGenerator<T> throws PostgresError | RowError | IoError | AbortError {
    const state = this.state.clone();
    const _permit = await state.gate.acquire();
    if (state.closed.load()) throw new IoError(CLOSED);
    let conn = await taken(state, this.config);
    const shape = await conn.described(sql);
    if (shape instanceof PostgresError) {
      await returned(state, conn);
      throw shape;
    }
    const refused = await conn.copying("COPY (" + sql + ") TO STDOUT");
    if (refused !== null) {
      await returned(state, conn);
      throw refused;
    }
    let failed: PostgresError | null = null;
    while (true) {
      const m = await conn.next();
      if (m.kind === 100)
        yield rowAs<T>(shape, copyRow(m.body, shape.names.length));
      else if (m.kind === 99) break;
      else if (m.kind === 69) {
        failed = serverError(m.body);
        break;
      }
    }
    const done = await conn.replies();
    await returned(state, conn);
    const stopped = failed;
    if (stopped !== null) throw stopped;
    if (done instanceof PostgresError) throw done;
  }

  // A transaction on a connection of its own, begun now. It holds one of the pool's max
  // connections until it commits or rolls back.
  async begin(
    this: Ref<this>,
    options?: TransactionOptions,
  ): Promise<Transaction> throws PostgresError | IoError | AbortError {
    const txTimeoutMs = validateQueryTimeout(options?.timeoutMs, "timeoutMs");
    const hasStmtTimeout =
      options !== undefined && options.statementTimeoutMs !== undefined;
    const stmtTimeoutMs = validateQueryTimeout(
      options?.statementTimeoutMs,
      "statementTimeoutMs",
    );
    const hasLockTimeout =
      options !== undefined && options.lockTimeoutMs !== undefined;
    const lockTimeoutMs = validateQueryTimeout(
      options?.lockTimeoutMs,
      "lockTimeoutMs",
    );
    const state = this.state.clone();
    const permit = await state.gate.acquire();
    if (state.closed.load()) throw new IoError(CLOSED);
    let conn = await taken(state, this.config);
    const begun = await conn.simple("BEGIN");
    if (begun instanceof PostgresError) {
      await returned(state, conn);
      throw begun;
    }
    if (hasStmtTimeout || txTimeoutMs > 0) {
      const limit = hasStmtTimeout ? stmtTimeoutMs : txTimeoutMs;
      const setStmt = await conn.simple(
        "SET LOCAL statement_timeout = " + String(limit),
      );
      if (setStmt instanceof PostgresError) {
        await returned(state, conn);
        throw setStmt;
      }
    }
    if (hasLockTimeout) {
      const setLock = await conn.simple(
        "SET LOCAL lock_timeout = " + String(lockTimeoutMs),
      );
      if (setLock instanceof PostgresError) {
        await returned(state, conn);
        throw setLock;
      }
    }
    const deadline: i64 = txTimeoutMs > 0 ? Date.now() + txTimeoutMs : 0;
    return new Transaction(conn, permit, state, this.config.clone(), deadline);
  }

  // Runs fn while holding a Postgres session-level advisory lock derived from name.
  // Acquires a dedicated pooled connection outside any transaction, runs pg_advisory_lock($1)
  // (or pg_try_advisory_lock($1) when options.wait is false), and passes fn an AbortSignal
  // that aborts if the holding connection drops or options.signal aborts. Always runs
  // pg_advisory_unlock($1) in finally and discards the connection if unlock fails or the
  // connection was lost so a leaked session lock never poisons the pool.
  async withLock<T, E = never>(
    this: Ref<this>,
    name: string,
    fn: (signal: AbortSignal) => Promise<T> throws E,
    options: LockOptions = {},
  ): Promise<T> throws
    E | LockBusyError | PostgresError | IoError | AbortError | TypeError {
    const key = advisoryLockKey(name);
    const wait = options.wait !== false;
    const timeoutMs =
      options.timeoutMs !== undefined
        ? optionMillis(
            options.timeoutMs,
            "timeoutMs, how long waiting for an advisory lock may take",
          )
        : 0;
    if (options.signal !== undefined && options.signal.aborted) {
      throw new AbortError(options.signal.reason ?? "aborted");
    }
    const state = this.state.clone();
    const _permit = await state.gate.acquire();
    if (state.closed.load()) throw new IoError(CLOSED);
    let conn = await taken(state, this.config);
    const locked = await acquireAdvisoryLock(
      conn,
      this.config,
      state,
      key,
      wait,
      timeoutMs,
      options.signal,
    );
    if (locked === null) {
      throw new LockBusyError(
        "advisory lock '" + name + "' is already held",
        name,
      );
    }
    return await runUnderAdvisoryLock<T, E>(
      locked,
      state,
      key,
      fn,
      options.signal,
    );
  }

  // Non-blocking variant of withLock: acquires via pg_try_advisory_lock($1) and returns null
  // immediately if another session holds the lock.
  async tryWithLock<T, E = never>(
    this: Ref<this>,
    name: string,
    fn: (signal: AbortSignal) => Promise<T> throws E,
    options: LockOptions = {},
  ): Promise<T | null> throws
    E | PostgresError | IoError | AbortError | TypeError {
    const key = advisoryLockKey(name);
    const timeoutMs =
      options.timeoutMs !== undefined
        ? optionMillis(
            options.timeoutMs,
            "timeoutMs, how long waiting for an advisory lock may take",
          )
        : 0;
    if (options.signal !== undefined && options.signal.aborted) {
      throw new AbortError(options.signal.reason ?? "aborted");
    }
    const state = this.state.clone();
    const _permit = await state.gate.acquire();
    if (state.closed.load()) throw new IoError(CLOSED);
    let conn = await taken(state, this.config);
    const locked = await acquireAdvisoryLock(
      conn,
      this.config,
      state,
      key,
      false,
      timeoutMs,
      options.signal,
    );
    if (locked === null) return null;
    return await runUnderAdvisoryLock<T, E>(
      locked,
      state,
      key,
      fn,
      options.signal,
    );
  }
}

// Derives a deterministic 64-bit Postgres advisory lock key from a non-empty name
// using the first 8 bytes of SHA-256 in big-endian signed 64-bit order.
export function advisoryLockKey(name: string): i64 throws TypeError | IoError {
  if (name.length === 0)
    throw new TypeError("advisory lock name must not be empty");
  const none: u8[] = [];
  const hash = digest(0, none, new TextEncoder().encode(name), 0);
  return get64(hash, 0);
}

// Runs fn while holding a Postgres session-level advisory lock derived from name on a
// dedicated connection from pool. Session advisory locks are tied to the live TCP session:
// if the holder disconnects or crashes, Postgres releases the lock automatically, and fn's
// AbortSignal aborts as soon as the client observes the dropped connection.
export async function withLock<T, E = never>(
  pool: Ref<Pool>,
  name: string,
  fn: (signal: AbortSignal) => Promise<T> throws E,
  options: LockOptions = {},
): Promise<T> throws
  E | LockBusyError | PostgresError | IoError | AbortError | TypeError {
  return await pool.withLock<T, E>(name, fn, options);
}

// Non-blocking variant of withLock: tries pg_try_advisory_lock($1) and returns null if busy.
export async function tryWithLock<T, E = never>(
  pool: Ref<Pool>,
  name: string,
  fn: (signal: AbortSignal) => Promise<T> throws E,
  options: LockOptions = {},
): Promise<T | null> throws
  E | PostgresError | IoError | AbortError | TypeError {
  return await pool.tryWithLock<T, E>(name, fn, options);
}

function parsePgBool(outcome: Ref<Outcome>): boolean {
  if (outcome.rows.length === 0 || outcome.rows[0].length === 0) return false;
  const raw = outcome.rows[0][0].clone();
  if (raw === null) return false;
  const text = new TextDecoder().decode(raw);
  return text === "t" || text === "true" || text === "1";
}

type AcquireWatchFlag = {
  done: Atomic<boolean>;
  timedOut: Atomic<boolean>;
  cancelled: Atomic<boolean>;
};

async function watchLockAcquire(
  timeoutMs: i64,
  callerSignal: AbortSignal | null,
  host: string,
  port: i64,
  pid: i64,
  secret: i64,
  stop: AbortSignal,
  readAbort: AbortController,
  flag: shared<AcquireWatchFlag>,
): Promise<void> {
  const waitSignal =
    callerSignal !== null
      ? AbortSignal.any([stop.clone(), callerSignal.clone()])
      : stop.clone();
  if (timeoutMs > 0) {
    try {
      await sleep(timeoutMs, waitSignal);
    } catch (_e) {
      if (flag.done.load()) return;
      if (callerSignal !== null && callerSignal.aborted) {
        flag.cancelled.store(true);
        if (pid !== 0) await sendCancel(host, port, pid, secret);
        readAbort.abort(callerSignal.reason ?? "aborted");
        return;
      }
      return;
    }
    if (flag.done.load()) return;
    flag.timedOut.store(true);
    if (pid === 0) {
      readAbort.abort();
      return;
    }
    await sendCancel(host, port, pid, secret);
    if (flag.done.load()) return;
    try {
      await sleep(5000, stop);
    } catch (_e) {
      return;
    }
    if (!flag.done.load()) readAbort.abort();
  } else if (callerSignal !== null) {
    while (!flag.done.load() && !callerSignal.aborted && !stop.aborted) {
      try {
        await sleep(60000, waitSignal.clone());
      } catch (_e) {
        break;
      }
    }
    if (flag.done.load()) return;
    if (callerSignal.aborted) {
      flag.cancelled.store(true);
      if (pid !== 0) await sendCancel(host, port, pid, secret);
      readAbort.abort(callerSignal.reason ?? "aborted");
    }
  }
}

async function runLockAcquireQuery(
  conn: Mut<Conn>,
  config: Ref<Config>,
  sql: string,
  key: i64,
  timeoutMs: i64,
  callerSignal: Ref<AbortSignal | undefined>,
): Promise<Outcome | PostgresError> throws IoError | AbortError {
  const params: SqlValue[] = [key];
  if (timeoutMs <= 0 && callerSignal === undefined) {
    return await conn.run(sql, params);
  }
  const stop = new AbortController();
  const readAbort = new AbortController();
  conn.opening.push(readAbort.signal.clone());
  const flag = shared<AcquireWatchFlag>({
    done: new Atomic(false),
    timedOut: new Atomic(false),
    cancelled: new Atomic(false),
  });
  const watcher = spawn(
    watchLockAcquire(
      timeoutMs,
      callerSignal !== undefined ? callerSignal.clone() : null,
      config.host.clone(),
      config.port,
      conn.backendPid,
      conn.backendSecret,
      stop.signal.clone(),
      readAbort,
      flag.clone(),
    ),
  );
  try {
    const result = await conn.run(sql, params);
    flag.done.store(true);
    stop.abort();
    conn.opening.pop();
    await watcher;
    return result;
  } catch (e) {
    flag.done.store(true);
    stop.abort();
    conn.opening.pop();
    await watcher;
    if (e instanceof AbortError && flag.timedOut.load()) {
      let late = new IoError(
        "waiting for Postgres advisory lock exceeded " +
          String(timeoutMs) +
          "ms timeout",
      );
      late.code = "ETIMEDOUT";
      throw late;
    }
    throw e;
  }
}

type LockLostFlag = {
  lost: Atomic<boolean>;
};

async function acquireAdvisoryLock(
  conn: Conn,
  config: Ref<Config>,
  state: Ref<shared<Shared>>,
  key: i64,
  wait: boolean,
  timeoutMs: i64,
  callerSignal: Ref<AbortSignal | undefined>,
): Promise<Conn | null> throws PostgresError | IoError | AbortError {
  let c = conn;
  const sql = wait
    ? "SELECT pg_advisory_lock($1)"
    : "SELECT pg_try_advisory_lock($1) AS acquired";
  let result: Outcome | PostgresError;
  try {
    result = await runLockAcquireQuery(
      c,
      config,
      sql,
      key,
      timeoutMs,
      callerSignal,
    );
  } catch (e) {
    await c.terminate();
    throw e;
  }
  if (result instanceof PostgresError) {
    if (c.status === 73) {
      try {
        await returned(state, c);
      } catch (_e) {}
    } else {
      await c.terminate();
    }
    throw result;
  }
  if (!wait && !parsePgBool(result)) {
    await returned(state, c);
    return null;
  }
  return c;
}

// Watches the idle lock-holding connection while fn runs. EOF, I/O failure, or an
// unsolicited ErrorResponse (kind 69, such as pg_terminate_backend or server shutdown)
// marks the connection lost and aborts lockAbort so fn stops promptly.
async function monitorLockConn(
  stream: TcpStream,
  stop: AbortSignal,
  lockAbort: AbortController,
  flag: shared<LockLostFlag>,
): Promise<void> {
  let buf: u8[] = [];
  let start: i64 = 0;
  while (!stop.aborted) {
    let got: u8[];
    try {
      got = await stream.read(65536, stop.clone());
    } catch (e) {
      if (stop.aborted || e instanceof AbortError) return;
      flag.lost.store(true);
      lockAbort.abort("Postgres advisory lock connection lost: " + e.message);
      return;
    }
    if (got.length === 0) {
      if (stop.aborted) return;
      flag.lost.store(true);
      lockAbort.abort("Postgres advisory lock connection closed by server");
      return;
    }
    for (const b of got) buf.push(b);
    while ((buf.length as i64) - start >= 5) {
      const len = get32(buf, start + 1);
      if (len < 4) {
        flag.lost.store(true);
        lockAbort.abort(
          "Postgres advisory lock connection sent malformed data",
        );
        return;
      }
      if ((buf.length as i64) - start < 1 + len) break;
      const kind = buf[start as usize];
      start += 1 + len;
      if (kind === 69) {
        flag.lost.store(true);
        lockAbort.abort(
          "Postgres advisory lock connection terminated by server",
        );
        return;
      }
    }
    if (start > 0) {
      buf.splice(0, start);
      start = 0;
    }
  }
}

async function releaseAdvisoryLockConn(
  conn: Conn,
  state: Ref<shared<Shared>>,
  key: i64,
  lost: boolean,
): Promise<void> {
  let c = conn;
  if (lost) {
    await c.terminate();
    return;
  }
  let unlocked = false;
  try {
    const params: SqlValue[] = [key];
    const res = await c.run("SELECT pg_advisory_unlock($1)", params);
    if (!(res instanceof PostgresError)) {
      unlocked = true;
    }
  } catch (_e) {
    unlocked = false;
  }
  if (unlocked && c.status === 73) {
    try {
      await returned(state, c);
    } catch (_e) {}
  } else {
    await c.terminate();
  }
}

async function runUnderAdvisoryLock<T, E = never>(
  conn: Conn,
  state: Ref<shared<Shared>>,
  key: i64,
  fn: (signal: AbortSignal) => Promise<T> throws E,
  callerSignal: Ref<AbortSignal | undefined>,
): Promise<T> throws E {
  const stopMonitor = new AbortController();
  const lockAbort = new AbortController();
  const lockSignal = lockAbort.signal.clone();
  const flag = shared<LockLostFlag>({ lost: new Atomic(false) });
  const monitor = spawn(
    monitorLockConn(
      conn.stream.clone(),
      stopMonitor.signal.clone(),
      lockAbort,
      flag.clone(),
    ),
  );
  const fnSignal =
    callerSignal !== undefined
      ? AbortSignal.any([lockSignal, callerSignal.clone()])
      : lockSignal;
  try {
    const value = await fn(fnSignal);
    stopMonitor.abort();
    await monitor;
    await releaseAdvisoryLockConn(conn, state, key, flag.lost.load());
    return value;
  } catch (e) {
    stopMonitor.abort();
    await monitor;
    await releaseAdvisoryLockConn(conn, state, key, flag.lost.load());
    throw e;
  }
}

const CLOSED = "the pool is closed; connect a new one with Pool.connect";

// What Pool.listen yields: the channel, the payload sent with it, and the sending backend's process id.
export type Notification = { channel: string; payload: string; processId: i64 };

// A connection of its own, listening on channel.
async function listening(
  config: Ref<Config>,
  channel: string,
): Promise<Conn> throws PostgresError | IoError | AbortError {
  let conn = await Conn.open(config);
  const answer = await conn.simple(
    'LISTEN "' + channel.replaceAll('"', '""') + '"',
  );
  if (answer instanceof PostgresError) throw answer;
  conn.listening = true;
  return conn;
}

// A listening connection opened again after one broke, tried with a backoff from 100 ms to 5 s for
// a minute, a server still starting up included; null once the pool is closed or signal aborts.
async function relistened(
  config: Ref<Config>,
  state: Ref<shared<Shared>>,
  channel: string,
  signal: AbortSignal | null = null,
): Promise<Conn | null> throws PostgresError | IoError | AbortError {
  const until = Date.now() + 60000;
  let wait: i64 = 100;
  while (true) {
    if (state.closed.load()) return null;
    if (signal !== null && signal.aborted) return null;
    try {
      if (signal !== null) await sleep(wait, signal.clone());
      else await sleep(wait);
    } catch (e) {
      if (e instanceof AbortError && signal !== null && signal.aborted)
        return null;
      throw e;
    }
    wait = wait * 2 > 5000 ? 5000 : wait * 2;
    try {
      return await listening(config, channel);
    } catch (e) {
      if (e instanceof AbortError && signal !== null && signal.aborted)
        return null;
      if (e instanceof AbortError || Date.now() >= until) throw e;
    }
  }
}

// A NotificationResponse's body as what it notifies.
function notification(body: Ref<u8[]>): Notification throws IoError {
  wellFormed(body.length >= 4);
  const [channel, at] = getCString(body, 4);
  const [payload, _] = getCString(body, at);
  return { channel: channel, payload: payload, processId: get32(body, 0) };
}

// An idle connection of the pool's, or a new one; one idle longer than idle_timeout is ended
// rather than used.
async function taken(
  state: Ref<shared<Shared>>,
  config: Ref<Config>,
): Promise<Conn> throws PostgresError | IoError | AbortError {
  while (true) {
    const idle = state.idle.update((cs) => cs.pop());
    if (idle === null) return await Conn.open(config);
    if (
      config.idleTimeout > 0 &&
      Date.now() - idle.idleSince > config.idleTimeout * 1000
    )
      await idle.terminate();
    else return idle;
  }
}

// A connection whose server answered goes back among the idle ones once it is idle again: a
// transaction left open, or failed, is rolled back, since the pool's next statement may run on
// another connection.
async function returned(
  state: Ref<shared<Shared>>,
  conn: Conn,
): Promise<void> throws IoError | AbortError {
  let c = conn;
  if (c.status !== 73) await c.rollback();
  if (c.status !== 73) return;
  c.idleSince = Date.now();
  state.idle.update((cs) => cs.push(c));
  // A pool closed while this ran may have drained before the connection came back.
  if (state.closed.load()) await drain(state);
}

// A savepoint's name, which goes into the SQL as it is, so only an identifier's letters are taken.
function savepointName(name: string): string throws TypeError {
  if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(name))
    throw new TypeError(
      "a savepoint's name is letters, digits and underscores, not starting with a digit, so '" +
        name +
        "' can't be one",
    );
  return name;
}

// Statements on one connection inside a transaction Pool.begin began, until commit or rollback,
// after which a call throws. 'await using' one rolls it back at the end of its scope unless it
// was committed; one dropped unfinished closes its connection, which ends the transaction on the
// server without committing it.
export class Transaction {
  private conn: Conn[];
  private permit: Permit[];
  private state: shared<Shared>;
  private config: Config;
  private deadline: i64;

  constructor(
    conn: Conn,
    permit: Permit,
    state: shared<Shared>,
    config: Config,
    deadline: i64 = 0,
  ) {
    this.conn = [conn];
    this.permit = [permit];
    this.state = state;
    this.config = config;
    this.deadline = deadline;
  }

  // The rows sql gives, each read by column name into a T.
  async query<T>(
    this: Mut<this>,
    sql: string,
    params: SqlValue[] = [],
    options?: QueryOptions,
  ): Promise<T[]> throws PostgresError | RowError | IoError | AbortError {
    const outcome = await this.exchange(sql, params, false, options);
    return rowsAs<T>(outcome);
  }

  // The first row sql gives as a T, or null when it gives none.
  async queryOne<T>(
    this: Mut<this>,
    sql: string,
    params: SqlValue[] = [],
    options?: QueryOptions,
  ): Promise<T | null> throws PostgresError | RowError | IoError | AbortError {
    let rows = await this.query<T>(sql, params, options);
    let first = rows.splice(0, 1);
    return first.pop();
  }

  // How many rows sql inserted, updated, deleted or gave.
  async execute(
    this: Mut<this>,
    sql: string,
    params: SqlValue[] = [],
    options?: QueryOptions,
  ): Promise<i64> throws PostgresError | IoError | AbortError {
    const outcome = await this.exchange(sql, params, false, options);
    return affected(outcome.tag);
  }

  // Runs every statement in sql in order, stopping at the first that fails.
  async exec(
    this: Mut<this>,
    sql: string,
    options?: QueryOptions,
  ): Promise<void> throws PostgresError | IoError | AbortError {
    const none: SqlValue[] = [];
    await this.exchange(sql, none, true, options);
  }

  // Marks a point rollbackTo can undo the transaction back to, keeping what came before it.
  async savepoint(
    this: Mut<this>,
    name: string,
  ): Promise<void> throws PostgresError | IoError | AbortError | TypeError {
    await this.exec("SAVEPOINT " + savepointName(name));
  }

  // Undoes what ran since the savepoint, which stays, and ends a failure since then, so the
  // transaction can go on.
  async rollbackTo(
    this: Mut<this>,
    name: string,
  ): Promise<void> throws PostgresError | IoError | AbortError | TypeError {
    await this.exec("ROLLBACK TO SAVEPOINT " + savepointName(name));
  }

  // Forgets a savepoint and those after it, keeping what ran since.
  async release(
    this: Mut<this>,
    name: string,
  ): Promise<void> throws PostgresError | IoError | AbortError | TypeError {
    await this.exec("RELEASE SAVEPOINT " + savepointName(name));
  }

  // Makes what the transaction did last. A transaction a failed statement left failed can't
  // commit: the server rolls it back instead, and this throws.
  async commit(
    this: Mut<this>,
  ): Promise<void> throws PostgresError | IoError | AbortError {
    const outcome = await this.finish("COMMIT");
    if (outcome.tag === "ROLLBACK")
      throw new PostgresError(
        "the transaction was rolled back rather than committed, as a statement in it failed",
        "25P02",
        null,
        "ERROR",
      );
  }

  // Undoes everything the transaction did.
  async rollback(
    this: Mut<this>,
  ): Promise<void> throws PostgresError | IoError | AbortError {
    await this.finish("ROLLBACK");
  }

  // What 'await using' a transaction awaits at the end of its scope: a rollback, unless it ended.
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {
    if (this.conn.length === 0) return;
    try {
      await this.rollback();
    } catch (_e) {}
  }

  private async exchange(
    this: Mut<this>,
    sql: string,
    params: Ref<SqlValue[]>,
    simple: boolean,
    options?: QueryOptions,
  ): Promise<Outcome> throws PostgresError | IoError | AbortError {
    let timeoutMs = validateQueryTimeout(options?.timeoutMs, "timeoutMs");
    if (this.deadline > 0) {
      const remaining = this.deadline - Date.now();
      if (remaining <= 0) {
        throw new PostgresError(
          "canceling statement due to statement timeout",
          "57014",
          null,
          "ERROR",
        );
      }
      if (timeoutMs <= 0 || remaining < timeoutMs) timeoutMs = remaining;
    }
    let conn = this.conn.pop();
    if (conn === null) throw new IoError(ENDED);
    const permit = this.permit.pop();
    let traced = __traceQuery("postgresql", sql.clone());
    const startedAt = Date.now();
    let result: Outcome | PostgresError;
    try {
      result = await runTimed(
        conn,
        this.config,
        sql,
        params,
        simple,
        timeoutMs,
      );
    } catch (e) {
      logSlowQuery(this.config, sql, startedAt, 0);
      __traceDone(traced, e.message);
      throw e;
    }
    this.conn.push(conn);
    if (permit !== null) this.permit.push(permit);
    if (result instanceof PostgresError) {
      logSlowQuery(this.config, sql, startedAt, 0);
      __traceDone(traced, result.message);
      throw result;
    }
    const count: i64 =
      result.rows.length > 0
        ? (result.rows.length as i64)
        : affected(result.tag);
    logSlowQuery(this.config, sql, startedAt, count);
    __traceDone(traced, null);
    return result;
  }

  // Ends the transaction with sql, giving the connection back to the pool, then the pool's place.
  private async finish(
    this: Mut<this>,
    sql: string,
  ): Promise<Outcome> throws PostgresError | IoError | AbortError {
    let conn = this.conn.pop();
    if (conn === null) throw new IoError(ENDED);
    const _permit = this.permit.pop();
    let traced = __traceQuery("postgresql", sql.clone());
    let result: Outcome | PostgresError;
    try {
      result = await conn.simple(sql);
      await returned(this.state, conn);
    } catch (e) {
      __traceDone(traced, e.message);
      throw e;
    }
    if (result instanceof PostgresError) {
      __traceDone(traced, result.message);
      throw result;
    }
    __traceDone(traced, null);
    return result;
  }
}

const ENDED = "the transaction has ended; begin another with Pool.begin";

const PG_SCHEMA =
  "CREATE TABLE IF NOT EXISTS fish_jobs (id BIGSERIAL PRIMARY KEY, queue TEXT NOT NULL, payload TEXT NOT NULL, state TEXT NOT NULL DEFAULT 'ready', attempts BIGINT NOT NULL DEFAULT 0, max_attempts BIGINT NOT NULL, run_at TIMESTAMPTZ NOT NULL, claim TEXT, last_error TEXT, priority BIGINT NOT NULL DEFAULT 0, unique_key TEXT, cron TEXT, tz TEXT, repeat_key TEXT);\nALTER TABLE fish_jobs ADD COLUMN IF NOT EXISTS claim TEXT;\nALTER TABLE fish_jobs ADD COLUMN IF NOT EXISTS priority BIGINT NOT NULL DEFAULT 0;\nALTER TABLE fish_jobs ADD COLUMN IF NOT EXISTS unique_key TEXT;\nALTER TABLE fish_jobs ADD COLUMN IF NOT EXISTS cron TEXT;\nALTER TABLE fish_jobs ADD COLUMN IF NOT EXISTS tz TEXT;\nALTER TABLE fish_jobs ADD COLUMN IF NOT EXISTS repeat_key TEXT;\nCREATE INDEX IF NOT EXISTS fish_jobs_due ON fish_jobs (queue, run_at) WHERE state = 'ready';\nCREATE INDEX IF NOT EXISTS fish_jobs_priority_due ON fish_jobs (queue, priority DESC, run_at, id) WHERE state = 'ready';\nCREATE UNIQUE INDEX IF NOT EXISTS fish_jobs_unique_active ON fish_jobs (queue, unique_key) WHERE state = 'ready' AND unique_key IS NOT NULL";

const PG_LAPSED =
  "UPDATE fish_jobs SET state = 'dead', claim = NULL, last_error = '" +
  __LEASE_LAPSED +
  "' WHERE queue = $1 AND state = 'ready' AND attempts >= max_attempts AND run_at <= now()";

// The claim: one statement, so it commits alone, and SKIP LOCKED lets workers racing for the
// highest-priority oldest job each take a different one rather than wait on each other.
const PG_CLAIM =
  'UPDATE fish_jobs SET attempts = attempts + 1, run_at = now() + make_interval(secs => $2::bigint / 1000.0), claim = $3 WHERE id = (SELECT id FROM fish_jobs WHERE queue = $1 AND state = \'ready\' AND attempts < max_attempts AND run_at <= now() ORDER BY priority DESC, run_at, id LIMIT 1 FOR UPDATE SKIP LOCKED) RETURNING id, queue, payload, attempts, max_attempts AS "maxAttempts", priority, unique_key AS "uniqueKey", cron, tz, repeat_key AS "repeatKey"';

const PG_ENQUEUE_DELAY =
  "INSERT INTO fish_jobs (queue, payload, max_attempts, run_at, priority, unique_key, cron, tz, repeat_key) VALUES ($1, $2, $3, now() + make_interval(secs => $4::bigint / 1000.0), $5, $6, $7, $8, $9) ON CONFLICT (queue, unique_key) WHERE state = 'ready' AND unique_key IS NOT NULL DO NOTHING RETURNING id";

const PG_ENQUEUE_AT =
  "INSERT INTO fish_jobs (queue, payload, max_attempts, run_at, priority, unique_key, cron, tz, repeat_key) VALUES ($1, $2, $3, to_timestamp($4::double precision / 1000.0), $5, $6, $7, $8, $9) ON CONFLICT (queue, unique_key) WHERE state = 'ready' AND unique_key IS NOT NULL DO NOTHING RETURNING id";

const PG_FIND_UNIQUE =
  "SELECT id FROM fish_jobs WHERE queue = $1 AND unique_key = $2 AND state = 'ready' LIMIT 1";

type PgPreparedJob = {
  sql: string;
  params: SqlValue[];
  uniqueKey: string | null;
};

type PgClaimedRow = {
  id: i64;
  queue: string;
  payload: string;
  attempts: i64;
  maxAttempts: i64;
  priority: i64;
  uniqueKey: string | null;
  cron: string | null;
  tz: string | null;
  repeatKey: string | null;
};

function preparePgJob(
  queue: Ref<string>,
  payload: Ref<string>,
  options: Ref<EnqueueOptions>,
): PgPreparedJob throws TypeError {
  const o: JobSettings = __jobSettings(options);
  let sql = PG_ENQUEUE_DELAY;
  let timeParam: i64 = o.delay;
  let uniqueKey = o.uniqueKey;
  let repeatKey = o.repeatKey;
  if (o.cron !== null) {
    const baseMs = Date.now() + o.delay;
    const tzStr = o.tz ?? "utc";
    const slotMs = __nextCronSlot(o.cron, baseMs, tzStr.clone());
    const rk = __resolvedRepeatKey(
      o.cron,
      tzStr,
      payload,
      repeatKey,
      uniqueKey,
    );
    uniqueKey = __repeatSlotKey(rk, slotMs);
    repeatKey = rk;
    sql = PG_ENQUEUE_AT;
    timeParam = slotMs;
  }
  const params: SqlValue[] = [
    queue.clone(),
    payload.clone(),
    o.maxAttempts,
    timeParam,
    o.priority,
    uniqueKey === null ? null : uniqueKey.clone(),
    o.cron === null ? null : o.cron.clone(),
    o.tz === null ? null : o.tz.clone(),
    repeatKey === null ? null : repeatKey.clone(),
  ];
  return { sql, params, uniqueKey };
}

// Options for PostgresQueue.enqueue: the shared delay, maxAttempts, priority, uniqueKey, and
// repeating cron fields, plus an optional open Transaction to insert the job inside.
export type PostgresEnqueueOptions =
  | EnqueueOptions
  | {
      delay?: i64;
      maxAttempts?: i64;
      priority?: i64;
      uniqueKey?: string;
      cron?: string;
      tz?: string;
      repeatKey?: string;
      tx: Mut<Transaction>;
    };

// A queue of jobs in the Postgres table fish_jobs. Workers on any number of pools and machines
// may claim from it at once; each due job goes to one of them.
export class PostgresQueue {
  private pool: Pool;
  private options: QueueSettings;

  private constructor(pool: Pool, options: QueueSettings) {
    this.pool = pool;
    this.options = options;
  }

  // The queue in pool's database, making fish_jobs when it is missing and upgrading older schemas
  // in place.
  static async open(
    pool: Pool,
    options: QueueOptions = {},
  ): Promise<PostgresQueue> throws
    PostgresError | IoError | AbortError | TypeError {
    const s = __queueSettings(options);
    await pool.exec(PG_SCHEMA);
    return new PostgresQueue(pool, s);
  }

  // Another handle on the same pool and queue settings.
  clone(this: Ref<this>): PostgresQueue {
    return new PostgresQueue(this.pool.clone(), this.options.clone());
  }

  // Adds a job to queue and gives its id. When options includes an open tx, inserts the job on
  // that transaction so it commits or rolls back with whatever else tx wrote. When uniqueKey
  // matches an active (waiting or running) job in the same queue, skips inserting a duplicate and
  // returns that active job's id.
  async enqueue(
    this: Ref<this>,
    queue: string,
    payload: string,
    options: PostgresEnqueueOptions = {},
  ): Promise<i64> throws
    PostgresError | RowError | IoError | AbortError | TypeError {
    if ("tx" in options) {
      const base: EnqueueOptions = {
        delay: options.delay,
        maxAttempts: options.maxAttempts,
        priority: options.priority,
        uniqueKey: options.uniqueKey,
        cron: options.cron,
        tz: options.tz,
        repeatKey: options.repeatKey,
      };
      return await this.enqueueIn(options.tx, queue, payload, base);
    }
    const prepared = preparePgJob(queue, payload, options);
    for (let attempt: i64 = 0; attempt < 3; attempt++) {
      const row = await this.pool.queryOne<{ id: i64 }>(
        prepared.sql.clone(),
        prepared.params.clone(),
      );
      if (row !== null) return row.id;
      if (prepared.uniqueKey !== null) {
        const existing = await this.pool.queryOne<{ id: i64 }>(PG_FIND_UNIQUE, [
          queue.clone(),
          prepared.uniqueKey.clone(),
        ]);
        if (existing !== null) return existing.id;
      }
    }
    throw new PostgresError(
      "failed to enqueue unique job after retries",
      "23505",
      null,
      "ERROR",
    );
  }

  // Adds a job to queue as part of tx, a transaction of the queue's database, and gives its id: the
  // job is there to claim once tx commits, with whatever else tx wrote, and never if it doesn't.
  async enqueueIn(
    this: Ref<this>,
    tx: Mut<Transaction>,
    queue: string,
    payload: string,
    options: EnqueueOptions = {},
  ): Promise<i64> throws
    PostgresError | RowError | IoError | AbortError | TypeError {
    const prepared = preparePgJob(queue, payload, options);
    for (let attempt: i64 = 0; attempt < 3; attempt++) {
      const row = await tx.queryOne<{ id: i64 }>(
        prepared.sql.clone(),
        prepared.params.clone(),
      );
      if (row !== null) return row.id;
      if (prepared.uniqueKey !== null) {
        const existing = await tx.queryOne<{ id: i64 }>(PG_FIND_UNIQUE, [
          queue.clone(),
          prepared.uniqueKey.clone(),
        ]);
        if (existing !== null) return existing.id;
      }
    }
    throw new PostgresError(
      "failed to enqueue unique job after retries",
      "23505",
      null,
      "ERROR",
    );
  }

  // Schedules a repeating job on a five-field cron expression. Guarantees at-most-once enqueue
  // per scheduled slot across concurrent callers or replicas.
  async repeat(
    this: Ref<this>,
    queue: string,
    payload: string,
    cron: string,
    options: RepeatOptions = {},
  ): Promise<i64> throws
    PostgresError | RowError | IoError | AbortError | TypeError {
    const opts: EnqueueOptions = {
      maxAttempts: options.maxAttempts,
      priority: options.priority,
      tz: options.tz,
      repeatKey: options.repeatKey,
      uniqueKey: options.uniqueKey,
      cron,
    };
    return await this.enqueue(queue, payload, opts);
  }

  // Removes pending (unclaimed) scheduled slots for a repeating job identified by repeatKey.
  async unrepeat(
    this: Ref<this>,
    queue: string,
    repeatKey: string,
  ): Promise<i64> throws PostgresError | IoError | AbortError {
    return await this.pool.execute(
      "DELETE FROM fish_jobs WHERE queue = $1 AND repeat_key = $2 AND state = 'ready' AND claim IS NULL",
      [queue, repeatKey],
    );
  }

  // The highest-priority, oldest due job of queue, claimed for the queue's lease, or null when
  // none is due. For a repeating job on its first attempt, automatically schedules the next future
  // cron slot with at-most-once deduplication.
  async claim(
    this: Ref<this>,
    queue: string,
  ): Promise<Job | null> throws
    PostgresError | RowError | IoError | AbortError {
    const now = Date.now();
    await this.pool.execute(PG_LAPSED, [queue.clone()]);
    const row = await this.pool.queryOne<PgClaimedRow>(PG_CLAIM, [
      queue,
      this.options.lease,
      __claimToken(),
    ]);
    if (row === null) return null;
    if (row.attempts === 1 && row.cron !== null && row.repeatKey !== null) {
      try {
        const tzOpt = row.tz === null ? undefined : row.tz.clone();
        let nextSlot = __nextCronSlot(row.cron, now, tzOpt);
        let nextUniqueKey = __repeatSlotKey(row.repeatKey, nextSlot);
        if (row.uniqueKey !== null && nextUniqueKey === row.uniqueKey) {
          const tzOpt2 = row.tz === null ? undefined : row.tz.clone();
          nextSlot = __nextCronSlot(row.cron, nextSlot, tzOpt2);
          nextUniqueKey = __repeatSlotKey(row.repeatKey, nextSlot);
        }
        await this.pool.queryOne<{ id: i64 }>(PG_ENQUEUE_AT, [
          row.queue.clone(),
          row.payload.clone(),
          row.maxAttempts,
          nextSlot,
          row.priority,
          nextUniqueKey,
          row.cron.clone(),
          row.tz === null ? null : row.tz.clone(),
          row.repeatKey.clone(),
        ]);
      } catch (_e) {
        // Ignore invalid stored cron or transient conflict so claim still returns the claimed job.
      }
    }
    return {
      id: row.id,
      queue: row.queue,
      payload: row.payload,
      attempts: row.attempts,
      maxAttempts: row.maxAttempts,
    };
  }

  // Ends a job that ran. False when its lease ran out and another worker claimed it again.
  async complete(
    this: Ref<this>,
    job: Ref<Job>,
  ): Promise<boolean> throws PostgresError | IoError | AbortError {
    const deleted = await this.pool.execute(
      "DELETE FROM fish_jobs WHERE id = $1 AND attempts = $2 AND state = 'ready'",
      [job.id, job.attempts],
    );
    return deleted > 0;
  }

  // Retries a job that failed after the backoff, or once it has used its attempts moves it to the
  // dead letters, keeping error. False when its lease ran out and another worker claimed it again.
  async fail(
    this: Ref<this>,
    job: Ref<Job>,
    error: string,
  ): Promise<boolean> throws PostgresError | IoError | AbortError {
    if (job.attempts >= job.maxAttempts) {
      const buried = await this.pool.execute(
        "UPDATE fish_jobs SET state = 'dead', claim = NULL, last_error = $3 WHERE id = $1 AND attempts = $2 AND state = 'ready'",
        [job.id, job.attempts, error],
      );
      return buried > 0;
    }
    const delay = __retryDelay(this.options.backoff, job.attempts);
    const rescheduled = await this.pool.execute(
      "UPDATE fish_jobs SET run_at = now() + make_interval(secs => $3::bigint / 1000.0), claim = NULL, last_error = $4 WHERE id = $1 AND attempts = $2 AND state = 'ready'",
      [job.id, job.attempts, delay, error],
    );
    return rescheduled > 0;
  }

  // queue's dead letters, oldest first.
  async dead(
    this: Ref<this>,
    queue: string,
  ): Promise<DeadJob[]> throws PostgresError | RowError | IoError | AbortError {
    return await this.pool.query<DeadJob>(
      "SELECT id, queue, payload, attempts, coalesce(last_error, '') AS error FROM fish_jobs WHERE queue = $1 AND state = 'dead' ORDER BY id",
      [queue],
    );
  }

  // Puts a dead letter (including a lapsed last-attempt lease) back in its queue, due now with
  // its attempts reset. When queue is given, refuses to retry a job in another queue.
  async retry(
    this: Ref<this>,
    id: i64,
    queue?: string,
  ): Promise<boolean> throws PostgresError | IoError | AbortError {
    if (queue !== undefined && queue.length > 0) {
      const revived = await this.pool.execute(
        "UPDATE fish_jobs SET state = 'ready', attempts = 0, run_at = now(), claim = NULL, last_error = NULL WHERE id = $1 AND queue = $2 AND (state = 'dead' OR (state = 'ready' AND attempts >= max_attempts AND run_at <= now()))",
        [id, queue],
      );
      return revived > 0;
    }
    const revived = await this.pool.execute(
      "UPDATE fish_jobs SET state = 'ready', attempts = 0, run_at = now(), claim = NULL, last_error = NULL WHERE id = $1 AND (state = 'dead' OR (state = 'ready' AND attempts >= max_attempts AND run_at <= now()))",
      [id],
    );
    return revived > 0;
  }

  // Lists waiting, running, and dead jobs (optionally filtered to one queue), oldest first,
  // bounded by limit (default 200, max 1000).
  async listJobs(
    this: Ref<this>,
    queue?: string,
    limit?: i64,
  ): Promise<JobSummary[] | Error> {
    try {
      const cap = __clampListLimit(limit);
      const baseSql =
        "SELECT id, queue, payload, CASE WHEN state = 'dead' OR (state = 'ready' AND attempts >= max_attempts AND run_at <= now()) THEN 'dead' WHEN state = 'ready' AND claim IS NOT NULL AND run_at > now() THEN 'running' ELSE 'waiting' END AS state, attempts, max_attempts AS \"maxAttempts\", (EXTRACT(EPOCH FROM run_at) * 1000)::bigint AS \"runAt\", coalesce(last_error, '') AS \"lastError\" FROM fish_jobs";
      let rows: __RawJobRow[] = [];
      if (queue !== undefined && queue.length > 0) {
        rows = await this.pool.query<__RawJobRow>(
          baseSql + " WHERE queue = $1 ORDER BY id LIMIT $2",
          [queue, cap],
        );
      } else {
        rows = await this.pool.query<__RawJobRow>(
          baseSql + " ORDER BY id LIMIT $1",
          [cap],
        );
      }
      let out: JobSummary[] = [];
      for (const r of rows) {
        out.push({
          id: r.id,
          queue: r.queue.clone(),
          payload: r.payload.clone(),
          state: __jobState(r.state),
          attempts: r.attempts,
          maxAttempts: r.maxAttempts,
          runAt: r.runAt,
          lastError: r.lastError.clone(),
        });
      }
      return out;
    } catch (e) {
      return new Error(e.message);
    }
  }

  // Retries a dead job by id through this queue's own retry method, optionally scoped to queue.
  async retryJob(
    this: Ref<this>,
    id: i64,
    queue?: string,
  ): Promise<boolean | Error> {
    try {
      return await this.retry(id, queue);
    } catch (e) {
      return new Error(e.message);
    }
  }
}

// What a committed change did to a row.
export type ChangeKind = "insert" | "update" | "delete" | "truncate";

// One row's change from logical replication. row<T>() reads the row as it is after an insert or
// update, or the key, or whole row with REPLICA IDENTITY FULL, a delete removed; old<T>() the row
// before an update, when the table's replica identity sends it. A truncate has no row.
// Columns are read by name as query<T> reads them; a TOASTed value an update left unchanged isn't
// sent, so it is missing from the row.
export class RowChange {
  readonly kind: ChangeKind;
  readonly schema: string;
  readonly table: string;
  private after: string;
  private before: string;

  constructor(
    kind: ChangeKind,
    schema: string,
    table: string,
    after: string,
    before: string,
  ) {
    this.kind = kind;
    this.schema = schema;
    this.table = table;
    this.after = after;
    this.before = before;
  }

  row<T>(this: Ref<this>): T throws RowError {
    const json = this.after !== "" ? this.after : this.before;
    if (json === "")
      throw new RowError(
        `a ${this.kind} of ${this.schema}.${this.table} carries no row`,
      );
    try {
      return JSON.parse<T>(json);
    } catch (e) {
      throw new RowError(
        `the ${this.kind} of ${this.schema}.${this.table} can't be read as the row type: ${e.message}`,
      );
    }
  }

  old<T>(this: Ref<this>): T | null throws RowError {
    if (this.before === "" || this.after === "") return null;
    try {
      return JSON.parse<T>(this.before);
    } catch (e) {
      throw new RowError(
        `the old row of ${this.schema}.${this.table} can't be read as the row type: ${e.message}`,
      );
    }
  }
}

// One committed transaction's changes, in commit order. lsn is where it ended, as Postgres writes
// one (`0/16B3748`); ack(lsn) tells the slot it's handled.
export type CommittedChanges = {
  lsn: string;
  xid: i64;
  committedAt: Date;
  changes: RowChange[];
};

// A replication slot's settings: the publication it reads, made FOR ALL TABLES or for tables when
// missing (named after the slot when not given).
export type ReplicationOptions = { publication?: string; tables?: string[] };

type Relation = {
  schema: string;
  table: string;
  names: string[];
  types: i64[];
};

function get64(bytes: Ref<u8[]>, at: i64): i64 {
  return (get32(bytes, at) << 32) | (get32(bytes, at + 4) & 4294967295);
}

function put64(out: Mut<u8[]>, n: i64) {
  put32(out, n >> 32);
  put32(out, n & 4294967295);
}

function lsnText(lsn: i64): string {
  return `${((lsn >> 32) & 4294967295).toString(16).toUpperCase()}/${(lsn & 4294967295).toString(16).toUpperCase()}`;
}

function lsnOf(text: string): i64 throws TypeError {
  const m = /^([0-9A-Fa-f]{1,8})\/([0-9A-Fa-f]{1,8})$/.exec(text);
  if (m === null)
    throw new TypeError(`'${text}' isn't an LSN, which reads like 0/16B3748`);
  return ((parseInt(m[1]!, 16) ?? 0) << 32) | (parseInt(m[2]!, 16) ?? 0);
}

// A name as an SQL identifier, each dot-separated part quoted.
function ident(name: string): string {
  return name
    .split(".")
    .map((part) => '"' + part.replaceAll('"', '""') + '"')
    .join(".");
}

// Microseconds since 2000-01-01, Postgres's epoch, for a standby status update.
function pgNow(): i64 {
  return (Date.now() - 946684800000) * 1000;
}

// pgoutput's TupleData from at, as a row's JSON by the relation's column names and types, and where
// it ends.
function tupleJson(
  body: Ref<u8[]>,
  at: i64,
  rel: Ref<Relation>,
): [string, i64] throws IoError {
  const size = body.length as i64;
  wellFormed(at + 2 <= size);
  const count = get16(body, at);
  let p = at + 2;
  let json = "{";
  let first = true;
  for (let i: i64 = 0; i < count; i++) {
    wellFormed(p < size && i < (rel.names.length as i64));
    const kind = body[p as usize];
    p += 1;
    let value: u8[] | null = null;
    if (kind === 117) continue;
    if (kind === 116) {
      wellFormed(p + 4 <= size);
      const length = get32(body, p);
      wellFormed(length >= 0 && p + 4 + length <= size);
      value = body.slice(p + 4, p + 4 + length);
      p += 4 + length;
    } else wellFormed(kind === 110);
    if (!first) json += ",";
    first = false;
    json +=
      JSON.stringify(rel.names[i as usize]) +
      ":" +
      columnJson(rel.types[i as usize], value);
  }
  return [json + "}", p];
}

// Committed row changes from a logical replication slot, decoded from pgoutput. connect makes the
// publication and the slot when they're missing, and streams from where the slot was last acked,
// so a restart resends what wasn't. The server needs wal_level = logical, and the user the
// REPLICATION attribute.
export class Replication {
  private conn: Conn;
  private relations: Map<i64, Relation> = new Map();
  private acked: i64 = 0;
  // The transaction being read. It outlives a call to next cancelled part way, as one that loses a
  // race is, so the next call goes on from there.
  private xid: i64 = 0;
  private changes: RowChange[] = [];
  // Set once a message couldn't be read, since the transaction would come back without it.
  private broken: boolean = false;
  readonly slot: string;
  readonly publication: string;

  private constructor(conn: Conn, slot: string, publication: string) {
    this.conn = conn;
    this.slot = slot;
    this.publication = publication;
  }

  static async connect(
    url: string,
    slot: string,
    options: ReplicationOptions = {},
  ): Promise<Replication> throws
    PostgresError | IoError | AbortError | TypeError {
    if (!/^[a-z0-9_]{1,63}$/.test(slot))
      throw new TypeError(
        `a replication slot's name is 1 to 63 lowercase letters, digits and underscores, not '${slot}'`,
      );
    let c = await config(url);
    c.replication = true;
    let conn = await Conn.open(c);
    const publication = options.publication ?? slot;
    const tables: string[] =
      options.tables !== undefined ? options.tables.clone() : [];
    const target =
      tables.length === 0
        ? "ALL TABLES"
        : "TABLE " + tables.map((t) => ident(t)).join(", ");
    const literal = "'" + publication.replaceAll("'", "''") + "'";
    const made = await conn.simple(
      `DO $fish$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_publication WHERE pubname = ${literal}) THEN CREATE PUBLICATION ${ident(publication)} FOR ${target}; END IF; END $fish$`,
    );
    if (made instanceof PostgresError) throw made;
    const created = await conn.simple(
      `CREATE_REPLICATION_SLOT ${slot} LOGICAL pgoutput`,
    );
    if (created instanceof PostgresError && created.code !== "42710")
      throw created;
    const started = await Replication.start(conn, slot, publication);
    if (started !== null) throw started;
    return new Replication(conn, slot, publication);
  }

  // Starts streaming: the server answers with CopyBothResponse, or an error and ReadyForQuery.
  private static async start(
    conn: Mut<Conn>,
    slot: string,
    publication: string,
  ): Promise<PostgresError | null> throws IoError | AbortError {
    let body: u8[] = [];
    putCString(
      body,
      `START_REPLICATION SLOT ${slot} LOGICAL 0/0 (proto_version '1', publication_names '${ident(publication).replaceAll("'", "''")}')`,
    );
    await conn.send(framed(81, body));
    let failed: PostgresError | null = null;
    while (true) {
      const m = await conn.next();
      if (m.kind === 87) return null;
      if (m.kind === 69) failed = serverError(m.body);
      else if (m.kind === 90)
        return (
          failed ??
          new PostgresError(
            "the server ended START_REPLICATION without streaming",
            "",
            null,
            "ERROR",
          )
        );
    }
  }

  // The next committed transaction, waiting for one. A call dropped before it finishes, as one that
  // loses a race with a timeout is, loses nothing: the next call goes on with what it had read.
  // Keepalives asking for a reply are answered with the last acked position.
  async next(
    this: Mut<this>,
  ): Promise<CommittedChanges> throws PostgresError | IoError | AbortError {
    if (this.broken)
      throw new IoError(
        "the replication stream sent a message that couldn't be read; connect again to go on from the last acked position",
      );
    while (true) {
      const m = await this.conn.next();
      if (m.kind === 69) throw serverError(m.body);
      if (m.kind === 99 || m.kind === 67)
        throw new IoError("the Postgres server ended the replication stream");
      if (m.kind !== 100 || m.body.length === 0) continue;
      const tag = m.body[0];
      if (tag === 107) {
        wellFormed(m.body.length >= 18);
        if (m.body[17] === 1) await this.status();
        continue;
      }
      if (tag !== 119) continue;
      this.broken = true;
      wellFormed(m.body.length >= 26);
      const done = this.take(m.body.slice(25, m.body.length as i64));
      this.broken = false;
      if (done !== null) return done;
    }
  }

  // Adds a pgoutput message to the transaction being read, giving the transaction when it commits.
  // Not async, so a cancelled next never leaves a message part handled.
  private take(
    this: Mut<this>,
    data: Ref<u8[]>,
  ): CommittedChanges | null throws IoError {
    const kind = data[0];
    if (kind === 66) {
      wellFormed(data.length >= 21);
      this.xid = get32(data, 17);
      this.changes = [];
    } else if (kind === 67) {
      wellFormed(data.length >= 26);
      const end = get64(data, 10);
      const at = new Date(get64(data, 18) / 1000 + 946684800000);
      return {
        lsn: lsnText(end),
        xid: this.xid,
        committedAt: at,
        changes: take(this.changes),
      };
    } else if (kind === 82) this.relation(data);
    else if (kind === 73 || kind === 85 || kind === 68) {
      const change = this.change(data);
      this.changes.push(change);
    } else if (kind === 84) {
      wellFormed(data.length >= 6);
      const count = get32(data, 1);
      wellFormed((data.length as i64) >= 6 + count * 4);
      for (let i: i64 = 0; i < count; i++) {
        const rel = this.relations.get(get32(data, 6 + i * 4));
        if (rel !== undefined)
          this.changes.push(
            new RowChange(
              "truncate",
              rel.schema.clone(),
              rel.table.clone(),
              "",
              "",
            ),
          );
      }
    }
    return null;
  }

  private relation(this: Mut<this>, data: Ref<u8[]>): void throws IoError {
    wellFormed(data.length >= 5);
    const id = get32(data, 1);
    const [schema, afterSchema] = getCString(data, 5);
    const [table, afterTable] = getCString(data, afterSchema);
    wellFormed(afterTable + 3 <= (data.length as i64));
    const count = get16(data, afterTable + 1);
    let at = afterTable + 3;
    let rel: Relation = { schema: schema, table: table, names: [], types: [] };
    for (let i: i64 = 0; i < count; i++) {
      const [name, next] = getCString(data, at + 1);
      wellFormed(next + 8 <= (data.length as i64));
      rel.names.push(name);
      rel.types.push(get32(data, next));
      at = next + 8;
    }
    this.relations.set(id, rel);
  }

  // An Insert, Update or Delete message as the change it describes.
  private change(this: Ref<this>, data: Ref<u8[]>): RowChange throws IoError {
    wellFormed(data.length >= 6);
    const kind = data[0];
    const rel = this.relations.get(get32(data, 1));
    if (rel === undefined)
      throw new IoError(
        "the Postgres server sent a change for a relation it hadn't described",
      );
    let at: i64 = 5;
    let before = "";
    let after = "";
    if (data[at as usize] === 75 || data[at as usize] === 79) {
      const [json, next] = tupleJson(data, at + 1, rel);
      before = json;
      at = next;
    }
    if (kind !== 68) {
      wellFormed(at < (data.length as i64) && data[at as usize] === 78);
      const [json, _] = tupleJson(data, at + 1, rel);
      after = json;
    }
    const what: ChangeKind =
      kind === 73 ? "insert" : kind === 85 ? "update" : "delete";
    return new RowChange(
      what,
      rel.schema.clone(),
      rel.table.clone(),
      after,
      before,
    );
  }

  // Tells the server everything up to lsn, a CommittedChanges' own, is handled, so the slot moves
  // past it and Postgres may recycle that WAL. What isn't acked is sent again after a reconnect.
  async ack(
    this: Mut<this>,
    lsn: string,
  ): Promise<void> throws IoError | AbortError | TypeError {
    const at = lsnOf(lsn);
    if (at > this.acked) this.acked = at;
    await this.status();
  }

  private async status(
    this: Ref<this>,
  ): Promise<void> throws IoError | AbortError {
    let update: u8[] = [114];
    put64(update, this.acked);
    put64(update, this.acked);
    put64(update, this.acked);
    put64(update, pgNow());
    update.push(0);
    await this.conn.send(framed(100, update));
  }

  // Ends the stream; the slot stays, and keeps WAL from its acked position until it's dropped.
  async close(this: Ref<this>): Promise<void> {
    await this.conn.terminate();
  }

  // Drops a slot, which stops it holding WAL back; a slot that doesn't exist is no failure.
  static async dropSlot(
    url: string,
    slot: string,
  ): Promise<void> throws PostgresError | IoError | AbortError | TypeError {
    if (!/^[a-z0-9_]{1,63}$/.test(slot))
      throw new TypeError(
        `a replication slot's name is 1 to 63 lowercase letters, digits and underscores, not '${slot}'`,
      );
    let c = await config(url);
    c.replication = true;
    let conn = await Conn.open(c);
    const dropped = await conn.simple(`DROP_REPLICATION_SLOT ${slot} WAIT`);
    await conn.terminate();
    if (dropped instanceof PostgresError && dropped.code !== "42704")
      throw dropped;
  }
}

// Options for PostgresRoomAdapter.
// channel names the Postgres LISTEN/NOTIFY channel shared by every copy of the service.
export type PostgresRoomAdapterOptions = {
  channel?: string;
};

type __pgRoomState = {
  closed: boolean;
  stopper: AbortController;
  done: Channel<boolean> | null;
};

// Cross-server WebSocket room adapter over std:postgres LISTEN and NOTIFY.
// Postgres NOTIFY payloads are limited to 8000 bytes; oversized messages or link failures
// are dropped without buffering and increment droppedCount.
// close() aborts the underlying LISTEN read signal and waits for the listener task and
// dedicated connection to terminate cleanly.
export class PostgresRoomAdapter {
  #pool: Pool;
  #channel: string;
  #shared: shared<{
    state: Lock<__pgRoomState>;
    dropped: Atomic<i64>;
  }>;

  constructor(pool: Pool, options: PostgresRoomAdapterOptions = {}) {
    this.#pool = pool;
    this.#channel = options.channel ?? "fish_ws_rooms";
    this.#shared = shared({
      state: new Lock<__pgRoomState>({
        closed: false,
        stopper: new AbortController(),
        done: null,
      }),
      dropped: new Atomic(0),
    });
  }

  get channel(): string {
    return this.#channel.clone();
  }

  get droppedCount(): i64 {
    return this.#shared.dropped.load();
  }

  async publish(
    this: Ref<this>,
    _room: string,
    payload: string,
  ): Promise<null | Error> {
    const sharedState = this.#shared.clone();
    const isClosed = sharedState.state.update((s): boolean => s.closed);
    if (isClosed) {
      sharedState.dropped.add(1);
      return new Error("PostgresRoomAdapter is closed");
    }
    if ((new TextEncoder().encode(payload).length as i64) > 8000) {
      sharedState.dropped.add(1);
      return new Error(
        "PostgresRoomAdapter payload exceeds Postgres NOTIFY 8000-byte limit",
      );
    }
    const pool = this.#pool.clone();
    const channel = this.#channel.clone();
    try {
      await pool.notify(channel, payload);
      return null;
    } catch (e) {
      sharedState.dropped.add(1);
      return new Error(e.message);
    }
  }

  async subscribe(
    this: Ref<this>,
    inbox: Channel<{ room: string; payload: string }>,
  ): Promise<null | Error> {
    const done = new Channel<boolean>(1);
    const stop = this.#shared.state.update((s): AbortSignal | null => {
      if (s.closed) return null;
      s.done = done.clone();
      return s.stopper.signal;
    });
    if (stop === null) {
      done.close();
      return new Error("PostgresRoomAdapter is closed");
    }
    const pool = this.#pool.clone();
    const channel = this.#channel.clone();
    const stopSig = stop!;
    spawn(async () => {
      try {
        for await (const note of pool.listen(channel, {
          signal: stopSig.clone(),
        })) {
          if (stopSig.aborted) break;
          inbox.trySend({ room: "", payload: note.payload });
        }
      } catch (_e) {}
      done.close();
    });
    return null;
  }

  async close(this: Ref<this>): Promise<void> {
    const snap = this.#shared.state.update(
      (
        s,
      ): {
        stopper: AbortController;
        done: Channel<boolean> | null;
      } => {
        s.closed = true;
        const done = s.done !== null ? s.done!.clone() : null;
        s.done = null;
        return { stopper: s.stopper.clone(), done: done };
      },
    );
    snap.stopper.abort();
    if (snap.done !== null) {
      await snap.done!.receive();
    }
  }
}

export function postgresRoomAdapter(
  pool: Pool,
  options: PostgresRoomAdapterOptions = {},
): PostgresRoomAdapter {
  return new PostgresRoomAdapter(pool, options);
}
