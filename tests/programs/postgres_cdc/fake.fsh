// A small Postgres walsender for the test: it trusts any user, answers the DO block making the
// publication and CREATE_REPLICATION_SLOT (refusing the second as a duplicate slot), and for
// START_REPLICATION streams two transactions in pgoutput's protocol 1 with a keepalive asking for a
// reply between them. It reports each query and each standby status update's position on `seen`.

function add(out: Mut<u8[]>, more: Ref<u8[]>) {
  for (const b of more) out.push(b);
}

function be(n: i64, width: i64): u8[] {
  let out: u8[] = [];
  for (let i: i64 = width - 1; i >= 0; i--) out.push(((n >> (8 * i)) & 255) as u8);
  return out;
}

function getBe(b: Ref<u8[]>, at: i64, width: i64): i64 {
  let n: i64 = 0;
  for (let i: i64 = 0; i < width; i++) n = (n << 8) | (b[(at + i) as usize] as i64);
  return n;
}

function cstring(s: string): u8[] {
  let out = new TextEncoder().encode(s);
  out.push(0);
  return out;
}

function message(kind: string, body: Ref<u8[]>): u8[] {
  let out: u8[] = [new TextEncoder().encode(kind)[0]];
  add(out, be((body.length as i64) + 4, 4));
  add(out, body);
  return out;
}

function ready(): u8[] {
  return message("Z", [73]);
}

function complete(tag: string): u8[] {
  let out = message("C", cstring(tag));
  add(out, ready());
  return out;
}

function failure(code: string, text: string): u8[] {
  let body: u8[] = [83];
  add(body, cstring("ERROR"));
  body.push(67);
  add(body, cstring(code));
  body.push(77);
  add(body, cstring(text));
  body.push(0);
  let out = message("E", body);
  add(out, ready());
  return out;
}

// A column of TupleData: text, or null.
function column(value: string | null): u8[] {
  if (value === null) return [110];
  const bytes = new TextEncoder().encode(value);
  let out: u8[] = [116];
  add(out, be(bytes.length as i64, 4));
  add(out, bytes);
  return out;
}

function tuple(values: (string | null)[]): u8[] {
  let out = be(values.length as i64, 2);
  for (const v of values) add(out, column(v));
  return out;
}

// pgoutput's message as XLogData inside CopyData.
function wal(data: Ref<u8[]>): u8[] {
  let body: u8[] = [119];
  add(body, be(0, 8));
  add(body, be(0, 8));
  add(body, be(0, 8));
  add(body, data);
  return message("d", body);
}

function letter(c: string): u8 {
  return new TextEncoder().encode(c)[0];
}

function begin(xid: i64): u8[] {
  let d: u8[] = [letter("B")];
  add(d, be(0, 8));
  add(d, be(0, 8));
  add(d, be(xid, 4));
  return wal(d);
}

// A commit at 2024-01-02T03:04:05Z, Postgres's microseconds since 2000.
function commit(end: i64): u8[] {
  let d: u8[] = [letter("C"), 0];
  add(d, be(end - 8, 8));
  add(d, be(end, 8));
  add(d, be((1704164645000 - 946684800000) * 1000, 8));
  return wal(d);
}

// public.users (id bigint, name text) as relation 16384.
function relation(): u8[] {
  let d: u8[] = [letter("R")];
  add(d, be(16384, 4));
  add(d, cstring("public"));
  add(d, cstring("users"));
  d.push(letter("d"));
  add(d, be(2, 2));
  d.push(1);
  add(d, cstring("id"));
  add(d, be(20, 4));
  add(d, be(-1, 4));
  d.push(0);
  add(d, cstring("name"));
  add(d, be(25, 4));
  add(d, be(-1, 4));
  return wal(d);
}

