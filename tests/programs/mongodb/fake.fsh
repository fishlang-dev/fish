// A small MongoDB server for the test, over OP_MSG: insert, find with getMore, update, delete,
// count and killCursors on documents kept as JSON, and SCRAM-SHA-256 for the user ann.
import { serialize, deserialize } from "std:mongodb";
import { hmac, sha256 } from "std:crypto";

type Store = { collections: Map<string, Json[]>; cursors: Map<i64, Json[]>; nextCursor: i64; killed: i64 };
type Server = { store: Lock<Store> };
// A connection's SCRAM exchange: the client's first message without its header, and the server's.
type Scram = { first: string; reply: string };

export async function fakeMongo(): Promise<i64> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const store: Store = { collections: new Map(), cursors: new Map(), nextCursor: 1, killed: 0 };
  const server = shared<Server>({ store: new Lock(store) });
  spawn(accepting(listener, server));
  return port;
}

async function accepting(listener: TcpListener, server: shared<Server>): Promise<void> {
  while (true) {
    try {
      const conn = await listener.accept();
      spawn(serving(conn, server.clone()));
    } catch (e) {
      return;
    }
  }
}

function le32(out: Mut<u8[]>, n: i64) {
  for (let i = 0; i < 4; i++) out.push(((n >> (8 * i)) & 255) as u8);
}

function get32(b: Ref<u8[]>, at: i64): i64 {
  let n: i64 = 0;
  for (let i = 3; i >= 0; i--) n = (n << 8) | (b[(at + i) as usize] as i64);
  return n;
}

// The next message's document, or null once the client has gone.
async function message(conn: Ref<TcpStream>, buffer: Mut<u8[]>): Promise<u8[] | null> throws IoError | AbortError {
  while (true) {
    if (buffer.length >= 4) {
      const n = get32(buffer, 0);
      if ((buffer.length as i64) >= n) {
        const whole = buffer.splice(0, n);
        return whole.slice(21, n);
      }
    }
    const got = await conn.read(65536);
    if (got.length === 0) return null;
    for (const b of got) buffer.push(b);
  }
}

async function serving(conn: TcpStream, server: shared<Server>): Promise<void> {
  let buffer: u8[] = [];
  let scram: Scram = { first: "", reply: "" };
  try {
    while (true) {
      const body = await message(conn, buffer);
      if (body === null) return;
      const command = deserialize<Json>(body);
      if (!(command instanceof Map)) return;
      let name = "";
      for (const [k, _v] of command) {
        name = k;
        break;
      }
      let reply: Json = null;
      if (name === "saslStart" || name === "saslContinue") reply = sasl(command, scram);
      else reply = server.store.update((s) => answer(s, name, command));
      // Long enough for the test to give up on it, the batch already taken off the cursor.
      if (name === "getMore" && text(command.get("collection")) === "slow") await sleep(400);
      const doc = serialize(reply);
      let out: u8[] = [];
      le32(out, (doc.length as i64) + 21);
      le32(out, 0);
      le32(out, 0);
      le32(out, 2013);
      le32(out, 0);
      out.push(0);
      for (const b of doc) out.push(b);
      await conn.write(out);
    }
  } catch (e) {
    return;
  }
}

function obj(): Map<string, Json> {
  return new Map<string, Json>();
}

function ok(m: Mut<Map<string, Json>>): Json {
  m.set("ok", 1.0);
  return m.clone();
}

function failed(message: string, code: f64, codeName: string): Json {
  let m = obj();
  m.set("ok", 0.0);
  m.set("errmsg", message);
  m.set("code", code);
  m.set("codeName", codeName);
  return m;
}

function num(v: Ref<Json | null>): f64 {
  if (v !== null && typeof v === "number") return v;
  return 0.0;
}

function text(v: Ref<Json | null>): string {
  if (v !== null && typeof v === "string") return v.clone();
  return "";
}

function list(v: Ref<Json | null>): Json[] {
  if (v !== null && Array.isArray(v)) return v.clone();
  return [];
}

function bytes(v: Ref<Json | null>): u8[] {
  let out: u8[] = [];
  for (const x of list(v)) out.push(num(x) as u8);
  return out;
}

function payload(s: string): Json {
  let out: Json[] = [];
  for (const b of new TextEncoder().encode(s)) out.push(b as f64);
  return out;
}

const SALT = "c2FsdHNhbHRzYWx0";
const ROUNDS = 4096;

