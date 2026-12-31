import { sha1, sha256 } from "crypto";
import type { CompiledQuery } from "std:query";
import { DatabaseError, type DbValue, type Dialect } from "std:db";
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

// A value a statement's ? placeholders can take, sent in MySQL's binary form: a boolean as a
// TINYINT, a Date as its UTC time in DATETIME's form.
export type SqlValue = null | boolean | i64 | f64 | string | u8[] | Date;

// What the server said went wrong: MySQL's error number, as 1062 for a duplicate key, and the
// SQLSTATE it maps to.
export class MysqlError extends Error {
  errno: i64;
  sqlState: string;
  constructor(message: string, errno: i64, sqlState: string) {
    super(message);
    this.name = "MysqlError";
    this.errno = errno;
    this.sqlState = sqlState;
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

// What a statement that gives no rows did: how many rows it changed, or matched for an UPDATE,
// and the AUTO_INCREMENT id of its first inserted row, 0 when it inserted none.
export type RunResult = { affectedRows: i64; insertId: i64 };

// What a URL asks for; ca is PEM certificates to trust in place of the system's, from ssl-ca.
type Config = {
  host: string;
  port: i64;
  user: string;
  password: string;
  database: string;
  tls: boolean;
  ca: string;
  max: i64;
};

// What a statement gave back: each row as the JSON it is read through, and the counts of its OK.
type Outcome = { rows: string[]; affected: i64; insertId: i64 };

// A column as a result set describes it: its name, type, flags, character set and display length.
type Column = {
  name: string;
  type: i64;
  flags: i64;
  charset: i64;
  length: i64;
};

// The capability flags Fish asks for, as the server has them: long passwords, matched rather than
// changed rows (as Postgres counts an UPDATE), long column flags, a database to connect with,
// protocol 4.1, TLS, transactions, 4.1 authentication, multiple statements and results, and
// authentication plugins with length-encoded data.
const LONG_PASSWORD: i64 = 1;
const FOUND_ROWS: i64 = 2;
const LONG_FLAG: i64 = 4;
const CONNECT_WITH_DB: i64 = 8;
const PROTOCOL_41: i64 = 0x200;
const SSL: i64 = 0x800;
const TRANSACTIONS: i64 = 0x2000;
const SECURE_CONNECTION: i64 = 0x8000;
const MULTI_STATEMENTS: i64 = 0x10000;
const MULTI_RESULTS: i64 = 0x20000;
const PS_MULTI_RESULTS: i64 = 0x40000;
const PLUGIN_AUTH: i64 = 0x80000;
const PLUGIN_AUTH_LENENC: i64 = 0x200000;

// Server status flags in an OK or EOF packet.
const IN_TRANSACTION: i64 = 1;
const MORE_RESULTS: i64 = 8;

// A packet's payload is at most this long; a longer one is split, the last part shorter.
const MAX_PAYLOAD: i64 = 0xffffff;

function putLe(out: Mut<u8[]>, n: i64, bytes: i64) {
  for (let i: i64 = 0; i < bytes; i++) out.push(((n >> (8 * i)) & 255) as u8);
}

function getLe(bytes: Ref<u8[]>, at: i64, count: i64): i64 {
  let n: i64 = 0;
  for (let i: i64 = count - 1; i >= 0; i--)
    n = (n << 8) | (bytes[(at + i) as usize] as i64);
  return n;
}

function putText(out: Mut<u8[]>, s: Ref<string>) {
  for (const b of new TextEncoder().encode(s)) out.push(b);
}

function putCString(out: Mut<u8[]>, s: Ref<string>) {
  putText(out, s);
  out.push(0);
}

// A length-encoded integer: one byte below 251, else a marker and two, three or eight bytes.
function putLenenc(out: Mut<u8[]>, n: i64) {
  if (n < 251) out.push(n as u8);
  else if (n < 65536) {
    out.push(0xfc);
    putLe(out, n, 2);
  } else if (n < 16777216) {
    out.push(0xfd);
    putLe(out, n, 3);
  } else {
    out.push(0xfe);
    putLe(out, n, 8);
  }
}

function putLenencBytes(out: Mut<u8[]>, bytes: Ref<u8[]>) {
  putLenenc(out, bytes.length as i64);
  for (const b of bytes) out.push(b);
}

// Throws unless what a packet holds is what its kind promises.
function wellFormed(ok: boolean): void throws IoError {
  if (!ok) throw new IoError("the MySQL server sent a malformed packet");
}

// A length-encoded integer at an index, and where what follows it starts.
function getLenenc(bytes: Ref<u8[]>, at: i64): [i64, i64] throws IoError {
  const size = bytes.length as i64;
  wellFormed(at < size);
  const first = bytes[at as usize] as i64;
  if (first < 0xfb) return [first, at + 1];
  const width: i64 = first === 0xfc ? 2 : first === 0xfd ? 3 : 8;
  wellFormed(first !== 0xfb && first !== 0xff && at + 1 + width <= size);
  return [getLe(bytes, at + 1, width), at + 1 + width];
}

// The length-encoded bytes at an index, and where what follows them starts.
function getLenencBytes(bytes: Ref<u8[]>, at: i64): [u8[], i64] throws IoError {
  const [length, from] = getLenenc(bytes, at);
  wellFormed(length >= 0 && length <= (bytes.length as i64) - from);
  return [bytes.slice(from, from + length), from + length];
}

// The NUL-terminated string starting at an index, and where the next field starts.
function getCString(bytes: Ref<u8[]>, at: i64): [string, i64] {
  let end = at;
  while (end < (bytes.length as i64) && bytes[end as usize] !== 0) end++;
  return [new TextDecoder().decode(bytes.slice(at, end)), end + 1];
}

// An ERR packet as the error it reports: its number, then '#' and the SQLSTATE, then the message.
function serverError(p: Ref<u8[]>): MysqlError {
  const size = p.length as i64;
  if (size < 3)
    return new MysqlError(
      "the MySQL server reported an error it didn't describe",
      0,
      "HY000",
    );
  const errno = getLe(p, 1, 2);
  if (size >= 9 && p[3] === 35)
    return new MysqlError(
      new TextDecoder().decode(p.slice(9)),
      errno,
      new TextDecoder().decode(p.slice(4, 9)),
    );
  return new MysqlError(new TextDecoder().decode(p.slice(3)), errno, "HY000");
}

function xor(a: Ref<u8[]>, b: Ref<u8[]>): u8[] {
  let out: u8[] = [];
  for (let i: usize = 0; i < a.length; i++) out.push(a[i] ^ b[i]);
  return out;
}

function joined(a: Ref<u8[]>, b: Ref<u8[]>): u8[] {
  let out = a.clone();
  for (const x of b) out.push(x);
  return out;
}

// What a password plugin sends for password, given the server's 20-byte scramble.
// mysql_native_password: SHA1(password) XOR SHA1(scramble + SHA1(SHA1(password))).
// caching_sha2_password: SHA256(password) XOR SHA256(SHA256(SHA256(password)) + scramble).
// mysql_clear_password sends it as it is, which Fish does only over TLS.
function authData(
  plugin: Ref<string>,
  password: Ref<string>,
  scramble: Ref<u8[]>,
  tls: boolean,
): u8[] throws IoError {
  if (password.length === 0) return [];
  if (plugin === "mysql_native_password") {
    const stage1 = sha1(password.clone());
    return xor(stage1, sha1(joined(scramble, sha1(stage1.clone()))));
  }
  if (plugin === "caching_sha2_password") {
    const stage1 = sha256(password.clone());
    return xor(stage1, sha256(joined(sha256(stage1.clone()), scramble)));
  }
  if (plugin === "mysql_clear_password") {
    if (!tls)
      throw new IoError(
        "the MySQL server asks for the password in clear text, which Fish sends only over TLS: add ssl-mode=REQUIRED to the URL",
      );
    let out = new TextEncoder().encode(password);
    out.push(0);
    return out;
  }
  throw new IoError(
    "the MySQL server asks for the authentication plugin " +
      plugin +
      ", which Fish doesn't support; it supports caching_sha2_password and mysql_native_password",
  );
}

class Conn {
  stream: TcpStream;
  // What has been read and not yet taken, from start on.
  buffer: u8[] = [];
  start: i64 = 0;
  // The sequence number the next packet carries, whichever side sends it, wrapping after 255; each
  // command starts again at 0.
  seq: i64 = 0;
  // Whether an ERR came out of order, after which the server ends the connection.
  ended: boolean = false;
  // The status flags of the last OK or EOF, of which IN_TRANSACTION says a transaction is open.
  status: i64 = 0;

  constructor(stream: TcpStream) {
    this.stream = stream;
  }

  // Sends payload as one packet, or as many as its length needs.
  async send(
    this: Mut<this>,
    payload: Ref<u8[]>,
  ): Promise<void> throws IoError | AbortError {
    let out: u8[] = [];
    let at: i64 = 0;
    const size = payload.length as i64;
    while (true) {
      const part = size - at > MAX_PAYLOAD ? MAX_PAYLOAD : size - at;
      putLe(out, part, 3);
      out.push(this.seq as u8);
      this.seq = (this.seq + 1) & 255;
      for (let i = at; i < at + part; i++) out.push(payload[i as usize]);
      at += part;
      // A payload of exactly the largest length is followed by an empty packet.
      if (part < MAX_PAYLOAD) break;
    }
    await this.stream.write(out);
  }

  // Starts a command: its packets count from 0.
  async command(
    this: Mut<this>,
    payload: Ref<u8[]>,
  ): Promise<void> throws IoError | AbortError {
    this.seq = 0;
    await this.send(payload);
  }

  // The next packet's payload, joined with those that continue it.
  async packet(this: Mut<this>): Promise<u8[]> throws IoError | AbortError {
    let payload: u8[] = [];
    while (true) {
      while (
        (this.buffer.length as i64) - this.start < 4 ||
        (this.buffer.length as i64) - this.start <
          4 + getLe(this.buffer, this.start, 3)
      ) {
        if (this.start > 0) {
          this.buffer.splice(0, this.start);
          this.start = 0;
        }
        const got = await this.stream.read(65536);
        if (got.length === 0)
          throw new IoError("the MySQL server closed the connection");
        for (const b of got) this.buffer.push(b);
      }
      const length = getLe(this.buffer, this.start, 3);
      if ((this.buffer[(this.start + 3) as usize] as i64) !== this.seq) {
        // A server ending a connection on its own, as one idle past wait_timeout, numbers the ERR
        // that says why from 0, so only that is taken out of order.
        if (
          payload.length > 0 ||
          length === 0 ||
          this.buffer[(this.start + 4) as usize] !== 0xff
        )
          throw new IoError("the MySQL server sent a packet out of order");
        this.ended = true;
      }
      this.seq = (this.seq + 1) & 255;
      for (let i = this.start + 4; i < this.start + 4 + length; i++)
        payload.push(this.buffer[i as usize]);
      this.start += 4 + length;
      if (length < MAX_PAYLOAD) return payload;
    }
  }

  // An OK packet's counts, and its status flags kept.
  ok(this: Mut<this>, p: Ref<u8[]>): Outcome throws IoError {
    const [affected, next] = getLenenc(p, 1);
    const [insertId, after] = getLenenc(p, next);
    wellFormed(after + 2 <= (p.length as i64));
    this.status = getLe(p, after, 2);
    return { rows: [], affected: affected, insertId: insertId };
  }

  // Whether p is an EOF packet, whose status flags are then kept.
  eof(this: Mut<this>, p: Ref<u8[]>): boolean {
    if (p.length === 0 || p[0] !== 0xfe || p.length >= 9) return false;
    if (p.length >= 5) this.status = getLe(p, 3, 2);
    return true;
  }

  // A connection made and authenticated: the server's greeting read, TLS begun when asked for,
  // then the handshake response, any plugin switch, and the OK.
  static async open(
    config: Ref<Config>,
  ): Promise<Conn> throws MysqlError | IoError | AbortError {
    const stream = await TcpStream.connect(config.host, config.port);
    let conn = new Conn(stream);
    const hello = await conn.packet();
    if (hello.length > 0 && hello[0] === 0xff) throw serverError(hello);
    wellFormed(hello.length > 0);
    if (hello[0] !== 10)
      throw new IoError(
        "the MySQL server speaks handshake protocol " +
          String(hello[0]) +
          ", and Fish speaks 10",
      );
    const [_version, afterVersion] = getCString(hello, 1);
    let at = afterVersion + 4;
    wellFormed(at + 8 + 1 + 2 <= (hello.length as i64));
    let scramble = hello.slice(at, at + 8);
    at += 9;
    let server = getLe(hello, at, 2);
    at += 2;
    let plugin = "mysql_native_password";
    if (at + 16 <= (hello.length as i64)) {
      server |= getLe(hello, at + 3, 2) << 16;
      const dataLength = hello[(at + 5) as usize] as i64;
      at += 16;
      if ((server & SECURE_CONNECTION) !== 0) {
        const rest = dataLength - 8 > 13 ? dataLength - 8 : 13;
        wellFormed(at + rest <= (hello.length as i64));
        // The scramble's second part is 12 bytes and a NUL.
        for (const b of hello.slice(at, at + rest - 1)) scramble.push(b);
        at += rest;
      }
      if ((server & PLUGIN_AUTH) !== 0 && at < (hello.length as i64)) {
        const [name, _] = getCString(hello, at);
        if (name.length > 0) plugin = name;
      }
    }
    if ((server & PROTOCOL_41) === 0 || (server & SECURE_CONNECTION) === 0)
      throw new IoError(
        "the MySQL server is older than 4.1, whose protocol Fish needs",
      );
    let flags =
      (LONG_PASSWORD |
        FOUND_ROWS |
        LONG_FLAG |
        PROTOCOL_41 |
        TRANSACTIONS |
        SECURE_CONNECTION |
        MULTI_STATEMENTS |
        MULTI_RESULTS |
        PS_MULTI_RESULTS |
        PLUGIN_AUTH |
        PLUGIN_AUTH_LENENC) &
      server;
    if (config.database.length > 0) flags |= CONNECT_WITH_DB;
    if (config.tls) flags |= SSL;
    let response: u8[] = [];
    putLe(response, flags, 4);
    putLe(response, MAX_PAYLOAD + 1, 4);
    // utf8mb4_general_ci, which MySQL 5.5 on and MariaDB all have.
    response.push(45);
    for (let i = 0; i < 23; i++) response.push(0);
    if (config.tls) {
      // The SSL request is the response's first 32 bytes; the rest follows over TLS.
      if ((server & SSL) === 0)
        throw new IoError(
          "the MySQL server doesn't take TLS connections, which ssl-mode asks for",
        );
      await conn.send(response);
      // Bytes read before the handshake came in plain text, from anyone on the network's path, and
      // would be taken as the server's answers over TLS.
      if ((conn.buffer.length as i64) > conn.start)
        throw new IoError(
          "the MySQL server sent more than its greeting before the TLS handshake, which can't be trusted",
        );
      await __tlsClient(
        conn.stream,
        config.host,
        config.ca,
        new AbortController().signal,
      );
    }
    putCString(response, config.user);
    const data = authData(plugin, config.password, scramble, config.tls);
    if ((flags & PLUGIN_AUTH_LENENC) !== 0) putLenencBytes(response, data);
    else {
      response.push(data.length as u8);
      for (const b of data) response.push(b);
    }
    if ((flags & CONNECT_WITH_DB) !== 0) putCString(response, config.database);
    if ((flags & PLUGIN_AUTH) !== 0) putCString(response, plugin);
    await conn.send(response);
    await conn.authenticated(config, plugin, scramble);
    return conn;
  }

  // Reads the server's answers to the handshake response up to its OK, answering a switch of
  // plugin and caching_sha2_password's requests.
  async authenticated(
    this: Mut<this>,
    config: Ref<Config>,
    first: string,
    given: u8[],
  ): Promise<void> throws MysqlError | IoError | AbortError {
    let plugin = first;
    let scramble = given;
    while (true) {
      const p = await this.packet();
      wellFormed(p.length > 0);
      if (p[0] === 0x00) {
        this.ok(p);
        return;
      }
      if (p[0] === 0xff) throw serverError(p);
      if (p[0] === 0xfe) {
        const [name, at] = getCString(p, 1);
        plugin = name;
        const end =
          (p.length as i64) > at && p[p.length - 1] === 0
            ? (p.length as i64) - 1
            : (p.length as i64);
        scramble = p.slice(at, end);
        const data = authData(plugin, config.password, scramble, config.tls);
        await this.send(data);
      } else if (
        p[0] === 0x01 &&
        plugin === "caching_sha2_password" &&
        p.length === 2 &&
        p[1] === 3
      ) {
        // Fast authentication passed; the OK follows.
      } else if (
        p[0] === 0x01 &&
        plugin === "caching_sha2_password" &&
        p.length === 2 &&
        p[1] === 4
      ) {
        // The server's cache doesn't hold the password, so it wants the password itself.
        if (!config.tls)
          throw new IoError(
            "the MySQL server wants the password itself, as caching_sha2_password does until a login has cached it, and Fish sends it only over TLS: add ssl-mode=REQUIRED to the URL",
          );
        let clear = new TextEncoder().encode(config.password);
        clear.push(0);
        await this.send(clear);
      } else
        throw new IoError(
          "the MySQL server sent an unexpected packet while authenticating",
        );
    }
  }

  // Tells the server the connection is ending; dropping it then closes the socket. A server already
  // gone is no failure here.
  async quit(this: Mut<this>): Promise<void> {
    const bye: u8[] = [0x01];
    try {
      await this.command(bye);
    } catch (_e) {}
  }

  // A result set's columns after its count, up to the EOF that ends them.
  async columns(
    this: Mut<this>,
    count: i64,
  ): Promise<Column[]> throws IoError | AbortError {
    let out: Column[] = [];
    for (let i: i64 = 0; i < count; i++) {
      const p = await this.packet();
      let at: i64 = 0;
      for (let skip = 0; skip < 4; skip++) {
        const [_skipped, next] = getLenencBytes(p, at);
        at = next;
      }
      const [name, afterName] = getLenencBytes(p, at);
      const [_original, afterOriginal] = getLenencBytes(p, afterName);
      const [_fixed, fields] = getLenenc(p, afterOriginal);
      wellFormed(fields + 10 <= (p.length as i64));
      out.push({
        name: new TextDecoder().decode(name),
        charset: getLe(p, fields, 2),
        length: getLe(p, fields + 2, 4),
        type: p[(fields + 6) as usize] as i64,
        flags: getLe(p, fields + 7, 2),
      });
    }
    const end = await this.packet();
    wellFormed(this.eof(end));
    return out;
  }

  // Reads every result of a command, from its first packet to the last OK, EOF or ERR, keeping the
  // first result set's rows and the last OK's counts. binary says the rows are a prepared
  // statement's.
  async results(
    this: Mut<this>,
    binary: boolean,
  ): Promise<Outcome | MysqlError> throws IoError | AbortError {
    let outcome: Outcome = { rows: [], affected: 0, insertId: 0 };
    let kept = false;
    while (true) {
      const p = await this.packet();
      wellFormed(p.length > 0);
      if (p[0] === 0xff) return serverError(p);
      if (p[0] === 0x00) {
        const counts = this.ok(p);
        outcome.affected = counts.affected;
        outcome.insertId = counts.insertId;
      } else {
        const [count, _] = getLenenc(p, 0);
        const columns = await this.columns(count);
        while (true) {
          const row = await this.packet();
          if (this.eof(row)) break;
          if (row.length > 0 && row[0] === 0xff) return serverError(row);
          if (!kept)
            outcome.rows.push(
              binary ? binaryRow(row, columns) : textRow(row, columns),
            );
        }
        kept = true;
      }
      if ((this.status & MORE_RESULTS) === 0) return outcome;
    }
  }

  // Runs sql with params as a prepared statement: COM_STMT_PREPARE, then COM_STMT_EXECUTE with each
  // value sent in its binary form apart from the text, then COM_STMT_CLOSE, which the server
  // doesn't answer.
  async run(
    this: Mut<this>,
    sql: Ref<string>,
    params: Ref<SqlValue[]>,
  ): Promise<Outcome | MysqlError> throws IoError | AbortError {
    let prepare: u8[] = [0x16];
    putText(prepare, sql);
    await this.command(prepare);
    const first = await this.packet();
    wellFormed(first.length > 0);
    if (first[0] === 0xff) return serverError(first);
    wellFormed(first[0] === 0x00 && first.length >= 12);
    const id = getLe(first, 1, 4);
    const columnCount = getLe(first, 5, 2);
    const takes = getLe(first, 7, 2);
    if (takes > 0) await this.columns(takes);
    if (columnCount > 0) await this.columns(columnCount);
    let result: Outcome | MysqlError;
    const given = params.length as i64;
    if (takes !== given)
      result = new MysqlError(
        "the statement takes " +
          String(takes) +
          (takes === 1 ? " parameter" : " parameters") +
          ", but " +
          String(given) +
          (given === 1 ? " was" : " were") +
          " given",
        1210,
        "HY000",
      );
    else {
      const request = execute(id, params);
      await this.command(request);
      result = await this.results(true);
    }
    let close: u8[] = [0x19];
    putLe(close, id, 4);
    await this.command(close);
    return result;
  }

  // Runs sql, which may hold many statements, as one COM_QUERY, reading every result. The server
  // stops at the first statement that fails.
  async simple(
    this: Mut<this>,
    sql: string,
  ): Promise<Outcome | MysqlError> throws IoError | AbortError {
    let query: u8[] = [0x03];
    putText(query, sql);
    await this.command(query);
    return await this.results(false);
  }
}

// MySQL's binary type codes, as a column or a parameter has them.
const TINY: i64 = 1;
const SHORT: i64 = 2;
const LONG: i64 = 3;
const FLOAT: i64 = 4;
const DOUBLE: i64 = 5;
const NULL_TYPE: i64 = 6;
const TIMESTAMP: i64 = 7;
const LONGLONG: i64 = 8;
const INT24: i64 = 9;
const DATE: i64 = 10;
const TIME: i64 = 11;
const DATETIME: i64 = 12;
const YEAR: i64 = 13;
const NEWDATE: i64 = 14;
const BIT: i64 = 16;
const JSON_TYPE: i64 = 245;
const VARCHAR: i64 = 15;
// TINY_BLOB, MEDIUM_BLOB, LONG_BLOB, BLOB, VAR_STRING, STRING and GEOMETRY, from here up.
const TINY_BLOB: i64 = 249;
const BLOB: i64 = 252;
const VAR_STRING: i64 = 253;

const UNSIGNED: i64 = 0x20;
// The character set of binary strings and blobs, read as bytes.
const BINARY_CHARSET: i64 = 63;

// COM_STMT_EXECUTE for a statement and its values: a NULL bitmap, each value's type, then the
// values that aren't null.
function execute(id: i64, params: Ref<SqlValue[]>): u8[] {
  let out: u8[] = [0x17];
  putLe(out, id, 4);
  out.push(0);
  putLe(out, 1, 4);
  if (params.length === 0) return out;
  let nulls: u8[] = new Array(((params.length as i64) + 7) / 8).fill(0 as u8);
  for (let i: usize = 0; i < params.length; i++)
    if (params[i] === null)
      nulls[i / 8] = nulls[i / 8] | (((1 as i64) << ((i % 8) as i64)) as u8);
  for (const b of nulls) out.push(b);
  out.push(1);
  let values: u8[] = [];
  for (const p of params) {
    const type = valueInto(values, p);
    out.push(type as u8);
    out.push(0);
  }
  for (const b of values) out.push(b);
  return out;
}

// Writes a parameter's binary value and gives its type.
function valueInto(out: Mut<u8[]>, p: Ref<SqlValue>): i64 {
  if (p === null) return NULL_TYPE;
  if (typeof p === "boolean") {
    out.push(p ? 1 : 0);
    return TINY;
  }
  if (typeof p === "string") {
    putLenencBytes(out, new TextEncoder().encode(p));
    return VAR_STRING;
  }
  if (typeof p === "number") {
    if (!__holdsFloat(p)) {
      putLe(out, p as i64, 8);
      return LONGLONG;
    }
    let view = new DataView(new ArrayBuffer(8));
    view.setFloat64(0, p as f64, true);
    for (let i: i64 = 0; i < 8; i++) out.push(view.getUint8(i));
    return DOUBLE;
  }
  if (p instanceof Date) {
    const iso = p.toISOString();
    putLenencBytes(
      out,
      new TextEncoder().encode(iso.slice(0, 10) + " " + iso.slice(11, 23)),
    );
    return VAR_STRING;
  }
  putLenencBytes(out, p);
  return BLOB;
}

function two(n: i64): string {
  return String(n).padStart(2, "0");
}

// Microseconds after a time, as ".ffffff" when there are any.
function fraction(micro: i64): string {
  return micro === 0 ? "" : "." + String(micro).padStart(6, "0");
}

// A DATE, DATETIME or TIMESTAMP's binary value, 0, 4, 7 or 11 bytes after its length, as MySQL
// writes it as text.
function dateText(v: Ref<u8[]>, at: i64, length: i64, type: i64): string {
  const year = length >= 4 ? getLe(v, at, 2) : 0;
  const date =
    String(year).padStart(4, "0") +
    "-" +
    two(length >= 4 ? (v[(at + 2) as usize] as i64) : 0) +
    "-" +
    two(length >= 4 ? (v[(at + 3) as usize] as i64) : 0);
  if (type === DATE || type === NEWDATE) return date;
  const time =
    two(length >= 7 ? (v[(at + 4) as usize] as i64) : 0) +
    ":" +
    two(length >= 7 ? (v[(at + 5) as usize] as i64) : 0) +
    ":" +
    two(length >= 7 ? (v[(at + 6) as usize] as i64) : 0);
  return date + " " + time + fraction(length >= 11 ? getLe(v, at + 7, 4) : 0);
}

// A TIME's binary value, 0, 8 or 12 bytes after its length: its sign, days, then the time.
function timeText(v: Ref<u8[]>, at: i64, length: i64): string {
  if (length < 8) return "00:00:00";
  const hours = getLe(v, at + 1, 4) * 24 + (v[(at + 5) as usize] as i64);
  return (
    (v[at as usize] === 1 ? "-" : "") +
    two(hours) +
    ":" +
    two(v[(at + 6) as usize] as i64) +
    ":" +
    two(v[(at + 7) as usize] as i64) +
    fraction(length >= 12 ? getLe(v, at + 8, 4) : 0)
  );
}

// A whole number's bytes, little-endian, as JSON: signed unless the column is UNSIGNED.
function integerJson(
  v: Ref<u8[]>,
  at: i64,
  width: i64,
  unsigned: boolean,
): string {
  let n: u64 = 0;
  for (let i: i64 = width - 1; i >= 0; i--)
    n = (n << 8) | (v[(at + i) as usize] as u64);
  if (unsigned) return String(n);
  const bits = (64 - 8 * width) as u64;
  return String(((n << bits) as i64) >> (bits as i64));
}

// A string's bytes as JSON: a binary string or blob as an array of bytes, JSON's own text as it
// is, BIT as a whole number, or a boolean for BIT(1), and anything else, DECIMAL's digits and
// dates included, as a string.
function bytesJson(c: Ref<Column>, bytes: Ref<u8[]>): string {
  if (c.type === JSON_TYPE) return new TextDecoder().decode(bytes);
  if (c.type === BIT) {
    if (c.length === 1)
      return bytes.length > 0 && bytes[bytes.length - 1] !== 0
        ? "true"
        : "false";
    let n: u64 = 0;
    for (const b of bytes) n = (n << 8) | (b as u64);
    return String(n);
  }
  if (
    c.charset === BINARY_CHARSET &&
    (c.type === VARCHAR || c.type >= TINY_BLOB)
  )
    return JSON.stringify(bytes);
  return JSON.stringify(new TextDecoder().decode(bytes));
}

// A column's binary value at an index as JSON, and where the next one starts. TINYINT(1), which is
// what MySQL's BOOLEAN is, reads as a boolean.
function binaryValue(
  c: Ref<Column>,
  v: Ref<u8[]>,
  at: i64,
): [string, i64] throws IoError {
  const size = v.length as i64;
  const unsigned = (c.flags & UNSIGNED) !== 0;
  const t = c.type;
  const width: i64 =
    t === TINY
      ? 1
      : t === SHORT || t === YEAR
        ? 2
        : t === LONG || t === INT24 || t === FLOAT
          ? 4
          : t === LONGLONG || t === DOUBLE
            ? 8
            : 0;
  if (width > 0) {
    wellFormed(at + width <= size);
    if (t === TINY && c.length === 1)
      return [v[at as usize] !== 0 ? "true" : "false", at + 1];
    if (t === FLOAT || t === DOUBLE) {
      let view = new DataView(new ArrayBuffer(8));
      for (let i: i64 = 0; i < width; i++)
        view.setUint8(i, v[(at + i) as usize]);
      return [
        JSON.stringify(
          t === FLOAT ? view.getFloat32(0, true) : view.getFloat64(0, true),
        ),
        at + width,
      ];
    }
    return [integerJson(v, at, width, unsigned), at + width];
  }
  if (
    t === DATE ||
    t === NEWDATE ||
    t === DATETIME ||
    t === TIMESTAMP ||
    t === TIME
  ) {
    wellFormed(at < size);
    const length = v[at as usize] as i64;
    wellFormed(at + 1 + length <= size);
    return [
      JSON.stringify(
        t === TIME
          ? timeText(v, at + 1, length)
          : dateText(v, at + 1, length, t),
      ),
      at + 1 + length,
    ];
  }
  const [bytes, next] = getLenencBytes(v, at);
  return [bytesJson(c, bytes), next];
}

// A binary row, after its 0x00 header: a NULL bitmap offset by two bits, then each value that isn't
// null, as the JSON object it is read through.
function binaryRow(
  row: Ref<u8[]>,
  columns: Ref<Column[]>,
): string throws IoError {
  const count = columns.length as i64;
  const bitmap = (count + 9) / 8;
  wellFormed((row.length as i64) >= 1 + bitmap && row[0] === 0x00);
  let at = 1 + bitmap;
  let json = "{";
  let i: i64 = 0;
  for (const c of columns) {
    if (i > 0) json += ",";
    json += JSON.stringify(c.name) + ":";
    const bit = i + 2;
    i += 1;
    if ((((row[(1 + bit / 8) as usize] as i64) >> (bit % 8)) & 1) === 1) {
      json += "null";
      continue;
    }
    const [value, next] = binaryValue(c, row, at);
    json += value;
    at = next;
  }
  return json + "}";
}

// A text row, each value length-encoded or 0xfb for NULL, as the JSON object it is read through.
function textRow(
  row: Ref<u8[]>,
  columns: Ref<Column[]>,
): string throws IoError {
  let at: i64 = 0;
  let json = "{";
  for (const c of columns) {
    if (json.length > 1) json += ",";
    json += JSON.stringify(c.name) + ":";
    wellFormed(at < (row.length as i64));
    if (row[at as usize] === 0xfb) {
      json += "null";
      at += 1;
      continue;
    }
    const [bytes, next] = getLenencBytes(row, at);
    at = next;
    const text = new TextDecoder().decode(bytes);
    const t = c.type;
    if (t === TINY && c.length === 1) json += text === "0" ? "false" : "true";
    else if (
      t === TINY ||
      t === SHORT ||
      t === LONG ||
      t === INT24 ||
      t === LONGLONG ||
      t === YEAR ||
      t === FLOAT ||
      t === DOUBLE
    )
      json += text;
    else json += bytesJson(c, bytes);
  }
  return json + "}";
}

function rowsAs<T>(rows: Ref<string[]>): T[] throws RowError {
  let out: T[] = [];
  for (const json of rows) {
    try {
      out.push(JSON.parse<T>(json));
    } catch (e) {
      throw new RowError(rowMessage(e.message, json));
    }
  }
  return out;
}

// A JSON reading error put in terms of columns: "missing field 'x' at $" is column x missing,
// and "... at $.x" is about column x, which may be a null its field can't hold.
function rowMessage(message: string, json: Ref<string>): string {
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
  if (json.includes(JSON.stringify(column) + ":null"))
    return (
      "column '" +
      column +
      "' is null, which its field can't hold; type it 'T | null'"
    );
  return "column '" + column + "': " + message.slice(0, at);
}

// A URL's percent-encoded user, password or database name, decoded as a query's values are, but
// for '+', which stays itself.
function decoded(text: string): string {
  return new URLSearchParams("v=" + text.replaceAll("+", "%2B")).get("v") ?? "";
}

// A mysql:// URL read as what to connect to and how: user, password, host, port and database,
// then ssl-mode, ssl-ca and max, the pool's size, from its query.
function config(url: string): Config throws TypeError | IoError {
  let u = new URL("mysql://localhost");
  try {
    u = new URL(url);
  } catch (e) {
    // The URL itself isn't repeated, as it may hold a password.
    throw new TypeError("the MySQL URL can't be read as a URL: " + e.message);
  }
  if (u.protocol !== "mysql:")
    throw new TypeError("a MySQL URL starts with mysql://, not " + u.protocol);
  const port = u.port.length === 0 ? 3306 : (parseInt(u.port) ?? 3306);
  const user = decoded(u.username);
  const password = decoded(u.password);
  const database = decoded(
    u.pathname.startsWith("/") ? u.pathname.slice(1) : u.pathname,
  );
  const mode = (u.searchParams.get("ssl-mode") ?? "DISABLED").toUpperCase();
  if (mode !== "DISABLED" && mode !== "REQUIRED" && mode !== "VERIFY_IDENTITY")
    throw new TypeError(
      "ssl-mode is 'DISABLED', 'REQUIRED' or 'VERIFY_IDENTITY', not " +
        __shown(mode),
    );
  if (mode === "DISABLED")
    __plainText(u.searchParams, "ssl-mode", "ssl-mode=REQUIRED");
  const root = u.searchParams.get("ssl-ca");
  const ca = root === null ? "" : new TextDecoder().decode(fileReadSync(root));
  const maxText = u.searchParams.get("max") ?? "10";
  const max = parseInt(maxText) ?? 0;
  if (max < 1)
    throw new TypeError(
      "max, the pool's size, is a whole number of at least 1, not " +
        __shown(maxText),
    );
  const host = u.hostname.startsWith("[")
    ? u.hostname.slice(1, (u.hostname.length as i64) - 1)
    : u.hostname;
  return {
    host: host.length === 0 ? "localhost" : host,
    port: port,
    user: user,
    password: password,
    database: database,
    tls: mode !== "DISABLED",
    ca: ca,
    max: max,
  };
}

type Shared = { gate: Semaphore; idle: Lock<Conn[]>; closed: Atomic<boolean> };

// Ends every idle connection of a pool.
async function drain(state: Ref<shared<Shared>>): Promise<void> {
  let conns = state.idle.update((cs) => cs.splice(0, cs.length as i64));
  while (true) {
    let c = conns.pop();
    if (c === null) return;
    await c.quit();
  }
}

// Connections to one server, at most max of them, each running one statement at a time. A caller
// takes an idle one or opens one, and waits in turn when all max are busy; a connection that breaks
// is dropped, and the next caller opens a new one. Clones share the connections.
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
  ): Promise<Pool> throws MysqlError | IoError | AbortError | TypeError {
    const c = config(url);
    const conn = await Conn.open(c);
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
  ): Promise<T[]> throws MysqlError | RowError | IoError | AbortError {
    const outcome = await this.exchange(sql, params, false);
    return rowsAs<T>(outcome.rows);
  }

