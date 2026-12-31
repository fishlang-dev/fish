// expect: nats-states: connected,disconnected,reconnecting,reconnected,closed
// expect: nats-sub-replayed: events.ok:workers
// expect: nats-post-reconnect: after-drop-1,after-drop-2
// expect: nats-reject: DISCONNECTED
// expect: nats-buffer-full: BUFFER_FULL
// expect: nats-buffered-flushed: buf-1,buf-2
// expect: nats-close-fast: true
// expect: amqp-states: connected,disconnected,reconnecting,reconnected,closed
// expect: amqp-topology: ex:alerts:direct q:jobs b:jobs:alerts:crit qos:4 cons:jobs
// expect: amqp-stale-ack: rejected
// expect: amqp-post-reconnect: after-drop-amqp
// expect: amqp-reject: rejected
// expect: amqp-buffer-full: full
// expect: amqp-buffered-flushed: abuf-1,abuf-2
// expect: amqp-close-fast: true
// expect: amqp-delete-queue-not-replayed: true
// expect: mqtt-states: connected,disconnected,reconnecting,reconnected,closed
// expect: mqtt-reconnect-clean: false
// expect: mqtt-sub-replayed: sensors/temp:1
// expect: mqtt-post-reconnect: after-drop-mqtt
// expect: mqtt-reject: rejected
// expect: mqtt-buffer-full: full
// expect: mqtt-buffered-flushed: mbuf-1,mbuf-2
// expect: mqtt-close-fast: true
// expect: mqtt-empty-clientid-nonempty: true
import * as nats from "std:nats";
import * as amqp from "std:amqp";
import * as mqtt from "std:mqtt";

type StringLog = {
  items: Lock<string[]>;
};

function newLog(): shared<StringLog> {
  return shared<StringLog>({ items: new Lock<string[]>([]) });
}

function logPush(log: Ref<shared<StringLog>>, s: string): void {
  log.items.update((xs) => xs.push(s));
}

function logAll(log: Ref<shared<StringLog>>): string[] {
  return log.items.update((xs): string[] => {
    let out: string[] = [];
    for (const x of xs) out.push(x.clone());
    return out;
  });
}

// =============================================================================
// Mock NATS server
// =============================================================================

type NatsMockSub = {
  subject: string;
  queue: string;
  sid: string;
};

type NatsMockState = {
  subs: Lock<string[]>;
  pubs: Lock<string[]>;
  dropOn: string;
  dropOnce: Atomic<i64>;
  delayAcceptMs: Atomic<i64>;
};

async function readLineNats(
  conn: Ref<TcpStream>,
  buf: Mut<u8[]>,
): Promise<string | null> throws IoError | AbortError {
  while (true) {
    for (let i: usize = 0; i + 1 < buf.length; i++) {
      if (buf[i] === 13 && buf[i + 1] === 10) {
        const line = new TextDecoder().decode(buf.slice(0, i as i64));
        const rest = buf.splice((i + 2) as i64);
        buf.splice(0);
        for (const b of rest) buf.push(b);
        return line;
      }
    }
    const got = await conn.read(65536);
    if (got.length === 0) return null;
    for (const b of got) buf.push(b);
  }
}

async function readExactNats(
  conn: Ref<TcpStream>,
  buf: Mut<u8[]>,
  n: i64,
): Promise<u8[] | null> throws IoError | AbortError {
  while ((buf.length as i64) < n + 2) {
    const got = await conn.read(65536);
    if (got.length === 0) return null;
    for (const b of got) buf.push(b);
  }
  const out = buf.slice(0, n);
  const rest = buf.splice(n + 2);
  buf.splice(0);
  for (const b of rest) buf.push(b);
  return out;
}

async function serveNatsConn(
  conn: TcpStream,
  st: shared<NatsMockState>,
): Promise<void> {
  let buf: u8[] = [];
  let subs: NatsMockSub[] = [];
  try {
    const d = st.delayAcceptMs.load();
    if (d > 0) await sleep(d);
    await conn.write(
      new TextEncoder().encode(
        'INFO {"server_id":"mock","version":"2.10.0","headers":true,"max_payload":1048576,"proto":1}\r\n',
      ),
    );
    while (true) {
      const l = await readLineNats(conn, buf);
      if (l === null) return;
      if (l.startsWith("CONNECT ")) continue;
      if (l === "PING") {
        await conn.write(new TextEncoder().encode("PONG\r\n"));
        continue;
      }
      if (l.startsWith("SUB ")) {
        const parts = l.split(" ");
        const subj = parts[1].clone();
        const queue = parts.length === 4 ? parts[2].clone() : "";
        const sid = parts[parts.length - 1].clone();
        subs.push({ subject: subj.clone(), queue: queue.clone(), sid: sid });
        st.subs.update((xs) => xs.push(subj + ":" + queue));
        continue;
      }
      if (l.startsWith("PUB ")) {
        const parts = l.split(" ");
        const subj = parts[1].clone();
        const size = parseInt(parts[parts.length - 1]) ?? 0;
        const body = await readExactNats(conn, buf, size);
        if (body === null) return;
        const text = new TextDecoder().decode(body);
        if (subj === st.dropOn && st.dropOnce.load() > 0) {
          st.dropOnce.sub(1);
          conn.shutdown("both");
          return;
        }
        st.pubs.update((xs) => xs.push(subj + "=" + text));
        for (const s of subs) {
          if (s.subject === subj) {
            const msg =
              "MSG " +
              subj +
              " " +
              s.sid +
              " " +
              String(body.length as i64) +
              "\r\n" +
              text +
              "\r\n";
            await conn.write(new TextEncoder().encode(msg));
          }
        }
        continue;
      }
    }
  } catch (_e) {
  } finally {
    conn.shutdown("both");
  }
}

