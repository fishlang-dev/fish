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

export type ConnectionState =
  "connected" | "reconnecting" | "reconnected" | "disconnected" | "closed";

export type ConnectionStateInfo = {
  server?: string;
  attempt?: i64;
  error?: string;
};

export type DisconnectedPublish = "buffer" | "reject";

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
  servers?: string[];
  reconnect?: boolean;
  maxReconnectAttempts?: i64;
  reconnectDelayMs?: i64;
  maxReconnectDelayMs?: i64;
  disconnectedPublish?: DisconnectedPublish;
  maxBufferedPublishes?: i64;
  onStateChange?: (state: ConnectionState, info: ConnectionStateInfo) => void;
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
type LinkConn = { stream: TcpStream; ws: boolean };
type Link = shared<{ gate: Semaphore; conn: Lock<LinkConn[]> }>;

function currentLink(link: Ref<Link>): LinkConn {
  return link.conn.update((c) => c[0].clone());
}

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
  const cur = currentLink(link);
  using whole = new Whole(cur.stream.clone());
  try {
    if (cur.ws) await cur.stream.write(frame(2, bytes));
    else await cur.stream.write(bytes);
  } catch (e) {
    whole.over = true;
    throw e;
  }
  whole.over = true;
}

// The longest WebSocket frame taken, several times MQTT's longest packet of 256 MiB.
const MAX_FRAME = 1073741824;

// What the reader has taken from the socket: raw bytes still to be unframed, and MQTT's bytes.
type Incoming = { stream: TcpStream; ws: boolean; raw: u8[]; data: u8[] };

