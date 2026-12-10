// A scripted server speaking Postgres's wire protocol, for tests/unit/postgres.fsh. Run as
// `fake <dir> <auth> <scenario> <close after ms>`: it listens on 127.0.0.1, writes its URL to
// <dir>/url, and answers each statement as the scenario says. What it saw is written to
// <dir>/state.json whenever it changes, always before the reply that lets a client go on, so a test
// reads it once its client has exited. A rule the client breaks is recorded there rather than
// thrown. With a delay other than 0 it exits that long after starting, so a client waiting on a
// server that sent all it will sees the connection close.
import { createHash, createHmac, pbkdf2Sync, randomBytes } from "crypto";
import { renameSync, writeFileSync } from "node:fs";

const USER = "fish";
const M32: i64 = 4294967295;

type State = { connections: i64; mostBusy: i64; count: i64; first: string; order: string[]; sqls: string[]; problems: string[] };

type Server = { dir: string; auth: string; scenario: string; password: string; state: Lock<State>; ids: Atomic<i64>; busy: Atomic<i64> };

type Column = { name: string; oid: i64 };

type Answer = { columns: Column[]; rows: (string | null)[][]; tag: string; error: string[]; drop: boolean; status: string; delay: i64; raw: u8[] | null };

function add(out: Mut<u8[]>, more: Ref<u8[]>) {
  for (const b of more) out.push(b);
}

function be(n: i64, width: i64): u8[] {
  let out: u8[] = [];
  for (let i: i64 = width - 1; i >= 0; i--) out.push(((n >> (8 * i)) & 255) as u8);
  return out;
}

// A big-endian signed integer of `width` bytes at `at`.
function signed(b: Ref<u8[]>, at: i64, width: i64): i64 {
  let n: i64 = 0;
  for (let i: i64 = 0; i < width; i++) n = (n << 8) | (b[(at + i) as usize] as i64);
  const top: i64 = 1 << (8 * width - 1);
  return n >= top ? n - 2 * top : n;
}

// Where the next 0 byte is from `from`, or the length when there is none.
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

function message(kind: string, body: Ref<u8[]>): u8[] {
  let out: u8[] = [bytes(kind)[0]];
  add(out, be((body.length as i64) + 4, 4));
  add(out, body);
  return out;
}

function lengthOnly(kind: string, length: i64): u8[] {
  let out: u8[] = [bytes(kind)[0]];
  add(out, be(length, 4));
  return out;
}

function ready(status: string): u8[] {
  return message("Z", bytes(status));
}

function errorResponse(code: string, text: string, detail: string): u8[] {
  const d = detail === "" ? "" : "D" + detail + "\0";
  return message("E", bytes("SERROR\0VERROR\0C" + code + "\0M" + text + "\0" + d + "\0"));
}

// A NotificationResponse from backend 4242.
function notification(channel: string, payload: string): u8[] {
  let body = be(4242, 4);
  add(body, cstring(channel));
  add(body, cstring(payload));
  return message("A", body);
}

// A RowDescription of one text column, 'who'.
function present(): u8[] {
  let body = be(1, 2);
  add(body, cstring("who"));
  add(body, be(0, 4));
  add(body, be(0, 2));
  add(body, be(25, 4));
  add(body, be(-1, 2));
  add(body, be(-1, 4));
  add(body, be(0, 2));
  return message("T", body);
}