async function startMockNats(
  dropOn: string,
  dropCount: i64,
  delayAcceptMs: i64 = 0,
): Promise<{ port: i64; state: shared<NatsMockState> }> throws
  IoError | AbortError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const st = shared<NatsMockState>({
    subs: new Lock<string[]>([]),
    pubs: new Lock<string[]>([]),
    dropOn: dropOn,
    dropOnce: new Atomic<i64>(dropCount),
    delayAcceptMs: new Atomic<i64>(delayAcceptMs),
  });
  const stCopy = st.clone();
  spawn(async () => {
    while (true) {
      try {
        const c = await listener.accept();
        spawn(serveNatsConn(c, stCopy.clone()));
      } catch (_e) {
        return;
      }
    }
  });
  return { port: port, state: st };
}

// =============================================================================
// Mock AMQP 0-9-1 broker
// =============================================================================

type AmqpMockState = {
  topo: Lock<string[]>;
  pubs: Lock<string[]>;
  dropOnKey: string;
  dropOnce: Atomic<i64>;
  delayAcceptMs: Atomic<i64>;
  deliverOnConsume: string;
};

function amqpPut16(out: Mut<u8[]>, n: i64): void {
  out.push(((n >> 8) & 255) as u8);
  out.push((n & 255) as u8);
}

function amqpPut32(out: Mut<u8[]>, n: i64): void {
  amqpPut16(out, n >> 16);
  amqpPut16(out, n);
}

function amqpPut64(out: Mut<u8[]>, n: i64): void {
  amqpPut32(out, n >> 32);
  amqpPut32(out, n);
}

function amqpPutShort(out: Mut<u8[]>, s: string): void {
  const b = new TextEncoder().encode(s);
  out.push(b.length as u8);
  for (const x of b) out.push(x);
}

function amqpGet16(b: Ref<u8[]>, at: i64): i64 {
  return ((b[at as usize] as i64) << 8) | (b[(at + 1) as usize] as i64);
}

function amqpGet32(b: Ref<u8[]>, at: i64): i64 {
  return (amqpGet16(b, at) << 16) | amqpGet16(b, at + 2);
}

function amqpReadShort(b: Ref<u8[]>, at: i64): [string, i64] {
  const n = b[at as usize] as i64;
  return [new TextDecoder().decode(b.slice(at + 1, at + 1 + n)), at + 1 + n];
}

function amqpFrame(kind: i64, channel: i64, payload: Ref<u8[]>): u8[] {
  let out: u8[] = [kind as u8];
  amqpPut16(out, channel);
  amqpPut32(out, payload.length as i64);
  for (const b of payload) out.push(b);
  out.push(206);
  return out;
}

function amqpMethod(channel: i64, c: i64, m: i64, args: Ref<u8[]>): u8[] {
  let p: u8[] = [];
  amqpPut16(p, c);
  amqpPut16(p, m);
  for (const b of args) p.push(b);
  return amqpFrame(1, channel, p);
}

function amqpDeliverFrames(
  channel: i64,
  consumerTag: string,
  deliveryTag: i64,
  exchange: string,
  routingKey: string,
  bodyText: string,
): u8[] {
  const body = new TextEncoder().encode(bodyText);
  let args: u8[] = [];
  amqpPutShort(args, consumerTag);
  amqpPut64(args, deliveryTag);
  args.push(0);
  amqpPutShort(args, exchange);
  amqpPutShort(args, routingKey);
  let out = amqpMethod(channel, 60, 60, args);
  let header: u8[] = [];
  amqpPut16(header, 60);
  amqpPut16(header, 0);
  amqpPut64(header, body.length as i64);
  amqpPut16(header, 0);
  for (const b of amqpFrame(2, channel, header)) out.push(b);
  if (body.length > 0) {
    for (const b of amqpFrame(3, channel, body)) out.push(b);
  }
  return out;
}

async function amqpNextFrame(
  conn: Ref<TcpStream>,
  buf: Mut<u8[]>,
): Promise<[i64, i64, u8[]] | null> throws IoError | AbortError {
  while (true) {
    if (buf.length >= 7) {
      const size = amqpGet32(buf, 3);
      if ((buf.length as i64) >= size + 8) {
        const whole = buf.splice(0, size + 8);
        return [whole[0] as i64, amqpGet16(whole, 1), whole.slice(7, size + 7)];
      }
    }
    const got = await conn.read(65536);
    if (got.length === 0) return null;
    for (const b of got) buf.push(b);
  }
}

type AmqpPendingPub = {
  exchange: string;
  key: string;
  size: i64;
  body: u8[];
};

