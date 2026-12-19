// A small AMQP 0-9-1 broker for the test: PLAIN login for guest, channels, queues, direct exchanges
// and bindings, publish with bodies split by a 4096-byte frame limit, get, consumers with prefetch
// left to the client, ack and nack, and a channel closed with 404 for a missing exchange.
type Stored = { body: u8[]; header: u8[]; exchange: string; key: string; redelivered: boolean };
type Consumer = { conn: i64; channel: i64; tag: string; queue: string; noAck: boolean; stream: TcpStream; unacked: Map<i64, Stored> };
type Broker = { queues: Map<string, Stored[]>; exchanges: Set<string>; bindings: [string, string, string][]; consumers: Consumer[]; nextTag: i64; nextConn: i64 };
type Server = { broker: Lock<Broker> };
// Bytes for a stream, written once the broker's lock is let go.
type Out = { stream: TcpStream; bytes: u8[] };

const FRAME_MAX = 4096;

export async function fakeAmqp(): Promise<i64> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const broker: Broker = { queues: new Map(), exchanges: new Set(), bindings: [], consumers: [], nextTag: 1, nextConn: 1 };
  const server = shared<Server>({ broker: new Lock(broker) });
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

function put16(out: Mut<u8[]>, n: i64) {
  out.push(((n >> 8) & 255) as u8);
  out.push((n & 255) as u8);
}

function put32(out: Mut<u8[]>, n: i64) {
  put16(out, n >> 16);
  put16(out, n);
}

function putShort(out: Mut<u8[]>, s: string) {
  const b = new TextEncoder().encode(s);
  out.push(b.length as u8);
  for (const x of b) out.push(x);
}

function get16(b: Ref<u8[]>, at: i64): i64 {
  return ((b[at as usize] as i64) << 8) | (b[(at + 1) as usize] as i64);
}

function get32(b: Ref<u8[]>, at: i64): i64 {
  return (get16(b, at) << 16) | get16(b, at + 2);
}

// A short string at at, and where the next field starts.
function short(b: Ref<u8[]>, at: i64): [string, i64] {
  const n = b[at as usize] as i64;
  return [new TextDecoder().decode(b.slice(at + 1, at + 1 + n)), at + 1 + n];
}

function frame(kind: i64, channel: i64, payload: Ref<u8[]>): u8[] {
  let out: u8[] = [kind as u8];
  put16(out, channel);
  put32(out, payload.length as i64);
  for (const b of payload) out.push(b);
  out.push(206);
  return out;
}

function method(channel: i64, c: i64, m: i64, args: Ref<u8[]>): u8[] {
  let p: u8[] = [];
  put16(p, c);
  put16(p, m);
  for (const b of args) p.push(b);
  return frame(1, channel, p);
}

// A stored message's header and body frames, after its method.
function content(out: Mut<u8[]>, channel: i64, s: Ref<Stored>) {
  for (const b of frame(2, channel, s.header)) out.push(b);
  let at: i64 = 0;
  while (at < (s.body.length as i64)) {
    const end = at + FRAME_MAX - 8 < (s.body.length as i64) ? at + FRAME_MAX - 8 : s.body.length as i64;
    for (const b of frame(3, channel, s.body.slice(at, end))) out.push(b);
    at = end;
  }
}

// The next frame: its type, channel and payload, or null once the client has gone.
async function next(conn: Ref<TcpStream>, buffer: Mut<u8[]>): Promise<[i64, i64, u8[]] | null> throws IoError | AbortError {
  while (true) {
    if (buffer.length >= 7) {
      const size = get32(buffer, 3);
      if ((buffer.length as i64) >= size + 8) {
        const whole = buffer.splice(0, size + 8);
        return [whole[0] as i64, get16(whole, 1), whole.slice(7, size + 7)];
      }
    }
    const got = await conn.read(65536);
    if (got.length === 0) return null;
    for (const b of got) buffer.push(b);
  }
}

// The messages waiting on a queue, copied out.
function queued(b: Ref<Broker>, queue: string): Stored[] {
  const held = b.queues.get(queue);
  if (held === null) return [];
  return held.clone();
}

// Hands queued messages to the queue's consumer, if it has one.
function deliver(b: Mut<Broker>, queue: string, out: Mut<Out[]>) {
  let ci = -1;
  for (let i: usize = 0; i < b.consumers.length; i++) if (b.consumers[i].queue === queue) ci = i as i64;
  if (ci < 0) return;
  let waiting = queued(b, queue);
  let c = b.consumers[ci as usize].clone();
  let bytes: u8[] = [];
  while (waiting.length > 0) {
    const s = waiting.shift()!;
    const tag = b.nextTag;
    b.nextTag += 1;
    let args: u8[] = [];
    putShort(args, c.tag);
    put32(args, tag >> 32);
    put32(args, tag);
    args.push(s.redelivered ? 1 : 0);
    putShort(args, s.exchange);
    putShort(args, s.key);
    for (const x of method(c.channel, 60, 60, args)) bytes.push(x);
    content(bytes, c.channel, s);
    if (!c.noAck) c.unacked.set(tag, s);
  }
  b.queues.set(queue, waiting);
  out.push({ stream: c.stream.clone(), bytes: bytes });
  b.consumers[ci as usize] = c;
}