// RFC 1321's MD5, which std's createHash doesn't offer; words are kept in i64 and masked to 32 bits.
function md5(input: Ref<u8[]>): u8[] {
  const shifts: i64[][] = [[7, 12, 17, 22], [5, 9, 14, 20], [4, 11, 16, 23], [6, 10, 15, 21]];
  let k: i64[] = [];
  for (let i: i64 = 0; i < 64; i++) k.push(Math.floor(Math.abs(Math.sin((i + 1) as f64)) * 4294967296) as i64);
  let msg = input.clone();
  msg.push(128);
  while (msg.length % 64 !== 56) msg.push(0);
  const bits = (input.length as i64) * 8;
  for (let i: i64 = 0; i < 8; i++) msg.push(((bits >> (8 * i)) & 255) as u8);
  let h: i64[] = [0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476];
  for (let chunk: i64 = 0; chunk < (msg.length as i64); chunk += 64) {
    let w: i64[] = [];
    for (let j: i64 = 0; j < 16; j++) {
      const at = chunk + 4 * j;
      w.push((msg[at as usize] as i64) | ((msg[(at + 1) as usize] as i64) << 8) | ((msg[(at + 2) as usize] as i64) << 16) | ((msg[(at + 3) as usize] as i64) << 24));
    }
    let a = h[0];
    let b = h[1];
    let c = h[2];
    let d = h[3];
    for (let i: i64 = 0; i < 64; i++) {
      let f = b ^ c ^ d;
      let g = (3 * i + 5) % 16;
      if (i < 16) {
        f = (b & c) | ((b ^ M32) & d);
        g = i;
      } else if (i < 32) {
        f = (d & b) | ((d ^ M32) & c);
        g = (5 * i + 1) % 16;
      } else if (i >= 48) {
        f = c ^ (b | (d ^ M32));
        g = (7 * i) % 16;
      }
      f = (f + a + k[i as usize] + w[g as usize]) & M32;
      const s = shifts[(i >> 4) as usize][(i % 4) as usize];
      a = d;
      d = c;
      c = b;
      b = (b + (((f << s) | (f >> (32 - s))) & M32)) & M32;
    }
    h[0] = (h[0] + a) & M32;
    h[1] = (h[1] + b) & M32;
    h[2] = (h[2] + c) & M32;
    h[3] = (h[3] + d) & M32;
  }
  let out: u8[] = [];
  for (const word of h) {
    for (let i: i64 = 0; i < 4; i++) out.push(((word >> (8 * i)) & 255) as u8);
  }
  return out;
}

function save(dir: string, state: Ref<State>): void {
  try {
    writeFileSync(dir + "/state.part", JSON.stringify(state));
    renameSync(dir + "/state.part", dir + "/state.json");
  } catch (e) {
    assert(false, "can't write the state: " + e.message);
  }
}

function check(server: Ref<shared<Server>>, ok: boolean, what: string): void {
  if (ok) return;
  const dir = server.dir;
  server.state.update((s) => {
    s.problems.push(what);
    save(dir, s);
  });
}

function answer(tag: string): Answer {
  return { columns: [], rows: [], tag, error: [], drop: false, status: "I", delay: 0, raw: null };
}

function rows(columns: Column[], rows: (string | null)[][], tag: string): Answer {
  let a = answer(tag);
  a.columns = columns;
  a.rows = rows;
  return a;
}

function failed(code: string, text: string, detail: string, status: string): Answer {
  let a = answer("");
  a.error = [code, text, detail];
  a.status = status;
  return a;
}

function raw(parts: u8[][]): Answer {
  let a = answer("");
  let out: u8[] = [];
  for (const p of parts) add(out, p);
  a.raw = out;
  return a;
}

function col(name: string, oid: i64): Column {
  return { name, oid };
}

// What the scenario answers `sql`, run with `params`.
function answerFor(scenario: string, sql: string, params: Ref<(string | null)[]>): Answer {
  if (scenario === "who") return rows([col("who", 25)], [["fish"]], "SELECT 1");
  if (scenario === "concurrent") {
    const n = (parseInt(params[0] ?? "0") ?? 0) * 10;
    let a = rows([col("n", 20)], [[String(n)]], "SELECT 1");
    a.delay = 30;
    return a;
  }
  if (scenario === "queries") {
    if (sql === "select everything") {
      const columns = [col("id", 20), col("name", 25), col("note", 25), col("ok", 16), col("score", 701), col("small", 21), col("raw", 17), col("doc", 3802), col("price", 1700), col("extra", 25)];
      return rows(columns, [["7", "it's", null, "t", "2.5", "-3", "\\x00ff", "{\"a\": [1, true]}", "12.50", "ignored"], ["9007199254740993", "", "n", "f", "-0.125", "32767", "\\x", "null", "0", null]], "SELECT 2");
    }
    if (sql === "fail") return failed("22012", "division by zero", "it was zero", "I");
    if (sql === "update") return answer("UPDATE 3");
    if (sql === "break") {
      let a = answer("");
      a.drop = true;
      return a;
    }
    if (sql === "fail in transaction") return failed("25P02", "current transaction is aborted", "", "E");
    if (sql === "after") return answer("INSERT 0 1");
    return rows([col("id", 20)], [], "SELECT 0");
  }
  if (scenario === "short-description") {
    let t = be(1, 2);
    add(t, cstring("who"));
    return raw([message("1", []), message("2", []), message("T", t), ready("I")]);
  }
  if (scenario === "long-value") {
    let d = be(1, 2);
    add(d, be(1000, 4));
    return raw([message("1", []), message("2", []), present(), message("D", d), ready("I")]);
  }
  if (scenario === "wrong-count") {
    let d = be(0, 2);
    add(d, be(3, 4));
    add(d, bytes("abc"));
    return raw([message("1", []), message("2", []), present(), message("D", d), ready("I")]);
  }
  if (scenario === "short-length") return raw([message("1", []), lengthOnly("N", -5), new Array(64).fill(0 as u8)]);
  if (scenario === "huge") return raw([message("1", []), lengthOnly("D", 1073741829)]);
  if (scenario === "copy" && sql === "copy") {
    let g: u8[] = [0];
    add(g, be(0, 2));
    return raw([message("1", []), message("2", []), message("n", []), message("G", g)]);
  }
  return answer("SELECT 0");
}