async function serveAmqpConn(
  conn: TcpStream,
  st: shared<AmqpMockState>,
): Promise<void> {
  let buf: u8[] = [];
  let pubMap = new Map<i64, AmqpPendingPub>();
  let consumerChannel: i64 = 0;
  let consumerTag = "ctag-1";
  let deliveryTag: i64 = 0;
  try {
    const d = st.delayAcceptMs.load();
    if (d > 0) await sleep(d);
    let greet: u8[] = [];
    while (greet.length < 8) {
      const got = await conn.read(8);
      if (got.length === 0) return;
      for (const b of got) greet.push(b);
    }
    let start: u8[] = [0, 9];
    amqpPut32(start, 0);
    amqpPut32(start, 5);
    for (const b of new TextEncoder().encode("PLAIN")) start.push(b);
    amqpPut32(start, 5);
    for (const b of new TextEncoder().encode("en_US")) start.push(b);
    await conn.write(amqpMethod(0, 10, 10, start));
    while (true) {
      const fr = await amqpNextFrame(conn, buf);
      if (fr === null) return;
      const [kind, ch, p] = fr;
      if (kind === 2 || kind === 3) {
        const cur = pubMap.get(ch);
        if (cur === null) continue;
        let msg = cur;
        if (kind === 2) {
          msg.size = amqpGet32(p, 8);
        } else {
          for (const b of p) msg.body.push(b);
        }
        if ((msg.body.length as i64) < msg.size) {
          pubMap.set(ch, msg);
          continue;
        }
        pubMap.delete(ch);
        const text = new TextDecoder().decode(msg.body);
        if (msg.key === st.dropOnKey && st.dropOnce.load() > 0) {
          st.dropOnce.sub(1);
          conn.shutdown("both");
          return;
        }
        st.pubs.update((xs) => xs.push(msg.key + "=" + text));
        if (consumerChannel > 0) {
          deliveryTag += 1;
          await conn.write(
            amqpDeliverFrames(
              consumerChannel,
              consumerTag,
              deliveryTag,
              msg.exchange,
              msg.key,
              text,
            ),
          );
        }
        continue;
      }
      if (kind !== 1) continue;
      const cid = amqpGet16(p, 0);
      const mid = amqpGet16(p, 2);
      if (cid === 10 && mid === 11) {
        let tune: u8[] = [];
        amqpPut16(tune, 0);
        amqpPut32(tune, 131072);
        amqpPut16(tune, 0);
        await conn.write(amqpMethod(0, 10, 30, tune));
      } else if (cid === 10 && mid === 40) {
        let ok: u8[] = [0];
        await conn.write(amqpMethod(0, 10, 41, ok));
      } else if (cid === 10 && mid === 50) {
        await conn.write(amqpMethod(0, 10, 51, []));
        return;
      } else if (cid === 20 && mid === 10) {
        let ok: u8[] = [0, 0, 0, 0];
        await conn.write(amqpMethod(ch, 20, 11, ok));
      } else if (cid === 20 && mid === 40) {
        await conn.write(amqpMethod(ch, 20, 41, []));
      } else if (cid === 40 && mid === 10) {
        const [ex, next1] = amqpReadShort(p, 6);
        const [exType, _] = amqpReadShort(p, next1);
        st.topo.update((xs) => xs.push("ex:" + ex + ":" + exType));
        await conn.write(amqpMethod(ch, 40, 11, []));
      } else if (cid === 50 && mid === 10) {
        const [q, _] = amqpReadShort(p, 6);
        st.topo.update((xs) => xs.push("q:" + q));
        let ok: u8[] = [];
        amqpPutShort(ok, q);
        amqpPut32(ok, 0);
        amqpPut32(ok, 0);
        await conn.write(amqpMethod(ch, 50, 11, ok));
      } else if (cid === 50 && mid === 20) {
        const [q, n1] = amqpReadShort(p, 6);
        const [ex, n2] = amqpReadShort(p, n1);
        const [pat, _] = amqpReadShort(p, n2);
        st.topo.update((xs) => xs.push("b:" + q + ":" + ex + ":" + pat));
        await conn.write(amqpMethod(ch, 50, 21, []));
      } else if (cid === 50 && mid === 40) {
        let ok: u8[] = [];
        amqpPut32(ok, 0);
        await conn.write(amqpMethod(ch, 50, 41, ok));
      } else if (cid === 60 && mid === 10) {
        const count = amqpGet16(p, 8);
        st.topo.update((xs) => xs.push("qos:" + String(count)));
        await conn.write(amqpMethod(ch, 60, 11, []));
      } else if (cid === 60 && mid === 20) {
        const [q, n1] = amqpReadShort(p, 6);
        const [tag, _] = amqpReadShort(p, n1);
        consumerChannel = ch;
        consumerTag = tag.length > 0 ? tag : "ctag-1";
        st.topo.update((xs) => xs.push("cons:" + q));
        let ok: u8[] = [];
        amqpPutShort(ok, consumerTag);
        await conn.write(amqpMethod(ch, 60, 21, ok));
        if (st.deliverOnConsume.length > 0) {
          deliveryTag += 1;
          await conn.write(
            amqpDeliverFrames(
              ch,
              consumerTag,
              deliveryTag,
              "alerts",
              "crit",
              st.deliverOnConsume,
            ),
          );
        }
      } else if (cid === 60 && mid === 40) {
        const [ex, n1] = amqpReadShort(p, 6);
        const [key, _] = amqpReadShort(p, n1);
        pubMap.set(ch, { exchange: ex, key: key, size: 0, body: [] });
      }
    }
  } catch (_e) {
  } finally {
    conn.shutdown("both");
  }
}

async function startMockAmqp(
  dropOnKey: string,
  dropCount: i64,
  deliverOnConsume: string = "",
  delayAcceptMs: i64 = 0,
): Promise<{ port: i64; state: shared<AmqpMockState> }> throws
  IoError | AbortError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const st = shared<AmqpMockState>({
    topo: new Lock<string[]>([]),
    pubs: new Lock<string[]>([]),
    dropOnKey: dropOnKey,
    dropOnce: new Atomic<i64>(dropCount),
    delayAcceptMs: new Atomic<i64>(delayAcceptMs),
    deliverOnConsume: deliverOnConsume,
  });
  const stCopy = st.clone();
  spawn(async () => {
    while (true) {
      try {
        const c = await listener.accept();
        spawn(serveAmqpConn(c, stCopy.clone()));
      } catch (_e) {
        return;
      }
    }
  });
  return { port: port, state: st };
}

// =============================================================================
// Mock MQTT 3.1.1 broker
// =============================================================================

type MqttMockState = {
  cleanFlags: Lock<boolean[]>;
  clientIds: Lock<string[]>;
  subs: Lock<string[]>;
  pubs: Lock<string[]>;
  dropOnTopic: string;
  dropOnce: Atomic<i64>;
  delayAcceptMs: Atomic<i64>;
};

