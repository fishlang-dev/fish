declare function fsh_rt_random_fill(at: MutPtr<u8>, count: usize): void;

// A refusal from the broker, with its return code (MQTT 3.1.1) or reason code (MQTT 5), or a
// connection that closed, with code -1.
export class MqttError extends Error {
  code: i64;
  constructor(message: string, code: i64 = -1) {
    super(message);
    this.name = "MqttError";
    this.code = code;
  }
}

// protocolVersion is 4 for MQTT 3.1.1 (the default) or 5; keepalive is in seconds, 0 for none;
// clean starts a new session rather than resuming the one the broker kept for the clientId.
export type MqttWill = {
  topic: string;
  payload: string | u8[];
  qos?: i64;
  retain?: boolean;
};
export type MqttOptions = {
  clientId?: string;
  username?: string;
  password?: string;
  protocolVersion?: i64;
  keepalive?: i64;
  clean?: boolean;
  will?: MqttWill;
};
export type PublishOptions = { qos?: i64; retain?: boolean };
export type SubscribeOptions = { qos?: i64 };
// What the broker granted a filter: its QoS, or 128 when it refused it.
export type Granted = { topic: string; qos: i64 };
export type MqttMessage = {
  topic: string;
  payload: u8[];
  qos: i64;
  retain: boolean;
};

const CONNECT = 1;
const CONNACK = 2;
const PUBLISH = 3;
const PUBACK = 4;
const SUBSCRIBE = 8;
const SUBACK = 9;
const UNSUBSCRIBE = 10;
const UNSUBACK = 11;
const PINGREQ = 12;
const DISCONNECT = 14;

function randomBytes(n: i64): u8[] {
  let out: u8[] = new Array(n).fill(0 as u8);
  unsafe {
    fsh_rt_random_fill(mutPtrOf(out[0]), n as usize);
  }
  return out;
}

function putString(out: Mut<u8[]>, s: string) {
  putBinary(out, new TextEncoder().encode(s));
}

function putBinary(out: Mut<u8[]>, b: Ref<u8[]>) {
  out.push(((b.length >> 8) & 255) as u8);
  out.push((b.length & 255) as u8);
  for (const x of b) out.push(x);
}

