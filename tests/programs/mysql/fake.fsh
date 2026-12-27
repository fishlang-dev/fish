// A small MySQL server for the test, speaking protocol 4.1 with EOF packets: caching_sha2_password
// logins, a switch to mysql_native_password for the user "native", prepared statements for a few
// known SQL texts with binary rows, transactions, scripts of statements, and COM_QUIT, which it
// reports on quits.
import { sha1, sha256 } from "std:crypto";

const PASSWORD = "secret";

function le(n: i64, width: i64): u8[] {
  let out: u8[] = [];
  for (let i: i64 = 0; i < width; i++) out.push(((n >> (8 * i)) & 255) as u8);
  return out;
}

function getLe(b: Ref<u8[]>, at: i64, width: i64): i64 {
  let n: i64 = 0;
  for (let i: i64 = width - 1; i >= 0; i--) n = (n << 8) | (b[(at + i) as usize] as i64);
  return n;
}

function add(out: Mut<u8[]>, more: Ref<u8[]>) {
  for (const b of more) out.push(b);
}

function cstring(s: string): u8[] {
  let out = new TextEncoder().encode(s);
  out.push(0);
  return out;
}

function lenenc(bytes: Ref<u8[]>): u8[] {
  let out: u8[] = [bytes.length as u8];
  add(out, bytes);
  return out;
}

function text(s: string): u8[] {
  return lenenc(new TextEncoder().encode(s));
}

function scramble(first: i64): u8[] {
  let out: u8[] = [];
  for (let i: i64 = 0; i < 20; i++) out.push((first + i) as u8);
  return out;
}

function xor(a: Ref<u8[]>, b: Ref<u8[]>): u8[] {
  let out: u8[] = [];
  for (let i: usize = 0; i < a.length; i++) out.push(a[i] ^ b[i]);
  return out;
}

function joined(a: Ref<u8[]>, b: Ref<u8[]>): u8[] {
  let out = a.clone();
  add(out, b);
  return out;
}

function native(salt: Ref<u8[]>): u8[] {
  const stage1 = sha1(PASSWORD);
  return xor(stage1, sha1(joined(salt, sha1(stage1.clone()))));
}

function cachingSha2(salt: Ref<u8[]>): u8[] {
  const stage1 = sha256(PASSWORD);
  return xor(stage1, sha256(joined(sha256(stage1.clone()), salt)));
}

function ok(affected: i64, insertId: i64, status: i64): u8[] {
  let out: u8[] = [0, affected as u8, insertId as u8];
  add(out, le(status, 2));
  add(out, le(0, 2));
  return out;
}

function err(errno: i64, state: string, message: string): u8[] {
  let out: u8[] = [0xff];
  add(out, le(errno, 2));
  out.push(35);
  add(out, new TextEncoder().encode(state + message));
  return out;
}

function eof(status: i64): u8[] {
  let out: u8[] = [0xfe, 0, 0];
  add(out, le(status, 2));
  return out;
}

function column(name: string, type: i64, flags: i64, charset: i64, length: i64): u8[] {
  let out = text("def");
  add(out, text("shop"));
  add(out, text("items"));
  add(out, text("items"));
  add(out, text(name));
  add(out, text(name));
  out.push(0x0c);
  add(out, le(charset, 2));
  add(out, le(length, 4));
  out.push(type as u8);
  add(out, le(flags, 2));
  out.push(0);
  add(out, le(0, 2));
  return out;
}

const SELECT = "SELECT id, name, note, ok, score, raw, born, price FROM items WHERE id > ?";
const KINDS = "DO ?, ?, ?, ?, ?, ?, ?";
const INSERT = "INSERT INTO items (name) VALUES (?)";
const DUPLICATE = "INSERT INTO items (id) VALUES (?)";
const BEGIN = "START TRANSACTION";

// How many ? a statement the server knows takes, or -1 for one it refuses.
function parameters(sql: Ref<string>): i64 {
  if (sql === SELECT || sql === INSERT || sql === DUPLICATE) return 1;
  if (sql === KINDS) return 7;
  if (sql === BEGIN) return 0;
  return -1;
}

function columns(): u8[][] {
  return [column("id", 8, 0x1003, 63, 20), column("name", 253, 0, 45, 400), column("note", 253, 0, 45, 400), column("ok", 1, 0, 63, 1), column("score", 5, 0, 63, 22), column("raw", 252, 0x90, 63, 65535), column("born", 12, 0x80, 63, 26), column("price", 246, 0, 63, 10)];
}

function double(x: f64): u8[] {
  let view = new DataView(new ArrayBuffer(8));
  view.setFloat64(0, x, true);
  let out: u8[] = [];
  for (let i: i64 = 0; i < 8; i++) out.push(view.getUint8(i));
  return out;
}