function mqttPutLen(out: Mut<u8[]>, n: i64): void {
  let v = n;
  while (true) {
    const low = v & 127;
    v = v >> 7;
    if (v > 0) out.push((low | 128) as u8);
    else {
      out.push(low as u8);
      return;
    }
  }
}

function mqttPacket(type: i64, flags: i64, body: Ref<u8[]>): u8[] {
  let out: u8[] = [((type << 4) | flags) as u8];
  mqttPutLen(out, body.length as i64);
  for (const b of body) out.push(b);
  return out;
}

async function mqttNextPacket(
  conn: Ref<TcpStream>,
  buf: Mut<u8[]>,
): Promise<[i64, i64, u8[]] | null> throws IoError | AbortError {
  while (true) {
    if (buf.length >= 2) {
      let size: i64 = 0;
      let shift: i64 = 0;
      let at: i64 = 1;
      let whole = false;
      while (at < (buf.length as i64) && at <= 4) {
        const b = buf[at as usize] as i64;
        size = size | ((b & 127) << shift);
        shift += 7;
        at += 1;
        if (b < 128) {
          whole = true;
          break;
        }
      }
      if (whole && (buf.length as i64) >= at + size) {
        const head = buf[0] as i64;
        const body = buf.slice(at, at + size);
        const rest = buf.splice(at + size);
        buf.splice(0);
        for (const b of rest) buf.push(b);
        return [head >> 4, head & 15, body];
      }
    }
    const got = await conn.read(65536);
    if (got.length === 0) return null;
    for (const b of got) buf.push(b);
  }
}

async function serveMqttConn(
  conn: TcpStream,
  st: shared<MqttMockState>,
): Promise<void> {
  let buf: u8[] = [];
  let subscribed: string[] = [];
  let nextPid: i64 = 100;
  try {
    const d = st.delayAcceptMs.load();
    if (d > 0) await sleep(d);
    while (true) {
      const pkt = await mqttNextPacket(conn, buf);
      if (pkt === null) return;
      const [kind, flags, b] = pkt;
      if (kind === 1) {
        const protoLen = ((b[0] as i64) << 8) | (b[1] as i64);
        const connectFlags = b[(2 + protoLen + 1) as usize] as i64;
        const clean = (connectFlags & 2) !== 0;
        const cidOff = 2 + protoLen + 4;
        const cidLen =
          ((b[cidOff as usize] as i64) << 8) |
          (b[(cidOff + 1) as usize] as i64);
        const cid = new TextDecoder().decode(
          b.slice(cidOff + 2, cidOff + 2 + cidLen),
        );
        st.cleanFlags.update((xs) => xs.push(clean));
        st.clientIds.update((xs) => xs.push(cid));
        await conn.write(mqttPacket(2, 0, [0 as u8, 0 as u8]));
      } else if (kind === 8) {
        const pid = ((b[0] as i64) << 8) | (b[1] as i64);
        let at: i64 = 2;
        let grants: u8[] = [((pid >> 8) & 255) as u8, (pid & 255) as u8];
        while (at < (b.length as i64)) {
          const tl =
            ((b[at as usize] as i64) << 8) | (b[(at + 1) as usize] as i64);
          at += 2;
          const topic = new TextDecoder().decode(b.slice(at, at + tl));
          at += tl;
          const qos = b[at as usize] as i64;
          at += 1;
          subscribed.push(topic.clone());
          st.subs.update((xs) => xs.push(topic + ":" + String(qos)));
          grants.push(qos as u8);
        }
        await conn.write(mqttPacket(9, 0, grants));
      } else if (kind === 3) {
        const qos = (flags >> 1) & 3;
        const tl = ((b[0] as i64) << 8) | (b[1] as i64);
        let at: i64 = 2 + tl;
        const topic = new TextDecoder().decode(b.slice(2, at));
        let pid: i64 = 0;
        if (qos > 0) {
          pid = ((b[at as usize] as i64) << 8) | (b[(at + 1) as usize] as i64);
          at += 2;
        }
        const text = new TextDecoder().decode(b.slice(at, b.length as i64));
        if (topic === st.dropOnTopic && st.dropOnce.load() > 0) {
          st.dropOnce.sub(1);
          conn.shutdown("both");
          return;
        }
        st.pubs.update((xs) => xs.push(topic + "=" + text));
        if (qos > 0) {
          await conn.write(
            mqttPacket(4, 0, [((pid >> 8) & 255) as u8, (pid & 255) as u8]),
          );
        }
        if (subscribed.includes(topic)) {
          let pb: u8[] = [];
          const tb = new TextEncoder().encode(topic);
          pb.push(((tb.length >> 8) & 255) as u8);
          pb.push((tb.length & 255) as u8);
          for (const x of tb) pb.push(x);
          if (qos > 0) {
            nextPid += 1;
            pb.push(((nextPid >> 8) & 255) as u8);
            pb.push((nextPid & 255) as u8);
          }
          for (const x of new TextEncoder().encode(text)) pb.push(x);
          await conn.write(mqttPacket(3, qos << 1, pb));
        }
      } else if (kind === 12) {
        await conn.write(mqttPacket(13, 0, []));
      } else if (kind === 14) {
        return;
      }
    }
  } catch (_e) {
  } finally {
    conn.shutdown("both");
  }
}