function row(kind: string, old: string, before: (string | null)[], after: (string | null)[]): u8[] {
  let d: u8[] = [letter(kind)];
  add(d, be(16384, 4));
  if (old !== "") {
    d.push(letter(old));
    add(d, tuple(before));
  }
  if (kind !== "D") {
    d.push(letter("N"));
    add(d, tuple(after));
  }
  return wal(d);
}

function truncate(): u8[] {
  let d: u8[] = [letter("T")];
  add(d, be(1, 4));
  d.push(0);
  add(d, be(16384, 4));
  return wal(d);
}

function keepalive(): u8[] {
  let body: u8[] = [107];
  add(body, be(0, 8));
  add(body, be(0, 8));
  body.push(1);
  return message("d", body);
}

function lsn(n: i64): string {
  return `${(n >> 32).toString(16).toUpperCase()}/${(n & 4294967295).toString(16).toUpperCase()}`;
}

function stream(): u8[] {
  let out = message("W", [0, 0, 0]);
  add(out, begin(731));
  add(out, relation());
  add(out, row("I", "", [], ["1", "ann"]));
  add(out, row("U", "O", ["1", "ann"], ["1", "bea"]));
  add(out, row("D", "K", ["1", null], []));
  add(out, commit(0x16B3748));
  add(out, keepalive());
  add(out, begin(732));
  add(out, truncate());
  add(out, commit(0x16B3800));
  return out;
}

class Session {
  conn: TcpStream;
  buffer: u8[] = [];
  constructor(conn: TcpStream) {
    this.conn = conn;
  }

  // The next `width` bytes past what was taken, read as they come.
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
}

const slots = new Atomic(0);

export async function fakeWalsender(seen: Channel<string>): Promise<i64> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  spawn(accepting(listener, seen));
  return port;
}

async function accepting(listener: TcpListener, seen: Channel<string>): Promise<void> {
  while (true) {
    try {
      const conn = await listener.accept();
      spawn(serving(new Session(conn), seen.clone()));
    } catch (_e) {
      return;
    }
  }
}

async function serving(session: Session, seen: Channel<string>): Promise<void> {
  let s = session;
  try {
    const head = await s.take(4);
    if (head === null) return;
    const startup = await s.take(getBe(head, 0, 4) - 4);
    if (startup === null) return;
    const params = new TextDecoder().decode(startup.slice(4, startup.length as i64)).split("\0");
    const at = params.indexOf("replication");
    await seen.send(`startup replication=${at < 0 ? "none" : params[(at + 1) as usize]!}`);
    let hello = message("R", be(0, 4));
    add(hello, ready());
    await s.conn.write(hello);
    while (true) {
      const kind = await s.take(1);
      if (kind === null) return;
      const size = await s.take(4);
      if (size === null) return;
      const body = await s.take(getBe(size, 0, 4) - 4);
      if (body === null) return;
      if (kind[0] === letter("X")) {
        await seen.send("terminated");
        return;
      }
      if (kind[0] === letter("d")) {
        if (body[0] === 114) await seen.send(`status ${lsn(getBe(body, 1, 8))}`);
        continue;
      }
      if (kind[0] !== letter("Q")) continue;
      const sql = new TextDecoder().decode(body.slice(0, (body.length as i64) - 1));
      await seen.send(`query ${sql.split(" ").slice(0, 2).join(" ")}`);
      if (sql.startsWith("DO ")) await s.conn.write(complete("DO"));
      else if (sql.startsWith("CREATE_REPLICATION_SLOT")) {
        if (slots.add(1) === 0) await s.conn.write(complete("CREATE_REPLICATION_SLOT"));
        else await s.conn.write(failure("42710", "replication slot \"app\" already exists"));
      } else if (sql.startsWith("START_REPLICATION")) await s.conn.write(stream());
      else if (sql.startsWith("DROP_REPLICATION_SLOT")) await s.conn.write(complete("DROP_REPLICATION_SLOT"));
      else await s.conn.write(failure("42601", "the fake doesn't run that"));
    }
  } catch (_e) {
    return;
  }
}