// Reads more of MQTT's bytes; false once the connection has closed. Over WebSockets, whole frames
// are unwrapped, pings answered and a close frame taken as the end.
async function more(
  into: Mut<Incoming>,
  link: Ref<Link>,
): Promise<boolean> throws IoError | AbortError {
  while (true) {
    const got = await into.stream.read(65536);
    if (got.length === 0) return false;
    if (!into.ws) {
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
        await into.stream.write(frame(10, payload));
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
type SubEntry = { topic: string; qos: i64 };
type BufferedPublish = {
  topic: string;
  payload: u8[];
  qos: i64;
  retain: boolean;
  done: Channel<string>;
};
type Lifecycle = {
  connected: boolean;
  closing: boolean;
  closed: boolean;
  buffer: BufferedPublish[];
};
type ConnectSpec = {
  version: i64;
  keepalive: i64;
  clientId: string;
  clean: boolean;
  username: string;
  password: string;
  will: MqttWill | null;
};
type ReconnectConfig = {
  enabled: boolean;
  servers: Target[];
  spec: ConnectSpec;
  maxAttempts: i64;
  delayMs: i64;
  maxDelayMs: i64;
  disconnectedPublish: DisconnectedPublish;
  maxBufferedPublishes: i64;
};
type State = {
  pending: Lock<Pending[]>;
  failure: Lock<string[]>;
  next: Atomic<i64>;
  version: i64;
  subs: Lock<SubEntry[]>;
  lifecycle: Lock<Lifecycle>;
  reconnect: ReconnectConfig;
  stateHandlers: Lock<
    ((state: ConnectionState, info: ConnectionStateInfo) => void)[]
  >;
  cancel: AbortController;
};

function notifyState(
  state: Ref<shared<State>>,
  next: ConnectionState,
  info: ConnectionStateInfo,
): void {
  const handlers = state.stateHandlers.update(
    (hs): ((s: ConnectionState, i: ConnectionStateInfo) => void)[] => {
      let out: ((s: ConnectionState, i: ConnectionStateInfo) => void)[] = [];
      for (const h of hs) out.push(h.clone());
      return out;
    },
  );
  for (const h of handlers) h(next, info.clone());
}

function serverLabel(to: Ref<Target>): string {
  const scheme = to.ws
    ? to.tls
      ? "wss://"
      : "ws://"
    : to.tls
      ? "mqtts://"
      : "mqtt://";
  return scheme + to.host + ":" + String(to.port);
}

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
    const validTopic = topicOf(topic);
    const payloadBytes = asBytes(message);
    const retain = options.retain === true;
    const done = new Channel<string>(1);
    const policy = this.state.reconnect.disconnectedPublish;
    const maxBuf = this.state.reconnect.maxBufferedPublishes;
    const decision = this.state.lifecycle.update((l): string => {
      if (l.closed || l.closing) return "closed";
      if (l.connected) return "connected";
      if (policy === "reject") return "reject";
      if ((l.buffer.length as i64) >= maxBuf) return "full";
      l.buffer.push({
        topic: validTopic.clone(),
        payload: payloadBytes.clone(),
        qos: qos,
        retain: retain,
        done: done.clone(),
      });
      return "buffered";
    });
    if (decision === "reject")
      throw new MqttError(
        "cannot publish while the MQTT client is disconnected",
      );
    if (decision === "full")
      throw new MqttError(
        "the MQTT publish buffer is full (limit " + String(maxBuf) + ")",
      );
    if (decision === "closed") {
      this.open();
      throw new MqttError("the connection closed");
    }
    if (decision === "buffered") {
      const err = await done.receive();
      if (err === null || err.length > 0)
        throw new MqttError(
          err !== null && err.length > 0
            ? err
            : "the connection closed before the buffered publish could be sent",
        );
      return;
    }
    let body: u8[] = [];
    putString(body, validTopic);
    const id = qos > 0 ? this.nextId() : 0;
    if (qos > 0) {
      body.push(((id >> 8) & 255) as u8);
      body.push((id & 255) as u8);
    }
    if (this.state.version === 5) body.push(0);
    for (const b of payloadBytes) body.push(b);
    const bytes = packet(PUBLISH, (qos << 1) | (retain ? 1 : 0), body);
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
      const grantedQos = code >= 0x80 ? 128 : code;
      out.push({ topic: list[i].clone(), qos: grantedQos });
    }
    this.state.subs.update((subs) => {
      for (const g of out) {
        if (g.qos >= 128) continue;
        let updated = false;
        for (let j: usize = 0; j < subs.length; j++) {
          if (subs[j].topic === g.topic) {
            subs[j] = { topic: g.topic.clone(), qos: g.qos };
            updated = true;
            break;
          }
        }
        if (!updated) subs.push({ topic: g.topic.clone(), qos: g.qos });
      }
    });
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
    this.state.subs.update((subs) => {
      let kept: SubEntry[] = [];
      for (const s of subs) {
        if (!list.includes(s.topic)) kept.push(s.clone());
      }
      subs.splice(0);
      for (const k of kept) subs.push(k.clone());
    });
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
    const wasConnected = this.state.lifecycle.update((l): boolean => {
      l.closing = true;
      return l.connected;
    });
    this.state.cancel.abort();
    if (wasConnected) await spawn(ended(this.link.clone()));
    else currentLink(this.link).stream.shutdown("both");
    await this.done.receive();
  }

  // Alias for endAsync().
  async close(this: Ref<this>): Promise<void> throws IoError | AbortError {
    await this.endAsync();
  }
}