async function startMockMqtt(
  dropOnTopic: string,
  dropCount: i64,
  delayAcceptMs: i64 = 0,
): Promise<{ port: i64; state: shared<MqttMockState> }> throws
  IoError | AbortError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const st = shared<MqttMockState>({
    cleanFlags: new Lock<boolean[]>([]),
    clientIds: new Lock<string[]>([]),
    subs: new Lock<string[]>([]),
    pubs: new Lock<string[]>([]),
    dropOnTopic: dropOnTopic,
    dropOnce: new Atomic<i64>(dropCount),
    delayAcceptMs: new Atomic<i64>(delayAcceptMs),
  });
  const stCopy = st.clone();
  spawn(async () => {
    while (true) {
      try {
        const c = await listener.accept();
        spawn(serveMqttConn(c, stCopy.clone()));
      } catch (_e) {
        return;
      }
    }
  });
  return { port: port, state: st };
}

// =============================================================================
// Protocol test suites
// =============================================================================

async function testNats(): Promise<void> throws
  nats.NatsError | TypeError | IoError | AbortError | TaskPanic {
  // 1. Multi-server failover, state callback, subscription replay, post-reconnect delivery.
  const srvA = await startMockNats("ctrl.drop", 1);
  const srvB = await startMockNats("never", 0);
  const states = newLog();
  const reconnectedCh = new Channel<boolean>(1);
  const statesRef = states.clone();
  const recRef = reconnectedCh.clone();

  const nc = await nats.connect({
    servers: [
      "nats://127.0.0.1:" + String(srvA.port),
      "nats://127.0.0.1:" + String(srvB.port),
    ],
    reconnect: true,
    reconnectDelayMs: 30,
    maxReconnectDelayMs: 100,
    onStateChange: move (
      state: nats.ConnectionState,
      _info: nats.ConnectionStateInfo,
    ) => {
      logPush(statesRef, state);
      if (state === "reconnected") recRef.trySend(true);
    },
  });

  const sub = await nc.subscribe("events.ok", { queue: "workers" });
  const received = newLog();
  const rxRef = received.clone();
  const rxDone = new Channel<boolean>(1);
  const rxDoneRef = rxDone.clone();
  spawn(async () => {
    let count: i64 = 0;
    for await (const m of sub.messages()) {
      logPush(rxRef, m.string());
      count += 1;
      if (count === 2) {
        rxDoneRef.trySend(true);
        break;
      }
    }
  });

  // Trigger drop on server A -> client fails over to server B.
  await nc.publish("ctrl.drop", "bye");
  await reconnectedCh.receive();

  await nc.publish("events.ok", "after-drop-1");
  await nc.publish("events.ok", "after-drop-2");
  await rxDone.receive();
  await nc.close();

  console.log("nats-states:", logAll(states).join(","));
  const replayed = srvB.state.subs.update((xs) => xs.join(","));
  console.log("nats-sub-replayed:", replayed);
  console.log("nats-post-reconnect:", logAll(received).join(","));

  // 2. disconnectedPublish: "reject" throws immediately while disconnected.
  const srvR1 = await startMockNats("ctrl.drop", 1);
  const srvR2 = await startMockNats("never", 0);
  const discR = new Channel<boolean>(1);
  const discRRef = discR.clone();
  const ncRej = await nats.connect({
    servers: [
      "nats://127.0.0.1:" + String(srvR1.port),
      "nats://127.0.0.1:" + String(srvR2.port),
    ],
    reconnect: true,
    reconnectDelayMs: 250,
    disconnectedPublish: "reject",
    onStateChange: move (
      state: nats.ConnectionState,
      _info: nats.ConnectionStateInfo,
    ) => {
      if (state === "disconnected") discRRef.trySend(true);
    },
  });
  await ncRej.publish("ctrl.drop", "x");
  await discR.receive();
  try {
    await ncRej.publish("dropped.msg", "nope");
    console.log("nats-reject: unexpected-ok");
  } catch (e) {
    if (e instanceof nats.NatsError) console.log("nats-reject:", e.code);
  }
  await ncRej.close();

  // 3. disconnectedPublish: "buffer" with maxBufferedPublishes: 2 flushes in order and throws when full.
  const srvB1 = await startMockNats("ctrl.drop", 1);
  const srvB2 = await startMockNats("never", 0);
  const discB = new Channel<boolean>(1);
  const discBRef = discB.clone();
  const ncBuf = await nats.connect({
    servers: [
      "nats://127.0.0.1:" + String(srvB1.port),
      "nats://127.0.0.1:" + String(srvB2.port),
    ],
    reconnect: true,
    reconnectDelayMs: 120,
    disconnectedPublish: "buffer",
    maxBufferedPublishes: 2,
    onStateChange: move (
      state: nats.ConnectionState,
      _info: nats.ConnectionStateInfo,
    ) => {
      if (state === "disconnected") discBRef.trySend(true);
    },
  });
  await ncBuf.publish("ctrl.drop", "x");
  await discB.receive();
  const ncBuf1 = ncBuf.clone();
  const ncBuf2 = ncBuf.clone();
  const p1 = spawn(async () => {
    await ncBuf1.publish("buf.topic", "buf-1");
  });
  await sleep(10);
  const p2 = spawn(async () => {
    await ncBuf2.publish("buf.topic", "buf-2");
  });
  await sleep(20);
  try {
    await ncBuf.publish("buf.topic", "buf-3-overflow");
    console.log("nats-buffer-full: unexpected-ok");
  } catch (e) {
    if (e instanceof nats.NatsError) console.log("nats-buffer-full:", e.code);
  }
  await p1.join();
  await p2.join();
  await ncBuf.flush();
  const flushed = srvB2.state.pubs.update((xs): string[] => {
    let out: string[] = [];
    for (const x of xs) out.push(x.split("=")[1]);
    return out;
  });
  console.log("nats-buffered-flushed:", flushed.join(","));
  await ncBuf.close();

  // 4. Clean close() during long reconnect backoff exits promptly.
  const srvC = await startMockNats("ctrl.drop", 1);
  const recC = new Channel<boolean>(1);
  const recCRef = recC.clone();
  const ncClose = await nats.connect({
    servers: ["nats://127.0.0.1:" + String(srvC.port)],
    reconnect: true,
    reconnectDelayMs: 5000,
    onStateChange: move (
      state: nats.ConnectionState,
      _info: nats.ConnectionStateInfo,
    ) => {
      if (state === "reconnecting") recCRef.trySend(true);
    },
  });
  await ncClose.publish("ctrl.drop", "x");
  await recC.receive();
  const t0 = Date.now();
  await ncClose.close();
  const elapsed = Date.now() - t0;
  console.log("nats-close-fast:", elapsed < 1500);
}

