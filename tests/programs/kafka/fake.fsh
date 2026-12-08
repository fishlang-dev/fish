// A small Kafka broker for the test, node 0 of a one-node cluster: topics and their partitions,
// record batches stored as produced with their offsets set, and consumer groups of one member
// with committed offsets. "events" has three partitions, "forbidden" refuses everyone, and any
// other topic is made with one partition when first named. Asking for "hangup"'s metadata closes
// the connection after the answer, as a broker closes one left idle.
type Log = { topic: string; partition: i64; batches: u8[][]; next: i64 };
type Group = { id: string; generation: i64; offsets: Map<string, i64>; assignment: u8[] };
type Broker = { logs: Log[]; groups: Group[]; members: i64 };
type Server = { port: i64; broker: Lock<Broker> };

export async function fakeKafka(): Promise<i64> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const broker: Broker = { logs: [], groups: [], members: 0 };
  spawn(accepting(listener, shared<Server>({ port: port, broker: new Lock(broker) })));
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

class In {
  b: u8[];
  at: i64 = 0;
  constructor(b: u8[]) {
    this.b = b;
  }
  int(this: Mut<this>, size: i64): i64 {
    let v: u64 = 0;
    for (let i: i64 = 0; i < size; i++) v = (v << 8) | (this.b[(this.at + i) as usize] as u64);
    this.at += size;
    if (size === 8) return v as i64;
    const top = (1 as u64) << ((size * 8 - 1) as u64);
    return v >= top ? (v as i64) - ((top as i64) * 2) : v as i64;
  }
  string(this: Mut<this>): string | null {
    const n = this.int(2);
    if (n < 0) return null;
    const s = new TextDecoder().decode(this.b.slice(this.at, this.at + n));
    this.at += n;
    return s;
  }
  bytes(this: Mut<this>): u8[] {
    const n = this.int(4);
    if (n < 0) return [];
    const s = this.b.slice(this.at, this.at + n);
    this.at += n;
    return s;
  }
}

function put(out: Mut<u8[]>, size: i64, n: i64) {
  for (let i = size - 1; i >= 0; i--) out.push(((n >> (8 * i)) & 255) as u8);
}

function putString(out: Mut<u8[]>, s: string) {
  const b = new TextEncoder().encode(s);
  put(out, 2, b.length as i64);
  for (const x of b) out.push(x);
}

function putBytes(out: Mut<u8[]>, b: Ref<u8[]>) {
  put(out, 4, b.length as i64);
  for (const x of b) out.push(x);
}

async function serving(conn: TcpStream, server: shared<Server>): Promise<void> {
  let buffer: u8[] = [];
  try {
    while (true) {
      while (buffer.length < 4 || (buffer.length as i64) < 4 + new In(buffer.slice(0, 4)).int(4)) {
        const got = await conn.read(65536);
        if (got.length === 0) return;
        for (const b of got) buffer.push(b);
      }
      const size = new In(buffer.slice(0, 4)).int(4);
      const rest = buffer.splice(4 + size);
      let r = new In(buffer.slice(4, 4 + size));
      buffer = rest;
      const key = r.int(2);
      r.int(2);
      const id = r.int(4);
      r.string();
      let body: u8[] = [];
      const reply = server.broker.update((b) => answer(b, key, r, server.port, body));
      if (key === 1 && reply === 0) await sleep(20);
      if (reply < 0) continue;
      const hangup = key === 3 && reply === 1;
      let out: u8[] = [];
      put(out, 4, (body.length as i64) + 4);
      put(out, 4, id);
      for (const x of body) out.push(x);
      await conn.write(out);
      if (hangup) return;
    }
  } catch (e) {
    return;
  }
}

function logOf(b: Mut<Broker>, topic: string, partition: i64): usize {
  for (let i: usize = 0; i < b.logs.length; i++) if (b.logs[i].topic === topic && b.logs[i].partition === partition) return i;
  b.logs.push({ topic: topic, partition: partition, batches: [], next: 0 });
  return b.logs.length - 1;
}

function groupOf(b: Mut<Broker>, id: string): usize {
  for (let i: usize = 0; i < b.groups.length; i++) if (b.groups[i].id === id) return i;
  b.groups.push({ id: id, generation: 0, offsets: new Map(), assignment: [] });
  return b.groups.length - 1;
}

function partitionsOf(topic: string): i64 {
  return topic === "events" ? 3 : 1;
}