// The SCRAM challenge a hostile scenario sends in place of an honest one, or "".
function challenge(scenario: string, nonce: string): string {
  if (scenario === "nonce") return "r=attacker,s=c2FsdA==,i=4096";
  if (scenario === "no-iterations") return "r=" + nonce + "x,s=c2FsdA==,i=0";
  if (scenario === "many-iterations") return "r=" + nonce + "x,s=c2FsdA==,i=2147483647";
  return "";
}

function xored(a: Ref<u8[]>, b: Ref<u8[]>): u8[] {
  let out: u8[] = [];
  for (let i: usize = 0; i < a.length; i++) out.push(a[i] ^ (i < b.length ? b[i] : 0));
  return out;
}

// The state is written as it changes, holding the thread, so it is on disk before the reply goes.
@allow("blocking")
class Session {
  conn: TcpStream;
  server: shared<Server>;
  id: i64;
  buffer: u8[] = [];
  sql: string = "";
  params: (string | null)[] = [];
  md5Salt: u8[] = [];
  scramFirst: string = "";
  serverFirst: string = "";
  salted: u8[] = [];

  constructor(conn: TcpStream, server: shared<Server>, id: i64) {
    this.conn = conn;
    this.server = server;
    this.id = id;
  }

  // The next `width` bytes past what was taken, read as they come, or null at the end.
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

  async finishAuth(this: Mut<this>): Promise<void> throws IoError | AbortError {
    let out = message("R", be(0, 4));
    let s = cstring("server_version");
    add(s, cstring("17.0"));
    add(out, message("S", s));
    let k = be(1, 4);
    add(k, be(2, 4));
    add(out, message("K", k));
    add(out, ready("I"));
    await this.conn.write(out);
  }

  async refuse(this: Mut<this>): Promise<void> throws IoError | AbortError {
    await this.conn.write(errorResponse("28P01", "password authentication failed for user \"" + USER + "\"", ""));
  }

  // Answers a password message; false once the connection is to end.
  async onPassword(this: Mut<this>, body: Ref<u8[]>): Promise<boolean> throws IoError | AbortError {
    const auth = this.server.auth;
    const password = this.server.password;
    const given = decoded(body, 0, (body.length as i64) - 1);
    if (auth === "cleartext" || auth === "md5") {
      let wanted = password;
      if (auth === "md5") {
        let inner = bytes(md5(bytes(password + USER)).toHex());
        add(inner, this.md5Salt);
        wanted = "md5" + md5(inner).toHex();
      }
      if (given !== wanted) {
        await this.refuse();
        return false;
      }
      await this.finishAuth();
      return true;
    }
    if (this.scramFirst === "") {
      const end = zero(body, 0);
      const mechanism = decoded(body, 0, end);
      check(this.server, mechanism === "SCRAM-SHA-256", "the mechanism is " + mechanism);
      const at = end + 1;
      const initial = decoded(body, at + 4, at + 4 + signed(body, at, 4));
      check(this.server, initial.startsWith("n,,n=,r="), "the initial message is " + initial);
      this.scramFirst = initial.slice(3);
      const nonce = this.scramFirst.slice(5);
      const salt = randomBytes(16);
      const forged = challenge(this.server.scenario, nonce);
      this.serverFirst = forged !== "" ? forged : "r=" + nonce + "server-nonce,s=" + salt.toBase64() + ",i=4096";
      this.salted = pbkdf2Sync(password, salt, 4096, 32, "sha256");
      let out = be(11, 4);
      add(out, bytes(this.serverFirst));
      await this.conn.write(message("R", out));
      return true;
    }
    const final = decoded(body, 0, body.length as i64);
    const cut = final.lastIndexOf(",p=");
    const withoutProof = final.slice(0, cut);
    const wanted = "c=biws,r=" + this.serverFirst.split(",")[0].slice(2);
    check(this.server, withoutProof === wanted, "the final message without its proof is " + withoutProof + ", not " + wanted);
    let proof: u8[] = [];
    try {
      proof = u8.fromBase64(final.slice(cut + 3));
    } catch (_e) {
      check(this.server, false, "the proof isn't base64: " + final.slice(cut + 3));
    }
    const authMessage = this.scramFirst + "," + this.serverFirst + "," + withoutProof;
    const clientKey = createHmac("sha256", this.salted.clone()).update("Client Key").digest();
    const storedKey = createHash("sha256").update(clientKey).digest();
    const signature = createHmac("sha256", storedKey.clone()).update(authMessage).digest();
    const proven = createHash("sha256").update(xored(proof, signature)).digest();
    if (proven.toHex() !== storedKey.toHex()) {
      await this.refuse();
      return false;
    }
    const serverKey = createHmac("sha256", this.salted.clone()).update("Server Key").digest();
    const verifier = this.server.scenario === "forge" ? randomBytes(32) : createHmac("sha256", serverKey.clone()).update(authMessage).digest();
    let out = be(12, 4);
    add(out, bytes("v=" + verifier.toBase64()));
    await this.conn.write(message("R", out));
    await this.finishAuth();
    return true;
  }

