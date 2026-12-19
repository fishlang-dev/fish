// A small MQTT broker for the test, speaking 3.1.1 and 5: + and # filters, QoS 0 and 1 with
// PUBACKs, retained messages given to new subscriptions (ahead of the SUBACK, to keep the test's
// order fixed), a refused filter under "forbidden", and
// a refused user "bad". fakeMqttWs puts std's WebSocket server in front of it, relaying binary
// messages to and from a TCP connection to the broker.
type Sub = { conn: TcpStream; owner: i64; filter: string; qos: i64; version: i64 };
type Retained = { topic: string; payload: u8[]; qos: i64 };
type Broker = { subs: Lock<Sub[]>; retained: Lock<Retained[]>; owners: Atomic<i64>; ids: Atomic<i64> };

export async function fakeMqtt(): Promise<i64> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const subs: Sub[] = [];
  const retained: Retained[] = [];
  spawn(accepting(listener, shared<Broker>({ subs: new Lock(subs), retained: new Lock(retained), owners: new Atomic<i64>(0), ids: new Atomic<i64>(0) })));
  return port;
}

async function relayOut(tcp: TcpStream, ws: WebSocketSender): Promise<void> {
  try {
    while (true) {
      const got = await tcp.read(65536);
      if (got.length === 0) break;
      ws.send(got);
    }
  } catch (e) {}
  ws.close();
}

// A WebSocket endpoint at /mqtt relaying to the broker on brokerPort; its port.
export async function fakeMqttWs(brokerPort: i64): Promise<i64> {
  let app = new Router();
  app.ws("/mqtt", async (ws, _req) => {
    try {
      const tcp = await TcpStream.connect("127.0.0.1", brokerPort);
      spawn(relayOut(tcp.clone(), ws.sender()));
      for await (const m of ws) {
        if (typeof m === "string") await tcp.write(new TextEncoder().encode(m));
        else await tcp.write(m);
      }
    } catch (e) {}
  });
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  return found.port.load();
}

async function accepting(listener: TcpListener, broker: shared<Broker>): Promise<void> {
  while (true) {
    try {
      const conn = await listener.accept();
      spawn(serving(conn, broker.clone()));
    } catch (e) {
      return;
    }
  }
}

type Packet = { type: i64; flags: i64; body: u8[] };

async function readPacket(conn: Ref<TcpStream>, buffer: Mut<u8[]>): Promise<Packet | null> throws IoError | AbortError {
  while (true) {
    if (buffer.length >= 2) {
      let size: i64 = 0;
      let shift: i64 = 0;
      let at: i64 = 1;
      let whole = false;
      while (at < (buffer.length as i64)) {
        const b = buffer[at as usize] as i64;
        size = size | ((b & 127) << shift);
        shift += 7;
        at += 1;
        if (b < 128) {
          whole = true;
          break;
        }
      }
      if (whole && (buffer.length as i64) >= at + size) {
        const head = buffer[0] as i64;
        const body = buffer.slice(at, at + size);
        const rest = buffer.splice(at + size);
        buffer.splice(0);
        for (const b of rest) buffer.push(b);
        return { type: head >> 4, flags: head & 15, body: body };
      }
    }
    const got = await conn.read(65536);
    if (got.length === 0) return null;
    for (const b of got) buffer.push(b);
  }
}

function packet(type: i64, flags: i64, body: Ref<u8[]>): u8[] {
  let out: u8[] = [((type << 4) | flags) as u8];
  let v = body.length as i64;
  while (true) {
    const low = v & 127;
    v = v >> 7;
    if (v > 0) out.push((low | 128) as u8);
    else {
      out.push(low as u8);
      break;
    }
  }
  for (const b of body) out.push(b);
  return out;
}

function str(b: Ref<u8[]>, at: i64): string {
  const n = ((b[at as usize] as i64) << 8) | (b[(at + 1) as usize] as i64);
  return new TextDecoder().decode(b.slice(at + 2, at + 2 + n));
}

function matches(filter: string, topic: string): boolean {
  const f = filter.split("/");
  const t = topic.split("/");
  for (let i: usize = 0; i < f.length; i++) {
    if (f[i] === "#") return true;
    if (i >= t.length) return false;
    if (f[i] !== "+" && f[i] !== t[i]) return false;
  }
  return f.length === t.length;
}

// A PUBLISH to one subscriber at the lower of the two QoS levels.
function delivery(broker: Ref<shared<Broker>>, s: Ref<Sub>, topic: string, payload: Ref<u8[]>, qos: i64, retain: boolean): u8[] {
  const q = qos < s.qos ? qos : s.qos;
  const t = new TextEncoder().encode(topic);
  let body: u8[] = [((t.length >> 8) & 255) as u8, (t.length & 255) as u8];
  for (const b of t) body.push(b);
  if (q > 0) {
    const id = (broker.ids.add(1) % 65535) + 1;
    body.push(((id >> 8) & 255) as u8);
    body.push((id & 255) as u8);
  }
  if (s.version === 5) body.push(0);
  for (const b of payload) body.push(b);
  return packet(3, (q << 1) | (retain ? 1 : 0), body);
}