  // The rows a query std:query compiled gives, typed by what it selected.
  async executeQuery<T>(
    this: Ref<this>,
    q: Ref<CompiledQuery<T>>,
  ): Promise<T[]> throws MysqlError | RowError | IoError | AbortError {
    let params: SqlValue[] = [];
    for (const p of q.parameters) params.push(p.clone());
    return await this.query<T>(q.sql, params);
  }

  // Runs a compiled write query and returns its affectedRows and AUTO_INCREMENT insertId.
  async runQuery<T>(
    this: Ref<this>,
    q: Ref<CompiledQuery<T>>,
  ): Promise<RunResult> throws MysqlError | IoError | AbortError {
    let params: SqlValue[] = [];
    for (const p of q.parameters) params.push(p.clone());
    return await this.run(q.sql, params);
  }

  // The first row sql gives as a T, or null when it gives none.
  async queryOne<T>(
    this: Ref<this>,
    sql: string,
    params: SqlValue[] = [],
  ): Promise<T | null> throws MysqlError | RowError | IoError | AbortError {
    let rows = await this.query<T>(sql, params);
    let first = rows.splice(0, 1);
    return first.pop();
  }

  // How many rows sql inserted, deleted, or for an UPDATE matched.
  async execute(
    this: Ref<this>,
    sql: string,
    params: SqlValue[] = [],
  ): Promise<i64> throws MysqlError | IoError | AbortError {
    const outcome = await this.exchange(sql, params, false);
    return outcome.affected;
  }