// MQTT's variable byte integer, seven bits a byte, low bits first.
function putLength(out: Mut<u8[]>, n: i64) {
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

function packet(type: i64, flags: i64, body: Ref<u8[]>): u8[] {
  let out: u8[] = [((type << 4) | flags) as u8];
  putLength(out, body.length as i64);
  for (const b of body) out.push(b);
  return out;
}

function asBytes(v: Ref<string | u8[]>): u8[] {
  if (typeof v === "string") return new TextEncoder().encode(v);
  return v.clone();
}

function qosOf(qos: i64): i64 throws TypeError {
  if (qos !== 0 && qos !== 1)
    throw new TypeError(
      "this client publishes and subscribes at QoS 0 or 1, not " + String(qos),
    );
  return qos;
}

// A topic to publish to: not empty, no wildcards.
function topicOf(topic: string): string throws TypeError {
  if (topic.length === 0 || topic.includes("+") || topic.includes("#"))
    throw new TypeError(
      "an MQTT topic to publish to is a non-empty name without + or #, not '" +
        topic +
        "'",
    );
  return topic;
}

// The connection's bytes, framed as binary WebSocket messages when it runs over WebSockets.
type Link = shared<{ gate: Semaphore; stream: TcpStream; ws: boolean }>;

// A client's WebSocket frame: final, binary, masked, as RFC 6455 has a client send.
function frame(opcode: i64, data: Ref<u8[]>): u8[] {
  let out: u8[] = [(128 | opcode) as u8];
  const n = data.length as i64;
  if (n < 126) out.push((128 | n) as u8);
  else if (n < 65536) {
    out.push((128 | 126) as u8);
    out.push(((n >> 8) & 255) as u8);
    out.push((n & 255) as u8);
  } else {
    out.push((128 | 127) as u8);
    for (let i = 7; i >= 0; i--) out.push(((n >> (8 * i)) & 255) as u8);
  }
  const mask = randomBytes(4);
  for (const m of mask) out.push(m);
  for (let i: usize = 0; i < data.length; i++) out.push(data[i] ^ mask[i % 4]);
  return out;
}

async function write(
  link: Ref<Link>,
  bytes: u8[],
): Promise<void> throws IoError | AbortError {
  const permit = await link.gate.acquire();
  await spawn(written(link.clone(), bytes, permit));
}

// Ends the connection when a write stops part way, by a panic, as nothing sent after it could be read.
class Whole {
  stream: TcpStream;
  over: boolean = false;

  constructor(stream: TcpStream) {
    this.stream = stream;
  }

  [Symbol.dispose](): void {
    if (!this.over) this.stream.shutdown("both");
  }
}

// A write holding the link's turn. It runs as a task of its own, so a caller that stops waiting part
// way doesn't leave the broker with part of a packet that the next one would continue.
async function written(
  link: Link,
  bytes: u8[],
  _permit: Permit,
): Promise<void> throws IoError | AbortError {
  using whole = new Whole(link.stream.clone());
  try {
    if (link.ws) await link.stream.write(frame(2, bytes));
    else await link.stream.write(bytes);
  } catch (e) {
    whole.over = true;
    throw e;
  }
  whole.over = true;
}

// The longest WebSocket frame taken, several times MQTT's longest packet of 256 MiB.
const MAX_FRAME = 1073741824;

// What the reader has taken from the socket: raw bytes still to be unframed, and MQTT's bytes.
type Incoming = { stream: TcpStream; raw: u8[]; data: u8[] };

// Reads more of MQTT's bytes; false once the connection has closed. Over WebSockets, whole frames
// are unwrapped, pings answered and a close frame taken as the end.
async function more(
  into: Mut<Incoming>,
  link: Ref<Link>,
): Promise<boolean> throws IoError | AbortError {
  while (true) {
    const got = await into.stream.read(65536);
    if (got.length === 0) return false;
    if (!link.ws) {
      for (const b of got) into.data.push(b);
      return true;
    }
    for (const b of got) into.raw.push(b);
    let grew = false;
    while (true) {
      if (into.raw.length < 2) break;
      const opcode = (into.raw[0] & 15) as i64;
      const masked = (into.raw[1] & 128) !== 0;
      let n = (into.raw[1] & 127) as i64;
      let at: i64 = 2;
      if (n === 126) {
        if (into.raw.length < 4) break;
        n = ((into.raw[2] as i64) << 8) | (into.raw[3] as i64);
        at = 4;
      } else if (n === 127) {
        if (into.raw.length < 10) break;
        n = 0;
        for (let i = 2; i < 10; i++)
          n = (n << 8) | (into.raw[i as usize] as i64);
        at = 10;
      }
      const maskAt = at;
      if (masked) at += 4;
      if (n < 0 || n > MAX_FRAME)
        throw new IoError(
          "the server sent a WebSocket frame length this client can't read",
        );
      if ((into.raw.length as i64) - at < n) break;
      let payload = into.raw.slice(at, at + n);
      if (masked)
        for (let i: usize = 0; i < payload.length; i++)
          payload[i] =
            payload[i] ^ into.raw[(maskAt + ((i as i64) % 4)) as usize];
      const rest = into.raw.splice(at + n);
      into.raw = rest;
      if (opcode === 8) return false;
      if (opcode === 9) {
        const _permit = await link.gate.acquire();
        await link.stream.write(frame(10, payload));
      } else if (opcode === 0 || opcode === 1 || opcode === 2) {
        for (const b of payload) into.data.push(b);
        grew = true;
      }
    }
    if (grew) return true;
  }
}

// Opens the WebSocket a ws:// URL names, asking for the mqtt subprotocol.
// ponytail: the server's Sec-WebSocket-Accept isn't checked against the key; a WebSocket client
// of std's own would check it.
async function upgrade(
  stream: Ref<TcpStream>,
  host: string,
  path: string,
  leftover: Mut<u8[]>,
): Promise<void> throws MqttError | IoError | AbortError {
  const key = randomBytes(16).toBase64();
  await stream.write(
    new TextEncoder().encode(
      "GET " +
        path +
        " HTTP/1.1\r\nHost: " +
        host +
        "\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: " +
        key +
        "\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Protocol: mqtt\r\n\r\n",
    ),
  );
  let head: u8[] = [];
  while (true) {
    for (let i: usize = 3; i < head.length; i++) {
      if (
        head[i - 3] === 13 &&
        head[i - 2] === 10 &&
        head[i - 1] === 13 &&
        head[i] === 10
      ) {
        const rest = head.splice((i + 1) as i64);
        for (const b of rest) leftover.push(b);
        const status = new TextDecoder().decode(head).split("\r\n")[0];
        if (!status.startsWith("HTTP/1.1 101"))
          throw new MqttError(
            "the server at " +
              host +
              path +
              " refused the WebSocket: " +
              status,
          );
        return;
      }
    }
    const got = await stream.read(65536);
    if (got.length === 0)
      throw new IoError(
        "the server closed the connection during the WebSocket handshake",
      );
    for (const b of got) head.push(b);
  }
}

type Ack = { kind: i64; codes: i64[] };
// A packet id waiting for its acknowledgement; the reader takes it out of the list to answer it,
// and is the only sender on its channel.
type Pending = { id: i64; answer: Channel<Ack> };
type State = {
  pending: Lock<Pending[]>;
  failure: Lock<string[]>;
  next: Atomic<i64>;
  version: i64;
};

type Target = {
  host: string;
  port: i64;
  tls: boolean;
  ws: boolean;
  path: string;
};

function target(url: string): Target throws TypeError {
  let u = new URL("mqtt://localhost");
  try {
    u = new URL(url);
  } catch (e) {
    // The URL itself isn't repeated, as it may hold a password.
    throw new TypeError("the MQTT URL can't be read as a URL: " + e.message);
  }
  const p = u.protocol;
  if (
    p !== "mqtt:" &&
    p !== "mqtts:" &&
    p !== "ws:" &&
    p !== "wss:" &&
    p !== "tcp:"
  )
    throw new TypeError(
      "an MQTT URL starts with mqtt://, mqtts://, ws:// or wss://, not " + p,
    );
  const tls = p === "mqtts:" || p === "wss:";
  const ws = p === "ws:" || p === "wss:";
  if (!tls)
    __plainText(
      u.searchParams,
      "",
      ws ? "wss:// for ws://" : "mqtts:// for " + p + "//",
    );
  const fallback =
    p === "mqtts:" ? 8883 : p === "wss:" ? 443 : p === "ws:" ? 80 : 1883;
  const port = u.port.length === 0 ? fallback : (parseInt(u.port) ?? fallback);
  const host = u.hostname.startsWith("[")
    ? u.hostname.slice(1, (u.hostname.length as i64) - 1)
    : u.hostname;
  const path =
    u.pathname.length === 0 || u.pathname === "/" ? "/mqtt" : u.pathname;
  return {
    host: host.length === 0 ? "localhost" : host,
    port: port,
    tls: tls,
    ws: ws,
    path: path,
  };
}

function connackReason(code: i64, version: i64): string {
  if (version === 4) {
    if (code === 1) return "it doesn't speak this protocol version";
    if (code === 2) return "it rejected the client id";
    if (code === 3) return "the server is unavailable";
    if (code === 4) return "bad user name or password";
    if (code === 5) return "not authorized";
  }
  if (code === 0x84) return "it doesn't speak this protocol version";
  if (code === 0x85) return "it rejected the client id";
  if (code === 0x86) return "bad user name or password";
  if (code === 0x87) return "not authorized";
  if (code === 0x88) return "the server is unavailable";
  return "reason code " + String(code);
}

// A client of one MQTT broker, as mqtt.js's connectAsync gives it: publishAsync, subscribeAsync and
// the rest, with the messages of every subscription read through for await over messages(). A task
// of its own reads what the broker sends, acknowledging QoS 1 messages once they are queued, and
// another pings at half the keepalive.
export class MqttClient {
  private link: Link;
  private state: shared<State>;
  private incoming: Channel<MqttMessage>;
  private done: Channel<boolean>;

  constructor(
    link: Link,
    state: shared<State>,
    incoming: Channel<MqttMessage>,
    done: Channel<boolean>,
  ) {
    this.link = link;
    this.state = state;
    this.incoming = incoming;
    this.done = done;
  }

  private open(this: Ref<this>): void throws MqttError {
    stillOpen(this.state);
  }

  private nextId(this: Ref<this>): i64 {
    return (this.state.next.add(1) % 65535) + 1;
  }

  // Publishes; at QoS 1 it resolves once the broker has acknowledged the message.
  async publishAsync(
    this: Ref<this>,
    topic: string,
    message: string | u8[],
    options: PublishOptions = {},
  ): Promise<void> throws MqttError | TypeError | IoError | AbortError {
    this.open();
    const qos = qosOf(options.qos ?? 0);
    let body: u8[] = [];
    putString(body, topicOf(topic));
    const id = qos > 0 ? this.nextId() : 0;
    if (qos > 0) {
      body.push(((id >> 8) & 255) as u8);
      body.push((id & 255) as u8);
    }
    if (this.state.version === 5) body.push(0);
    for (const b of asBytes(message)) body.push(b);
    const bytes = packet(
      PUBLISH,
      (qos << 1) | (options.retain === true ? 1 : 0),
      body,
    );
    if (qos === 0) {
      await write(this.link, bytes);
      return;
    }
    const ack = await acked(this.link.clone(), this.state.clone(), id, bytes);
    const code = ack.codes.length > 0 ? ack.codes[0] : 0;
    if (code >= 0x80)
      throw new MqttError(
        "the broker refused the message to '" +
          topic +
          "' with reason code " +
          String(code),
        code,
      );
  }

  // Subscribes to topic filters, wildcards allowed, at most at the QoS given; what the broker
  // granted each, 128 where it refused.
  async subscribeAsync(
    this: Ref<this>,
    topics: string | string[],
    options: SubscribeOptions = {},
  ): Promise<Granted[]> throws MqttError | TypeError | IoError | AbortError {
    this.open();
    const qos = qosOf(options.qos ?? 0);
    let list: string[] = [];
    if (typeof topics === "string") list.push(topics);
    else for (const t of topics) list.push(t.clone());
    if (list.length === 0)
      throw new TypeError("subscribeAsync needs at least one topic filter");
    const id = this.nextId();
    let body: u8[] = [((id >> 8) & 255) as u8, (id & 255) as u8];
    if (this.state.version === 5) body.push(0);
    for (const t of list) {
      if (t.length === 0)
        throw new TypeError("an MQTT topic filter isn't empty");
      putString(body, t);
      body.push(qos as u8);
    }
    const ack = await acked(
      this.link.clone(),
      this.state.clone(),
      id,
      packet(SUBSCRIBE, 2, body),
    );
    let out: Granted[] = [];
    for (let i: usize = 0; i < list.length; i++) {
      const code = i < ack.codes.length ? ack.codes[i] : 128;
      out.push({ topic: list[i].clone(), qos: code >= 0x80 ? 128 : code });
    }
    return out;
  }

  async unsubscribeAsync(
    this: Ref<this>,
    topics: string | string[],
  ): Promise<void> throws MqttError | TypeError | IoError | AbortError {
    this.open();
    let list: string[] = [];
    if (typeof topics === "string") list.push(topics);
    else for (const t of topics) list.push(t.clone());
    if (list.length === 0)
      throw new TypeError("unsubscribeAsync needs at least one topic filter");
    const id = this.nextId();
    let body: u8[] = [((id >> 8) & 255) as u8, (id & 255) as u8];
    if (this.state.version === 5) body.push(0);
    for (const t of list) putString(body, t);
    // A task of its own, so a caller that stops waiting is still unsubscribed.
    await spawn(
      acked(
        this.link.clone(),
        this.state.clone(),
        id,
        packet(UNSUBSCRIBE, 2, body),
      ),
    );
  }

  // Every message of the client's subscriptions as it comes, until the connection closes.
  async *messages(this: Ref<this>): AsyncGenerator<MqttMessage> {
    for await (const m of this.incoming.clone()) yield m;
  }

  // Disconnects cleanly, so the broker doesn't publish the will, and waits for the reader to end.
  async endAsync(this: Ref<this>): Promise<void> throws IoError | AbortError {
    const failure = this.state.failure.update((f) => f.join(""));
    if (failure.length === 0) await spawn(ended(this.link.clone()));
    await this.done.receive();
  }
}

// Disconnects, as a task of its own so a caller that stops waiting still ends the connection.
async function ended(link: Link): Promise<void> {
  try {
    await write(link, packet(DISCONNECT, 0, []));
  } catch (_e) {}
  link.stream.shutdown("both");
}

function stillOpen(state: Ref<shared<State>>): void throws MqttError {
  const failure = state.failure.update((f) => f.join(""));
  if (failure.length > 0)
    throw new MqttError("the connection closed: " + failure);
}

// Sends a packet that has an id, and waits for its acknowledgement.
async function acked(
  link: Link,
  state: shared<State>,
  id: i64,
  bytes: u8[],
): Promise<Ack> throws MqttError | IoError | AbortError {
  const answer = new Channel<Ack>(1);
  const p: Pending = { id: id, answer: answer.clone() };
  // The id is listed only once its packet is sure to be sent, or a call dropped while it waited
  // would leave it there to take the answer of a later packet given the same one.
  const permit = await link.gate.acquire();
  state.pending.update((ps) => ps.push(p));
  stillOpen(state);
  await spawn(written(link.clone(), bytes, permit));
  const ack = await answer.receive();
  if (ack === null) {
    stillOpen(state);
    throw new MqttError("the connection closed before the broker acknowledged");
  }
  return ack;
}

// Connects to the broker a URL names, mqtt:// or mqtts:// over TCP and ws:// or wss:// over
// WebSockets, and waits for its CONNACK.
export async function connectAsync(
  url: string,
  options: MqttOptions = {},
): Promise<MqttClient> throws MqttError | TypeError | IoError | AbortError {
  const to = target(url);
  const version = options.protocolVersion ?? 4;
  if (version !== 4 && version !== 5)
    throw new TypeError(
      "protocolVersion is 4 for MQTT 3.1.1 or 5 for MQTT 5, not " +
        String(version),
    );
  const keepalive = options.keepalive ?? 60;
  if (keepalive < 0 || keepalive > 65535)
    throw new TypeError(
      "keepalive is a number of seconds from 0 to 65535, not " +
        String(keepalive),
    );
  const clientId = options.clientId ?? "fish_" + randomBytes(4).toHex();
  let flags: i64 = options.clean === false ? 0 : 2;
  let tail: u8[] = [];
  putString(tail, clientId);
  const will = options.will;
  if (will !== null) {
    flags =
      flags | 4 | (qosOf(will.qos ?? 0) << 3) | (will.retain === true ? 32 : 0);
    if (version === 5) tail.push(0);
    putString(tail, topicOf(will.topic));
    putBinary(tail, asBytes(will.payload));
  }
  const username = options.username ?? "";
  const password = options.password ?? "";
  if (username.length > 0) {
    flags = flags | 128;
    putString(tail, username);
  }
  if (password.length > 0) {
    flags = flags | 64;
    putString(tail, password);
  }
  let body: u8[] = [];
  putString(body, "MQTT");
  body.push(version as u8);
  body.push(flags as u8);
  body.push(((keepalive >> 8) & 255) as u8);
  body.push((keepalive & 255) as u8);
  if (version === 5) body.push(0);
  for (const b of tail) body.push(b);
  const stream = await TcpStream.connect(to.host, to.port);
  if (to.tls)
    await __tlsClient(stream, to.host, "", new AbortController().signal);
  let leftover: u8[] = [];
  if (to.ws) await upgrade(stream, to.host, to.path, leftover);
  const link: Link = shared({
    gate: new Semaphore(1),
    stream: stream.clone(),
    ws: to.ws,
  });
  await write(link, packet(CONNECT, 0, body));
  let into: Incoming = { stream: stream, raw: leftover, data: [] };
  const first = await next(into, link);
  if (first === null)
    throw new IoError(
      "the MQTT broker closed the connection before accepting it",
    );
  if (first.type !== CONNACK || first.body.length < 2)
    throw new MqttError(
      "the broker answered CONNECT with packet type " + String(first.type),
    );
  const code = first.body[1] as i64;
  if (code !== 0)
    throw new MqttError(
      "the MQTT broker refused the connection: " + connackReason(code, version),
      code,
    );
  const pending: Pending[] = [];
  const failures: string[] = [];
  const state = shared<State>({
    pending: new Lock(pending),
    failure: new Lock(failures),
    next: new Atomic<i64>(0),
    version: version,
  });
  const incoming = new Channel<MqttMessage>(256);
  const done = new Channel<boolean>(1);
  spawn(
    reading(into, link.clone(), state.clone(), incoming.clone(), done.clone()),
  );
  if (keepalive > 0) spawn(pinging(link.clone(), state.clone(), keepalive));
  return new MqttClient(link, state, incoming, done);
}

async function pinging(
  link: Link,
  state: shared<State>,
  keepalive: i64,
): Promise<void> {
  while (true) {
    await sleep(keepalive * 500);
    const failure = state.failure.update((f) => f.length);
    if (failure > 0) return;
    try {
      await write(link, packet(PINGREQ, 0, []));
    } catch (e) {
      return;
    }
  }
}

type Packet = { type: i64; flags: i64; body: u8[] };

// The next whole packet, or null once the connection has closed.
async function next(
  into: Mut<Incoming>,
  link: Ref<Link>,
): Promise<Packet | null> throws MqttError | IoError | AbortError {
  while (true) {
    if (into.data.length >= 2) {
      let size: i64 = 0;
      let shift: i64 = 0;
      let at: i64 = 1;
      let whole = false;
      while (at < (into.data.length as i64) && at <= 4) {
        const b = into.data[at as usize] as i64;
        size = size | ((b & 127) << shift);
        shift += 7;
        at += 1;
        if (b < 128) {
          whole = true;
          break;
        }
      }
      if (!whole && at > 4)
        throw new MqttError(
          "the broker sent a packet length this client can't read",
        );
      if (whole && (into.data.length as i64) >= at + size) {
        const head = into.data[0] as i64;
        const body = into.data.slice(at, at + size);
        const rest = into.data.splice(at + size);
        into.data = rest;
        return { type: head >> 4, flags: head & 15, body: body };
      }
    }
    const grew = await more(into, link);
    if (!grew) return null;
  }
}

// Takes a pending packet id out of the list, for the one who answers it.
function taken(state: Ref<shared<State>>, id: i64): Channel<Ack> | null {
  return state.pending.update((ps): Channel<Ack> | null => {
    for (let i: usize = 0; i < ps.length; i++) {
      if (ps[i].id !== id) continue;
      const found = ps[i].answer.clone();
      const rest = ps.splice(i as i64);
      for (let j: usize = 1; j < rest.length; j++) ps.push(rest[j].clone());
      return found;
    }
    return null;
  });
}

async function reading(
  into: Incoming,
  link: Link,
  state: shared<State>,
  incoming: Channel<MqttMessage>,
  done: Channel<boolean>,
): Promise<void> {
  let failure = "closed";
  try {
    // A task of its own, so a panic over what the broker sent still wakes everyone waiting.
    failure = await spawn(
      dispatch(into, link.clone(), state.clone(), incoming.clone()),
    ).join();
  } catch (e) {
    failure = e.message;
  } finally {
    link.stream.shutdown("both");
  }
  state.failure.update((f) => f.push(failure));
  incoming.close();
  const pending = state.pending.update((ps) => {
    let out: Channel<Ack>[] = [];
    while (ps.length > 0) out.push(ps.pop()!.answer);
    return out;
  });
  for (const a of pending) a.close();
  done.close();
}

// Where the properties starting at an index end, or -1 when their length takes more than the four
// bytes MQTT allows or runs past the packet.
function pastProperties(b: Ref<u8[]>, from: i64): i64 {
  let n: i64 = 0;
  for (let i: i64 = 0; i < 4 && from + i < (b.length as i64); i++) {
    const x = b[(from + i) as usize] as i64;
    n = n | ((x & 127) << (i * 7));
    if (x < 128) {
      const end = from + i + 1 + n;
      return end <= (b.length as i64) ? end : -1;
    }
  }
  return -1;
}

// Reads the broker's packets until the connection ends; why it ended.
async function dispatch(
  start: Incoming,
  link: Link,
  state: shared<State>,
  incoming: Channel<MqttMessage>,
): Promise<string> throws MqttError | IoError | AbortError {
  let into = start;
  while (true) {
    const p = await next(into, link);
    if (p === null) return "closed";
    const b = p.body;
    if (p.type === PUBLISH) {
      const qos = (p.flags >> 1) & 3;
      if (b.length < 2)
        return "the broker sent a PUBLISH this client can't read";
      const tl = ((b[0] as i64) << 8) | (b[1] as i64);
      let at = 2 + tl;
      if ((b.length as i64) < at)
        return "the broker sent a PUBLISH this client can't read";
      const topic = new TextDecoder().decode(b.slice(2, at));
      let id: i64 = 0;
      if (qos > 0) {
        if ((b.length as i64) < at + 2)
          return "the broker sent a PUBLISH this client can't read";
        id = ((b[at as usize] as i64) << 8) | (b[(at + 1) as usize] as i64);
        at += 2;
      }
      if (state.version === 5) {
        at = pastProperties(b, at);
        if (at < 0) return "the broker sent a PUBLISH this client can't read";
      }
      // ponytail: a full queue stalls the reader until messages() is read; a bounded queue that
      // reports what it drops would keep acknowledgements flowing.
      await incoming.send({
        topic: topic,
        payload: b.slice(at, b.length as i64),
        qos: qos,
        retain: (p.flags & 1) !== 0,
      });
      if (qos > 0)
        await write(
          link,
          packet(PUBACK, 0, [((id >> 8) & 255) as u8, (id & 255) as u8]),
        );
      continue;
    }
    if (p.type === PUBACK || p.type === SUBACK || p.type === UNSUBACK) {
      if (b.length < 2)
        return "the broker sent an acknowledgement this client can't read";
      const id = ((b[0] as i64) << 8) | (b[1] as i64);
      let codes: i64[] = [];
      let at: i64 = 2;
      if (p.type === PUBACK) {
        if (b.length > 2) codes.push(b[2] as i64);
      } else {
        if (state.version === 5 && b.length > 2) {
          at = pastProperties(b, at);
          if (at < 0)
            return "the broker sent an acknowledgement this client can't read";
        }
        for (let i = at; i < (b.length as i64); i++)
          codes.push(b[i as usize] as i64);
      }
      const answer = taken(state, id);
      if (answer !== null) await answer.send({ kind: p.type, codes: codes });
      continue;
    }
    if (p.type === DISCONNECT) {
      const reason = b.length > 0 ? (b[0] as i64) : 0;
      return "the broker disconnected with reason code " + String(reason);
    }
  }
}
