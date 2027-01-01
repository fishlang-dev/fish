// What the server said went wrong when it closed a channel or the connection: AMQP's reply code, as
// 404 for a queue or exchange that isn't there or 403 for a refused login, and its text.
export class AmqpError extends Error {
  code: i64;
  constructor(message: string, code: i64) {
    super(message);
    this.name = "AmqpError";
    this.code = code;
  }
}

// A message's properties, as amqplib names them; timestamp is seconds since the epoch.
export type MessageProperties = {
  contentType?: string;
  contentEncoding?: string;
  deliveryMode?: i64;
  priority?: i64;
  correlationId?: string;
  replyTo?: string;
  expiration?: string;
  messageId?: string;
  timestamp?: i64;
  type?: string;
  userId?: string;
  appId?: string;
};
export type ConnectionState =
  "connected" | "reconnecting" | "reconnected" | "disconnected" | "closed";

export type ConnectionStateInfo = {
  server?: string;
  attempt?: i64;
  error?: string;
};

export type DisconnectedPublish = "buffer" | "reject";

export type ConnectOptions = {
  servers?: string[];
  reconnect?: boolean;
  maxReconnectAttempts?: i64;
  reconnectDelayMs?: i64;
  maxReconnectDelayMs?: i64;
  disconnectedPublish?: DisconnectedPublish;
  maxBufferedPublishes?: i64;
  onStateChange?: (state: ConnectionState, info: ConnectionStateInfo) => void;
};

// Where a message came from: its delivery tag, which ack and nack name, and the exchange and
// routing key it was published with. consumerTag is "" for a message from get.
export type MessageFields = {
  deliveryTag: i64;
  redelivered: boolean;
  exchange: string;
  routingKey: string;
  consumerTag: string;
  epoch?: i64;
};
// A message delivered to a consumer or taken by get, as amqplib gives it.
export type Message = {
  content: u8[];
  fields: MessageFields;
  properties: MessageProperties;
};

// What publish and sendToQueue set on a message: its properties, persistent for deliveryMode 2,
// so a durable queue keeps it across a restart, and mandatory to ask the broker to return
// unroutable messages instead of dropping them.
export type PublishOptions = {
  contentType?: string;
  contentEncoding?: string;
  persistent?: boolean;
  deliveryMode?: i64;
  priority?: i64;
  correlationId?: string;
  replyTo?: string;
  expiration?: string;
  messageId?: string;
  timestamp?: i64;
  type?: string;
  userId?: string;
  appId?: string;
  mandatory?: boolean;
};

// A mandatory message the broker returned because no queue matched its routing key.
export type ReturnedMessage = {
  replyCode: i64;
  replyText: string;
  exchange: string;
  routingKey: string;
  properties: MessageProperties;
  content: u8[];
};

// Options for a confirm-mode channel: maxOutstanding limits unconfirmed publishes in flight, and
// onReturn receives mandatory messages the broker could not route to any queue.
export type ConfirmChannelOptions = {
  maxOutstanding?: i64;
  onReturn?: (message: ReturnedMessage) => void;
};
export type AssertQueueOptions = {
  durable?: boolean;
  exclusive?: boolean;
  autoDelete?: boolean;
};
export type AssertQueueReply = {
  queue: string;
  messageCount: i64;
  consumerCount: i64;
};
export type AssertExchangeOptions = {
  durable?: boolean;
  autoDelete?: boolean;
  internal?: boolean;
};
// noAck delivers without waiting for ack; a consumer gets a tag from the server unless it names one.
export type ConsumeOptions = {
  noAck?: boolean;
  exclusive?: boolean;
  consumerTag?: string;
};
export type GetOptions = { noAck?: boolean };

// A frame as AMQP 0-9-1 sends it: its type (1 method, 2 content header, 3 body, 8 heartbeat), its
// channel, and its payload.
type Frame = { kind: i64; channel: i64; payload: u8[] };
const FRAME_END: u8 = 206;

// What a channel's methods wait for: the method the server answered with and its arguments, a
// message for get, or code and text when the server closed the channel.
type Reply = {
  classId: i64;
  methodId: i64;
  args: u8[];
  message: Message[];
  code: i64;
  text: string;
  settling: shared<{ permit: Permit }> | null;
};

// A channel's turn to call a method, and the hold on settled that a get's reply carries until its
// message has a taker or is back on the queue.
type Turn = shared<{ gate: Semaphore; settled: Semaphore }>;

function newTurn(): Turn {
  return shared<{ gate: Semaphore; settled: Semaphore }>({
    gate: new Semaphore(1),
    settled: new Semaphore(1),
  });
}

// The outcome of one confirmed publish or waitForConfirms call: ok when acked, or a code and
// message when nacked or the channel or connection closed.
type ConfirmResult = {
  ok: boolean;
  code: i64;
  text: string;
};

// One in-flight publish waiting for basic.ack or basic.nack from the broker.
type PendingConfirm = {
  tag: i64;
  done: Channel<ConfirmResult>;
  slot: shared<{ permit: Permit }> | null;
};

// One waitForConfirms() caller waiting until every tag up to target has settled.
type ConfirmWaiter = {
  target: i64;
  done: Channel<ConfirmResult>;
  failed: boolean;
  failCode: i64;
  failText: string;
};

// Maximum returned messages buffered when no onReturn handler is registered yet.
const MAX_RETURNED_QUEUE: usize = 1024;

// Per-channel publisher-confirm state, shared between the channel handle and the connection reader.
type ConfirmInner = {
  nextTag: i64;
  pending: PendingConfirm[];
  waiters: ConfirmWaiter[];
  closed: boolean;
  closeCode: i64;
  closeText: string;
  unreportedNack: string;
  returnHandlers: ((message: ReturnedMessage) => void)[];
  returnedQueue: ReturnedMessage[];
};

type ConfirmBox = shared<{
  inner: Lock<ConfirmInner>;
  credits: shared<{ sem: Semaphore }> | null;
}>;

type ExchangeDecl = {
  exchange: string;
  type: string;
  durable: boolean;
  autoDelete: boolean;
  internal: boolean;
};

type QueueDecl = {
  queue: string;
  durable: boolean;
  exclusive: boolean;
  autoDelete: boolean;
};

type BindingDecl = {
  queue: string;
  source: string;
  pattern: string;
};

type ConsumerDecl = {
  queue: string;
  consumerTag: string;
  noAck: boolean;
  exclusive: boolean;
};

type ChannelTopology = {
  isConfirm: boolean;
  exchanges: ExchangeDecl[];
  queues: QueueDecl[];
  bindings: BindingDecl[];
  prefetchCount: i64;
  consumer: ConsumerDecl | null;
};

type BufferedPublish = {
  channelId: i64;
  serial: i64;
  exchange: string;
  routingKey: string;
  content: u8[];
  options: PublishOptions;
  done: Channel<string>;
};

type Lifecycle = {
  connected: boolean;
  closing: boolean;
  closed: boolean;
  buffer: BufferedPublish[];
};

type ReconnectConfig = {
  enabled: boolean;
  servers: Config[];
  maxAttempts: i64;
  delayMs: i64;
  maxDelayMs: i64;
  disconnectedPublish: DisconnectedPublish;
  maxBufferedPublishes: i64;
};

// A channel's queues, which the connection's reader fills: replies to its methods and deliveries
// to its consumer, plus confirm state when the channel is in publisher-confirm mode.
// serial tells a channel from a later one given its number.
type Route = {
  id: i64;
  serial: i64;
  replies: Channel<Reply>;
  deliveries: Channel<Message>;
  turn: Turn;
  confirm: ConfirmBox | null;
  topology: shared<{ inner: Lock<ChannelTopology> }>;
  waitingReply: shared<{ count: Atomic<i64> }>;
};

// What a connection's handles share: its channels' routes, the turn to write a frame, the
// largest frame the server takes, and, once the reader has ended, why.
type Shared = {
  stream: Lock<TcpStream[]>;
  routes: Lock<Route[]>;
  ended: Lock<Ended[]>;
  writing: Semaphore;
  frameMax: Atomic<i64>;
  serials: Atomic<i64>;
  epoch: Atomic<i64>;
  lifecycle: Lock<Lifecycle>;
  reconnect: ReconnectConfig;
  stateHandlers: Lock<
    ((state: ConnectionState, info: ConnectionStateInfo) => void)[]
  >;
  cancel: AbortController;
  done: Channel<boolean>;
};

function currentStream(state: Ref<shared<Shared>>): TcpStream {
  return state.stream.update((s) => s[0].clone());
}

function serverLabel(c: Ref<Config>): string {
  return (c.tls ? "amqps://" : "amqp://") + c.host + ":" + String(c.port);
}