// Writes the response to a request into out; gives -1 when none is sent, and for a fetch how many
// bytes of records it holds.
function answer(b: Mut<Broker>, key: i64, r: Mut<In>, port: i64, out: Mut<u8[]>): i64 {
  if (key === 3) {
    let topics: string[] = [];
    const n = r.int(4);
    for (let i = 0; i < n; i++) topics.push(r.string() ?? "");
    const hangup = topics.includes("hangup");
    put(out, 4, 0);
    put(out, 4, 1);
    put(out, 4, 0);
    putString(out, "127.0.0.1");
    put(out, 4, port);
    put(out, 2, -1);
    put(out, 2, -1);
    put(out, 4, 0);
    put(out, 4, topics.length as i64);
    for (const t of topics) {
      const refused = t === "forbidden";
      put(out, 2, refused ? 29 : 0);
      putString(out, t);
      out.push(0);
      const np = refused ? 0 : partitionsOf(t);
      put(out, 4, np);
      for (let p = 0; p < np; p++) {
        put(out, 2, 0);
        put(out, 4, p);
        put(out, 4, 0);
        put(out, 4, 1);
        put(out, 4, 0);
        put(out, 4, 1);
        put(out, 4, 0);
      }
    }
    return hangup ? 1 : 0;
  }
  if (key === 0) {
    r.string();
    const acks = r.int(2);
    r.int(4);
    const nt = r.int(4);
    let body: u8[] = [];
    put(body, 4, nt);
    for (let i = 0; i < nt; i++) {
      const topic = r.string() ?? "";
      putString(body, topic);
      const np = r.int(4);
      put(body, 4, np);
      for (let j = 0; j < np; j++) {
        const partition = r.int(4);
        let batch = r.bytes();
        let log = logOf(b, topic, partition);
        const base = b.logs[log].next;
        const count = new In(batch.slice(57, 61)).int(4);
        let at: i64 = 0;
        let fixed: u8[] = [];
        put(fixed, 8, base);
        for (const x of fixed) {
          batch[at as usize] = x;
          at += 1;
        }
        b.logs[log].batches.push(batch);
        b.logs[log].next = base + count;
        put(body, 4, partition);
        put(body, 2, 0);
        put(body, 8, base);
        put(body, 8, -1);
      }
    }
    put(body, 4, 0);
    if (acks === 0) return -1;
    for (const x of body) out.push(x);
    return 0;
  }
  if (key === 10) {
    r.string();
    put(out, 4, 0);
    put(out, 2, 0);
    put(out, 2, -1);
    put(out, 4, 0);
    putString(out, "127.0.0.1");
    put(out, 4, port);
    return 0;
  }
  if (key === 11) {
    const group = groupOf(b, r.string() ?? "");
    r.int(4);
    r.int(4);
    let member = r.string() ?? "";
    r.string();
    r.int(4);
    r.string();
    const meta = r.bytes();
    if (member.length === 0) {
      b.members += 1;
      member = "member-" + String(b.members);
    }
    b.groups[group].generation += 1;
    put(out, 4, 0);
    put(out, 2, 0);
    put(out, 4, b.groups[group].generation);
    putString(out, "range");
    putString(out, member);
    putString(out, member);
    put(out, 4, 1);
    putString(out, member);
    putBytes(out, meta);
    return 0;
  }
  if (key === 14) {
    const group = groupOf(b, r.string() ?? "");
    r.int(4);
    r.string();
    const n = r.int(4);
    for (let i = 0; i < n; i++) {
      r.string();
      b.groups[group].assignment = r.bytes();
    }
    put(out, 4, 0);
    put(out, 2, 0);
    putBytes(out, b.groups[group].assignment);
    return 0;
  }
  if (key === 12) {
    put(out, 4, 0);
    put(out, 2, 0);
    return 0;
  }
  if (key === 9) {
    const group = groupOf(b, r.string() ?? "");
    const nt = r.int(4);
    put(out, 4, nt);
    for (let i = 0; i < nt; i++) {
      const topic = r.string() ?? "";
      putString(out, topic);
      const np = r.int(4);
      put(out, 4, np);
      for (let j = 0; j < np; j++) {
        const p = r.int(4);
        put(out, 4, p);
        put(out, 8, b.groups[group].offsets.get(topic + "/" + String(p)) ?? -1);
        putString(out, "");
        put(out, 2, 0);
      }
    }
    return 0;
  }
  if (key === 8) {
    const group = groupOf(b, r.string() ?? "");
    r.int(4);
    r.string();
    r.int(8);
    const nt = r.int(4);
    put(out, 4, nt);
    for (let i = 0; i < nt; i++) {
      const topic = r.string() ?? "";
      putString(out, topic);
      const np = r.int(4);
      put(out, 4, np);
      for (let j = 0; j < np; j++) {
        const p = r.int(4);
        const offset = r.int(8);
        r.string();
        b.groups[group].offsets.set(topic + "/" + String(p), offset);
        put(out, 4, p);
        put(out, 2, 0);
      }
    }
    return 0;
  }
  if (key === 2) {
    r.int(4);
    const nt = r.int(4);
    put(out, 4, nt);
    for (let i = 0; i < nt; i++) {
      const topic = r.string() ?? "";
      putString(out, topic);
      const np = r.int(4);
      put(out, 4, np);
      for (let j = 0; j < np; j++) {
        const p = r.int(4);
        const when = r.int(8);
        const log = logOf(b, topic, p);
        put(out, 4, p);
        put(out, 2, 0);
        put(out, 8, -1);
        put(out, 8, when === -2 ? 0 : b.logs[log].next);
      }
    }
    return 0;
  }
  if (key === 1) {
    r.int(4);
    r.int(4);
    r.int(4);
    r.int(4);
    r.int(1);
    const nt = r.int(4);
    let sent: i64 = 0;
    put(out, 4, 0);
    put(out, 4, nt);
    for (let i = 0; i < nt; i++) {
      const topic = r.string() ?? "";
      putString(out, topic);
      const np = r.int(4);
      put(out, 4, np);
      for (let j = 0; j < np; j++) {
        const p = r.int(4);
        const from = r.int(8);
        r.int(4);
        const log = logOf(b, topic, p);
        let records: u8[] = [];
        for (const batch of b.logs[log].batches) {
          const base = new In(batch.slice(0, 8)).int(8);
          const count = new In(batch.slice(57, 61)).int(4);
          if (base + count <= from) continue;
          for (const x of batch) records.push(x);
        }
        sent += records.length as i64;
        put(out, 4, p);
        put(out, 2, 0);
        put(out, 8, b.logs[log].next);
        put(out, 8, b.logs[log].next);
        put(out, 4, 0);
        putBytes(out, records);
      }
    }
    return sent;
  }
  return -1;
}