// Disconnects, as a task of its own so a caller that stops waiting still ends the connection.
async function ended(link: Link): Promise<void> {
  try {
    await write(link, packet(DISCONNECT, 0, []));
  } catch (_e) {}
  currentLink(link).stream.shutdown("both");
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

function buildConnectBody(
  spec: Ref<ConnectSpec>,
  cleanSession: boolean,
): u8[] throws TypeError {
  let flags: i64 = cleanSession ? 2 : 0;
  let tail: u8[] = [];
  putString(tail, spec.clientId);
  const will = spec.will.clone();
  if (will !== null) {
    flags =
      flags | 4 | (qosOf(will.qos ?? 0) << 3) | (will.retain === true ? 32 : 0);
    if (spec.version === 5) tail.push(0);
    putString(tail, topicOf(will.topic));
    putBinary(tail, asBytes(will.payload));
  }
  if (spec.username.length > 0) {
    flags = flags | 128;
    putString(tail, spec.username);
  }
  if (spec.password.length > 0) {
    flags = flags | 64;
    putString(tail, spec.password);
  }
  let body: u8[] = [];
  putString(body, "MQTT");
  body.push(spec.version as u8);
  body.push(flags as u8);
  body.push(((spec.keepalive >> 8) & 255) as u8);
  body.push((spec.keepalive & 255) as u8);
  if (spec.version === 5) body.push(0);
  for (const b of tail) body.push(b);
  return body;
}

type DialedMqtt = {
  stream: TcpStream;
  ws: boolean;
  into: Incoming;
};

async function sendRaw(
  stream: Ref<TcpStream>,
  ws: boolean,
  bytes: u8[],
): Promise<void> throws IoError | AbortError {
  if (ws) await stream.write(frame(2, bytes));
  else await stream.write(bytes);
}

async function dialMqtt(
  to: Ref<Target>,
  spec: Ref<ConnectSpec>,
  cleanSession: boolean,
): Promise<DialedMqtt> throws MqttError | TypeError | IoError | AbortError {
  const body = buildConnectBody(spec, cleanSession);
  const stream = await TcpStream.connect(to.host, to.port);
  if (to.tls)
    await __tlsClient(stream, to.host, "", new AbortController().signal);
  let leftover: u8[] = [];
  if (to.ws) await upgrade(stream, to.host, to.path, leftover);
  await sendRaw(stream, to.ws, packet(CONNECT, 0, body));
  let into: Incoming = {
    stream: stream.clone(),
    ws: to.ws,
    raw: leftover,
    data: [],
  };
  const tempLink: Link = shared({
    gate: new Semaphore(1),
    conn: new Lock<LinkConn[]>([{ stream: stream.clone(), ws: to.ws }]),
  });
  const first = await next(into, tempLink);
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
      "the MQTT broker refused the connection: " +
        connackReason(code, spec.version),
      code,
    );
  return { stream: stream, ws: to.ws, into: into };
}