function notifyState(
  state: Ref<shared<Shared>>,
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

function newTopology(
  isConfirm: boolean,
): shared<{ inner: Lock<ChannelTopology> }> {
  return shared<{ inner: Lock<ChannelTopology> }>({
    inner: new Lock<ChannelTopology>({
      isConfirm: isConfirm,
      exchanges: [],
      queues: [],
      bindings: [],
      prefetchCount: 0,
      consumer: null,
    }),
  });
}

// Why a connection ended: the server's code and text, or 0 when it was closed on purpose.
type Ended = { code: i64; text: string };

function put16(out: Mut<u8[]>, n: i64) {
  out.push(((n >> 8) & 255) as u8);
  out.push((n & 255) as u8);
}

function put32(out: Mut<u8[]>, n: i64) {
  put16(out, n >> 16);
  put16(out, n);
}

function put64(out: Mut<u8[]>, n: i64) {
  put32(out, n >> 32);
  put32(out, n);
}

function putShort(out: Mut<u8[]>, s: string): void throws TypeError {
  const bytes = new TextEncoder().encode(s);
  if (bytes.length > 255)
    throw new TypeError(
      "an AMQP name is at most 255 bytes, and '" +
        s.slice(0, 32) +
        "...' is " +
        String(bytes.length as i64),
    );
  out.push(bytes.length as u8);
  for (const b of bytes) out.push(b);
}

function putLong(out: Mut<u8[]>, bytes: Ref<u8[]>) {
  put32(out, bytes.length as i64);
  for (const b of bytes) out.push(b);
}

// A field table of string values, as client properties are sent.
function putTable(
  out: Mut<u8[]>,
  entries: Ref<[string, string][]>,
): void throws TypeError {
  let body: u8[] = [];
  for (const [k, v] of entries) {
    putShort(body, k);
    body.push(83);
    putLong(body, new TextEncoder().encode(v));
  }
  putLong(out, body);
}

// Reads a frame's fields in order, each read throwing once it runs past the end.
class Args {
  bytes: u8[];
  at: i64 = 0;
  constructor(bytes: u8[]) {
    this.bytes = bytes;
  }

  take(this: Mut<this>, n: i64): i64 throws IoError {
    if (n < 0 || this.at + n > (this.bytes.length as i64))
      throw new IoError("the AMQP server sent a malformed frame");
    const start = this.at;
    this.at += n;
    return start;
  }

  u8(this: Mut<this>): i64 throws IoError {
    return this.bytes[this.take(1) as usize] as i64;
  }

  u16(this: Mut<this>): i64 throws IoError {
    const i = this.take(2);
    return (
      ((this.bytes[i as usize] as i64) << 8) |
      (this.bytes[(i + 1) as usize] as i64)
    );
  }

  u32(this: Mut<this>): i64 throws IoError {
    const high = this.u16();
    return (high << 16) | this.u16();
  }

  u64(this: Mut<this>): i64 throws IoError {
    const high = this.u32();
    return (high << 32) | this.u32();
  }

  short(this: Mut<this>): string throws IoError {
    const n = this.u8();
    const i = this.take(n);
    return new TextDecoder().decode(this.bytes.slice(i, i + n));
  }

  long(this: Mut<this>): string throws IoError {
    const n = this.u32();
    const i = this.take(n);
    return new TextDecoder().decode(this.bytes.slice(i, i + n));
  }

  // A long string or a field table, passed over.
  skipLong(this: Mut<this>): void throws IoError {
    const n = this.u32();
    this.take(n);
  }
}

// Frames read off a stream, holding what came past the last one.
class Frames {
  buffer: u8[] = [];

  async next(
    this: Mut<this>,
    stream: Ref<TcpStream>,
    frameMax: i64,
  ): Promise<Frame> throws IoError | AbortError {
    while (true) {
      if (this.buffer.length >= 7) {
        let head = new Args(this.buffer.slice(0, 7));
        const kind = head.u8();
        const channel = head.u16();
        const size = head.u32();
        if (size > frameMax)
          throw new IoError(
            "the AMQP server sent a frame of " +
              String(size) +
              " bytes, past the " +
              String(frameMax) +
              " agreed",
          );
        if ((this.buffer.length as i64) >= size + 8) {
          const whole = this.buffer.splice(0, size + 8);
          if (whole[(size + 7) as usize] !== FRAME_END)
            throw new IoError(
              "the AMQP server sent a frame without its end byte",
            );
          return {
            kind: kind,
            channel: channel,
            payload: whole.slice(7, size + 7),
          };
        }
      }
      const got = await stream.read(65536);
      if (got.length === 0)
        throw new IoError("the AMQP server closed the connection");
      for (const b of got) this.buffer.push(b);
    }
  }
}

// A frame's bytes.
function frame(kind: i64, channel: i64, payload: Ref<u8[]>): u8[] {
  let out: u8[] = [kind as u8];
  put16(out, channel);
  put32(out, payload.length as i64);
  for (const b of payload) out.push(b);
  out.push(FRAME_END);
  return out;
}

// A method frame's bytes: its class and method, then its arguments.
function method(
  channel: i64,
  classId: i64,
  methodId: i64,
  args: Ref<u8[]>,
): u8[] {
  let payload: u8[] = [];
  put16(payload, classId);
  put16(payload, methodId);
  for (const b of args) payload.push(b);
  return frame(1, channel, payload);
}

// Writes bytes whole, one writer at a time, so a message's frames aren't split by another's.
async function send(
  state: Ref<shared<Shared>>,
  bytes: u8[],
): Promise<void> throws IoError | AbortError {
  const turn = await state.writing.acquire();
  const stream = currentStream(state);
  await spawn(written(stream, bytes, turn));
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

// A write holding the connection's turn. It runs as a task of its own, so a caller that stops waiting
// part way doesn't leave the server with part of a frame that the next one would continue.
async function written(
  stream: TcpStream,
  bytes: u8[],
  _turn: Permit,
): Promise<void> throws IoError | AbortError {
  using whole = new Whole(stream.clone());
  try {
    await stream.write(bytes);
  } catch (e) {
    whole.over = true;
    throw e;
  }
  whole.over = true;
}

// Writes a channel's frames, unless the channel was closed, whose number another may have now.
async function sendOn(
  state: Ref<shared<Shared>>,
  serial: i64,
  bytes: u8[],
): Promise<void> throws IoError | AbortError {
  const open = state.routes.update((rs) => rs.some((r) => r.serial === serial));
  if (!open) throw new IoError("the AMQP channel is closed");
  await send(state, bytes);
}

// Sends a method and waits for its reply, with the channel's turn held. Replies are told apart only
// by their order, so this runs in a task of its own: a caller that stops waiting leaves it to take
// the reply, rather than the channel's next call.
async function exchanged(
  state: Ref<shared<Shared>>,
  route: Ref<Route>,
  bytes: u8[],
): Promise<Reply> throws AmqpError | IoError | AbortError {
  const wr = route.waitingReply.clone();
  wr.count.add(1);
  try {
    await sendOn(state, route.serial, bytes);
    const reply = await route.replies.receive();
    if (reply === null) throw new IoError("the AMQP channel is closed");
    if (reply.code !== 0) throw new AmqpError(reply.text, reply.code);
    return reply;
  } finally {
    wr.count.sub(1);
  }
}

async function called(
  state: shared<Shared>,
  route: Route,
  bytes: u8[],
  _turn: Permit,
): Promise<Reply> throws AmqpError | IoError | AbortError {
  return await exchanged(state, route, bytes);
}

// Closed as a call's scope ends. A call that got as far as handing its result over sends true first,
// so a task receiving null knows the caller stopped waiting.
class Hold {
  kept: Channel<boolean>;

  constructor(kept: Channel<boolean>) {
    this.kept = kept;
  }

  [Symbol.dispose](): void {
    this.kept.close();
  }
}

// A get's reply, its message put back on the queue when the caller stopped waiting for it, as the
// server would otherwise hold it for an acknowledgement until the channel closes.
async function got(
  state: shared<Shared>,
  route: Route,
  bytes: u8[],
  turn: Permit,
  kept: Channel<boolean>,
): Promise<Reply> throws AmqpError | IoError | AbortError {
  const reply = await exchanged(state, route, bytes);
  if (reply.message.length > 0)
    spawn(
      requeued(
        state,
        route.serial,
        nacked(route.id, reply.message[0].fields.deliveryTag, 2),
        kept,
        reply.settling?.clone() ?? null,
        turn,
      ),
    );
  return reply;
}

// Holds the channel's turn until the message has a taker or its nack is sent, so the next get finds
// it, and settling, so an ack of every message up to a later one doesn't count it.
async function requeued(
  state: shared<Shared>,
  serial: i64,
  nack: u8[],
  kept: Channel<boolean>,
  _settling: shared<{ permit: Permit }> | null,
  _turn: Permit,
): Promise<void> {
  const held = await kept.receive();
  if (held === true) return;
  try {
    await sendOn(state, serial, nack);
  } catch (_e) {}
}

// Basic.Nack's bytes: bit 1 of flags for every message up to the tag, bit 2 to requeue.
function nacked(channel: i64, tag: i64, flags: i64): u8[] {
  let args: u8[] = [];
  put64(args, tag);
  args.push(flags as u8);
  return method(channel, 60, 120, args);
}

// Closes a channel whose createChannel was dropped before it gave it to anyone, freeing its number.
async function abandoned(
  ch: AmqpChannel,
  kept: Channel<boolean>,
): Promise<void> {
  const held = await kept.receive();
  if (held === true) return;
  try {
    await ch.close();
  } catch (_e) {}
}

// Closes a channel and ends its route, as one task, so the route doesn't outlive a caller that stops
// waiting for the server's answer.
async function closed(
  state: shared<Shared>,
  route: Route,
): Promise<void> throws AmqpError | IoError | AbortError {
  const _turn = await route.turn.gate.acquire();
  const args = closing();
  await exchanged(state, route, method(route.id, 20, 40, args));
  const gone = takeRoutes(state, route.id);
  await closeRoutes(gone, 0, "");
}

// Closes the connection, as a task of its own so a caller that stops waiting still closes it.
async function quit(
  state: shared<Shared>,
): Promise<void> throws IoError | AbortError {
  const zero = routesOf(state, 0);
  const args = closing();
  try {
    await send(state, method(0, 10, 50, args));
    for (const r of zero) await r.replies.receive();
  } catch (_e) {
    currentStream(state).shutdown("both");
  }
}

// A message's properties as a content header's flags and fields.
function properties(o: Ref<PublishOptions>): u8[] throws TypeError {
  let flags: i64 = 0;
  let fields: u8[] = [];
  const contentType = o.contentType;
  if (contentType !== undefined) {
    flags |= 1 << 15;
    putShort(fields, contentType);
  }
  const contentEncoding = o.contentEncoding;
  if (contentEncoding !== undefined) {
    flags |= 1 << 14;
    putShort(fields, contentEncoding);
  }
  const mode = o.persistent === true ? 2 : (o.deliveryMode ?? 0);
  if (mode !== 0) {
    flags |= 1 << 12;
    fields.push(mode as u8);
  }
  const priority = o.priority;
  if (priority !== undefined) {
    flags |= 1 << 11;
    fields.push(priority as u8);
  }
  const texts: [string | undefined, i64][] = [
    [o.correlationId.clone(), 10],
    [o.replyTo.clone(), 9],
    [o.expiration.clone(), 8],
    [o.messageId.clone(), 7],
  ];
  for (const [text, bit] of texts) {
    if (text === undefined) continue;
    flags |= 1 << bit;
    putShort(fields, text);
  }
  const timestamp = o.timestamp;
  if (timestamp !== undefined) {
    flags |= 1 << 6;
    put64(fields, timestamp);
  }
  const rest: [string | undefined, i64][] = [
    [o.type.clone(), 5],
    [o.userId.clone(), 4],
    [o.appId.clone(), 3],
  ];
  for (const [text, bit] of rest) {
    if (text === undefined) continue;
    flags |= 1 << bit;
    putShort(fields, text);
  }
  let out: u8[] = [];
  put16(out, flags);
  for (const b of fields) out.push(b);
  return out;
}

// A content header's properties, past its class, weight and size.
function readProperties(a: Mut<Args>): MessageProperties throws IoError {
  const flags = a.u16();
  let p: MessageProperties = {};
  if ((flags & (1 << 15)) !== 0) p.contentType = a.short();
  if ((flags & (1 << 14)) !== 0) p.contentEncoding = a.short();
  if ((flags & (1 << 13)) !== 0) a.skipLong();
  if ((flags & (1 << 12)) !== 0) p.deliveryMode = a.u8();
  if ((flags & (1 << 11)) !== 0) p.priority = a.u8();
  if ((flags & (1 << 10)) !== 0) p.correlationId = a.short();
  if ((flags & (1 << 9)) !== 0) p.replyTo = a.short();
  if ((flags & (1 << 8)) !== 0) p.expiration = a.short();
  if ((flags & (1 << 7)) !== 0) p.messageId = a.short();
  if ((flags & (1 << 6)) !== 0) p.timestamp = a.u64();
  if ((flags & (1 << 5)) !== 0) p.type = a.short();
  if ((flags & (1 << 4)) !== 0) p.userId = a.short();
  if ((flags & (1 << 3)) !== 0) p.appId = a.short();
  return p;
}

// A message being read: what its method said, then its header and body frames.
type Pending = {
  kind: i64;
  fields: MessageFields;
  replyCode: i64;
  replyText: string;
  size: i64;
  properties: MessageProperties;
  body: u8[];
  headed: boolean;
};

// A close method's arguments: reply code 200, "OK", and no method that caused it.
function closing(): u8[] {
  let args: u8[] = [];
  put16(args, 200);
  for (const b of [2, 79, 75]) args.push(b as u8);
  put16(args, 0);
  put16(args, 0);
  return args;
}

// Takes the routes of a channel, or every one when id is -1, out of the connection.
function takeRoutes(state: Ref<shared<Shared>>, id: i64): Route[] {
  return state.routes.update((rs) => {
    let taken: Route[] = [];
    let kept: Route[] = [];
    while (rs.length > 0) {
      const r = rs.pop()!;
      if (id < 0 || r.id === id) taken.push(r);
      else kept.push(r);
    }
    while (kept.length > 0) rs.push(kept.pop()!);
    return taken;
  });
}

// Settles matching pending confirms on a broker basic.ack or basic.nack, releasing their
// backpressure slots and waking any waitForConfirms() callers whose target tags are all done.
function settleConfirms(
  confirm: Ref<ConfirmBox>,
  deliveryTag: i64,
  multiple: boolean,
  acked: boolean,
): void {
  const settled = confirm.inner.update(
    (
      s,
    ): {
      items: [Channel<ConfirmResult>, ConfirmResult][];
      waiters: [Channel<ConfirmResult>, ConfirmResult][];
    } => {
      let items: [Channel<ConfirmResult>, ConfirmResult][] = [];
      let kept: PendingConfirm[] = [];
      let nackedTags: i64[] = [];
      for (const p of s.pending) {
        const matches = multiple
          ? deliveryTag === 0 || p.tag <= deliveryTag
          : p.tag === deliveryTag;
        if (matches) {
          if (acked) {
            items.push([p.done.clone(), { ok: true, code: 0, text: "" }]);
          } else {
            nackedTags.push(p.tag);
            items.push([
              p.done.clone(),
              {
                ok: false,
                code: 0,
                text: "the AMQP broker nacked delivery tag " + String(p.tag),
              },
            ]);
          }
        } else {
          kept.push(p.clone());
        }
      }
      s.pending = kept;
      let waiters: [Channel<ConfirmResult>, ConfirmResult][] = [];
      let keptWaiters: ConfirmWaiter[] = [];
      let reportedToWaiter = false;
      for (const w of s.waiters) {
        let next = w.clone();
        if (!acked) {
          for (const nt of nackedTags) {
            if (nt <= next.target) {
              reportedToWaiter = true;
              if (!next.failed) {
                next.failed = true;
                next.failCode = 0;
                next.failText =
                  "the AMQP broker nacked delivery tag " + String(nt);
              }
              break;
            }
          }
        }
        let stillPending = false;
        for (const p of s.pending) {
          if (p.tag <= next.target) {
            stillPending = true;
            break;
          }
        }
        if (!stillPending) {
          if (next.failed) {
            waiters.push([
              next.done.clone(),
              { ok: false, code: next.failCode, text: next.failText },
            ]);
          } else {
            waiters.push([next.done.clone(), { ok: true, code: 0, text: "" }]);
          }
        } else {
          keptWaiters.push(next);
        }
      }
      s.waiters = keptWaiters;
      if (
        !acked &&
        nackedTags.length > 0 &&
        !reportedToWaiter &&
        s.unreportedNack.length === 0
      ) {
        s.unreportedNack =
          "the AMQP broker nacked delivery tag " + String(nackedTags[0]);
      }
      return { items: items, waiters: waiters };
    },
  );
  for (const [ch, res] of settled.items) {
    ch.trySend(res.clone());
    ch.close();
  }
  for (const [ch, res] of settled.waiters) {
    ch.trySend(res.clone());
    ch.close();
  }
}

// Removes one pending confirm after a local write error so its slot is freed and waitForConfirms
// does not hang waiting for a frame the broker never received.
function failPendingTag(
  confirm: Ref<ConfirmBox>,
  tag: i64,
  code: i64,
  text: string,
): void {
  const waiters = confirm.inner.update(
    (s): [Channel<ConfirmResult>, ConfirmResult][] => {
      let kept: PendingConfirm[] = [];
      for (const p of s.pending) {
        if (p.tag !== tag) kept.push(p.clone());
      }
      s.pending = kept;
      let ready: [Channel<ConfirmResult>, ConfirmResult][] = [];
      let keptWaiters: ConfirmWaiter[] = [];
      for (const w of s.waiters) {
        let next = w.clone();
        if (tag <= next.target && !next.failed) {
          next.failed = true;
          next.failCode = code;
          next.failText = text.clone();
        }
        let stillPending = false;
        for (const p of s.pending) {
          if (p.tag <= next.target) {
            stillPending = true;
            break;
          }
        }
        if (!stillPending) {
          ready.push([
            next.done.clone(),
            next.failed
              ? { ok: false, code: next.failCode, text: next.failText }
              : { ok: true, code: 0, text: "" },
          ]);
        } else {
          keptWaiters.push(next);
        }
      }
      s.waiters = keptWaiters;
      return ready;
    },
  );
  for (const [ch, res] of waiters) {
    ch.trySend(res.clone());
    ch.close();
  }
}

// Rejects every in-flight publish and waitForConfirms waiter when the channel or connection closes.
function closeConfirm(confirm: Ref<ConfirmBox>, code: i64, text: string): void {
  const reason = text.length > 0 ? text.clone() : "the AMQP channel was closed";
  const dropped = confirm.inner.update(
    (
      s,
    ): {
      pending: Channel<ConfirmResult>[];
      waiters: Channel<ConfirmResult>[];
    } => {
      if (!s.closed) {
        s.closed = true;
        s.closeCode = code;
        s.closeText = reason.clone();
      }
      let pending: Channel<ConfirmResult>[] = [];
      for (const p of s.pending) pending.push(p.done.clone());
      s.pending = [];
      let waiters: Channel<ConfirmResult>[] = [];
      for (const w of s.waiters) waiters.push(w.done.clone());
      s.waiters = [];
      s.returnedQueue = [];
      return { pending: pending, waiters: waiters };
    },
  );
  const res: ConfirmResult = { ok: false, code: code, text: reason };
  for (const ch of dropped.pending) {
    ch.trySend(res.clone());
    ch.close();
  }
  for (const ch of dropped.waiters) {
    ch.trySend(res.clone());
    ch.close();
  }
}

// Checks whether a confirm channel is already closed, throwing its AmqpError if so.
function checkConfirmOpen(confirm: Ref<ConfirmBox>): void throws AmqpError {
  const st = confirm.inner.update(
    (s): { closed: boolean; code: i64; text: string } => ({
      closed: s.closed,
      code: s.closeCode,
      text: s.closeText.clone(),
    }),
  );
  if (st.closed) throw new AmqpError(st.text, st.code);
}

// Delivers a basic.return message to registered onReturn handlers, or queues it until one is added.
function deliverReturn(
  confirm: Ref<ConfirmBox>,
  returned: ReturnedMessage,
): void {
  const handlers = confirm.inner.update(
    (s): ((message: ReturnedMessage) => void)[] => {
      if (s.returnHandlers.length === 0) {
        if (s.returnedQueue.length >= MAX_RETURNED_QUEUE)
          s.returnedQueue.shift();
        s.returnedQueue.push(returned.clone());
        return [];
      }
      let fns: ((message: ReturnedMessage) => void)[] = [];
      for (const fn of s.returnHandlers) fns.push(fn.clone());
      return fns;
    },
  );
  for (const fn of handlers) fn(returned.clone());
}

// Ends routes, telling a method waiting on each why when the server closed it.
async function closeRoutes(
  routes: Ref<Route[]>,
  code: i64,
  text: string,
): Promise<void> {
  for (const r of routes) {
    if (r.confirm !== null) closeConfirm(r.confirm, code, text);
    if (code !== 0)
      await r.replies.send({
        classId: 0,
        methodId: 0,
        args: [],
        message: [],
        code: code,
        text: text.clone(),
        settling: null,
      });
    r.replies.close();
    r.deliveries.close();
  }
}

// The routes of a channel, still in place.
function routesOf(state: Ref<shared<Shared>>, id: i64): Route[] {
  return state.routes.update((rs) => {
    let found: Route[] = [];
    for (const r of rs) if (r.id === id) found.push(r.clone());
    return found;
  });
}

// Fails in-flight confirms from a dropped connection without permanently closing the confirm box,
// and resets nextTag to 1 for the reconnected channel.
function resetConfirmForReconnect(
  confirm: Ref<ConfirmBox>,
  code: i64,
  text: string,
): void {
  const dropped = confirm.inner.update(
    (
      s,
    ): {
      pending: Channel<ConfirmResult>[];
      waiters: Channel<ConfirmResult>[];
    } => {
      let pending: Channel<ConfirmResult>[] = [];
      for (const p of s.pending) pending.push(p.done.clone());
      s.pending = [];
      let waiters: Channel<ConfirmResult>[] = [];
      for (const w of s.waiters) waiters.push(w.done.clone());
      s.waiters = [];
      s.nextTag = 1;
      return { pending: pending, waiters: waiters };
    },
  );
  const res: ConfirmResult = { ok: false, code: code, text: text };
  for (const ch of dropped.pending) {
    ch.trySend(res.clone());
    ch.close();
  }
  for (const ch of dropped.waiters) {
    ch.trySend(res.clone());
    ch.close();
  }
}

type DialedAmqp = {
  stream: TcpStream;
  frames: Frames;
  frameMax: i64;
};

async function dialAmqp(
  c: Ref<Config>,
): Promise<DialedAmqp> throws AmqpError | IoError | AbortError | TypeError {
  const stream = await TcpStream.connect(c.host, c.port);
  if (c.tls)
    await __tlsClient(stream, c.host, "", new AbortController().signal);
  await stream.write(new TextEncoder().encode("AMQP\u0000\u0000\u0009\u0001"));
  let frames = new Frames();
  let start = await handshake(stream, frames, 10, 10);
  start.u8();
  start.u8();
  start.skipLong();
  const mechanisms = start.long();
  if (!mechanisms.split(" ").includes("PLAIN"))
    throw new IoError(
      "the AMQP server offers no login Fish speaks, only " + mechanisms,
    );
  let ok: u8[] = [];
  const props: [string, string][] = [
    ["product", "Fish"],
    ["platform", "Fish"],
  ];
  putTable(ok, props);
  putShort(ok, "PLAIN");
  putLong(
    ok,
    new TextEncoder().encode("\u0000" + c.user + "\u0000" + c.password),
  );
  putShort(ok, "en_US");
  await stream.write(method(0, 10, 11, ok));
  let tune = await handshake(stream, frames, 10, 30);
  const channelMax = tune.u16();
  const offered = tune.u32();
  const frameMax = offered === 0 || offered > 131072 ? 131072 : offered;
  let tuned: u8[] = [];
  put16(tuned, channelMax);
  put32(tuned, frameMax);
  put16(tuned, 0);
  let open: u8[] = [];
  putShort(open, c.vhost);
  putShort(open, "");
  open.push(0);
  let both = method(0, 10, 31, tuned);
  for (const b of method(0, 10, 40, open)) both.push(b);
  await stream.write(both);
  await handshake(stream, frames, 10, 41);
  return { stream: stream, frames: frames, frameMax: frameMax };
}

async function replayRpc(
  stream: Ref<TcpStream>,
  frames: Mut<Frames>,
  frameMax: i64,
  channelId: i64,
  classId: i64,
  methodId: i64,
  args: Ref<u8[]>,
  answer: i64,
  early: Mut<Frame[]>,
): Promise<void> throws AmqpError | IoError | AbortError {
  await stream.write(method(channelId, classId, methodId, args));
  while (true) {
    const fr = await frames.next(stream, frameMax + 8);
    if (fr.kind === 8) continue;
    if (fr.kind === 1 && fr.channel === 0) {
      let a = new Args(fr.payload.clone());
      const c = a.u16();
      const m = a.u16();
      if (c === 10 && m === 50) {
        const code = a.u16();
        const text = a.short();
        throw new AmqpError(text, code);
      }
    }
    if (fr.kind === 1 && fr.channel === channelId) {
      let a = new Args(fr.payload.clone());
      const c = a.u16();
      const m = a.u16();
      if (c === 20 && m === 40) {
        const code = a.u16();
        const text = a.short();
        throw new AmqpError(text, code);
      }
      if (c === classId && m === answer) return;
    }
    early.push(fr);
  }
}

async function replayChannel(
  stream: Ref<TcpStream>,
  frames: Mut<Frames>,
  frameMax: i64,
  r: Ref<Route>,
  early: Mut<Frame[]>,
): Promise<void> throws AmqpError | IoError | AbortError | TypeError {
  const topoBox = r.topology.clone();
  const topo = topoBox.inner.update((t): ChannelTopology => t.clone());
  let openArgs: u8[] = [0];
  await replayRpc(stream, frames, frameMax, r.id, 20, 10, openArgs, 11, early);
  if (topo.isConfirm) {
    let selArgs: u8[] = [0];
    await replayRpc(stream, frames, frameMax, r.id, 85, 10, selArgs, 11, early);
  }
  for (const ex of topo.exchanges) {
    let args: u8[] = [0, 0];
    putShort(args, ex.exchange);
    putShort(args, ex.type);
    args.push(
      ((ex.durable ? 2 : 0) |
        (ex.autoDelete ? 4 : 0) |
        (ex.internal ? 8 : 0)) as u8,
    );
    put32(args, 0);
    await replayRpc(stream, frames, frameMax, r.id, 40, 10, args, 11, early);
  }
  for (const q of topo.queues) {
    let args: u8[] = [0, 0];
    putShort(args, q.queue);
    args.push(
      ((q.durable ? 2 : 0) |
        (q.exclusive ? 4 : 0) |
        (q.autoDelete ? 8 : 0)) as u8,
    );
    put32(args, 0);
    await replayRpc(stream, frames, frameMax, r.id, 50, 10, args, 11, early);
  }
  for (const b of topo.bindings) {
    let args: u8[] = [0, 0];
    putShort(args, b.queue);
    putShort(args, b.source);
    putShort(args, b.pattern);
    args.push(0);
    put32(args, 0);
    await replayRpc(stream, frames, frameMax, r.id, 50, 20, args, 21, early);
  }
  if (topo.prefetchCount > 0) {
    let args: u8[] = [0, 0, 0, 0];
    put16(args, topo.prefetchCount);
    args.push(0);
    await replayRpc(stream, frames, frameMax, r.id, 60, 10, args, 11, early);
  }
  const cons = topo.consumer;
  if (cons !== null) {
    let args: u8[] = [0, 0];
    putShort(args, cons.queue);
    putShort(args, cons.consumerTag);
    args.push(((cons.noAck ? 2 : 0) | (cons.exclusive ? 4 : 0)) as u8);
    put32(args, 0);
    await replayRpc(stream, frames, frameMax, r.id, 60, 20, args, 21, early);
  }
}

// The connection's reader: each frame handed to its channel's route, a message once its body is
// whole, until the connection ends, when every channel is closed with why.
async function reading(
  initialStream: TcpStream,
  initialFrames: Frames,
  initialServerIdx: usize,
  state: shared<Shared>,
): Promise<void> {
  let stream = initialStream;
  let f = initialFrames;
  let serverIdx = initialServerIdx;
  let earlyFrames: Frame[] = [];
  let code: i64 = 320;
  let text = "the AMQP connection was lost";

  while (true) {
    let pending = new Map<i64, Pending>();
    code = 320;
    text = "the AMQP connection was lost";
    const curEpoch = state.epoch.load();
    const curFrameMax = state.frameMax.load();
    let gracefulClose = false;
    try {
      while (true) {
        let fr: Frame = { kind: 0, channel: 0, payload: [] };
        if (earlyFrames.length > 0) {
          fr = earlyFrames.shift()!;
        } else {
          fr = await f.next(stream, curFrameMax + 8);
        }
        if (fr.kind === 8) continue;
        if (fr.kind === 1) {
          let a = new Args(fr.payload.clone());
          const classId = a.u16();
          const methodId = a.u16();
          if (
            classId === 60 &&
            (methodId === 60 || methodId === 71 || methodId === 50)
          ) {
            let fields: MessageFields = {
              deliveryTag: 0,
              redelivered: false,
              exchange: "",
              routingKey: "",
              consumerTag: "",
              epoch: curEpoch,
            };
            let replyCode: i64 = 0;
            let replyText = "";
            if (methodId === 60) fields.consumerTag = a.short();
            if (methodId === 50) {
              replyCode = a.u16();
              replyText = a.short();
            } else {
              fields.deliveryTag = a.u64();
              fields.redelivered = a.u8() !== 0;
            }
            fields.exchange = a.short();
            fields.routingKey = a.short();
            pending.set(fr.channel, {
              kind: methodId,
              fields: fields,
              replyCode: replyCode,
              replyText: replyText,
              size: 0,
              properties: {},
              body: [],
              headed: false,
            });
            continue;
          }
          if (classId === 60 && (methodId === 80 || methodId === 120)) {
            const deliveryTag = a.u64();
            const flags = a.u8();
            const multiple = (flags & 1) !== 0;
            const acked = methodId === 80;
            for (const r of routesOf(state, fr.channel)) {
              if (r.confirm !== null)
                settleConfirms(r.confirm, deliveryTag, multiple, acked);
            }
            continue;
          }
          if (fr.channel === 0 && classId === 10 && methodId === 50) {
            code = a.u16();
            text = a.short();
            const none: u8[] = [];
            try {
              await send(state, method(0, 10, 51, none));
            } catch (_e) {}
            break;
          }
          const id = fr.channel;
          if (classId === 20 && methodId === 40) {
            const why = a.u16();
            const said = a.short();
            const none: u8[] = [];
            await send(state, method(id, 20, 41, none));
            const gone = takeRoutes(state, id);
            await closeRoutes(gone, why, said);
            continue;
          }
          const reply: Reply = {
            classId: classId,
            methodId: methodId,
            args: fr.payload.slice(4),
            message: [],
            code: 0,
            text: "",
            settling: null,
          };
          for (const r of routesOf(state, id))
            await r.replies.send(reply.clone());
          if (fr.channel === 0 && classId === 10 && methodId === 51) {
            code = 0;
            gracefulClose = true;
            break;
          }
          continue;
        }
        const p = pending.get(fr.channel);
        if (p === null) continue;
        let message = p;
        if (fr.kind === 2) {
          let a = new Args(fr.payload);
          a.u16();
          a.u16();
          message.size = a.u64();
          message.properties = readProperties(a);
          message.headed = true;
        } else if (fr.kind === 3)
          for (const b of fr.payload) message.body.push(b);
        if (!message.headed || (message.body.length as i64) < message.size) {
          pending.set(fr.channel, message);
          continue;
        }
        pending.delete(fr.channel);
        // A mandatory message the server returned because no queue matched its routing key.
        if (message.kind === 50) {
          const returned: ReturnedMessage = {
            replyCode: message.replyCode,
            replyText: message.replyText,
            exchange: message.fields.exchange,
            routingKey: message.fields.routingKey,
            properties: message.properties,
            content: message.body,
          };
          for (const r of routesOf(state, fr.channel)) {
            if (r.confirm !== null) deliverReturn(r.confirm, returned.clone());
          }
          continue;
        }
        const whole: Message = {
          content: message.body,
          fields: message.fields,
          properties: message.properties,
        };
        const id = fr.channel;
        for (const r of routesOf(state, id)) {
          if (message.kind === 60) await r.deliveries.send(whole.clone());
          else {
            const permit = await r.turn.settled.acquire();
            await r.replies.send({
              classId: 60,
              methodId: 71,
              args: [],
              message: [whole.clone()],
              code: 0,
              text: "",
              settling: shared<{ permit: Permit }>({ permit: permit }),
            });
          }
        }
      }
    } catch (_e) {
    } finally {
      stream.shutdown("both");
    }

    const closingNow = state.lifecycle.update((l): boolean => l.closing);
    if (
      gracefulClose ||
      closingNow ||
      !state.reconnect.enabled ||
      state.reconnect.maxAttempts === 0
    ) {
      break;
    }

    state.lifecycle.update((l) => {
      l.connected = false;
    });
    const activeRoutes = state.routes.update((rs): Route[] => {
      let copy: Route[] = [];
      for (const r of rs) copy.push(r.clone());
      return copy;
    });
    for (const r of activeRoutes) {
      if (r.confirm !== null) resetConfirmForReconnect(r.confirm, code, text);
      if (r.waitingReply.count.load() > 0) {
        r.replies.trySend({
          classId: 0,
          methodId: 0,
          args: [],
          message: [],
          code: code,
          text: text.clone(),
          settling: null,
        });
      }
    }
    const prevCfg = state.reconnect.servers[serverIdx].clone();
    notifyState(state, "disconnected", {
      server: serverLabel(prevCfg),
      error: text.clone(),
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
      const cfg = state.reconnect.servers[serverIdx].clone();
      notifyState(state, "reconnecting", {
        server: serverLabel(cfg),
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
        const dialed = await dialAmqp(cfg);
        const newStream = dialed.stream;
        dialedStream = newStream.clone();
        let newFrames = dialed.frames;
        const newFrameMax = dialed.frameMax;
        let nextEarly: Frame[] = [];
        if (state.lifecycle.update((l): boolean => l.closing)) {
          newStream.shutdown("both");
          shouldBreak = true;
        } else {
          let flushErr = "";
          let closedMidRestore = false;
          {
            const _writeTurn = await state.writing.acquire();
            state.epoch.add(1);
            state.frameMax.store(newFrameMax);
            state.stream.update((s) => {
              s[0] = newStream.clone();
            });
            const channelsToRestore = state.routes.update((rs): Route[] => {
              let copy: Route[] = [];
              for (const r of rs) if (r.id > 0) copy.push(r.clone());
              return copy;
            });
            for (const r of channelsToRestore) {
              while (r.replies.tryReceive() !== null) {}
              await replayChannel(
                newStream,
                newFrames,
                newFrameMax,
                r,
                nextEarly,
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
                const open = state.routes.update((rs) =>
                  rs.some((r) => r.serial === item.serial),
                );
                if (!open) {
                  item.done.trySend("the AMQP channel is closed");
                  item.done.close();
                  continue;
                }
                try {
                  const bytes = buildPublishFrames(
                    item.channelId,
                    newFrameMax,
                    item.exchange,
                    item.routingKey,
                    item.content.clone(),
                    item.options,
                  );
                  await newStream.write(bytes);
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
            text = flushErr;
            continue;
          } else {
            stream = newStream;
            f = newFrames;
            earlyFrames = nextEarly;
            reconnected = true;
            notifyState(state, "reconnected", {
              server: serverLabel(cfg),
              attempt: attempt,
            });
            shouldBreak = true;
          }
        }
      } catch (de) {
        if (dialedStream !== null) dialedStream.shutdown("both");
        text = de.message;
      }
      if (shouldBreak) break;
    }
    if (!reconnected) break;
  }

  // Before the routes go, so a channel made after this finds why.
  const leftover = state.lifecycle.update((l): BufferedPublish[] => {
    l.connected = false;
    l.closed = true;
    return l.buffer.splice(0);
  });
  for (const item of leftover) {
    item.done.trySend(
      text.length > 0 ? text.clone() : "the AMQP connection is closed",
    );
    item.done.close();
  }
  const why: Ended = { code: code, text: text.clone() };
  state.ended.update((e) => e.push(why));
  const all = takeRoutes(state, -1);
  await closeRoutes(all, code, text);
  notifyState(state, "closed", { error: code === 0 ? "" : text });
  state.done.close();
}

type Config = {
  host: string;
  port: i64;
  user: string;
  password: string;
  vhost: string;
  tls: boolean;
};

// An amqp:// or amqps:// URL as what to connect to: user and password (guest by default), host,
// port and the vhost its path names, "/" when it names none.
function config(url: string): Config throws TypeError {
  let u = new URL("amqp://localhost");
  try {
    u = new URL(url);
  } catch (e) {
    // The URL itself isn't repeated, as it may hold a password.
    throw new TypeError("the AMQP URL can't be read as a URL: " + e.message);
  }
  if (u.protocol !== "amqp:" && u.protocol !== "amqps:")
    throw new TypeError(
      "an AMQP URL starts with amqp:// or amqps://, not " + u.protocol,
    );
  const tls = u.protocol === "amqps:";
  if (!tls) __plainText(u.searchParams, "", "amqps:// for amqp://");
  const port =
    u.port.length === 0 ? (tls ? 5671 : 5672) : (parseInt(u.port) ?? 5672);
  const path = u.pathname.startsWith("/") ? u.pathname.slice(1) : u.pathname;
  const user = decoded(u.username);
  const host = u.hostname.startsWith("[")
    ? u.hostname.slice(1, (u.hostname.length as i64) - 1)
    : u.hostname;
  return {
    host: host.length === 0 ? "localhost" : host,
    port: port,
    user: user.length === 0 ? "guest" : user,
    password: user.length === 0 ? "guest" : decoded(u.password),
    vhost: path.length === 0 ? "/" : decoded(path),
    tls: tls,
  };
}

// A URL's user, password or vhost with its percent escapes decoded, '+' staying itself.
function decoded(text: string): string {
  return new URLSearchParams("v=" + text.replaceAll("+", "%2B")).get("v") ?? "";
}

// The next method frame of the handshake on channel 0, the server's Connection.Close thrown.
async function handshake(
  stream: Ref<TcpStream>,
  frames: Mut<Frames>,
  classId: i64,
  methodId: i64,
): Promise<Args> throws AmqpError | IoError | AbortError {
  while (true) {
    const fr = await frames.next(stream, 131072 + 8);
    if (fr.kind !== 1) continue;
    let a = new Args(fr.payload);
    const c = a.u16();
    const m = a.u16();
    if (c === 10 && m === 50) {
      const code = a.u16();
      const text = a.short();
      throw new AmqpError(text, code);
    }
    if (c !== classId || m !== methodId)
      throw new IoError(
        "the AMQP server sent method " +
          String(c) +
          "." +
          String(m) +
          " where " +
          String(classId) +
          "." +
          String(methodId) +
          " belongs",
      );
    return a;
  }
}

// Connects to a broker, as amqplib's connect: AMQP 0-9-1, signed in with PLAIN, on the URL's vhost.
// ponytail: heartbeats are turned off; a connection a firewall drops silently is noticed only at the
// next write.
export async function connect(
  url: string = "amqp://localhost",
  options: ConnectOptions = {},
): Promise<Connection> throws AmqpError | IoError | AbortError | TypeError {
  let urls: string[] = [];
  const givenServers = options.servers;
  if (givenServers !== undefined && givenServers.length > 0) {
    if (
      url.length > 0 &&
      url !== "amqp://localhost" &&
      !givenServers.includes(url)
    ) {
      urls.push(url);
    }
    for (const s of givenServers) urls.push(s.clone());
  } else {
    urls.push(url);
  }
  let servers: Config[] = [];
  for (const u of urls) servers.push(config(u));
  if (servers.length === 0)
    throw new TypeError("connect needs at least one AMQP server");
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
  const rc: ReconnectConfig = {
    enabled: reconnectEnabled,
    servers: servers.clone(),
    maxAttempts: options.maxReconnectAttempts ?? -1,
    delayMs: delayMs,
    maxDelayMs: maxDelayMs < delayMs ? delayMs : maxDelayMs,
    disconnectedPublish: options.disconnectedPublish ?? "reject",
    maxBufferedPublishes: maxBuffered,
  };
  let handlers: ((
    state: ConnectionState,
    info: ConnectionStateInfo,
  ) => void)[] = [];
  if (options.onStateChange !== undefined) handlers.push(options.onStateChange);

  let dialed: DialedAmqp | null = null;
  let serverIdx: usize = 0;
  let lastErr = new IoError("no AMQP server answered");
  for (let i: usize = 0; i < servers.length; i++) {
    try {
      dialed = await dialAmqp(servers[i]);
      serverIdx = i;
      break;
    } catch (e) {
      if (e instanceof IoError) lastErr = e;
      else throw e;
    }
  }
  if (dialed === null) throw lastErr;
  const zero: Route = {
    id: 0,
    serial: 0,
    replies: new Channel<Reply>(16),
    deliveries: new Channel<Message>(1),
    turn: newTurn(),
    confirm: null,
    topology: newTopology(false),
    waitingReply: shared<{ count: Atomic<i64> }>({ count: new Atomic(0) }),
  };
  const routes: Route[] = [zero];
  const state = shared<Shared>({
    stream: new Lock<TcpStream[]>([dialed.stream.clone()]),
    routes: new Lock<Route[]>(routes),
    ended: new Lock<Ended[]>([]),
    writing: new Semaphore(1),
    frameMax: new Atomic(dialed.frameMax),
    serials: new Atomic(0),
    epoch: new Atomic(1),
    lifecycle: new Lock<Lifecycle>({
      connected: true,
      closing: false,
      closed: false,
      buffer: [],
    }),
    reconnect: rc,
    stateHandlers: new Lock(handlers),
    cancel: new AbortController(),
    done: new Channel<boolean>(1),
  });
  notifyState(state, "connected", { server: serverLabel(servers[serverIdx]) });
  spawn(reading(dialed.stream, dialed.frames, serverIdx, state.clone()));
  return new Connection(state);
}

export type AmqpConnection = Connection;

// A connection to a broker, carrying channels. Clones share it.
export class Connection {
  private state: shared<Shared>;

  constructor(state: shared<Shared>) {
    this.state = state;
  }

  private async openChannel(
    this: Ref<this>,
    confirm: ConfirmBox | null,
  ): Promise<AmqpChannel> throws AmqpError | IoError | AbortError {
    const replies = new Channel<Reply>(16);
    const deliveries = new Channel<Message>(256);
    const serial = this.state.serials.add(1) + 1;
    const turn = newTurn();
    const isConfirm = confirm !== null;
    const topology = newTopology(isConfirm);
    const waitingReply = shared<{ count: Atomic<i64> }>({
      count: new Atomic(0),
    });
    const route: Route = {
      id: 0,
      serial: serial,
      replies: replies.clone(),
      deliveries: deliveries.clone(),
      turn: turn.clone(),
      confirm: confirm?.clone() ?? null,
      topology: topology.clone(),
      waitingReply: waitingReply.clone(),
    };
    const id = this.state.routes.update((rs) => {
      let n: i64 = 1;
      while (rs.some((r) => r.id === n)) n++;
      let r = route.clone();
      r.id = n;
      rs.push(r);
      return n;
    });
    // The reader sets this before it ends the routes, so one listed too late for it is seen here.
    const ended = this.state.ended.update((e) => e.clone());
    if (ended.length > 0) {
      takeRoutes(this.state, id);
      if (ended[0].code !== 0)
        throw new AmqpError(ended[0].text, ended[0].code);
      throw new IoError("the AMQP connection is closed");
    }
    let ch = new AmqpChannel(
      id,
      serial,
      this.state.clone(),
      replies,
      deliveries,
      turn,
      confirm,
      topology,
      waitingReply,
    );
    const kept = new Channel<boolean>(1);
    using _hold = new Hold(kept.clone());
    spawn(abandoned(ch.clone(), kept.clone()));
    let none: u8[] = [0];
    await ch.call(20, 10, none, 11);
    if (isConfirm) {
      let selectArgs: u8[] = [0];
      await ch.call(85, 10, selectArgs, 11);
    }
    kept.trySend(true);
    return ch;
  }

  // A new channel, numbered by the lowest number free.
  async createChannel(
    this: Ref<this>,
  ): Promise<AmqpChannel> throws AmqpError | IoError | AbortError {
    return await this.openChannel(null);
  }

  // A new channel in publisher-confirm mode (confirm.select), where publish and sendToQueue
  // settle once the broker sends basic.ack or throw AmqpError on basic.nack or close.
  async createConfirmChannel(
    this: Ref<this>,
    options: ConfirmChannelOptions = {},
  ): Promise<AmqpConfirmChannel> throws
    AmqpError | IoError | AbortError | TypeError {
    let credits: shared<{ sem: Semaphore }> | null = null;
    if (options.maxOutstanding !== undefined) {
      if (options.maxOutstanding <= 0)
        throw new TypeError("maxOutstanding must be a positive integer");
      credits = shared<{ sem: Semaphore }>({
        sem: new Semaphore(options.maxOutstanding),
      });
    }
    let handlers: ((message: ReturnedMessage) => void)[] = [];
    if (options.onReturn !== undefined) handlers.push(options.onReturn);
    const confirm: ConfirmBox = shared<{
      inner: Lock<ConfirmInner>;
      credits: shared<{ sem: Semaphore }> | null;
    }>({
      inner: new Lock<ConfirmInner>({
        nextTag: 1,
        pending: [],
        waiters: [],
        closed: false,
        closeCode: 0,
        closeText: "",
        unreportedNack: "",
        returnHandlers: handlers,
        returnedQueue: [],
      }),
      credits: credits,
    });
    const ch = await this.openChannel(confirm.clone());
    return new AmqpConfirmChannel(ch, confirm);
  }

  // Closes the connection, its channels with it.
  async close(
    this: Ref<this>,
  ): Promise<void> throws AmqpError | IoError | AbortError {
    const wasConnected = this.state.lifecycle.update((l): boolean => {
      l.closing = true;
      return l.connected;
    });
    this.state.cancel.abort();
    if (wasConnected) {
      await spawn(quit(this.state.clone()));
    } else {
      currentStream(this.state).shutdown("both");
    }
    await this.state.done.receive();
  }
}

// Registers a delivery tag and writes a confirmed publish's frames as one task, so cancelling the
// caller mid-write cannot leave the broker's sequence numbers out of step with ConfirmInner.
async function publishedConfirmed(
  state: shared<Shared>,
  serial: i64,
  confirm: ConfirmBox,
  out: u8[],
  done: Channel<ConfirmResult>,
  slot: shared<{ permit: Permit }> | null,
  _gate: Permit,
): Promise<void> throws AmqpError {
  let held = slot;
  const reg = confirm.inner.update(
    (s): { tag: i64; closed: boolean; code: i64; text: string } => {
      if (s.closed)
        return {
          tag: 0,
          closed: true,
          code: s.closeCode,
          text: s.closeText.clone(),
        };
      const next = s.nextTag;
      s.nextTag += 1;
      s.pending.push({
        tag: next,
        done: done.clone(),
        slot: held?.clone() ?? null,
      });
      return { tag: next, closed: false, code: 0, text: "" };
    },
  );
  if (reg.closed) throw new AmqpError(reg.text, reg.code);
  held = null;
  try {
    await sendOn(state, serial, out);
  } catch (e) {
    const failText = e.message;
    failPendingTag(confirm, reg.tag, 0, failText);
    const closedNow = confirm.inner.update(
      (s): { closed: boolean; code: i64; text: string } => ({
        closed: s.closed,
        code: s.closeCode,
        text: s.closeText.clone(),
      }),
    );
    if (closedNow.closed) throw new AmqpError(closedNow.text, closedNow.code);
    throw new AmqpError(failText, 0);
  }
}

// Encodes a basic.publish method frame, its content header, and body frames split by frameMax.
function buildPublishFrames(
  channelId: i64,
  frameMax: i64,
  exchange: string,
  routingKey: string,
  content: string | u8[],
  options: Ref<PublishOptions>,
): u8[] throws TypeError {
  const body: u8[] =
    typeof content === "string" ? new TextEncoder().encode(content) : content;
  let args: u8[] = [0, 0];
  putShort(args, exchange);
  putShort(args, routingKey);
  args.push(options.mandatory === true ? 1 : 0);
  let out = method(channelId, 60, 40, args);
  let header: u8[] = [];
  put16(header, 60);
  put16(header, 0);
  put64(header, body.length as i64);
  for (const b of properties(options)) header.push(b);
  for (const b of frame(2, channelId, header)) out.push(b);
  const most = frameMax - 8;
  let at: i64 = 0;
  while (at < (body.length as i64)) {
    const end =
      at + most < (body.length as i64) ? at + most : (body.length as i64);
    for (const b of frame(3, channelId, body.slice(at, end))) out.push(b);
    at = end;
  }
  return out;
}

// A channel, as amqplib's: queues and exchanges declared, messages published, consumed and
// acknowledged. Its methods wait their turn, one at a time; deliveries to its consumer queue up
// to 256, so a consumer should prefetch fewer.
// ponytail: a full delivery queue holds up the connection's reader, every channel with it; a
// queue per consumer that grows, or credit from prefetch, would keep one slow consumer to itself.
export class AmqpChannel {
  readonly id: i64;
  private serial: i64;
  private state: shared<Shared>;
  private replies: Channel<Reply>;
  private deliveries: Channel<Message>;
  private turn: Turn;
  private confirm: ConfirmBox | null;
  private topology: shared<{ inner: Lock<ChannelTopology> }>;
  private waitingReply: shared<{ count: Atomic<i64> }>;

  constructor(
    id: i64,
    serial: i64,
    state: shared<Shared>,
    replies: Channel<Reply>,
    deliveries: Channel<Message>,
    turn: Turn,
    confirm: ConfirmBox | null,
    topology: shared<{ inner: Lock<ChannelTopology> }>,
    waitingReply: shared<{ count: Atomic<i64> }>,
  ) {
    this.id = id;
    this.serial = serial;
    this.state = state;
    this.replies = replies;
    this.deliveries = deliveries;
    this.turn = turn;
    this.confirm = confirm;
    this.topology = topology;
    this.waitingReply = waitingReply;
  }

  private async write(
    this: Ref<this>,
    bytes: u8[],
  ): Promise<void> throws IoError | AbortError {
    await sendOn(this.state, this.serial, bytes);
  }

  private route(this: Ref<this>): Route {
    return {
      id: this.id,
      serial: this.serial,
      replies: this.replies.clone(),
      deliveries: this.deliveries.clone(),
      turn: this.turn.clone(),
      confirm: this.confirm?.clone() ?? null,
      topology: this.topology.clone(),
      waitingReply: this.waitingReply.clone(),
    };
  }

  // Waits until a get's message the server gave before this has a taker or is back on the queue.
  private async settled(this: Ref<this>): Promise<void> {
    const turn = this.turn.clone();
    const _permit = await turn.settled.acquire();
  }

  // Sends a method and gives the reply, which must be methodId of the same class.
  async call(
    this: Ref<this>,
    classId: i64,
    methodId: i64,
    args: Ref<u8[]>,
    answer: i64,
  ): Promise<Reply> throws AmqpError | IoError | AbortError {
    const turn = this.turn.clone();
    const mine = await turn.gate.acquire();
    const reply = await spawn(
      called(
        this.state.clone(),
        this.route(),
        method(this.id, classId, methodId, args),
        mine,
      ),
    );
    if (reply.classId !== classId || reply.methodId !== answer)
      throw new IoError(
        "the AMQP server answered method " +
          String(classId) +
          "." +
          String(methodId) +
          " with " +
          String(reply.classId) +
          "." +
          String(reply.methodId),
      );
    return reply;
  }

  // Declares a queue, made when it isn't there; "" asks the server to name it.
  async assertQueue(
    this: Ref<this>,
    queue: string,
    options: AssertQueueOptions = {},
  ): Promise<AssertQueueReply> throws
    AmqpError | IoError | AbortError | TypeError {
    const durable = options.durable === true;
    const exclusive = options.exclusive === true;
    const autoDelete = options.autoDelete === true;
    let args: u8[] = [0, 0];
    putShort(args, queue);
    args.push(
      ((durable ? 2 : 0) | (exclusive ? 4 : 0) | (autoDelete ? 8 : 0)) as u8,
    );
    put32(args, 0);
    const reply = await this.call(50, 10, args, 11);
    let a = new Args(reply.args);
    const name = a.short();
    const messages = a.u32();
    const consumers = a.u32();
    this.topology.inner.update((t) => {
      let updated = false;
      for (let i: usize = 0; i < t.queues.length; i++) {
        if (t.queues[i].queue === name) {
          t.queues[i] = {
            queue: name.clone(),
            durable: durable,
            exclusive: exclusive,
            autoDelete: autoDelete,
          };
          updated = true;
          break;
        }
      }
      if (!updated)
        t.queues.push({
          queue: name.clone(),
          durable: durable,
          exclusive: exclusive,
          autoDelete: autoDelete,
        });
    });
    return { queue: name, messageCount: messages, consumerCount: consumers };
  }

  // Deletes a queue and gives how many messages it held.
  async deleteQueue(
    this: Ref<this>,
    queue: string,
  ): Promise<i64> throws AmqpError | IoError | AbortError | TypeError {
    let args: u8[] = [0, 0];
    putShort(args, queue);
    args.push(0);
    const reply = await this.call(50, 40, args, 41);
    let a = new Args(reply.args);
    const count = a.u32();
    this.topology.inner.update((t) => {
      let keptQ: QueueDecl[] = [];
      for (const q of t.queues) if (q.queue !== queue) keptQ.push(q.clone());
      t.queues = keptQ;
      let keptB: BindingDecl[] = [];
      for (const b of t.bindings) if (b.queue !== queue) keptB.push(b.clone());
      t.bindings = keptB;
      if (t.consumer !== null && t.consumer.queue === queue) t.consumer = null;
    });
    return count;
  }

  // Declares an exchange of a type, "direct", "fanout", "topic" or "headers", made when it isn't there.
  async assertExchange(
    this: Ref<this>,
    exchange: string,
    type: string,
    options: AssertExchangeOptions = {},
  ): Promise<void> throws AmqpError | IoError | AbortError | TypeError {
    const durable = options.durable === true;
    const autoDelete = options.autoDelete === true;
    const internal = options.internal === true;
    let args: u8[] = [0, 0];
    putShort(args, exchange);
    putShort(args, type);
    args.push(
      ((durable ? 2 : 0) | (autoDelete ? 4 : 0) | (internal ? 8 : 0)) as u8,
    );
    put32(args, 0);
    await this.call(40, 10, args, 11);
    this.topology.inner.update((t) => {
      let updated = false;
      for (let i: usize = 0; i < t.exchanges.length; i++) {
        if (t.exchanges[i].exchange === exchange) {
          t.exchanges[i] = {
            exchange: exchange.clone(),
            type: type.clone(),
            durable: durable,
            autoDelete: autoDelete,
            internal: internal,
          };
          updated = true;
          break;
        }
      }
      if (!updated)
        t.exchanges.push({
          exchange: exchange.clone(),
          type: type.clone(),
          durable: durable,
          autoDelete: autoDelete,
          internal: internal,
        });
    });
  }

  // Routes an exchange's messages whose routing key matches pattern to a queue.
  async bindQueue(
    this: Ref<this>,
    queue: string,
    source: string,
    pattern: string,
  ): Promise<void> throws AmqpError | IoError | AbortError | TypeError {
    let args: u8[] = [0, 0];
    putShort(args, queue);
    putShort(args, source);
    putShort(args, pattern);
    args.push(0);
    put32(args, 0);
    await this.call(50, 20, args, 21);
    this.topology.inner.update((t) => {
      for (const b of t.bindings) {
        if (b.queue === queue && b.source === source && b.pattern === pattern)
          return;
      }
      t.bindings.push({
        queue: queue.clone(),
        source: source.clone(),
        pattern: pattern.clone(),
      });
    });
  }

  // Limits how many messages the server sends this channel's consumer before they are acknowledged.
  async prefetch(
    this: Ref<this>,
    count: i64,
  ): Promise<void> throws AmqpError | IoError | AbortError {
    let args: u8[] = [0, 0, 0, 0];
    put16(args, count);
    args.push(0);
    await this.call(60, 10, args, 11);
    this.topology.inner.update((t) => {
      t.prefetchCount = count;
    });
  }

  // Publishes a message to an exchange with a routing key; "" is the default exchange, which routes
  // to the queue the key names. The server answers nothing: a missing exchange closes the channel,
  // which the channel's next call throws.
  async publish(
    this: Ref<this>,
    exchange: string,
    routingKey: string,
    content: string | u8[],
    options: PublishOptions = {},
  ): Promise<void> throws IoError | AbortError | TypeError {
    const body: u8[] =
      typeof content === "string"
        ? new TextEncoder().encode(content)
        : content.clone();
    const out = buildPublishFrames(
      this.id,
      this.state.frameMax.load(),
      exchange,
      routingKey,
      body.clone(),
      options,
    );
    const done = new Channel<string>(1);
    const policy = this.state.reconnect.disconnectedPublish;
    const maxBuf = this.state.reconnect.maxBufferedPublishes;
    const decision = this.state.lifecycle.update((l): string => {
      if (l.closed || l.closing) return "closed";
      if (l.connected) return "connected";
      if (policy === "reject") return "reject";
      if ((l.buffer.length as i64) >= maxBuf) return "full";
      l.buffer.push({
        channelId: this.id,
        serial: this.serial,
        exchange: exchange.clone(),
        routingKey: routingKey.clone(),
        content: body.clone(),
        options: options.clone(),
        done: done.clone(),
      });
      return "buffered";
    });
    if (decision === "connected") {
      const turn = this.turn.clone();
      const _turn = await turn.gate.acquire();
      await this.write(out);
      return;
    }
    if (decision === "reject")
      throw new IoError(
        "cannot publish while the AMQP connection is disconnected",
      );
    if (decision === "full")
      throw new IoError(
        "the AMQP publish buffer is full (limit " + String(maxBuf) + ")",
      );
    if (decision === "closed") throw new IoError("the AMQP channel is closed");
    const err = await done.receive();
    if (err === null || err.length > 0)
      throw new IoError(
        err !== null && err.length > 0
          ? err
          : "the AMQP connection closed before the buffered publish could be sent",
      );
  }

  // Publishes a message on a confirm-mode channel, assigning the next delivery tag in wire order
  // and awaiting the broker's basic.ack or throwing AmqpError on basic.nack or close.
  async publishConfirmed(
    this: Ref<this>,
    confirm: Ref<ConfirmBox>,
    exchange: string,
    routingKey: string,
    content: string | u8[],
    options: PublishOptions = {},
  ): Promise<void> throws AmqpError | IoError | AbortError | TypeError {
    const out = buildPublishFrames(
      this.id,
      this.state.frameMax.load(),
      exchange,
      routingKey,
      content,
      options,
    );
    checkConfirmOpen(confirm);
    let slot: shared<{ permit: Permit }> | null = null;
    const credits = confirm.credits?.clone() ?? null;
    if (credits !== null) {
      const permit = await credits.sem.acquire();
      slot = shared<{ permit: Permit }>({ permit: permit });
    }
    const done = new Channel<ConfirmResult>(1);
    const turn = this.turn.clone();
    const gate = await turn.gate.acquire();
    await spawn(
      publishedConfirmed(
        this.state.clone(),
        this.serial,
        confirm.clone(),
        out,
        done.clone(),
        slot,
        gate,
      ),
    );
    const res = await done.receive();
    if (res === null) throw new AmqpError("the AMQP channel was closed", 0);
    if (!res.ok) throw new AmqpError(res.text, res.code);
  }

  // Publishes to the queue named, through the default exchange.
  async sendToQueue(
    this: Ref<this>,
    queue: string,
    content: string | u8[],
    options: PublishOptions = {},
  ): Promise<void> throws IoError | AbortError | TypeError {
    await this.publish("", queue, content, options);
  }

  // The messages delivered from a queue, until the channel closes. A channel carries one consumer.
  async *consume(
    this: Ref<this>,
    queue: string,
    options: ConsumeOptions = {},
  ): AsyncGenerator<Message> throws
    AmqpError | IoError | AbortError | TypeError {
    const consumerTag = options.consumerTag ?? "";
    const noAck = options.noAck === true;
    const exclusive = options.exclusive === true;
    let args: u8[] = [0, 0];
    putShort(args, queue);
    putShort(args, consumerTag);
    args.push(((noAck ? 2 : 0) | (exclusive ? 4 : 0)) as u8);
    put32(args, 0);
    await this.call(60, 20, args, 21);
    this.topology.inner.update((t) => {
      t.consumer = {
        queue: queue.clone(),
        consumerTag: consumerTag.clone(),
        noAck: noAck,
        exclusive: exclusive,
      };
    });
    try {
      while (true) {
        const m = await this.deliveries.receive();
        if (m === null) return;
        yield m;
      }
    } finally {
      this.topology.inner.update((t) => {
        t.consumer = null;
      });
    }
  }

  // The next message on a queue, or null when it holds none.
  async get(
    this: Ref<this>,
    queue: string,
    options: GetOptions = {},
  ): Promise<Message | null> throws
    AmqpError | IoError | AbortError | TypeError {
    let args: u8[] = [0, 0];
    putShort(args, queue);
    args.push(options.noAck === true ? 1 : 0);
    const turn = this.turn.clone();
    const mine = await turn.gate.acquire();
    const kept = new Channel<boolean>(1);
    using _hold = new Hold(kept.clone());
    // With noAck the server forgets a message as it sends it, so there is nothing to put back.
    if (options.noAck === true) kept.trySend(true);
    const reply = await spawn(
      got(
        this.state.clone(),
        this.route(),
        method(this.id, 60, 70, args),
        mine,
        kept.clone(),
      ),
    );
    kept.trySend(true);
    if (reply.methodId === 72) return null;
    let found = reply.message;
    return found.pop();
  }

  // Acknowledges a message, and with allUpTo every one before it on this channel too.
  async ack(
    this: Ref<this>,
    message: Ref<Message>,
    allUpTo: boolean = false,
  ): Promise<void> throws IoError | AbortError {
    const curEpoch = this.state.epoch.load();
    const msgEpoch = message.fields.epoch;
    if (msgEpoch !== undefined && msgEpoch !== curEpoch)
      throw new IoError(
        "cannot acknowledge delivery tag " +
          String(message.fields.deliveryTag) +
          " from a previous connection; the broker will redeliver it",
      );
    const isConnected = this.state.lifecycle.update(
      (l): boolean => l.connected,
    );
    if (!isConnected)
      throw new IoError(
        "the AMQP connection is disconnected; cannot acknowledge delivery tag " +
          String(message.fields.deliveryTag),
      );
    let args: u8[] = [];
    put64(args, message.fields.deliveryTag);
    args.push(allUpTo ? 1 : 0);
    if (allUpTo) await this.settled();
    await this.write(method(this.id, 60, 80, args));
  }

  // Refuses a message, put back on its queue unless requeue is false.
  async nack(
    this: Ref<this>,
    message: Ref<Message>,
    allUpTo: boolean = false,
    requeue: boolean = true,
  ): Promise<void> throws IoError | AbortError {
    const curEpoch = this.state.epoch.load();
    const msgEpoch = message.fields.epoch;
    if (msgEpoch !== undefined && msgEpoch !== curEpoch)
      throw new IoError(
        "cannot reject delivery tag " +
          String(message.fields.deliveryTag) +
          " from a previous connection; the broker will redeliver it",
      );
    const isConnected = this.state.lifecycle.update(
      (l): boolean => l.connected,
    );
    if (!isConnected)
      throw new IoError(
        "the AMQP connection is disconnected; cannot reject delivery tag " +
          String(message.fields.deliveryTag),
      );
    if (allUpTo) await this.settled();
    await this.write(
      nacked(
        this.id,
        message.fields.deliveryTag,
        (allUpTo ? 1 : 0) | (requeue ? 2 : 0),
      ),
    );
  }

  // Closes the channel; its consumer's loop ends.
  async close(
    this: Ref<this>,
  ): Promise<void> throws AmqpError | IoError | AbortError {
    await spawn(closed(this.state.clone(), this.route()));
  }
}

// A channel in publisher-confirm mode, as amqplib's ConfirmChannel: every publish and sendToQueue
// waits for the broker's basic.ack, throws AmqpError on basic.nack or channel/connection close,
// enforces an optional maxOutstanding backpressure limit, and delivers basic.return frames to
// registered onReturn handlers.
export class AmqpConfirmChannel {
  readonly id: i64;
  private channel: AmqpChannel;
  private confirm: ConfirmBox;

  constructor(channel: AmqpChannel, confirm: ConfirmBox) {
    this.id = channel.id;
    this.channel = channel;
    this.confirm = confirm;
  }

  // Registers a handler for mandatory messages returned by the broker via basic.return.
  onReturn(this: Ref<this>, handler: (message: ReturnedMessage) => void): void {
    const queued = this.confirm.inner.update((s): ReturnedMessage[] => {
      s.returnHandlers.push(handler.clone());
      return s.returnedQueue.splice(0);
    });
    for (const m of queued) handler(m.clone());
  }

  // Waits until every publish currently in flight on this channel has been confirmed by the broker,
  // throwing AmqpError if any of them was nacked or the channel or connection closed.
  async waitForConfirms(this: Ref<this>): Promise<void> throws AmqpError {
    const done = new Channel<ConfirmResult>(1);
    const state = this.confirm.inner.update(
      (s): { immediate: boolean; ok: boolean; code: i64; text: string } => {
        if (s.closed)
          return {
            immediate: true,
            ok: false,
            code: s.closeCode,
            text: s.closeText.clone(),
          };
        const priorNack = s.unreportedNack.clone();
        s.unreportedNack = "";
        if (s.pending.length === 0)
          return {
            immediate: true,
            ok: priorNack.length === 0,
            code: 0,
            text: priorNack,
          };
        const target = s.pending[s.pending.length - 1].tag;
        s.waiters.push({
          target: target,
          done: done.clone(),
          failed: priorNack.length > 0,
          failCode: 0,
          failText: priorNack,
        });
        return { immediate: false, ok: true, code: 0, text: "" };
      },
    );
    if (state.immediate) {
      if (!state.ok) throw new AmqpError(state.text, state.code);
      return;
    }
    const res = await done.receive();
    if (res === null) throw new AmqpError("the AMQP channel was closed", 0);
    if (!res.ok) throw new AmqpError(res.text, res.code);
  }

  async assertQueue(
    this: Ref<this>,
    queue: string,
    options: AssertQueueOptions = {},
  ): Promise<AssertQueueReply> throws
    AmqpError | IoError | AbortError | TypeError {
    return await this.channel.assertQueue(queue, options);
  }

  async deleteQueue(
    this: Ref<this>,
    queue: string,
  ): Promise<i64> throws AmqpError | IoError | AbortError | TypeError {
    return await this.channel.deleteQueue(queue);
  }

  async assertExchange(
    this: Ref<this>,
    exchange: string,
    type: string,
    options: AssertExchangeOptions = {},
  ): Promise<void> throws AmqpError | IoError | AbortError | TypeError {
    await this.channel.assertExchange(exchange, type, options);
  }

  async bindQueue(
    this: Ref<this>,
    queue: string,
    source: string,
    pattern: string,
  ): Promise<void> throws AmqpError | IoError | AbortError | TypeError {
    await this.channel.bindQueue(queue, source, pattern);
  }

  async prefetch(
    this: Ref<this>,
    count: i64,
  ): Promise<void> throws AmqpError | IoError | AbortError {
    await this.channel.prefetch(count);
  }

  async publish(
    this: Ref<this>,
    exchange: string,
    routingKey: string,
    content: string | u8[],
    options: PublishOptions = {},
  ): Promise<void> throws AmqpError | IoError | AbortError | TypeError {
    await this.channel.publishConfirmed(
      this.confirm,
      exchange,
      routingKey,
      content,
      options,
    );
  }

  async sendToQueue(
    this: Ref<this>,
    queue: string,
    content: string | u8[],
    options: PublishOptions = {},
  ): Promise<void> throws AmqpError | IoError | AbortError | TypeError {
    await this.publish("", queue, content, options);
  }

  async *consume(
    this: Ref<this>,
    queue: string,
    options: ConsumeOptions = {},
  ): AsyncGenerator<Message> throws
    AmqpError | IoError | AbortError | TypeError {
    for await (const m of this.channel.consume(queue, options)) yield m;
  }

  async get(
    this: Ref<this>,
    queue: string,
    options: GetOptions = {},
  ): Promise<Message | null> throws
    AmqpError | IoError | AbortError | TypeError {
    return await this.channel.get(queue, options);
  }

  async ack(
    this: Ref<this>,
    message: Ref<Message>,
    allUpTo: boolean = false,
  ): Promise<void> throws IoError | AbortError {
    await this.channel.ack(message, allUpTo);
  }

  async nack(
    this: Ref<this>,
    message: Ref<Message>,
    allUpTo: boolean = false,
    requeue: boolean = true,
  ): Promise<void> throws IoError | AbortError {
    await this.channel.nack(message, allUpTo, requeue);
  }

  async close(
    this: Ref<this>,
  ): Promise<void> throws AmqpError | IoError | AbortError {
    await this.channel.close();
  }
}