  // What sql changed, with the AUTO_INCREMENT id it inserted.
  async run(
    this: Ref<this>,
    sql: string,
    params: SqlValue[] = [],
  ): Promise<RunResult> throws MysqlError | IoError | AbortError {
    const outcome = await this.exchange(sql, params, false);
    return { affectedRows: outcome.affected, insertId: outcome.insertId };
  }

  // Runs every statement in sql in order on one connection, as one query with no parameters,
  // stopping at the first that fails.
  async exec(
    this: Ref<this>,
    sql: string,
  ): Promise<void> throws MysqlError | IoError | AbortError {
    const none: SqlValue[] = [];
    await this.exchange(sql, none, true);
  }

  // std:db's Database, whose query, queryOne, execute and exec call these, the error as a value.
  dialect(): Dialect {
    return "mysql";
  }

  async rowsJson(
    this: Ref<this>,
    sql: string,
    params: DbValue[],
  ): Promise<string[] | DatabaseError | IoError> {
    const values = widened(params);
    try {
      const outcome = await this.exchange(sql, values, false);
      return outcome.rows;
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
      const outcome = await this.exchange(sql, values, false);
      return outcome.affected;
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

  private async exchange(
    this: Ref<this>,
    sql: string,
    params: Ref<SqlValue[]>,
    simple: boolean,
  ): Promise<Outcome> throws MysqlError | IoError | AbortError {
    let traced = __traceQuery("mysql", sql.clone());
    try {
      const out = await this.onConnection(sql, params, simple);
      __traceDone(traced, null);
      return out;
    } catch (e) {
      __traceDone(traced, e.message);
      throw e;
    }
  }

  private async onConnection(
    this: Ref<this>,
    sql: string,
    params: Ref<SqlValue[]>,
    simple: boolean,
  ): Promise<Outcome> throws MysqlError | IoError | AbortError {
    const state = this.state.clone();
    const _permit = await state.gate.acquire();
    if (state.closed.load()) throw new IoError(CLOSED);
    let conn = await taken(state, this.config);
    let result: Outcome | MysqlError;
    if (simple) result = await conn.simple(sql);
    else result = await conn.run(sql, params);
    await returned(state, conn);
    if (result instanceof MysqlError) throw result;
    return result;
  }

  // A transaction on a connection of its own, begun now. It holds one of the pool's max
  // connections until it commits or rolls back.
  async begin(
    this: Ref<this>,
  ): Promise<Transaction> throws MysqlError | IoError | AbortError {
    const state = this.state.clone();
    const permit = await state.gate.acquire();
    if (state.closed.load()) throw new IoError(CLOSED);
    let conn = await taken(state, this.config);
    const begun = await conn.simple("BEGIN");
    if (begun instanceof MysqlError) {
      await returned(state, conn);
      throw begun;
    }
    return new Transaction(conn, permit, state);
  }
}

const CLOSED = "the pool is closed; connect a new one with Pool.connect";

// std:db's values as this module's, which also take a Date.
function widened(params: Ref<DbValue[]>): SqlValue[] {
  let out: SqlValue[] = [];
  for (const p of params) out.push(p.clone());
  return out;
}

// A failure as std:db's Database gives it: the server's error as a DatabaseError coded by its
// SQLSTATE, an abort as an IoError coded ABORT_ERR.
function asDatabaseError(
  e: MysqlError | IoError | AbortError,
): DatabaseError | IoError {
  if (e instanceof MysqlError) return new DatabaseError(e.message, e.sqlState);
  if (e instanceof IoError) return e;
  let aborted = new IoError(e.message);
  aborted.code = "ABORT_ERR";
  return aborted;
}

// An idle connection of the pool's, or a new one.
async function taken(
  state: Ref<shared<Shared>>,
  config: Ref<Config>,
): Promise<Conn> throws MysqlError | IoError | AbortError {
  const idle = state.idle.update((cs) => cs.pop());
  if (idle === null) return await Conn.open(config);
  return idle;
}

// A connection whose server answered goes back among the idle ones: a transaction left open is
// rolled back first, since the pool's next statement may run on another connection.
async function returned(
  state: Ref<shared<Shared>>,
  conn: Conn,
): Promise<void> throws IoError | AbortError {
  let c = conn;
  if (c.ended) return;
  if ((c.status & IN_TRANSACTION) !== 0) await c.simple("ROLLBACK");
  if ((c.status & IN_TRANSACTION) !== 0) return;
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
// server without committing it. MySQL commits a transaction itself before a statement that
// changes a table's definition, as CREATE TABLE or ALTER TABLE.
export class Transaction {
  private conn: Conn[];
  private permit: Permit[];
  private state: shared<Shared>;

  constructor(conn: Conn, permit: Permit, state: shared<Shared>) {
    this.conn = [conn];
    this.permit = [permit];
    this.state = state;
  }

  // The rows sql gives, each read by column name into a T.
  async query<T>(
    this: Mut<this>,
    sql: string,
    params: SqlValue[] = [],
  ): Promise<T[]> throws MysqlError | RowError | IoError | AbortError {
    const outcome = await this.exchange(sql, params, false);
    return rowsAs<T>(outcome.rows);
  }

  // The rows a query std:query compiled gives, typed by what it selected.
  async executeQuery<T>(
    this: Mut<this>,
    q: Ref<CompiledQuery<T>>,
  ): Promise<T[]> throws MysqlError | RowError | IoError | AbortError {
    let params: SqlValue[] = [];
    for (const p of q.parameters) params.push(p.clone());
    return await this.query<T>(q.sql, params);
  }

  // Runs a compiled write query and returns its affectedRows and AUTO_INCREMENT insertId.
  async runQuery<T>(
    this: Mut<this>,
    q: Ref<CompiledQuery<T>>,
  ): Promise<RunResult> throws MysqlError | IoError | AbortError {
    let params: SqlValue[] = [];
    for (const p of q.parameters) params.push(p.clone());
    return await this.run(q.sql, params);
  }

  // The first row sql gives as a T, or null when it gives none.
  async queryOne<T>(
    this: Mut<this>,
    sql: string,
    params: SqlValue[] = [],
  ): Promise<T | null> throws MysqlError | RowError | IoError | AbortError {
    let rows = await this.query<T>(sql, params);
    let first = rows.splice(0, 1);
    return first.pop();
  }

  // How many rows sql inserted, deleted, or for an UPDATE matched.
  async execute(
    this: Mut<this>,
    sql: string,
    params: SqlValue[] = [],
  ): Promise<i64> throws MysqlError | IoError | AbortError {
    const outcome = await this.exchange(sql, params, false);
    return outcome.affected;
  }

  // What sql changed, with the AUTO_INCREMENT id it inserted.
  async run(
    this: Mut<this>,
    sql: string,
    params: SqlValue[] = [],
  ): Promise<RunResult> throws MysqlError | IoError | AbortError {
    const outcome = await this.exchange(sql, params, false);
    return { affectedRows: outcome.affected, insertId: outcome.insertId };
  }

  // Runs every statement in sql in order, stopping at the first that fails.
  async exec(
    this: Mut<this>,
    sql: string,
  ): Promise<void> throws MysqlError | IoError | AbortError {
    const none: SqlValue[] = [];
    await this.exchange(sql, none, true);
  }

  // Marks a point rollbackTo can undo the transaction back to, keeping what came before it.
  async savepoint(
    this: Mut<this>,
    name: string,
  ): Promise<void> throws MysqlError | IoError | AbortError | TypeError {
    await this.exec("SAVEPOINT " + savepointName(name));
  }

  // Undoes what ran since the savepoint, which stays.
  async rollbackTo(
    this: Mut<this>,
    name: string,
  ): Promise<void> throws MysqlError | IoError | AbortError | TypeError {
    await this.exec("ROLLBACK TO SAVEPOINT " + savepointName(name));
  }

  // Forgets a savepoint and those after it, keeping what ran since.
  async release(
    this: Mut<this>,
    name: string,
  ): Promise<void> throws MysqlError | IoError | AbortError | TypeError {
    await this.exec("RELEASE SAVEPOINT " + savepointName(name));
  }

  // Makes what the transaction did last.
  async commit(
    this: Mut<this>,
  ): Promise<void> throws MysqlError | IoError | AbortError {
    await this.finish("COMMIT");
  }

  // Undoes everything the transaction did.
  async rollback(
    this: Mut<this>,
  ): Promise<void> throws MysqlError | IoError | AbortError {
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
  ): Promise<Outcome> throws MysqlError | IoError | AbortError {
    let conn = this.conn.pop();
    if (conn === null) throw new IoError(ENDED);
    const permit = this.permit.pop();
    let traced = __traceQuery("mysql", sql.clone());
    let result: Outcome | MysqlError;
    try {
      if (simple) result = await conn.simple(sql);
      else result = await conn.run(sql, params);
    } catch (e) {
      __traceDone(traced, e.message);
      throw e;
    }
    this.conn.push(conn);
    if (permit !== null) this.permit.push(permit);
    if (result instanceof MysqlError) {
      __traceDone(traced, result.message);
      throw result;
    }
    __traceDone(traced, null);
    return result;
  }

  // Ends the transaction with sql, giving the connection back to the pool, then the pool's place.
  private async finish(
    this: Mut<this>,
    sql: string,
  ): Promise<void> throws MysqlError | IoError | AbortError {
    let conn = this.conn.pop();
    if (conn === null) throw new IoError(ENDED);
    const _permit = this.permit.pop();
    let traced = __traceQuery("mysql", sql.clone());
    let result: Outcome | MysqlError;
    try {
      result = await conn.simple(sql);
      await returned(this.state, conn);
    } catch (e) {
      __traceDone(traced, e.message);
      throw e;
    }
    if (result instanceof MysqlError) {
      __traceDone(traced, result.message);
      throw result;
    }
    __traceDone(traced, null);
  }
}

const ENDED = "the transaction has ended; begin another with Pool.begin";

const MYSQL_SCHEMA =
  "CREATE TABLE IF NOT EXISTS fish_jobs (id BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY, queue VARCHAR(255) NOT NULL, payload LONGTEXT NOT NULL, state VARCHAR(16) NOT NULL DEFAULT 'ready', attempts BIGINT NOT NULL DEFAULT 0, max_attempts BIGINT NOT NULL, run_at BIGINT NOT NULL, claim VARCHAR(64) NULL, last_error TEXT NULL, priority BIGINT NOT NULL DEFAULT 0, unique_key VARCHAR(255) NULL, active_unique_key VARCHAR(255) GENERATED ALWAYS AS (IF(state = 'ready', unique_key, NULL)) STORED, cron VARCHAR(255) NULL, tz VARCHAR(128) NULL, repeat_key VARCHAR(255) NULL, INDEX fish_jobs_due (queue, state, run_at), INDEX fish_jobs_priority_due (queue, state, priority DESC, run_at, id), UNIQUE KEY fish_jobs_unique_active (queue, active_unique_key)) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4";

const MYSQL_ENQUEUE =
  "INSERT IGNORE INTO fish_jobs (queue, payload, max_attempts, run_at, priority, unique_key, cron, tz, repeat_key) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)";

const MYSQL_FIND_UNIQUE =
  "SELECT id FROM fish_jobs WHERE queue = ? AND unique_key = ? AND state = 'ready' LIMIT 1";

const MYSQL_LAPSED =
  "UPDATE fish_jobs SET state = 'dead', claim = NULL, last_error = ? WHERE queue = ? AND state = 'ready' AND attempts >= max_attempts AND run_at <= ?";

const MYSQL_SELECT_CLAIM =
  "SELECT id, queue, payload, attempts, max_attempts AS maxAttempts, priority, unique_key AS uniqueKey, cron, tz, repeat_key AS repeatKey FROM fish_jobs WHERE queue = ? AND state = 'ready' AND attempts < max_attempts AND run_at <= ? ORDER BY priority DESC, run_at ASC, id ASC LIMIT 1 FOR UPDATE SKIP LOCKED";

const MYSQL_MARK_CLAIMED =
  "UPDATE fish_jobs SET attempts = attempts + 1, run_at = ?, claim = ? WHERE id = ?";

type MysqlPreparedJob = {
  params: SqlValue[];
  uniqueKey: string | null;
};

type MysqlClaimedRow = {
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

function prepareMysqlJob(
  queue: Ref<string>,
  payload: Ref<string>,
  options: Ref<EnqueueOptions>,
): MysqlPreparedJob throws TypeError {
  const o: JobSettings = __jobSettings(options);
  const baseMs = Date.now() + o.delay;
  let runAt = baseMs;
  let uniqueKey = o.uniqueKey;
  let repeatKey = o.repeatKey;
  if (o.cron !== null) {
    const tzStr = o.tz ?? "utc";
    runAt = __nextCronSlot(o.cron, baseMs, tzStr.clone());
    const rk = __resolvedRepeatKey(
      o.cron,
      tzStr,
      payload,
      repeatKey,
      uniqueKey,
    );
    uniqueKey = __repeatSlotKey(rk, runAt);
    repeatKey = rk;
  }
  const params: SqlValue[] = [
    queue.clone(),
    payload.clone(),
    o.maxAttempts,
    runAt,
    o.priority,
    uniqueKey === null ? null : uniqueKey.clone(),
    o.cron === null ? null : o.cron.clone(),
    o.tz === null ? null : o.tz.clone(),
    repeatKey === null ? null : repeatKey.clone(),
  ];
  return { params, uniqueKey };
}

// Options for MysqlQueue.enqueue: the shared delay, maxAttempts, priority, uniqueKey, and
// repeating cron fields, plus an optional open Transaction to insert the job inside.
export type MysqlEnqueueOptions =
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

// A queue of jobs in the MySQL table fish_jobs. Workers on any number of pools and machines
// may claim from it at once using FOR UPDATE SKIP LOCKED; each due job goes to one of them.
export class MysqlQueue {
  private pool: Pool;
  private options: QueueSettings;

  private constructor(pool: Pool, options: QueueSettings) {
    this.pool = pool;
    this.options = options;
  }

  // The queue in pool's database, making fish_jobs when it is missing.
  static async open(
    pool: Pool,
    options: QueueOptions = {},
  ): Promise<MysqlQueue> throws MysqlError | IoError | AbortError | TypeError {
    const s = __queueSettings(options);
    await pool.exec(MYSQL_SCHEMA);
    return new MysqlQueue(pool, s);
  }

  // Another handle on the same pool and queue settings.
  clone(this: Ref<this>): MysqlQueue {
    return new MysqlQueue(this.pool.clone(), this.options.clone());
  }

  // Closes the underlying pool.
  async close(this: Ref<this>): Promise<void> {
    await this.pool.close();
  }

  // What 'await using' a queue awaits at the end of its scope: close().
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {
    await this.close();
  }

  // Adds a job to queue and gives its id. When options includes an open tx, inserts the job on
  // that transaction so it commits or rolls back with whatever else tx wrote. When uniqueKey
  // matches an active (waiting or running) job in the same queue, skips inserting a duplicate and
  // returns that active job's id.
  async enqueue(
    this: Ref<this>,
    queue: string,
    payload: string,
    options: MysqlEnqueueOptions = {},
  ): Promise<i64> throws
    MysqlError | RowError | IoError | AbortError | TypeError {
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
    const prepared = prepareMysqlJob(queue, payload, options);
    for (let attempt: i64 = 0; attempt < 3; attempt++) {
      const out = await this.pool.run(MYSQL_ENQUEUE, prepared.params.clone());
      if (out.affectedRows > 0) return out.insertId;
      if (prepared.uniqueKey === null) return out.insertId;
      const existing = await this.pool.queryOne<{ id: i64 }>(
        MYSQL_FIND_UNIQUE,
        [queue.clone(), prepared.uniqueKey.clone()],
      );
      if (existing !== null) return existing.id;
    }
    throw new MysqlError(
      "failed to enqueue unique job after retries",
      1062,
      "23000",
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
    MysqlError | RowError | IoError | AbortError | TypeError {
    const prepared = prepareMysqlJob(queue, payload, options);
    for (let attempt: i64 = 0; attempt < 3; attempt++) {
      const out = await tx.run(MYSQL_ENQUEUE, prepared.params.clone());
      if (out.affectedRows > 0) return out.insertId;
      if (prepared.uniqueKey === null) return out.insertId;
      const existing = await tx.queryOne<{ id: i64 }>(MYSQL_FIND_UNIQUE, [
        queue.clone(),
        prepared.uniqueKey.clone(),
      ]);
      if (existing !== null) return existing.id;
    }
    throw new MysqlError(
      "failed to enqueue unique job after retries",
      1062,
      "23000",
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
    MysqlError | RowError | IoError | AbortError | TypeError {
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
  ): Promise<i64> throws MysqlError | IoError | AbortError {
    return await this.pool.execute(
      "DELETE FROM fish_jobs WHERE queue = ? AND repeat_key = ? AND state = 'ready' AND claim IS NULL",
      [queue, repeatKey],
    );
  }

  // The highest-priority, oldest due job of queue, claimed atomically with FOR UPDATE SKIP LOCKED
  // for the queue's lease, or null when none is due. For a repeating job on its first attempt,
  // automatically schedules the next future cron slot with at-most-once deduplication.
  async claim(
    this: Ref<this>,
    queue: string,
  ): Promise<Job | null> throws MysqlError | RowError | IoError | AbortError {
    const now = Date.now();
    await this.pool.execute(MYSQL_LAPSED, [__LEASE_LAPSED, queue.clone(), now]);
    let tx = await this.pool.begin();
    let row: MysqlClaimedRow | null = null;
    try {
      row = await tx.queryOne<MysqlClaimedRow>(MYSQL_SELECT_CLAIM, [
        queue.clone(),
        now,
      ]);
      if (row === null) {
        await tx.commit();
        return null;
      }
      const claim = __claimToken();
      await tx.execute(MYSQL_MARK_CLAIMED, [
        now + this.options.lease,
        claim,
        row.id,
      ]);
      await tx.commit();
    } catch (e) {
      try {
        await tx.rollback();
      } catch (_rb) {}
      throw e;
    }
    const claimed = row!;
    const attempts = claimed.attempts + 1;
    if (attempts === 1 && claimed.cron !== null && claimed.repeatKey !== null) {
      try {
        const tzOpt = claimed.tz === null ? undefined : claimed.tz.clone();
        let nextSlot = __nextCronSlot(claimed.cron, now, tzOpt);
        let nextUniqueKey = __repeatSlotKey(claimed.repeatKey, nextSlot);
        if (claimed.uniqueKey !== null && nextUniqueKey === claimed.uniqueKey) {
          const tzOpt2 = claimed.tz === null ? undefined : claimed.tz.clone();
          nextSlot = __nextCronSlot(claimed.cron, nextSlot, tzOpt2);
          nextUniqueKey = __repeatSlotKey(claimed.repeatKey, nextSlot);
        }
        await this.pool.run(MYSQL_ENQUEUE, [
          claimed.queue.clone(),
          claimed.payload.clone(),
          claimed.maxAttempts,
          nextSlot,
          claimed.priority,
          nextUniqueKey,
          claimed.cron.clone(),
          claimed.tz === null ? null : claimed.tz.clone(),
          claimed.repeatKey.clone(),
        ]);
      } catch (_e) {
        // Ignore invalid stored cron or transient conflict so claim still returns the claimed job.
      }
    }
    return {
      id: claimed.id,
      queue: claimed.queue,
      payload: claimed.payload,
      attempts: attempts,
      maxAttempts: claimed.maxAttempts,
    };
  }

  // Ends a job that ran. False when its lease ran out and another worker claimed it again.
  async complete(
    this: Ref<this>,
    job: Ref<Job>,
  ): Promise<boolean> throws MysqlError | IoError | AbortError {
    const deleted = await this.pool.execute(
      "DELETE FROM fish_jobs WHERE id = ? AND attempts = ? AND state = 'ready'",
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
  ): Promise<boolean> throws MysqlError | IoError | AbortError {
    if (job.attempts >= job.maxAttempts) {
      const buried = await this.pool.execute(
        "UPDATE fish_jobs SET state = 'dead', claim = NULL, last_error = ? WHERE id = ? AND attempts = ? AND state = 'ready'",
        [error, job.id, job.attempts],
      );
      return buried > 0;
    }
    const due = Date.now() + __retryDelay(this.options.backoff, job.attempts);
    const rescheduled = await this.pool.execute(
      "UPDATE fish_jobs SET run_at = ?, claim = NULL, last_error = ? WHERE id = ? AND attempts = ? AND state = 'ready'",
      [due, error, job.id, job.attempts],
    );
    return rescheduled > 0;
  }

  // queue's dead letters, oldest first.
  async dead(
    this: Ref<this>,
    queue: string,
  ): Promise<DeadJob[]> throws MysqlError | RowError | IoError | AbortError {
    return await this.pool.query<DeadJob>(
      "SELECT id, queue, payload, attempts, COALESCE(last_error, '') AS error FROM fish_jobs WHERE queue = ? AND state = 'dead' ORDER BY id",
      [queue],
    );
  }

  // Puts a dead letter (including a lapsed last-attempt lease) back in its queue, due now with
  // its attempts reset. When queue is given, refuses to retry a job in another queue.
  async retry(
    this: Ref<this>,
    id: i64,
    queue?: string,
  ): Promise<boolean> throws MysqlError | IoError | AbortError {
    const now = Date.now();
    if (queue !== undefined && queue.length > 0) {
      const revived = await this.pool.execute(
        "UPDATE fish_jobs SET state = 'ready', attempts = 0, run_at = ?, claim = NULL, last_error = NULL WHERE id = ? AND queue = ? AND (state = 'dead' OR (state = 'ready' AND attempts >= max_attempts AND run_at <= ?))",
        [now, id, queue, now],
      );
      return revived > 0;
    }
    const revived = await this.pool.execute(
      "UPDATE fish_jobs SET state = 'ready', attempts = 0, run_at = ?, claim = NULL, last_error = NULL WHERE id = ? AND (state = 'dead' OR (state = 'ready' AND attempts >= max_attempts AND run_at <= ?))",
      [now, id, now],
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
      const now = Date.now();
      const cap = __clampListLimit(limit);
      const baseSql =
        "SELECT id, queue, payload, CASE WHEN state = 'dead' OR (state = 'ready' AND attempts >= max_attempts AND run_at <= ?) THEN 'dead' WHEN state = 'ready' AND claim IS NOT NULL AND run_at > ? THEN 'running' ELSE 'waiting' END AS state, attempts, max_attempts AS maxAttempts, run_at AS runAt, COALESCE(last_error, '') AS lastError FROM fish_jobs";
      let rows: __RawJobRow[] = [];
      if (queue !== undefined && queue.length > 0) {
        rows = await this.pool.query<__RawJobRow>(
          baseSql + " WHERE queue = ? ORDER BY id LIMIT ?",
          [now, now, queue, cap],
        );
      } else {
        rows = await this.pool.query<__RawJobRow>(
          baseSql + " ORDER BY id LIMIT ?",
          [now, now, cap],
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