  // Records a simple statement, or what a COPY was failed with.
  seenSimple(this: Ref<this>, sql: string): void {
    const dir = this.server.dir;
    const id = this.id;
    this.server.state.update((s) => {
      if (s.count === 0) s.first = "{\"conn\":" + String(id) + ",\"simple\":" + JSON.stringify(sql) + "}";
      s.count += 1;
      s.order.push(String(id) + ": " + sql);
      s.sqls.push(sql);
      save(dir, s);
    });
  }

  // Answers a Sync; false once the connection is to end.
  async onSync(this: Mut<this>): Promise<boolean> throws IoError | AbortError {
    const dir = this.server.dir;
    const id = this.id;
    const sql = this.sql;
    const params = this.params.clone();
    const busy = this.server.busy.add(1) + 1;
    this.server.state.update((s) => {
      if (s.count === 0) s.first = "{\"conn\":" + String(id) + ",\"sql\":" + JSON.stringify(sql) + ",\"params\":" + JSON.stringify(params) + "}";
      s.count += 1;
      s.order.push(String(id) + ": " + sql);
      s.sqls.push(sql);
      if (busy > s.mostBusy) s.mostBusy = busy;
      save(dir, s);
    });
    const a = answerFor(this.server.scenario, this.sql, this.params);
    if (a.delay > 0) await sleep(a.delay);
    this.server.busy.add(-1);
    if (a.drop) return false;
    const r = a.raw;
    if (r !== null) {
      await this.conn.write(r);
      return true;
    }
    let out = message("1", []);
    add(out, message("2", []));
    if (a.error.length > 0) add(out, errorResponse(a.error[0], a.error[1], a.error[2]));
    else {
      if (a.columns.length === 0) add(out, message("n", []));
      else {
        let t = be(a.columns.length as i64, 2);
        for (const c of a.columns) {
          add(t, cstring(c.name));
          add(t, be(0, 4));
          add(t, be(0, 2));
          add(t, be(c.oid, 4));
          add(t, be(-1, 2));
          add(t, be(-1, 4));
          add(t, be(0, 2));
        }
        add(out, message("T", t));
      }
      for (const row of a.rows) {
        let d = be(row.length as i64, 2);
        for (const v of row) {
          if (v === null) add(d, be(-1, 4));
          else {
            const b = bytes(v);
            add(d, be(b.length as i64, 4));
            add(d, b);
          }
        }
        add(out, message("D", d));
      }
      add(out, message("C", cstring(a.tag)));
    }
    add(out, ready(a.status));
    await this.conn.write(out);
    return true;
  }