async function serving(conn: TcpStream, broker: shared<Broker>): Promise<void> {
  const owner = broker.owners.add(1) + 1;
  let buffer: u8[] = [];
  let version: i64 = 4;
  try {
    while (true) {
      const p = await readPacket(conn, buffer);
      if (p === null) break;
      const b = p.body;
      if (p.type === 1) {
        version = b[6] as i64;
        const flags = b[7] as i64;
        let at: i64 = 10;
        if (version === 5) at += 1;
        at += 2 + (((b[at as usize] as i64) << 8) | (b[(at + 1) as usize] as i64));
        if ((flags & 4) !== 0) {
          if (version === 5) at += 1;
          at += 2 + (((b[at as usize] as i64) << 8) | (b[(at + 1) as usize] as i64));
          at += 2 + (((b[at as usize] as i64) << 8) | (b[(at + 1) as usize] as i64));
        }
        const user = (flags & 128) !== 0 ? str(b, at) : "";
        const refused = user === "bad";
        let ack: u8[] = [0, refused ? (version === 5 ? 0x87 : 5) : 0];
        if (version === 5) ack.push(0);
        await conn.write(packet(2, 0, ack));
        if (refused) break;
      } else if (p.type === 3) {
        const qos = (p.flags >> 1) & 3;
        const retain = (p.flags & 1) !== 0;
        const topic = str(b, 0);
        let at: i64 = 2 + (new TextEncoder().encode(topic).length as i64);
        let id: i64 = 0;
        if (qos > 0) {
          id = ((b[at as usize] as i64) << 8) | (b[(at + 1) as usize] as i64);
          at += 2;
        }
        if (version === 5) at += 1;
        const payload = b.slice(at, b.length as i64);
        if (retain) {
          const kept: Retained = { topic: topic.clone(), payload: payload.clone(), qos: qos };
          broker.retained.update((rs) => {
            let others: Retained[] = [];
            while (rs.length > 0) {
              const r = rs.pop()!;
              if (r.topic !== topic) others.push(r);
            }
            while (others.length > 0) rs.push(others.pop()!);
            if (kept.payload.length > 0) rs.push(kept);
          });
        }
        const targets = broker.subs.update((s) => {
          let out: Sub[] = [];
          for (const x of s) if (matches(x.filter, topic)) out.push(x.clone());
          return out;
        });
        for (const t of targets) await t.conn.write(delivery(broker, t, topic, payload, qos, false));
        if (qos > 0) {
          let ack: u8[] = [((id >> 8) & 255) as u8, (id & 255) as u8];
          if (version === 5 && targets.length === 0) ack.push(0x10);
          await conn.write(packet(4, 0, ack));
        }
      } else if (p.type === 8) {
        let at: i64 = 2;
        if (version === 5) at += 1;
        let codes: u8[] = [b[0], b[1]];
        if (version === 5) codes.push(0);
        let added: Sub[] = [];
        while (at < (b.length as i64)) {
          const filter = str(b, at);
          at += 2 + (new TextEncoder().encode(filter).length as i64);
          const want = (b[at as usize] as i64) & 3;
          at += 1;
          if (filter.startsWith("forbidden")) {
            codes.push(0x80);
            continue;
          }
          const q = want < 1 ? want : 1;
          codes.push(q as u8);
          added.push({ conn: conn.clone(), owner: owner, filter: filter, qos: q, version: version });
        }
        // Retained messages go before the SUBACK, so a client that has its SUBACK has them too.
        for (const s of added) {
          const sub = s.clone();
          broker.subs.update((all) => all.push(sub));
          const kept = broker.retained.update((rs) => {
            let out: Retained[] = [];
            for (const r of rs) if (matches(s.filter, r.topic)) out.push(r.clone());
            return out;
          });
          for (const r of kept) await conn.write(delivery(broker, s, r.topic, r.payload, r.qos, true));
        }
        await conn.write(packet(9, 0, codes));
      } else if (p.type === 10) {
        let at: i64 = 2;
        if (version === 5) at += 1;
        let gone: string[] = [];
        while (at < (b.length as i64)) {
          const filter = str(b, at);
          at += 2 + (new TextEncoder().encode(filter).length as i64);
          gone.push(filter);
        }
        broker.subs.update((s) => {
          let kept: Sub[] = [];
          while (s.length > 0) {
            const x = s.pop()!;
            if (x.owner !== owner || !gone.includes(x.filter)) kept.push(x);
          }
          while (kept.length > 0) s.push(kept.pop()!);
        });
        let ack: u8[] = [b[0], b[1]];
        if (version === 5) {
          ack.push(0);
          for (const _ of gone) ack.push(0);
        }
        await conn.write(packet(11, 0, ack));
      } else if (p.type === 12) {
        await conn.write(packet(13, 0, []));
      } else if (p.type === 14) {
        break;
      }
    }
  } catch (e) {}
  broker.subs.update((s) => {
    let kept: Sub[] = [];
    while (s.length > 0) {
      const x = s.pop()!;
      if (x.owner !== owner) kept.push(x);
    }
    while (kept.length > 0) s.push(kept.pop()!);
  });
}