// PBKDF2 over HMAC-SHA-256, its first 32-byte block.
function pbkdf2(password: string, salt: u8[], rounds: i64): u8[] {
  let block = salt.clone();
  block.push(0);
  block.push(0);
  block.push(0);
  block.push(1);
  let u = hmac("sha256", password, block);
  let out = u.clone();
  for (let r = 1; r < rounds; r++) {
    u = hmac("sha256", password, u);
    for (let i: usize = 0; i < out.length; i++) out[i] = out[i] ^ u[i];
  }
  return out;
}

// The server's half of SCRAM-SHA-256 for ann, whose password is secret.
function sasl(command: Ref<Map<string, Json>>, scram: Mut<Scram>): Json throws TypeError {
  const said = new TextDecoder().decode(bytes(command.get("payload")));
  if (command.has("saslStart")) {
    scram.first = said.slice(3);
    const nonce = scram.first.split(",r=")[1];
    scram.reply = "r=" + nonce + "server,s=" + SALT + ",i=" + String(ROUNDS);
    let m = obj();
    m.set("conversationId", 1.0);
    m.set("done", false);
    m.set("payload", payload(scram.reply));
    return ok(m);
  }
  const at = said.indexOf(",p=");
  const final = said.slice(0, at);
  const proof = u8.fromBase64(said.slice(at + 3));
  const salted = pbkdf2("secret", u8.fromBase64(SALT), ROUNDS);
  const message = scram.first + "," + scram.reply + "," + final;
  const storedKey = sha256(hmac("sha256", salted.clone(), "Client Key"));
  const signature = hmac("sha256", storedKey.clone(), message.clone());
  let clientKey: u8[] = [];
  for (let i: usize = 0; i < proof.length; i++) clientKey.push(proof[i] ^ signature[i]);
  if (!scram.first.startsWith("n=ann,") || sha256(clientKey).toHex() !== storedKey.toHex()) return failed("Authentication failed.", 18.0, "AuthenticationFailed");
  let m = obj();
  m.set("conversationId", 1.0);
  m.set("done", true);
  m.set("payload", payload("v=" + hmac("sha256", hmac("sha256", salted, "Server Key"), message).toBase64()));
  return ok(m);
}

// Whether a document matches a filter: each field equal, or above a $gt.
function matches(doc: Ref<Json>, filter: Ref<Json | null>): boolean {
  if (filter === null || !(filter instanceof Map) || !(doc instanceof Map)) return true;
  for (const [k, want] of filter) {
    const have = doc.get(k);
    if (want instanceof Map && want.has("$gt")) {
      if (!(num(have) > num(want.get("$gt")))) return false;
    } else if (JSON.stringify(have) !== JSON.stringify(want)) return false;
  }
  return true;
}

// A document with an update's $set and $inc applied, or replaced but for its _id.
function updated(doc: Ref<Json>, update: Ref<Json | null>): Json {
  if (!(doc instanceof Map) || update === null || !(update instanceof Map)) return doc.clone();
  let out = doc.clone();
  if (!update.has("$set") && !update.has("$inc")) {
    let replaced = obj();
    const id = doc.get("_id");
    if (id !== null) replaced.set("_id", id.clone());
    for (const [k, v] of update) replaced.set(k, v.clone());
    return replaced;
  }
  const set = update.get("$set");
  if (set !== null && set instanceof Map) for (const [k, v] of set) out.set(k, v.clone());
  const inc = update.get("$inc");
  if (inc !== null && inc instanceof Map) for (const [k, v] of inc) out.set(k, num(out.get(k)) + num(v));
  return out;
}

// The batch of up to n documents off the front of docs.
function batch(docs: Mut<Json[]>, n: i64): Json[] {
  return docs.splice(0, n < (docs.length as i64) ? n : docs.length as i64);
}

function cursorReply(s: Mut<Store>, ns: string, field: string, docs: Json[], id: i64): Json {
  let cursor = obj();
  cursor.set("id", id as f64);
  cursor.set("ns", ns);
  cursor.set(field, docs);
  let m = obj();
  m.set("cursor", cursor);
  if (id !== 0 && field === "firstBatch") s.nextCursor += 1;
  return ok(m);
}