// One binary row of the SELECT; note is null when it isn't given, and name too when named is false.
function row(id: i64, named: boolean, note: string | null, good: boolean, score: f64, raw: u8[], born: u8[], price: string): u8[] {
  let nulls: i64 = 0;
  if (!named) nulls |= 1 << 3;
  if (note === null) nulls |= 1 << 4;
  let out: u8[] = [0];
  add(out, le(nulls, 2));
  add(out, le(id, 8));
  if (named) add(out, text(id === 1 ? "pen's \"best\"" : "cup"));
  if (note !== null) add(out, text(note));
  out.push(good ? 1 : 0);
  add(out, double(score));
  add(out, lenenc(raw));
  add(out, born);
  add(out, text(price));
  return out;
}

// The rows the SELECT gives for its parameter: two for 0, one with a null name for 99, one
// whose name says it is as long as an i64 holds for 98, none else.
function rows(from: i64): u8[][] {
  if (from === 0) return [row(1, true, null, true, 1.25, [1, 2], [11, 232, 7, 5, 6, 7, 8, 9, 32, 161, 7, 0], "3.50"), row(2, true, "blue", false, -0.5, [], [4, 178, 7, 1, 1], "-1.00")];
  if (from === 98) {
    let huge: u8[] = [0, 0, 0];
    add(huge, le(4, 8));
    huge.push(0xfe);
    add(huge, le(9223372036854775807, 8));
    return [huge];
  }
  if (from === 99) return [row(3, false, null, false, 0.0, [], [0], "0.00")];
  return [];
}

// The parameters of a COM_STMT_EXECUTE, each as its type's name and value.
function described(p: Ref<u8[]>, count: i64): string[] {
  let out: string[] = [];
  const bitmap = (count + 7) / 8;
  let types = 10 + bitmap + 1;
  let at = types + 2 * count;
  for (let i: i64 = 0; i < count; i++) {
    const type = p[(types + 2 * i) as usize] as i64;
    if ((((p[(10 + i / 8) as usize] as i64) >> (i % 8)) & 1) === 1) {
      out.push("NULL");
      continue;
    }
    if (type === 8) {
      out.push("LONGLONG " + String(getLe(p, at, 8)));
      at += 8;
    } else if (type === 1) {
      out.push("TINY " + String(p[at as usize]));
      at += 1;
    } else if (type === 5) {
      let view = new DataView(new ArrayBuffer(8));
      for (let k: i64 = 0; k < 8; k++) view.setUint8(k, p[(at + k) as usize]);
      out.push("DOUBLE " + String(view.getFloat64(0, true)));
      at += 8;
    } else {
      const n = p[at as usize] as i64;
      const bytes = p.slice(at + 1, at + 1 + n);
      out.push((type === 252 ? "BLOB " + bytes.toHex() : type === 253 ? "VAR_STRING " + new TextDecoder().decode(bytes) : "type " + String(type)));
      at += 1 + n;
    }
  }
  return out;
}

class Session {
  conn: TcpStream;
  buffer: u8[] = [];
  seq: i64 = 0;
  inTransaction: boolean = false;
  constructor(conn: TcpStream) {
    this.conn = conn;
  }

  // The status flags an OK carries: autocommit, and a transaction when one is open.
  status(this: Ref<this>): i64 {
    return this.inTransaction ? 3 : 2;
  }

  // The next packet's payload, or null once the client has gone.
  async next(this: Mut<this>): Promise<u8[] | null> throws IoError | AbortError {
    while ((this.buffer.length as i64) < 4 || (this.buffer.length as i64) < 4 + getLe(this.buffer, 0, 3)) {
      const got = await this.conn.read(65536);
      if (got.length === 0) return null;
      add(this.buffer, got);
    }
    const length = getLe(this.buffer, 0, 3);
    this.seq = (this.buffer[3] as i64) + 1;
    const payload = this.buffer.slice(4, 4 + length);
    this.buffer.splice(0, 4 + length);
    return payload;
  }

  async send(this: Mut<this>, payloads: u8[][]): Promise<void> throws IoError | AbortError {
    let out: u8[] = [];
    for (const p of payloads) {
      add(out, le(p.length as i64, 3));
      out.push(this.seq as u8);
      this.seq += 1;
      add(out, p);
    }
    await this.conn.write(out);
  }
}

export async function fakeMysql(quits: Channel<string>): Promise<i64> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  spawn(accepting(listener, quits));
  return port;
}

async function accepting(listener: TcpListener, quits: Channel<string>): Promise<void> {
  while (true) {
    try {
      const conn = await listener.accept();
      spawn(serving(new Session(conn), quits.clone()));
    } catch (e) {
      return;
    }
  }
}

