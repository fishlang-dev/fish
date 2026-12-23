// A Postgres walsender for the test that streams what it is told to, when it is told to: each batch
// of bytes received on `sent` is written once START_REPLICATION is answered. Every standby status
// update's position is reported on `seen`.

function add(out: Mut<u8[]>, more: Ref<u8[]>) {
  for (const b of more) out.push(b);
}

function be(n: i64, width: i64): u8[] {
  let out: u8[] = [];
  for (let i: i64 = width - 1; i >= 0; i--)
    out.push(i > 7 ? 0 : (((n >> (8 * i)) & 255) as u8));
  return out;
}

function getBe(b: Ref<u8[]>, at: i64, width: i64): i64 {
  let n: i64 = 0;
  for (let i: i64 = 0; i < width; i++)
    n = (n << 8) | (b[(at + i) as usize] as i64);
  return n;
}

function letter(c: string): u8 {
  return new TextEncoder().encode(c)[0];
}

function cstring(s: string): u8[] {
  let out = new TextEncoder().encode(s);
  out.push(0);
  return out;
}

function message(kind: string, body: Ref<u8[]>): u8[] {
  let out: u8[] = [letter(kind)];
  add(out, be((body.length as i64) + 4, 4));
  add(out, body);
  return out;
}

export function joined(parts: Ref<u8[][]>): u8[] {
  let out: u8[] = [];
  for (const p of parts) add(out, p);
  return out;
}

// pgoutput's message as XLogData inside CopyData.
function wal(data: Ref<u8[]>): u8[] {
  let body: u8[] = [119];
  add(body, be(0, 24));
  add(body, data);
  return message("d", body);
}

export function begin(xid: i64): u8[] {
  let d: u8[] = [letter("B")];
  add(d, be(0, 16));
  add(d, be(xid, 4));
  return wal(d);
}

export function commit(end: i64): u8[] {
  let d: u8[] = [letter("C"), 0];
  add(d, be(end - 8, 8));
  add(d, be(end, 8));
  add(d, be(0, 8));
  return wal(d);
}

// public.users (id bigint, name text) as relation 16384.
export function relation(): u8[] {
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

function tuple(id: i64, name: string): u8[] {
  let out = be(2, 2);
  for (const v of [String(id), name]) {
    const bytes = new TextEncoder().encode(v);
    out.push(letter("t"));
    add(out, be(bytes.length as i64, 4));
    add(out, bytes);
  }
  return out;
}

// An insert, update or delete of a row: I, U or D.
export function row(kind: string, id: i64, name: string): u8[] {
  let d: u8[] = [letter(kind)];
  add(d, be(16384, 4));
  d.push(letter(kind === "D" ? "O" : "N"));
  add(d, tuple(id, name));
  return wal(d);
}

// A truncate naming public.users `times` over.
export function truncate(times: i64): u8[] {
  let d: u8[] = [letter("T")];
  add(d, be(times, 4));
  d.push(0);
  for (let i: i64 = 0; i < times; i++) add(d, be(16384, 4));
  return wal(d);
}

// A begin cut off after its kind.
export function cut(): u8[] {
  return wal([letter("B")]);
}

// A keepalive asking for a reply.
export function keepalive(): u8[] {
  let body: u8[] = [107];
  add(body, be(0, 16));
  body.push(1);
  return message("d", body);
}

export async function walsender(
  sent: Channel<u8[]>,
  seen: Channel<string>,
): Promise<i64> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  spawn(serving(listener, sent, seen));
  return port;
}

async function streaming(conn: TcpStream, sent: Channel<u8[]>): Promise<void> {
  try {
    while (true) {
      const bytes = await sent.receive();
      if (bytes === null) return;
      await conn.write(bytes);
    }
  } catch (_e) {
    return;
  }
}

async function serving(
  listener: TcpListener,
  sent: Channel<u8[]>,
  seen: Channel<string>,
): Promise<void> {
  try {
    const conn = await listener.accept();
    let buffer: u8[] = [];
    let started = false;
    while (true) {
      const got = await conn.read(65536);
      if (got.length === 0) return;
      add(buffer, got);
      while (true) {
        // The startup message has no type byte.
        const at: i64 = started ? 1 : 0;
        if ((buffer.length as i64) < at + 4) break;
        const size = at + getBe(buffer, at, 4);
        if ((buffer.length as i64) < size) break;
        const body = buffer.slice(at + 4, size);
        const kind = buffer[0];
        buffer.splice(0, size);
        if (!started) {
          started = true;
          await conn.write(
            joined([message("R", be(0, 4)), message("Z", [73])]),
          );
        } else if (kind === letter("d")) {
          await seen.send(
            `${getBe(body, 1, 4).toString(16)}/${getBe(body, 5, 4).toString(16)}`,
          );
        } else if (kind === letter("Q")) {
          if (new TextDecoder().decode(body).startsWith("START_REPLICATION")) {
            await conn.write(message("W", [0, 0, 0]));
            spawn(streaming(conn.clone(), sent.clone()));
          } else
            await conn.write(
              joined([message("C", cstring("OK")), message("Z", [73])]),
            );
        } else return;
      }
    }
  } catch (_e) {
    return;
  }
}