async function testAmqp(): Promise<void> throws
  amqp.AmqpError | TypeError | IoError | AbortError | TaskPanic {
  // 1. Multi-server failover, topology replay, stale delivery tag rejection, post-reconnect delivery.
  const srvA = await startMockAmqp("ctrl.drop", 1, "unacked-before-drop");
  const srvB = await startMockAmqp("never", 0);
  const states = newLog();
  const reconnectedCh = new Channel<boolean>(1);
  const statesRef = states.clone();
  const recRef = reconnectedCh.clone();

  const conn = await amqp.connect(
    "amqp://guest:guest@127.0.0.1:" + String(srvA.port) + "/",
    {
      servers: [
        "amqp://guest:guest@127.0.0.1:" + String(srvA.port) + "/",
        "amqp://guest:guest@127.0.0.1:" + String(srvB.port) + "/",
      ],
      reconnect: true,
      reconnectDelayMs: 30,
      maxReconnectDelayMs: 100,
      onStateChange: move (
        state: amqp.ConnectionState,
        _info: amqp.ConnectionStateInfo,
      ) => {
        logPush(statesRef, state);
        if (state === "reconnected") recRef.trySend(true);
      },
    },
  );

  const ch = await conn.createChannel();
  await ch.assertExchange("alerts", "direct", { durable: true });
  await ch.assertQueue("jobs", { durable: true });
  await ch.bindQueue("jobs", "alerts", "crit");
  await ch.prefetch(4);

  const staleCh = new Channel<amqp.Message>(1);
  const postCh = new Channel<string>(1);
  const staleRef = staleCh.clone();
  const postRef = postCh.clone();
  const chConsume = ch.clone();
  spawn(async () => {
    let idx: i64 = 0;
    for await (const m of chConsume.consume("jobs")) {
      idx += 1;
      if (idx === 1) {
        // Leave this delivery unacknowledged across the drop!
        staleRef.trySend(m);
      } else {
        await chConsume.ack(m);
        postRef.trySend(new TextDecoder().decode(m.content));
        break;
      }
    }
  });

  const staleMsg = await staleCh.receive();
  // Trigger drop on server A -> fails over to server B and replays topology.
  await ch.publish("alerts", "ctrl.drop", "bye");
  await reconnectedCh.receive();

  let staleRejected = false;
  if (staleMsg !== null) {
    try {
      await ch.ack(staleMsg);
    } catch (_e) {
      staleRejected = true;
    }
  }
  await ch.publish("alerts", "crit", "after-drop-amqp");
  const postMsg = (await postCh.receive()) ?? "";
  await conn.close();

  console.log("amqp-states:", logAll(states).join(","));
  const topo = srvB.state.topo.update((xs) => xs.join(" "));
  console.log("amqp-topology:", topo);
  console.log("amqp-stale-ack:", staleRejected ? "rejected" : "accepted");
  console.log("amqp-post-reconnect:", postMsg);

  // 2. disconnectedPublish: "reject" throws immediately.
  const srvR1 = await startMockAmqp("ctrl.drop", 1);
  const srvR2 = await startMockAmqp("never", 0);
  const discR = new Channel<boolean>(1);
  const discRRef = discR.clone();
  const connRej = await amqp.connect(
    "amqp://guest:guest@127.0.0.1:" + String(srvR1.port) + "/",
    {
      servers: [
        "amqp://guest:guest@127.0.0.1:" + String(srvR1.port) + "/",
        "amqp://guest:guest@127.0.0.1:" + String(srvR2.port) + "/",
      ],
      reconnect: true,
      reconnectDelayMs: 250,
      disconnectedPublish: "reject",
      onStateChange: move (
        state: amqp.ConnectionState,
        _info: amqp.ConnectionStateInfo,
      ) => {
        if (state === "disconnected") discRRef.trySend(true);
      },
    },
  );
  const chRej = await connRej.createChannel();
  await chRej.publish("", "ctrl.drop", "x");
  await discR.receive();
  try {
    await chRej.sendToQueue("jobs", "nope");
    console.log("amqp-reject: unexpected-ok");
  } catch (_e) {
    console.log("amqp-reject: rejected");
  }
  await connRej.close();

  // 3. disconnectedPublish: "buffer" with maxBufferedPublishes: 2.
  const srvB1 = await startMockAmqp("ctrl.drop", 1);
  const srvB2 = await startMockAmqp("never", 0);
  const discB = new Channel<boolean>(1);
  const discBRef = discB.clone();
  const connBuf = await amqp.connect(
    "amqp://guest:guest@127.0.0.1:" + String(srvB1.port) + "/",
    {
      servers: [
        "amqp://guest:guest@127.0.0.1:" + String(srvB1.port) + "/",
        "amqp://guest:guest@127.0.0.1:" + String(srvB2.port) + "/",
      ],
      reconnect: true,
      reconnectDelayMs: 120,
      disconnectedPublish: "buffer",
      maxBufferedPublishes: 2,
      onStateChange: move (
        state: amqp.ConnectionState,
        _info: amqp.ConnectionStateInfo,
      ) => {
        if (state === "disconnected") discBRef.trySend(true);
      },
    },
  );
  const chBuf = await connBuf.createChannel();
  await chBuf.publish("", "ctrl.drop", "x");
  await discB.receive();
  const chBuf1 = chBuf.clone();
  const chBuf2 = chBuf.clone();
  const p1 = spawn(async () => {
    await chBuf1.sendToQueue("jobs", "abuf-1");
  });
  await sleep(10);
  const p2 = spawn(async () => {
    await chBuf2.sendToQueue("jobs", "abuf-2");
  });
  await sleep(20);
  try {
    await chBuf.sendToQueue("jobs", "abuf-3-overflow");
    console.log("amqp-buffer-full: unexpected-ok");
  } catch (_e) {
    console.log("amqp-buffer-full: full");
  }
  await p1.join();
  await p2.join();
  await sleep(40);
  const flushed = srvB2.state.pubs.update((xs): string[] => {
    let out: string[] = [];
    for (const x of xs) out.push(x.split("=")[1]);
    return out;
  });
  console.log("amqp-buffered-flushed:", flushed.join(","));
  await connBuf.close();

  // 4. Clean close() during reconnect backoff exits promptly.
  const srvC = await startMockAmqp("ctrl.drop", 1);
  const recC = new Channel<boolean>(1);
  const recCRef = recC.clone();
  const connClose = await amqp.connect(
    "amqp://guest:guest@127.0.0.1:" + String(srvC.port) + "/",
    {
      reconnect: true,
      reconnectDelayMs: 5000,
      onStateChange: move (
        state: amqp.ConnectionState,
        _info: amqp.ConnectionStateInfo,
      ) => {
        if (state === "reconnecting") recCRef.trySend(true);
      },
    },
  );
  const chClose = await connClose.createChannel();
  await chClose.publish("", "ctrl.drop", "x");
  await recC.receive();
  const t0 = Date.now();
  await connClose.close();
  const elapsed = Date.now() - t0;
  console.log("amqp-close-fast:", elapsed < 1500);

  // 5. deleteQueue clears queue and consumer from replay topology on reconnect.
  const srvD1 = await startMockAmqp("ctrl.drop", 1);
  const srvD2 = await startMockAmqp("never", 0);
  const recD = new Channel<boolean>(1);
  const recDRef = recD.clone();
  const connDel = await amqp.connect(
    "amqp://guest:guest@127.0.0.1:" + String(srvD1.port) + "/",
    {
      servers: [
        "amqp://guest:guest@127.0.0.1:" + String(srvD1.port) + "/",
        "amqp://guest:guest@127.0.0.1:" + String(srvD2.port) + "/",
      ],
      reconnect: true,
      reconnectDelayMs: 30,
      onStateChange: move (
        state: amqp.ConnectionState,
        _info: amqp.ConnectionStateInfo,
      ) => {
        if (state === "reconnected") recDRef.trySend(true);
      },
    },
  );
  const chDel = await connDel.createChannel();
  await chDel.assertQueue("tempq");
  await chDel.assertQueue("keepq");
  await chDel.deleteQueue("tempq");
  await chDel.publish("", "ctrl.drop", "x");
  await recD.receive();
  const topoDel = srvD2.state.topo.update((xs) => xs.join(" "));
  console.log(
    "amqp-delete-queue-not-replayed:",
    !topoDel.includes("tempq") && topoDel.includes("q:keepq"),
  );
  await connDel.close();
}