function answer(s: Mut<Store>, name: string, command: Ref<Map<string, Json>>): Json {
  const collection = text(command.get(name));
  if (name === "hello") {
    let m = obj();
    m.set("isWritablePrimary", true);
    m.set("maxWireVersion", 17.0);
    return ok(m);
  }
  let docs: Json[] = [];
  const held = s.collections.get(collection);
  if (held !== null) docs = held.clone();
  if (name === "insert") {
    let n = 0.0;
    let errors: Json[] = [];
    for (const d of list(command.get("documents"))) {
      let dup = false;
      if (d instanceof Map) for (const have of docs) if (have instanceof Map && JSON.stringify(have.get("_id")) === JSON.stringify(d.get("_id"))) dup = true;
      if (dup) {
        let e = obj();
        e.set("index", n);
        e.set("code", 11000.0);
        e.set("errmsg", "E11000 duplicate key error collection: " + collection);
        errors.push(e);
        break;
      }
      docs.push(d.clone());
      n += 1.0;
    }
    s.collections.set(collection, docs);
    let m = obj();
    m.set("n", n);
    if (errors.length > 0) m.set("writeErrors", errors);
    return ok(m);
  }
  if (name === "find") {
    const filter = command.get("filter");
    let found: Json[] = [];
    for (const d of docs) if (matches(d, filter)) found.push(d.clone());
    const sort = command.get("sort");
    if (sort !== null && sort instanceof Map) {
      for (const [k, dir] of sort) {
        const key = k.clone();
        const up = num(dir) > 0.0;
        found.sort((a, b) => {
          const x = a instanceof Map ? num(a.get(key)) : 0.0;
          const y = b instanceof Map ? num(b.get(key)) : 0.0;
          return up ? x - y : y - x;
        });
      }
    }
    const skip = num(command.get("skip")) as i64;
    batch(found, skip);
    const limit = num(command.get("limit")) as i64;
    if (limit > 0 && (found.length as i64) > limit) found.splice(limit);
    const size = command.has("batchSize") ? num(command.get("batchSize")) as i64 : 101;
    const first = batch(found, size);
    const id = found.length > 0 && !command.has("singleBatch") ? s.nextCursor : 0;
    if (id !== 0) s.cursors.set(id, found);
    return cursorReply(s, collection, "firstBatch", first, id);
  }
  if (name === "getMore") {
    const id = num(command.get("getMore")) as i64;
    let rest: Json[] = [];
    const held = s.cursors.get(id);
    if (held !== null) rest = held.clone();
    const size = command.has("batchSize") ? num(command.get("batchSize")) as i64 : 101;
    const next = batch(rest, size);
    const coll = text(command.get("collection"));
    if (rest.length === 0) {
      s.cursors.delete(id);
      return cursorReply(s, coll, "nextBatch", next, 0);
    }
    s.cursors.set(id, rest);
    return cursorReply(s, coll, "nextBatch", next, id);
  }
  if (name === "killCursors") {
    for (const id of list(command.get("cursors"))) if (s.cursors.delete(num(id) as i64)) s.killed += 1;
    let m = obj();
    m.set("killed", s.killed as f64);
    return ok(m);
  }
  if (name === "count") {
    const query = command.get("query");
    let n = 0.0;
    for (const d of docs) if (matches(d, query)) n += 1.0;
    let m = obj();
    m.set("n", n);
    return ok(m);
  }
  if (name === "update") {
    let n = 0.0;
    let modified = 0.0;
    let upserted: Json[] = [];
    for (const u of list(command.get("updates"))) {
      if (!(u instanceof Map)) continue;
      const q = u.get("q");
      const change = u.get("u");
      const multi = u.get("multi") === true;
      let hit = false;
      for (let i: usize = 0; i < docs.length; i++) {
        if (!matches(docs[i], q)) continue;
        hit = true;
        n += 1.0;
        const next = updated(docs[i], change);
        if (JSON.stringify(next) !== JSON.stringify(docs[i])) modified += 1.0;
        docs[i] = next;
        if (!multi) break;
      }
      if (!hit && u.get("upsert") === true) {
        let made = obj();
        if (q !== null && q instanceof Map) for (const [k, v] of q) made.set(k, v.clone());
        const doc = updated(made, change);
        docs.push(doc);
        let one = obj();
        one.set("index", 0.0);
        upserted.push(one);
        n += 1.0;
      }
    }
    s.collections.set(collection, docs);
    let m = obj();
    m.set("n", n);
    m.set("nModified", modified);
    if (upserted.length > 0) m.set("upserted", upserted);
    return ok(m);
  }
  if (name === "delete") {
    let n = 0.0;
    for (const d of list(command.get("deletes"))) {
      if (!(d instanceof Map)) continue;
      const q = d.get("q");
      const one = num(d.get("limit")) === 1.0;
      let kept: Json[] = [];
      let gone = false;
      for (const doc of docs) {
        if (!(one && gone) && matches(doc, q)) {
          n += 1.0;
          gone = true;
        } else kept.push(doc.clone());
      }
      docs = kept;
    }
    s.collections.set(collection, docs);
    let m = obj();
    m.set("n", n);
    return ok(m);
  }
  return failed("no such command: '" + name + "'", 59.0, "CommandNotFound");
}