// Where a publish to an exchange with a key goes: the queue the key names for the default
// exchange, or the queues bound with that key.
function route(b: Ref<Broker>, exchange: string, key: string): string[] | null {
  if (exchange === "") return [key];
  if (!b.exchanges.has(exchange)) return null;
  let qs: string[] = [];
  for (const [e, q, k] of b.bindings) if (e === exchange && k === key) qs.push(q.clone());
  return qs;
}

async function serving(conn: TcpStream, server: shared<Server>): Promise<void> {
  let buffer: u8[] = [];
  const id = server.broker.update((b) => {
    b.nextConn += 1;
    return b.nextConn;
  });
  // A publish waiting for its header and body: channel, exchange, key, size, header, body.
  let publishing: Map<i64, Stored> = new Map();
  let sizes: Map<i64, i64> = new Map();
  // Channels this side closed, whose frames are passed over until the client's CloseOk.
  let closing = new Set<i64>();
  try {
    let greeting: u8[] = [];
    while (greeting.length < 8) {
      const got = await conn.read(8);
      if (got.length === 0) return;
      for (const b of got) greeting.push(b);
    }
    let start: u8[] = [0, 9];
    put32(start, 0);
    put32(start, 5);
    for (const b of new TextEncoder().encode("PLAIN")) start.push(b);
    put32(start, 5);
    for (const b of new TextEncoder().encode("en_US")) start.push(b);
    await conn.write(method(0, 10, 10, start));
    while (true) {
      const f = await next(conn, buffer);
      if (f === null) return;
      const [kind, channel, p] = f;
      if (closing.has(channel)) {
        if (kind === 1 && get16(p, 0) === 20 && get16(p, 2) === 41) closing.delete(channel);
        continue;
      }
      if (kind === 2 || kind === 3) {
        let s = publishing.get(channel);
        if (s === null) continue;
        let msg = s;
        if (kind === 2) {
          sizes.set(channel, get32(p, 8));
          msg.header = p.clone();
        } else for (const b of p) msg.body.push(b);
        if ((msg.body.length as i64) < (sizes.get(channel) ?? 0)) {
          publishing.set(channel, msg);
          continue;
        }
        publishing.delete(channel);
        let out: Out[] = [];
        const closed = server.broker.update((b): boolean => {
          const qs = route(b, msg.exchange, msg.key);
          if (qs === null) return true;
          for (const q of qs) {
            let waiting = queued(b, q);
            waiting.push(msg.clone());
            b.queues.set(q, waiting);
            deliver(b, q, out);
          }
          return false;
        });
        for (const o of out) await o.stream.write(o.bytes.clone());
        if (closed) {
          let args: u8[] = [];
          put16(args, 404);
          putShort(args, "NOT_FOUND - no exchange '" + msg.exchange + "' in vhost '/'");
          put16(args, 60);
          put16(args, 40);
          await conn.write(method(channel, 20, 40, args));
          closing.add(channel);
        }
        continue;
      }
      if (kind !== 1) continue;
      const c = get16(p, 0);
      const m = get16(p, 2);
      if (c === 10 && m === 11) {
        let at: i64 = 4 + 4 + get32(p, 4);
        const [_mech, a1] = short(p, at);
        const n = get32(p, a1);
        const response = new TextDecoder().decode(p.slice(a1 + 4, a1 + 4 + n));
        if (response !== "\u0000guest\u0000guest") {
          let args: u8[] = [];
          put16(args, 403);
          putShort(args, "ACCESS_REFUSED - Login was refused using authentication mechanism PLAIN");
          put16(args, 0);
          put16(args, 0);
          await conn.write(method(0, 10, 50, args));
          return;
        }
        let tune: u8[] = [];
        put16(tune, 2047);
        put32(tune, FRAME_MAX);
        put16(tune, 60);
        await conn.write(method(0, 10, 30, tune));
        continue;
      }
      if (c === 10 && m === 40) {
        const none: u8[] = [0];
        await conn.write(method(0, 10, 41, none));
        continue;
      }
      if (c === 10 && m === 50) {
        const none: u8[] = [];
        await conn.write(method(0, 10, 51, none));
        return;
      }
      if (c === 20 && m === 10) {
        let ok: u8[] = [];
        put32(ok, 0);
        await conn.write(method(channel, 20, 11, ok));
        continue;
      }
      if (c === 20 && m === 40) {
        const none: u8[] = [];
        await conn.write(method(channel, 20, 41, none));
        continue;
      }
      if (c === 20 && m === 41) continue;
      if (c === 50 && m === 10) {
        const [name, _a] = short(p, 6);
        const queue = name.length === 0 ? "amq.gen-1" : name;
        const counts = server.broker.update((b): i64[] => {
          if (!b.queues.has(queue)) b.queues.set(queue, []);
          let consumers = 0;
          for (const k of b.consumers) if (k.queue === queue) consumers++;
          return [(queued(b, queue)).length as i64, consumers];
        });
        let ok: u8[] = [];
        putShort(ok, queue);
        put32(ok, counts[0]);
        put32(ok, counts[1]);
        await conn.write(method(channel, 50, 11, ok));
        continue;
      }
      if (c === 50 && m === 40) {
        const [queue, _a] = short(p, 6);
        const n = server.broker.update((b) => {
          const held = (queued(b, queue)).length as i64;
          b.queues.delete(queue);
          return held;
        });
        let ok: u8[] = [];
        put32(ok, n);
        await conn.write(method(channel, 50, 41, ok));
        continue;
      }
      if (c === 40 && m === 10) {
        const [exchange, _a] = short(p, 6);
        server.broker.update((b) => {
          b.exchanges.add(exchange);
        });
        const none: u8[] = [];
        await conn.write(method(channel, 40, 11, none));
        continue;
      }
      if (c === 50 && m === 20) {
        const [queue, a1] = short(p, 6);
        const [exchange, a2] = short(p, a1);
        const [key, _a3] = short(p, a2);
        server.broker.update((b) => {
          b.bindings.push([exchange, queue, key]);
        });
        const none: u8[] = [];
        await conn.write(method(channel, 50, 21, none));
        continue;
      }
      if (c === 60 && m === 10) {
        const none: u8[] = [];
        await conn.write(method(channel, 60, 11, none));
        continue;
      }
      if (c === 60 && m === 40) {
        const [exchange, a1] = short(p, 6);
        const [key, _a2] = short(p, a1);
        publishing.set(channel, { body: [], header: [], exchange: exchange, key: key, redelivered: false });
        sizes.set(channel, 0);
        continue;
      }
      if (c === 60 && m === 70) {
        const [queue, _a] = short(p, 6);
        const got = server.broker.update((b): { first: Stored | null; tag: i64; left: i64 } => {
          let waiting = queued(b, queue);
          const first = waiting.shift();
          const left = waiting.length as i64;
          b.queues.set(queue, waiting);
          const tag = b.nextTag;
          b.nextTag += 1;
          return { first: first, tag: tag, left: left };
        });
        const first = got.first;
        const tag = got.tag;
        const left = got.left;
        if (first === null) {
          const empty: u8[] = [0];
          await conn.write(method(channel, 60, 72, empty));
          continue;
        }
        let args: u8[] = [];
        put32(args, 0);
        put32(args, tag);
        args.push(first.redelivered ? 1 : 0);
        putShort(args, first.exchange);
        putShort(args, first.key);
        put32(args, left);
        let out = method(channel, 60, 71, args);
        content(out, channel, first);
        await conn.write(out);
        continue;
      }
      if (c === 60 && m === 20) {
        const [queue, a1] = short(p, 6);
        const [given, a2] = short(p, a1);
        const noAck = (p[a2 as usize] & 2) !== 0;
        const tag = given.length === 0 ? "amq.ctag-" + String(id) + "-" + String(channel) : given;
        let ok: u8[] = [];
        putShort(ok, tag);
        await conn.write(method(channel, 60, 21, ok));
        let out: Out[] = [];
        const stream = conn.clone();
        server.broker.update((b) => {
          b.consumers.push({ conn: id, channel: channel, tag: tag, queue: queue, noAck: noAck, stream: stream, unacked: new Map() });
          deliver(b, queue, out);
        });
        for (const o of out) await o.stream.write(o.bytes.clone());
        continue;
      }
      if (c === 60 && (m === 80 || m === 120)) {
        const tag = get32(p, 8);
        const requeue = m === 120 && (p[12] & 2) !== 0;
        let out: Out[] = [];
        server.broker.update((b) => {
          for (let i: usize = 0; i < b.consumers.length; i++) {
            if (b.consumers[i].conn !== id || b.consumers[i].channel !== channel) continue;
            let k = b.consumers[i].clone();
            const s = k.unacked.get(tag);
            k.unacked.delete(tag);
            const queue = k.queue.clone();
            b.consumers[i] = k;
            if (s !== null && requeue) {
              let back = s;
              back.redelivered = true;
              let waiting = queued(b, queue);
              waiting.unshift(back);
              b.queues.set(queue, waiting);
              deliver(b, queue, out);
            }
          }
        });
        for (const o of out) await o.stream.write(o.bytes.clone());
        continue;
      }
    }
  } catch (e) {
    return;
  }
}