// Connects to the broker a URL names, mqtt:// or mqtts:// over TCP and ws:// or wss:// over
// WebSockets, and waits for its CONNACK.
export async function connectAsync(
  url: string,
  options: MqttOptions = {},
): Promise<MqttClient> throws MqttError | TypeError | IoError | AbortError {
  let urls: string[] = [];
  const givenServers = options.servers;
  if (givenServers !== undefined && givenServers.length > 0) {
    if (url.length > 0 && !givenServers.includes(url)) urls.push(url);
    for (const s of givenServers) urls.push(s.clone());
  } else {
    urls.push(url);
  }
  let servers: Target[] = [];
  for (const u of urls) servers.push(target(u));
  if (servers.length === 0)
    throw new TypeError("connectAsync needs at least one MQTT server");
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
  const delayMs = options.reconnectDelayMs ?? 100;
  if (delayMs < 0) throw new TypeError("reconnectDelayMs must be non-negative");
  const maxDelayMs = options.maxReconnectDelayMs ?? 5000;
  if (maxDelayMs < 0)
    throw new TypeError("maxReconnectDelayMs must be non-negative");
  const maxBuffered = options.maxBufferedPublishes ?? 256;
  if (maxBuffered < 0)
    throw new TypeError("maxBufferedPublishes must be non-negative");
  const reconnectEnabled =
    options.reconnect === true ||
    (options.reconnect !== false &&
      (options.maxReconnectAttempts !== undefined ||
        options.reconnectDelayMs !== undefined ||
        options.maxReconnectDelayMs !== undefined ||
        options.disconnectedPublish !== undefined ||
        options.maxBufferedPublishes !== undefined));
  const givenClientId = options.clientId;
  const needsNonEmptyId = reconnectEnabled || options.clean === false;
  const clientId =
    givenClientId !== undefined &&
    (givenClientId.length > 0 || !needsNonEmptyId)
      ? givenClientId
      : "fish_" + randomBytes(4).toHex();
  const spec: ConnectSpec = {
    version: version,
    keepalive: keepalive,
    clientId: clientId,
    clean: options.clean !== false,
    username: options.username ?? "",
    password: options.password ?? "",
    will: options.will?.clone() ?? null,
  };
  // Validate connect body upfront (e.g. will topic/qos) before dialing.
  buildConnectBody(spec, spec.clean);

  let dialed: DialedMqtt | null = null;
  let serverIdx: usize = 0;
  let lastErr = new IoError("no MQTT broker answered");
  for (let i: usize = 0; i < servers.length; i++) {
    try {
      dialed = await dialMqtt(servers[i], spec, spec.clean);
      serverIdx = i;
      break;
    } catch (e) {
      if (e instanceof IoError) lastErr = e;
      else throw e;
    }
  }
  if (dialed === null) throw lastErr;
  const link: Link = shared({
    gate: new Semaphore(1),
    conn: new Lock<LinkConn[]>([
      { stream: dialed.stream.clone(), ws: dialed.ws },
    ]),
  });
  const pending: Pending[] = [];
  const failures: string[] = [];
  const subs: SubEntry[] = [];
  let handlers: ((
    state: ConnectionState,
    info: ConnectionStateInfo,
  ) => void)[] = [];
  if (options.onStateChange !== undefined) handlers.push(options.onStateChange);
  const rc: ReconnectConfig = {
    enabled: reconnectEnabled,
    servers: servers.clone(),
    spec: spec,
    maxAttempts: options.maxReconnectAttempts ?? -1,
    delayMs: delayMs,
    maxDelayMs: maxDelayMs < delayMs ? delayMs : maxDelayMs,
    disconnectedPublish: options.disconnectedPublish ?? "reject",
    maxBufferedPublishes: maxBuffered,
  };
  const state = shared<State>({
    pending: new Lock(pending),
    failure: new Lock(failures),
    next: new Atomic<i64>(0),
    version: version,
    subs: new Lock(subs),
    lifecycle: new Lock<Lifecycle>({
      connected: true,
      closing: false,
      closed: false,
      buffer: [],
    }),
    reconnect: rc,
    stateHandlers: new Lock(handlers),
    cancel: new AbortController(),
  });
  notifyState(state, "connected", { server: serverLabel(servers[serverIdx]) });
  const incoming = new Channel<MqttMessage>(256);
  const done = new Channel<boolean>(1);
  spawn(
    reading(
      dialed.into,
      serverIdx,
      link.clone(),
      state.clone(),
      incoming.clone(),
      done.clone(),
    ),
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
    try {
      await sleep(keepalive * 500, state.cancel.signal.clone());
    } catch (_e) {
      return;
    }
    const status = state.lifecycle.update((l): string => {
      if (l.closed || l.closing) return "closed";
      return l.connected ? "connected" : "disconnected";
    });
    if (status === "closed") return;
    if (status === "disconnected") continue;
    try {
      await write(link, packet(PINGREQ, 0, []));
    } catch (_e) {}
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

async function readUntilAck(
  into: Mut<Incoming>,
  link: Ref<Link>,
  state: Ref<shared<State>>,
  expectedType: i64,
  expectedId: i64,
  incoming: Ref<Channel<MqttMessage>>,
): Promise<Ack> throws MqttError | IoError | AbortError {
  while (true) {
    const p = await next(into, link);
    if (p === null)
      throw new IoError("the MQTT broker closed the connection during restore");
    const b = p.body;
    if (p.type === PUBLISH) {
      const qos = (p.flags >> 1) & 3;
      if (b.length < 2)
        throw new MqttError("the broker sent a PUBLISH this client can't read");
      const tl = ((b[0] as i64) << 8) | (b[1] as i64);
      let at = 2 + tl;
      if ((b.length as i64) < at)
        throw new MqttError("the broker sent a PUBLISH this client can't read");
      const topic = new TextDecoder().decode(b.slice(2, at));
      let id: i64 = 0;
      if (qos > 0) {
        if ((b.length as i64) < at + 2)
          throw new MqttError(
            "the broker sent a PUBLISH this client can't read",
          );
        id = ((b[at as usize] as i64) << 8) | (b[(at + 1) as usize] as i64);
        at += 2;
      }
      if (state.version === 5) {
        at = pastProperties(b, at);
        if (at < 0)
          throw new MqttError(
            "the broker sent a PUBLISH this client can't read",
          );
      }
      await incoming.send({
        topic: topic,
        payload: b.slice(at, b.length as i64),
        qos: qos,
        retain: (p.flags & 1) !== 0,
      });
      if (qos > 0)
        await sendRaw(
          into.stream,
          into.ws,
          packet(PUBACK, 0, [((id >> 8) & 255) as u8, (id & 255) as u8]),
        );
      continue;
    }
    if (p.type === expectedType) {
      if (b.length < 2)
        throw new MqttError(
          "the broker sent an acknowledgement this client can't read",
        );
      const id = ((b[0] as i64) << 8) | (b[1] as i64);
      if (id !== expectedId) continue;
      let codes: i64[] = [];
      let at: i64 = 2;
      if (p.type === PUBACK) {
        if (b.length > 2) codes.push(b[2] as i64);
      } else {
        if (state.version === 5 && b.length > 2) {
          at = pastProperties(b, at);
          if (at < 0)
            throw new MqttError(
              "the broker sent an acknowledgement this client can't read",
            );
        }
        for (let i = at; i < (b.length as i64); i++)
          codes.push(b[i as usize] as i64);
      }
      return { kind: p.type, codes: codes };
    }
    if (p.type === DISCONNECT) {
      const reason = b.length > 0 ? (b[0] as i64) : 0;
      throw new MqttError(
        "the broker disconnected with reason code " + String(reason),
        reason,
      );
    }
  }
}

async function reading(
  initialInto: Incoming,
  initialServerIdx: usize,
  link: Link,
  state: shared<State>,
  incoming: Channel<MqttMessage>,
  done: Channel<boolean>,
): Promise<void> {
  let curInto = initialInto;
  let serverIdx = initialServerIdx;
  let failure = "closed";
  while (true) {
    failure = "closed";
    try {
      // A task of its own, so a panic over what the broker sent still wakes everyone waiting.
      failure = await spawn(
        dispatch(
          curInto.clone(),
          link.clone(),
          state.clone(),
          incoming.clone(),
        ),
      ).join();
    } catch (e) {
      failure = e.message;
    } finally {
      currentLink(link).stream.shutdown("both");
    }
    const closingNow = state.lifecycle.update((l): boolean => l.closing);
    if (
      closingNow ||
      !state.reconnect.enabled ||
      state.reconnect.maxAttempts === 0
    ) {
      break;
    }
    state.lifecycle.update((l) => {
      l.connected = false;
    });
    // Fail in-flight QoS 1 / SUBACK / UNSUBACK waiters from the dropped connection.
    const droppedPending = state.pending.update((ps) => {
      let out: Channel<Ack>[] = [];
      while (ps.length > 0) out.push(ps.pop()!.answer);
      return out;
    });
    for (const a of droppedPending) a.close();
    const prevTarget = state.reconnect.servers[serverIdx].clone();
    notifyState(state, "disconnected", {
      server: serverLabel(prevTarget),
      error: failure.clone(),
    });

    let attempt: i64 = 0;
    let delay = state.reconnect.delayMs;
    let reconnected = false;
    while (true) {
      if (state.lifecycle.update((l): boolean => l.closing)) break;
      if (
        state.reconnect.maxAttempts >= 0 &&
        attempt >= state.reconnect.maxAttempts
      )
        break;
      attempt += 1;
      serverIdx = (serverIdx + 1) % state.reconnect.servers.length;
      const to = state.reconnect.servers[serverIdx].clone();
      notifyState(state, "reconnecting", {
        server: serverLabel(to),
        attempt: attempt,
      });
      if (delay > 0) {
        try {
          await sleep(delay, state.cancel.signal.clone());
        } catch (_e) {
          break;
        }
      }
      delay =
        delay * 2 > state.reconnect.maxDelayMs
          ? state.reconnect.maxDelayMs
          : delay * 2;
      if (state.lifecycle.update((l): boolean => l.closing)) break;
      let dialedStream: TcpStream | null = null;
      let shouldBreak = false;
      try {
        // Reconnect with cleanSession = false so the broker preserves session state and redelivers
        // unacknowledged QoS 1/2 messages, and also replay active subscriptions.
        const spec = state.reconnect.spec.clone();
        const dialed = await dialMqtt(to, spec, false);
        const newStream = dialed.stream;
        dialedStream = newStream.clone();
        const newWs = dialed.ws;
        let newInto = dialed.into;
        if (state.lifecycle.update((l): boolean => l.closing)) {
          newStream.shutdown("both");
          shouldBreak = true;
        } else {
          let flushErr = "";
          let closedMidRestore = false;
          const tempLink: Link = shared({
            gate: new Semaphore(1),
            conn: new Lock<LinkConn[]>([
              { stream: newStream.clone(), ws: newWs },
            ]),
          });
          {
            const _permit = await link.gate.acquire();
            link.conn.update((c) => {
              c[0] = { stream: newStream.clone(), ws: newWs };
            });
            const subsSnap = state.subs.update((subs): SubEntry[] => {
              let copy: SubEntry[] = [];
              for (const s of subs) copy.push(s.clone());
              return copy;
            });
            if (subsSnap.length > 0) {
              const id = (state.next.add(1) % 65535) + 1;
              let body: u8[] = [((id >> 8) & 255) as u8, (id & 255) as u8];
              if (state.version === 5) body.push(0);
              for (const s of subsSnap) {
                putString(body, s.topic);
                body.push(s.qos as u8);
              }
              await sendRaw(newStream, newWs, packet(SUBSCRIBE, 2, body));
              await readUntilAck(
                newInto,
                tempLink,
                state,
                SUBACK,
                id,
                incoming,
              );
            }
            const res = state.lifecycle.update(
              (l): { closing: boolean; queued: BufferedPublish[] } => {
                if (l.closing) return { closing: true, queued: [] };
                l.connected = true;
                return { closing: false, queued: l.buffer.splice(0) };
              },
            );
            if (res.closing) {
              newStream.shutdown("both");
              closedMidRestore = true;
            } else {
              for (const item of res.queued) {
                if (flushErr.length > 0) {
                  item.done.trySend(flushErr.clone());
                  item.done.close();
                  continue;
                }
                try {
                  let body: u8[] = [];
                  putString(body, item.topic);
                  const id = item.qos > 0 ? (state.next.add(1) % 65535) + 1 : 0;
                  if (item.qos > 0) {
                    body.push(((id >> 8) & 255) as u8);
                    body.push((id & 255) as u8);
                  }
                  if (state.version === 5) body.push(0);
                  for (const b of item.payload) body.push(b);
                  const bytes = packet(
                    PUBLISH,
                    (item.qos << 1) | (item.retain ? 1 : 0),
                    body,
                  );
                  await sendRaw(newStream, newWs, bytes);
                  if (item.qos > 0) {
                    const ack = await readUntilAck(
                      newInto,
                      tempLink,
                      state,
                      PUBACK,
                      id,
                      incoming,
                    );
                    const code = ack.codes.length > 0 ? ack.codes[0] : 0;
                    if (code >= 0x80) {
                      item.done.trySend(
                        "the broker refused the message to '" +
                          item.topic +
                          "' with reason code " +
                          String(code),
                      );
                      item.done.close();
                      continue;
                    }
                  }
                  item.done.trySend("");
                  item.done.close();
                } catch (we) {
                  flushErr = we.message;
                  item.done.trySend(flushErr.clone());
                  item.done.close();
                }
              }
              if (flushErr.length > 0) {
                state.lifecycle.update((l) => {
                  l.connected = false;
                });
                newStream.shutdown("both");
              }
            }
          }
          if (closedMidRestore) {
            shouldBreak = true;
          } else if (flushErr.length > 0) {
            failure = flushErr;
            continue;
          } else {
            curInto.stream = newInto.stream;
            curInto.ws = newInto.ws;
            curInto.raw = newInto.raw;
            curInto.data = newInto.data;
            reconnected = true;
            notifyState(state, "reconnected", {
              server: serverLabel(to),
              attempt: attempt,
            });
            shouldBreak = true;
          }
        }
      } catch (de) {
        if (dialedStream !== null) dialedStream.shutdown("both");
        failure = de.message;
      }
      if (shouldBreak) break;
    }
    if (!reconnected) break;
  }

  const leftover = state.lifecycle.update((l): BufferedPublish[] => {
    l.connected = false;
    l.closed = true;
    return l.buffer.splice(0);
  });
  for (const item of leftover) {
    item.done.trySend("the connection closed: " + failure);
    item.done.close();
  }
  state.failure.update((f) => f.push(failure.clone()));
  incoming.close();
  const pending = state.pending.update((ps) => {
    let out: Channel<Ack>[] = [];
    while (ps.length > 0) out.push(ps.pop()!.answer);
    return out;
  });
  for (const a of pending) a.close();
  notifyState(state, "closed", { error: failure });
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