async function testMqtt(): Promise<void> throws
  mqtt.MqttError | TypeError | IoError | AbortError | TaskPanic {
  // 1. Multi-server failover, cleanSession=false on reconnect, SUBSCRIBE replay, post-reconnect delivery.
  const srvA = await startMockMqtt("ctrl/drop", 1);
  const srvB = await startMockMqtt("never", 0);
  const states = newLog();
  const reconnectedCh = new Channel<boolean>(1);
  const statesRef = states.clone();
  const recRef = reconnectedCh.clone();

  const client = await mqtt.connectAsync(
    "mqtt://127.0.0.1:" + String(srvA.port),
    {
      clientId: "mqtt-recon-1",
      keepalive: 0,
      servers: [
        "mqtt://127.0.0.1:" + String(srvA.port),
        "mqtt://127.0.0.1:" + String(srvB.port),
      ],
      reconnect: true,
      reconnectDelayMs: 30,
      maxReconnectDelayMs: 100,
      onStateChange: move (
        state: mqtt.ConnectionState,
        _info: mqtt.ConnectionStateInfo,
      ) => {
        logPush(statesRef, state);
        if (state === "reconnected") recRef.trySend(true);
      },
    },
  );

  await client.subscribeAsync("sensors/temp", { qos: 1 });
  const postCh = new Channel<string>(1);
  const postRef = postCh.clone();
  const cSub = client.clone();
  spawn(async () => {
    for await (const m of cSub.messages()) {
      postRef.trySend(new TextDecoder().decode(m.payload));
      break;
    }
  });

  await client.publishAsync("ctrl/drop", "bye");
  await reconnectedCh.receive();

  await client.publishAsync("sensors/temp", "after-drop-mqtt", { qos: 1 });
  const postMsg = (await postCh.receive()) ?? "";
  await client.endAsync();

  console.log("mqtt-states:", logAll(states).join(","));
  const cleanOnB = srvB.state.cleanFlags.update((xs) =>
    xs.length > 0 ? xs[0] : true,
  );
  console.log("mqtt-reconnect-clean:", cleanOnB);
  const replayed = srvB.state.subs.update((xs) => xs.join(","));
  console.log("mqtt-sub-replayed:", replayed);
  console.log("mqtt-post-reconnect:", postMsg);

  // 2. disconnectedPublish: "reject" throws immediately.
  const srvR1 = await startMockMqtt("ctrl/drop", 1);
  const srvR2 = await startMockMqtt("never", 0);
  const discR = new Channel<boolean>(1);
  const discRRef = discR.clone();
  const cRej = await mqtt.connectAsync(
    "mqtt://127.0.0.1:" + String(srvR1.port),
    {
      clientId: "mqtt-rej",
      keepalive: 0,
      servers: [
        "mqtt://127.0.0.1:" + String(srvR1.port),
        "mqtt://127.0.0.1:" + String(srvR2.port),
      ],
      reconnect: true,
      reconnectDelayMs: 250,
      disconnectedPublish: "reject",
      onStateChange: move (
        state: mqtt.ConnectionState,
        _info: mqtt.ConnectionStateInfo,
      ) => {
        if (state === "disconnected") discRRef.trySend(true);
      },
    },
  );
  await cRej.publishAsync("ctrl/drop", "x");
  await discR.receive();
  try {
    await cRej.publishAsync("sensors/temp", "nope");
    console.log("mqtt-reject: unexpected-ok");
  } catch (e) {
    if (e instanceof mqtt.MqttError) console.log("mqtt-reject: rejected");
  }
  await cRej.endAsync();

  // 3. disconnectedPublish: "buffer" with maxBufferedPublishes: 2.
  const srvB1 = await startMockMqtt("ctrl/drop", 1);
  const srvB2 = await startMockMqtt("never", 0);
  const discB = new Channel<boolean>(1);
  const discBRef = discB.clone();
  const cBuf = await mqtt.connectAsync(
    "mqtt://127.0.0.1:" + String(srvB1.port),
    {
      clientId: "mqtt-buf",
      keepalive: 0,
      servers: [
        "mqtt://127.0.0.1:" + String(srvB1.port),
        "mqtt://127.0.0.1:" + String(srvB2.port),
      ],
      reconnect: true,
      reconnectDelayMs: 120,
      disconnectedPublish: "buffer",
      maxBufferedPublishes: 2,
      onStateChange: move (
        state: mqtt.ConnectionState,
        _info: mqtt.ConnectionStateInfo,
      ) => {
        if (state === "disconnected") discBRef.trySend(true);
      },
    },
  );
  await cBuf.publishAsync("ctrl/drop", "x");
  await discB.receive();
  const cBuf1 = cBuf.clone();
  const cBuf2 = cBuf.clone();
  const p1 = spawn(async () => {
    await cBuf1.publishAsync("sensors/buf", "mbuf-1", { qos: 1 });
  });
  await sleep(10);
  const p2 = spawn(async () => {
    await cBuf2.publishAsync("sensors/buf", "mbuf-2", { qos: 0 });
  });
  await sleep(20);
  try {
    await cBuf.publishAsync("sensors/buf", "mbuf-3-overflow", { qos: 0 });
    console.log("mqtt-buffer-full: unexpected-ok");
  } catch (e) {
    if (e instanceof mqtt.MqttError) console.log("mqtt-buffer-full: full");
  }
  await p1.join();
  await p2.join();
  await sleep(40);
  const flushed = srvB2.state.pubs.update((xs): string[] => {
    let out: string[] = [];
    for (const x of xs) out.push(x.split("=")[1]);
    return out;
  });
  console.log("mqtt-buffered-flushed:", flushed.join(","));
  await cBuf.endAsync();

  // 4. Clean close() during reconnect backoff exits promptly.
  const srvC = await startMockMqtt("ctrl/drop", 1);
  const recC = new Channel<boolean>(1);
  const recCRef = recC.clone();
  const cClose = await mqtt.connectAsync(
    "mqtt://127.0.0.1:" + String(srvC.port),
    {
      clientId: "mqtt-close",
      keepalive: 0,
      reconnect: true,
      reconnectDelayMs: 5000,
      onStateChange: move (
        state: mqtt.ConnectionState,
        _info: mqtt.ConnectionStateInfo,
      ) => {
        if (state === "reconnecting") recCRef.trySend(true);
      },
    },
  );
  await cClose.publishAsync("ctrl/drop", "x");
  await recC.receive();
  const t0 = Date.now();
  await cClose.close();
  const elapsed = Date.now() - t0;
  console.log("mqtt-close-fast:", elapsed < 1500);

  // 5. Empty clientId with reconnect enabled generates a non-empty ClientId for cleanSession=0.
  const srvE1 = await startMockMqtt("ctrl/drop", 1);
  const srvE2 = await startMockMqtt("never", 0);
  const recE = new Channel<boolean>(1);
  const recERef = recE.clone();
  const cEmpty = await mqtt.connectAsync(
    "mqtt://127.0.0.1:" + String(srvE1.port),
    {
      clientId: "",
      keepalive: 0,
      servers: [
        "mqtt://127.0.0.1:" + String(srvE1.port),
        "mqtt://127.0.0.1:" + String(srvE2.port),
      ],
      reconnect: true,
      reconnectDelayMs: 30,
      onStateChange: move (
        state: mqtt.ConnectionState,
        _info: mqtt.ConnectionStateInfo,
      ) => {
        if (state === "reconnected") recERef.trySend(true);
      },
    },
  );
  await cEmpty.publishAsync("ctrl/drop", "x");
  await recE.receive();
  const reconCid = srvE2.state.clientIds.update((xs) =>
    xs.length > 0 ? xs[0].clone() : "",
  );
  console.log("mqtt-empty-clientid-nonempty:", reconCid.length > 0);
  await cEmpty.endAsync();
}

async function main(): Promise<void> throws
  | nats.NatsError
  | amqp.AmqpError
  | mqtt.MqttError
  | TypeError
  | IoError
  | AbortError
  | TaskPanic {
  await testNats();
  await testAmqp();
  await testMqtt();
}