  // Answers one message after the startup; false once the connection is to end.
  async onMessage(this: Mut<this>, kind: u8, body: Ref<u8[]>): Promise<boolean> throws IoError | AbortError {
    if (kind === 112) return await this.onPassword(body);
    if (kind === 80) {
      const nameEnd = zero(body, 0);
      const sqlEnd = zero(body, nameEnd + 1);
      this.sql = decoded(body, nameEnd + 1, sqlEnd);
      check(this.server, signed(body, sqlEnd + 1, 2) === 0, "a Parse names parameter types");
    } else if (kind === 66) {
      let at = zero(body, zero(body, 0) + 1) + 1;
      check(this.server, signed(body, at, 2) === 0, "a Bind gives parameter formats");
      const count = signed(body, at + 2, 2);
      at += 4;
      let params: (string | null)[] = [];
      for (let i: i64 = 0; i < count; i++) {
        const length = signed(body, at, 4);
        at += 4;
        if (length < 0) params.push(null);
        else {
          params.push(decoded(body, at, at + length));
          at += length;
        }
      }
      this.params = params;
    } else if (kind === 83) return await this.onSync();
    else if (kind === 102) {
      this.seenSimple("CopyFail: " + decoded(body, 0, (body.length as i64) - 1));
      let out = errorResponse("57014", "COPY from stdin failed", "");
      add(out, ready("I"));
      await this.conn.write(out);
    } else if (kind === 81) {
      const sql = decoded(body, 0, (body.length as i64) - 1);
      this.seenSimple(sql);
      let out = message("C", cstring(sql));
      add(out, ready("I"));
      // The listen scenario's first listening connection gets two notifications and is dropped;
      // the one listening again after it gets a third.
      if (this.server.scenario === "listen" && sql.startsWith("LISTEN ")) {
        const first = this.id === 2;
        for (const payload of first ? ["one", "two"] : ["three"]) add(out, notification("jobs", payload));
        await this.conn.write(out);
        return !first;
      }
      await this.conn.write(out);
    } else if (kind === 88) return false;
    return true;
  }

  // Reads the startup, answering an SSLRequest with N; false once the connection is to end.
  async startup(this: Mut<this>): Promise<boolean> throws IoError | AbortError {
    while (true) {
      const head = await this.take(4);
      if (head === null) return false;
      const body = await this.take(signed(head, 0, 4) - 4);
      if (body === null) return false;
      const version = signed(body, 0, 4);
      if (version === 80877103) {
        await this.conn.write([78]);
        continue;
      }
      check(this.server, version === 196608, "the protocol version is " + String(version));
      const fields = decoded(body, 4, body.length as i64).split("\0");
      check(this.server, JSON.stringify(fields.slice(0, 4)) === JSON.stringify(["user", USER, "database", "db"]), "the startup fields are " + JSON.stringify(fields));
      const auth = this.server.auth;
      if (auth === "trust") await this.finishAuth();
      else if (auth === "cleartext") await this.conn.write(message("R", be(3, 4)));
      else if (auth === "md5") {
        this.md5Salt = randomBytes(4);
        let out = be(5, 4);
        add(out, this.md5Salt);
        await this.conn.write(message("R", out));
      } else {
        let out = be(10, 4);
        add(out, cstring("SCRAM-SHA-256-PLUS"));
        add(out, cstring("SCRAM-SHA-256"));
        out.push(0);
        await this.conn.write(message("R", out));
      }
      return true;
    }
  }
}

async function serving(session: Session): Promise<void> {
  let s = session;
  try {
    if (!(await s.startup())) return;
    while (true) {
      const head = await s.take(5);
      if (head === null) return;
      const body = await s.take(signed(head, 1, 4) - 4);
      if (body === null) return;
      if (!(await s.onMessage(head[0], body))) return;
    }
  } catch (_e) {
    return;
  }
}

@allow("blocking")
async function accepting(listener: TcpListener, server: shared<Server>): Promise<void> {
  while (true) {
    try {
      const conn = await listener.accept();
      const id = server.ids.add(1) + 1;
      const dir = server.dir;
      server.state.update((s) => {
        s.connections = id;
        save(dir, s);
      });
      spawn(serving(new Session(conn, server.clone(), id)));
    } catch (_e) {
      return;
    }
  }
}

@allow("blocking")
async function main(): Promise<void> throws IoError {
  const dir = process.argv[2];
  const auth = process.argv[3];
  const scenario = process.argv[4];
  const closeAfter = parseInt(process.argv[5]) ?? 0;
  // The URL's password is written encoded, as encodeURIComponent would.
  const password = scenario === "who" ? "p@ss word+1" : "secret";
  const inUrl = scenario === "who" ? "p%40ss%20word%2B1" : "secret";
  const state: State = { connections: 0, mostBusy: 0, count: 0, first: "null", order: [], sqls: [], problems: [] };
  save(dir, state);
  const server = shared({ dir, auth, scenario, password, state: new Lock(state), ids: new Atomic(0), busy: new Atomic(0) });
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const url = "postgres://" + USER + ":" + inUrl + "@127.0.0.1:" + String(listener.port) + "/db";
  writeFileSync(dir + "/url.part", url);
  renameSync(dir + "/url.part", dir + "/url");
  spawn(accepting(listener, server));
  if (closeAfter > 0) {
    await sleep(closeAfter);
    process.exit(0);
  }
  while (true) await sleep(3600000);
}