// Logs a client in, true when its password was right.
async function login(s: Mut<Session>): Promise<boolean> throws IoError | AbortError {
  let hello: u8[] = [10];
  add(hello, cstring("8.0.36-fake"));
  add(hello, le(7, 4));
  // go-sql-driver/mysql's test scramble, whose answer for this password the test holds.
  const salt: u8[] = [10, 47, 74, 111, 75, 73, 34, 48, 88, 76, 114, 74, 37, 13, 3, 80, 82, 2, 23, 21];
  add(hello, salt.slice(0, 8));
  hello.push(0);
  const caps: i64 = 1 | 2 | 4 | 8 | 0x200 | 0x2000 | 0x8000 | 0x10000 | 0x20000 | 0x40000 | 0x80000 | 0x200000;
  add(hello, le(caps & 0xffff, 2));
  hello.push(45);
  add(hello, le(2, 2));
  add(hello, le(caps >> 16, 2));
  hello.push(21);
  for (let i = 0; i < 10; i++) hello.push(0);
  add(hello, salt.slice(8, 20));
  hello.push(0);
  add(hello, cstring("caching_sha2_password"));
  s.seq = 0;
  await s.send([hello]);
  const response = await s.next();
  if (response === null) return false;
  let at: i64 = 32;
  let end = at;
  while (response[end as usize] !== 0) end++;
  const user = new TextDecoder().decode(response.slice(at, end));
  at = end + 1;
  const n = response[at as usize] as i64;
  const token = response.slice(at + 1, at + 1 + n);
  at = at + 1 + n;
  let database = "";
  if ((response[0] & 8) !== 0) {
    end = at;
    while (response[end as usize] !== 0) end++;
    database = new TextDecoder().decode(response.slice(at, end));
  }
  console.log("login", user, database.length > 0 ? "to " + database : "to no database");
  let right = token.toHex() === cachingSha2(salt).toHex();
  if (right) console.log("caching_sha2_password:", token.toHex());
  if (user === "native") {
    const second = scramble(40);
    let change: u8[] = [0xfe];
    add(change, cstring("mysql_native_password"));
    add(change, second);
    change.push(0);
    await s.send([change]);
    const answer = await s.next();
    if (answer === null) return false;
    right = answer.toHex() === native(second).toHex();
  } else if (right) {
    const fast: u8[] = [1, 3];
    await s.send([fast]);
  }
  if (!right) {
    await s.send([err(1045, "28000", "Access denied for user '" + user + "'@'localhost' (using password: YES)")]);
    return false;
  }
  await s.send([ok(0, 0, 2)]);
  return true;
}

async function serving(session: Session, quits: Channel<string>): Promise<void> {
  let s = session;
  try {
    const allowed = await login(s);
    if (!allowed) return;
    let statements: string[] = [];
    while (true) {
      const p = await s.next();
      if (p === null) return;
      const command = p[0];
      if (command === 0x01) {
        await quits.send("quit");
        return;
      }
      if (command === 0x03) {
        const sql = new TextDecoder().decode(p.slice(1));
        if (!sql.includes(";")) {
          console.log("fake:", sql);
          if (sql === "SELECT too_long") {
            // A column whose first field says it is as long as an i64 goes.
            const count: u8[] = [1];
            const wrong: u8[] = [0xfe, 255, 255, 255, 255, 255, 255, 255, 127];
            await s.send([count, wrong]);
            continue;
          }
          if (sql === "COMMIT" || sql === "ROLLBACK") s.inTransaction = false;
          else if (sql === "BEGIN") s.inTransaction = true;
          await s.send([ok(0, 0, s.status())]);
          continue;
        }
        const count = sql.split(";").length as i64;
        console.log("fake: a script of", count, "statements");
        let replies: u8[][] = [];
        for (let i: i64 = 0; i < count; i++) replies.push(ok(0, 0, i + 1 < count ? 2 | 8 : 2));
        await s.send(replies);
        continue;
      }
      if (command === 0x16) {
        const sql = new TextDecoder().decode(p.slice(1));
        const takes = parameters(sql);
        if (takes < 0) {
          await s.send([err(1064, "42000", "You have an error in your SQL syntax near '" + sql + "'")]);
          continue;
        }
        statements.push(sql);
        const cols: u8[][] = sql === SELECT ? columns() : [];
        let first: u8[] = [0];
        add(first, le(statements.length as i64, 4));
        add(first, le(cols.length as i64, 2));
        add(first, le(takes, 2));
        first.push(0);
        add(first, le(0, 2));
        let replies: u8[][] = [first];
        if (takes > 0) {
          for (let i: i64 = 0; i < takes; i++) replies.push(column("?", 253, 0, 63, 0));
          replies.push(eof(2));
        }
        if (cols.length > 0) {
          for (const c of cols) replies.push(c.clone());
          replies.push(eof(2));
        }
        await s.send(replies);
        continue;
      }
      if (command === 0x17) {
        const sql = statements[(getLe(p, 1, 4) - 1) as usize].clone();
        if (sql === SELECT) {
          let replies: u8[][] = [[8]];
          for (const c of columns()) replies.push(c.clone());
          replies.push(eof(2));
          for (const r of rows(getLe(p, 10 + 2 + 2, 8))) replies.push(r.clone());
          replies.push(eof(2));
          await s.send(replies);
        } else if (sql === KINDS) {
          console.log("fake params:", described(p, 7).join(" | "));
          await s.send([ok(0, 0, 2)]);
        } else if (sql === INSERT) await s.send([ok(1, 42, s.status())]);
        else if (sql === DUPLICATE) await s.send([err(1062, "23000", "Duplicate entry '1' for key 'items.PRIMARY'")]);
        else {
          s.inTransaction = true;
          await s.send([ok(0, 0, 3)]);
        }
      }
    }
  } catch (e) {
    return;
  }
}
