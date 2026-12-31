// A failure as nats.js names it by code: "TIMEOUT", "503" when a request has no responders,
// "BAD_SUBJECT", "MAX_PAYLOAD_EXCEEDED", "CONNECTION_CLOSED", or the server's own -ERR text
// ("AUTHORIZATION_VIOLATION" and the rest) upper-cased with underscores.
export class NatsError extends Error {
  code: string;
  constructor(message: string, code: string) {
    super(message);
    this.name = "NatsError";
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

// servers are "host:port", "nats://[user:pass@]host:port" or "tls://host:port", tried in order;
// user and pass, or token, sign in when the URL doesn't.
export type ConnectionOptions = {
  servers?: string | string[];
  user?: string;
  pass?: string;
  token?: string;
  name?: string;
  reconnect?: boolean;
  maxReconnectAttempts?: i64;
  reconnectDelayMs?: i64;
  maxReconnectDelayMs?: i64;
  disconnectedPublish?: DisconnectedPublish;
  maxBufferedPublishes?: i64;
  onStateChange?: (state: ConnectionState, info: ConnectionStateInfo) => void;
};
// queue joins a queue group, where each message goes to one of its members; max unsubscribes
// after that many messages.
export type SubscriptionOptions = { queue?: string; max?: i64 };
export type PublishOptions = {
  reply?: string;
  headers?: Record<string, string>;
};
// timeout is in milliseconds, 5000 when not given.
export type RequestOptions = {
  timeout?: i64;
  headers?: Record<string, string>;
};

type Writer = shared<{ gate: Semaphore; stream: Lock<TcpStream[]> }>;

function currentStream(w: Ref<Writer>): TcpStream {
  return w.stream.update((s) => s[0].clone());
}

// Writes a protocol line and any payload whole, one writer at a time.
async function send(
  w: Ref<Writer>,
  bytes: u8[],
): Promise<void> throws IoError | AbortError {
  const permit = await w.gate.acquire();
  await spawn(written(w.clone(), bytes, permit));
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

// A write holding the writer's turn. It runs as a task of its own, so a caller that stops waiting
// part way doesn't leave the server with part of a frame that the next one would continue.
async function written(
  w: Writer,
  bytes: u8[],
  _permit: Permit,
): Promise<void> throws IoError | AbortError {
  const stream = currentStream(w);
  using whole = new Whole(stream.clone());
  try {
    await stream.write(bytes);
  } catch (e) {
    whole.over = true;
    throw e;
  }
  whole.over = true;
}

// A message received, as nats.js's Msg gives it: the payload as bytes and as text, its headers,
// and respond() publishing to its reply subject.
export class Msg {
  subject: string;
  sid: i64;
  reply: string | null;
  data: u8[];
  headers: Record<string, string> | null;
  private writer: Writer;

  constructor(
    subject: string,
    sid: i64,
    reply: string | null,
    data: u8[],
    headers: Record<string, string> | null,
    writer: Writer,
  ) {
    this.subject = subject;
    this.sid = sid;
    this.reply = reply;
    this.data = data;
    this.headers = headers;
    this.writer = writer;
  }

  string(this: Ref<this>): string {
    return new TextDecoder().decode(this.data);
  }

  // A header's value, or null when it has none; a status line's code is "Status".
  header(this: Ref<this>, name: string): string | null {
    if (this.headers === null) return null;
    return this.headers[name] ?? null;
  }

  // Publishes to the reply subject; false when the message has none.
  async respond(
    this: Ref<this>,
    data: string | u8[] = "",
    options: PublishOptions = {},
  ): Promise<boolean> throws NatsError | IoError | AbortError {
    const reply = this.reply;
    if (reply === null) return false;
    await send(
      this.writer,
      publishBytes(
        reply,
        payload(data),
        options.reply ?? null,
        options.headers ?? null,
      ),
    );
    return true;
  }
}

function payload(data: Ref<string | u8[]>): u8[] {
  if (typeof data === "string") return new TextEncoder().encode(data);
  return data.clone();
}

// A subject or queue name as the protocol allows: not empty, no whitespace.
function checked(subject: string, what: string): string throws NatsError {
  if (
    subject.length === 0 ||
    subject.includes(" ") ||
    subject.includes("\t") ||
    subject.includes("\r") ||
    subject.includes("\n")
  )
    throw new NatsError(
      "a NATS " +
        what +
        " is a non-empty name without whitespace, not '" +
        subject +
        "'",
      "BAD_SUBJECT",
    );
  return subject;
}

// PUB, or HPUB when there are headers, with its payload.
function publishBytes(
  subject: string,
  data: Ref<u8[]>,
  reply: string | null,
  headers: Ref<Record<string, string> | null>,
): u8[] {
  const to = reply === null ? subject : subject + " " + reply;
  let out: u8[] = [];
  if (headers === null) {
    out = new TextEncoder().encode(
      "PUB " + to + " " + String(data.length as i64) + "\r\n",
    );
  } else {
    let block = "NATS/1.0\r\n";
    for (const [k, v] of Object.entries(headers))
      block += k + ": " + v + "\r\n";
    block += "\r\n";
    const head = new TextEncoder().encode(block);
    out = new TextEncoder().encode(
      "HPUB " +
        to +
        " " +
        String(head.length as i64) +
        " " +
        String((head.length + data.length) as i64) +
        "\r\n",
    );
    for (const b of head) out.push(b);
  }
  for (const b of data) out.push(b);
  out.push(13);
  out.push(10);
  return out;
}

type Sub = {
  sid: i64;
  subject: string;
  queue: string | null;
  inbox: Channel<Msg>;
  left: i64;
};
type Delivery = { inbox: Channel<Msg>; last: boolean };
// A request waiting for its answer. Whoever takes it out of the pending list, the reader with an
// answer or the timer, is the one to send on or close its channel, so neither meets a closed one.
type Pending = { token: string; answer: Channel<Msg> };
// A PING waiting for its PONG, and the subscriptions to end once it comes: the reader is their
// only sender, and the server sends nothing for them past the UNSUB the PING follows.
type Waiter = { pong: Channel<boolean>; ending: Channel<Msg>[] };
type BufferedPublish = {
  bytes: u8[];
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
  servers: Server[];
  auth: Auth;
  maxAttempts: i64;
  delayMs: i64;
  maxDelayMs: i64;
  disconnectedPublish: DisconnectedPublish;
  maxBufferedPublishes: i64;
};
type State = {
  subs: Lock<Sub[]>;
  pending: Lock<Pending[]>;
  pongs: Lock<Waiter[]>;
  next: Atomic<i64>;
  failure: Lock<string[]>;
  prefix: string;
  inboxSid: Atomic<i64>;
  maxPayload: Atomic<i64>;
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

function serverLabel(s: Ref<Server>): string {
  return (s.tls ? "tls://" : "nats://") + s.host + ":" + String(s.port);
}

type Info = { tls_required?: boolean; max_payload?: i64 };
type Server = {
  host: string;
  port: i64;
  tls: boolean;
  user: string;
  pass: string;
};

function server(text: string): Server throws TypeError {
  let rest = text;
  let tls = false;
  const scheme = /^[a-z][a-z0-9+.-]*:\/\//i.exec(rest);
  if (scheme !== null) {
    const name = scheme[0].toLowerCase();
    // The URL itself isn't repeated, as it may hold a password.
    if (name !== "nats://" && name !== "tls://")
      throw new TypeError(
        "a NATS server's URL starts with nats:// or tls://, not " + name,
      );
    tls = name === "tls://";
    rest = rest.slice(name.length as i64);
  }
  // Read before the password, so an '@' in the query isn't taken for the one before the host.
  const query = rest.indexOf("?");
  if (query >= 0 && query < rest.indexOf("@"))
    throw new TypeError(
      "a NATS server's URL has a '?' before its first '@'; write a '?' in a password as %3F, and an '@' in a query as %40",
    );
  if (query >= 0) {
    if (!tls)
      __plainText(
        new URLSearchParams(rest.slice(query)),
        "",
        "tls:// for nats://",
      );
    rest = rest.slice(0, query);
  }
  let user = "";
  let pass = "";
  const at = rest.lastIndexOf("@");
  if (at >= 0) {
    const auth = rest.slice(0, at);
    rest = rest.slice(at + 1);
    const colon = auth.indexOf(":");
    user = unescaped(colon < 0 ? auth : auth.slice(0, colon));
    pass = colon < 0 ? "" : unescaped(auth.slice(colon + 1));
  }
  const colon = rest.lastIndexOf(":");
  const port = colon < 0 ? 4222 : (parseInt(rest.slice(colon + 1)) ?? -1);
  let host = colon < 0 ? rest : rest.slice(0, colon);
  if (host.startsWith("[") && host.endsWith("]"))
    host = host.slice(1, (host.length as i64) - 1);
  if (host.length === 0 || port < 1 || port > 65535)
    throw new TypeError(
      "a NATS server is 'host:port' or 'nats://host:port', not " +
        __shown(text),
    );
  return { host: host, port: port, tls: tls, user: user, pass: pass };
}

// A connection to a NATS server over its text protocol, as nats.js's connect gives it. A task of
// its own reads what the server sends and hands each message to its subscription.
export class NatsConnection {
  private writer: Writer;
  private state: shared<State>;
  private done: Channel<boolean>;

  constructor(writer: Writer, state: shared<State>, done: Channel<boolean>) {
    this.writer = writer;
    this.state = state;
    this.done = done;
  }

  // Publishes data to a subject; it is written to the connection when this returns, and flush()
  // waits for the server to have it.
  async publish(
    this: Ref<this>,
    subject: string,
    data: string | u8[] = "",
    options: PublishOptions = {},
  ): Promise<void> throws NatsError | IoError | AbortError {
    this.open();
    const bytes = payload(data);
    const maxPayload = this.state.maxPayload.load();
    if ((bytes.length as i64) > maxPayload)
      throw new NatsError(
        "the payload is " +
          String(bytes.length as i64) +
          " bytes, past the server's limit of " +
          String(maxPayload),
        "MAX_PAYLOAD_EXCEEDED",
      );
    const reply = options.reply;
    if (reply !== null && reply !== undefined) checked(reply, "reply subject");
    const wire = publishBytes(
      checked(subject, "subject"),
      bytes,
      reply ?? null,
      options.headers ?? null,
    );
    const done = new Channel<string>(1);
    const policy = this.state.reconnect.disconnectedPublish;
    const maxBuf = this.state.reconnect.maxBufferedPublishes;
    const decision = this.state.lifecycle.update((l): string => {
      if (l.closed || l.closing) return "closed";
      if (l.connected) return "connected";
      if (policy === "reject") return "reject";
      if ((l.buffer.length as i64) >= maxBuf) return "full";
      l.buffer.push({ bytes: wire.clone(), done: done.clone() });
      return "buffered";
    });
    if (decision === "connected") {
      await send(this.writer, wire);
      return;
    }
    if (decision === "reject")
      throw new NatsError(
        "cannot publish while the NATS connection is disconnected",
        "DISCONNECTED",
      );
    if (decision === "full")
      throw new NatsError(
        "the NATS publish buffer is full (limit " + String(maxBuf) + ")",
        "BUFFER_FULL",
      );
    if (decision === "closed") {
      this.open();
      throw new NatsError("the connection closed", "CONNECTION_CLOSED");
    }
    const err = await done.receive();
    if (err === null || err.length > 0)
      throw new NatsError(
        err !== null && err.length > 0
          ? err
          : "the connection closed before the buffered publish could be sent",
        "CONNECTION_CLOSED",
      );
  }

  // Subscribes to a subject, wildcards allowed; read its messages with for await over messages().
  async subscribe(
    this: Ref<this>,
    subject: string,
    options: SubscriptionOptions = {},
  ): Promise<Subscription> throws NatsError | IoError | AbortError {
    this.open();
    checked(subject, "subject");
    const sid = this.state.next.add(1) + 1;
    const inbox = new Channel<Msg>(256);
    const max = options.max ?? -1;
    const queue = options.queue;
    const queueName =
      queue === null || queue === undefined
        ? null
        : checked(queue, "queue group");
    const line =
      queueName === null
        ? "SUB " + subject + " " + String(sid) + "\r\n"
        : "SUB " + subject + " " + queueName + " " + String(sid) + "\r\n";
    let text = line;
    if (max > 0) text += "UNSUB " + String(sid) + " " + String(max) + "\r\n";
    const permit = await this.writer.gate.acquire();
    const sub: Sub = {
      sid: sid,
      subject: subject.clone(),
      queue: queueName,
      inbox: inbox.clone(),
      left: max,
    };
    this.state.subs.update((s) => s.push(sub));
    this.open();
    const kept = new Channel<boolean>(1);
    using _hold = new Hold(kept.clone());
    spawn(
      abandoned(
        this.writer.clone(),
        this.state.clone(),
        sid,
        inbox.clone(),
        kept.clone(),
      ),
    );
    await spawn(
      written(this.writer.clone(), new TextEncoder().encode(text), permit),
    );
    kept.trySend(true);
    return new Subscription(
      subject,
      sid,
      inbox,
      this.writer.clone(),
      this.state.clone(),
    );
  }

  // Publishes a request with a reply subject of its own and gives the first response, through one
  // wildcard inbox subscription shared by every request, as nats.js does.
  async request(
    this: Ref<this>,
    subject: string,
    data: string | u8[] = "",
    options: RequestOptions = {},
  ): Promise<Msg> throws NatsError | IoError | AbortError {
    this.open();
    const prefix = this.state.prefix.clone();
    if (this.state.inboxSid.load() === 0) {
      const permit = await this.writer.gate.acquire();
      // Kept only with the turn to write in hand, so its SUB is sure to be sent, and first.
      if (this.state.inboxSid.load() === 0) {
        const sid = this.state.next.add(1) + 1;
        this.state.inboxSid.store(sid);
        await spawn(
          written(
            this.writer.clone(),
            new TextEncoder().encode(
              "SUB " + prefix + ".* " + String(sid) + "\r\n",
            ),
            permit,
          ),
        );
      }
    }
    const token = String(this.state.next.add(1) + 1);
    const answer = new Channel<Msg>(1);
    const p: Pending = { token: token.clone(), answer: answer.clone() };
    this.state.pending.update((ps) => ps.push(p));
    using _pending = new PendingRequest(this.state.clone(), token.clone());
    // The reader may have ended while this waited its turn, and won't look at the list again.
    this.open();
    const timeout = options.timeout ?? 5000;
    spawn(expire(this.state.clone(), token.clone(), timeout));
    const bytes = payload(data);
    await send(
      this.writer,
      publishBytes(
        checked(subject, "subject"),
        bytes,
        prefix + "." + token,
        options.headers ?? null,
      ),
    );
    const got = await answer.receive();
    if (got === null) {
      const failure = this.state.failure.update((f) => f.join(""));
      if (failure.length > 0)
        throw new NatsError(
          "the connection closed: " + failure,
          "CONNECTION_CLOSED",
        );
      throw new NatsError(
        "no response to the request on '" +
          subject +
          "' within " +
          String(timeout) +
          " ms",
        "TIMEOUT",
      );
    }
    if (got.data.length === 0 && got.header("Status") === "503")
      throw new NatsError(
        "no responders are subscribed to '" + subject + "'",
        "503",
      );
    return got;
  }

  // Waits until the server has answered a PING sent after everything written so far.
  async flush(
    this: Ref<this>,
  ): Promise<void> throws NatsError | IoError | AbortError {
    this.open();
    const pong = new Channel<boolean>(1);
    const mine: Waiter = { pong: pong.clone(), ending: [] };
    const permit = await this.writer.gate.acquire();
    this.open();
    await pinged(this.writer, this.state, "PING\r\n", mine, permit);
    const ok = await pong.receive();
    if (ok !== true)
      throw new NatsError(
        "the connection closed before the server answered",
        "CONNECTION_CLOSED",
      );
  }

  // Closes the connection; subscriptions' loops end and pending requests fail.
  async close(this: Ref<this>): Promise<void> throws IoError | AbortError {
    this.state.lifecycle.update((l) => {
      l.closing = true;
    });
    this.state.cancel.abort();
    currentStream(this.writer).shutdown("both");
    await this.done.receive();
  }

  // Resolves once the connection has closed, by close() or by the server; the server's error, or
  // "" when it gave none.
  async closed(this: Ref<this>): Promise<string> {
    await this.done.receive();
    return this.state.failure.update((f) => f.join(""));
  }

  // Returns a JetStream client sharing this connection for publishing and consuming durable streams.
  jetstream(
    this: Ref<this>,
    options: JetStreamOptions = {},
  ): JetStreamClient throws NatsError {
    const prefix = jsPrefix(options);
    const timeout = options.timeout ?? 5000;
    return new JetStreamClient(
      this.writer.clone(),
      this.state.clone(),
      this.done.clone(),
      prefix,
      timeout,
    );
  }

  // Returns a JetStream management client for creating, inspecting, updating, and deleting streams and consumers.
  jetstreamManager(
    this: Ref<this>,
    options: JetStreamOptions = {},
  ): JetStreamManager throws NatsError {
    const prefix = jsPrefix(options);
    const timeout = options.timeout ?? 5000;
    return new JetStreamManager(
      this.writer.clone(),
      this.state.clone(),
      this.done.clone(),
      prefix,
      timeout,
    );
  }

  private open(this: Ref<this>): void throws NatsError {
    const failure = this.state.failure.update((f) => f.join(""));
    if (failure.length > 0)
      throw new NatsError(
        "the connection closed: " + failure,
        "CONNECTION_CLOSED",
      );
  }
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

// Ends a subscription whose subscribe was dropped before it gave it to anyone, as its unread
// messages would fill its queue and stall the reader.
async function abandoned(
  w: Writer,
  state: shared<State>,
  sid: i64,
  inbox: Channel<Msg>,
  kept: Channel<boolean>,
): Promise<void> {
  const held = await kept.receive();
  if (held === true) return;
  unsubscribed(state, sid);
  // The reader may be waiting for room to add one more.
  while (inbox.tryReceive() !== null) {}
  try {
    await send(w, new TextEncoder().encode("UNSUB " + String(sid) + "\r\n"));
  } catch (_e) {}
}

// Takes a subscription out of the list, giving its queue, or null when it is gone already.
function unsubscribed(
  state: Ref<shared<State>>,
  sid: i64,
): Channel<Msg> | null {
  return state.subs.update((s): Channel<Msg> | null => {
    for (let i: usize = 0; i < s.length; i++) {
      if (s[i].sid !== sid) continue;
      const found = s[i].inbox.clone();
      s.splice(i as i64, 1);
      return found;
    }
    return null;
  });
}

// Sends text, which ends in a PING, with the turn to write in hand, so a waiter is only ever
// queued for a PING that goes out, and in the order the PINGs do.
async function pinged(
  w: Ref<Writer>,
  state: Ref<shared<State>>,
  text: string,
  waiter: Waiter,
  permit: Permit,
): Promise<void> throws IoError | AbortError {
  state.pongs.update((ps) => ps.push(waiter));
  // The reader may have ended while this waited its turn, and won't look at the list again.
  if (state.failure.update((f) => f.length) > 0) endPongs(state);
  await spawn(written(w.clone(), new TextEncoder().encode(text), permit));
}

// Ends every wait for a PONG, once no more will come.
function endPongs(state: Ref<shared<State>>): void {
  const pongs = state.pongs.update((ps) => ps.splice(0));
  for (const w of pongs) {
    w.pong.close();
    for (const c of w.ending) c.close();
  }
}

// Closes a request's channel once its time is up, so its receive gives null.
async function expire(
  state: shared<State>,
  token: string,
  ms: i64,
): Promise<void> {
  await sleep(ms);
  const answer = taken(state, token);
  if (answer !== null) answer.close();
}

// Removes a pending request entry if the caller is cancelled or throws before receiving a reply.
class PendingRequest {
  state: shared<State>;
  token: string;
  constructor(state: shared<State>, token: string) {
    this.state = state;
    this.token = token;
  }
  [Symbol.dispose](): void {
    const ch = taken(this.state, this.token);
    if (ch !== null) ch.close();
  }
}

function taken(state: Ref<shared<State>>, token: string): Channel<Msg> | null {
  return state.pending.update((ps): Channel<Msg> | null => {
    for (let i: usize = 0; i < ps.length; i++) {
      if (ps[i].token !== token) continue;
      const found = ps[i].answer.clone();
      const rest = ps.splice(i as i64);
      for (let j: usize = 1; j < rest.length; j++) ps.push(rest[j].clone());
      return found;
    }
    return null;
  });
}

// One subscription: its messages until it is unsubscribed, reaches its max, or the connection
// closes.
export class Subscription {
  subject: string;
  sid: i64;
  private inbox: Channel<Msg>;
  private writer: Writer;
  private state: shared<State>;

  constructor(
    subject: string,
    sid: i64,
    inbox: Channel<Msg>,
    writer: Writer,
    state: shared<State>,
  ) {
    this.subject = subject;
    this.sid = sid;
    this.inbox = inbox;
    this.writer = writer;
    this.state = state;
  }

  async *messages(this: Ref<this>): AsyncGenerator<Msg> {
    for await (const m of this.inbox.clone()) yield m;
  }

  // Stops the subscription; messages the server sent before it had the UNSUB are still read,
  // and the loop over messages() then ends.
  async unsubscribe(
    this: Ref<this>,
  ): Promise<void> throws IoError | AbortError {
    // Out of the list at once, as a caller that stops waiting reads no more, and messages nobody reads
    // would stall the reader.
    const inbox = unsubscribed(this.state, this.sid);
    if (inbox === null) return;
    await spawn(
      stopped(this.writer.clone(), this.state.clone(), this.sid, inbox),
    );
  }
}

// Sends a subscription's UNSUB, and has its queue closed once the server has seen it.
async function stopped(
  w: Writer,
  state: shared<State>,
  sid: i64,
  inbox: Channel<Msg>,
): Promise<void> throws IoError | AbortError {
  const permit = await w.gate.acquire();
  const ending: Waiter = { pong: new Channel<boolean>(1), ending: [inbox] };
  await pinged(
    w,
    state,
    "UNSUB " + String(sid) + "\r\nPING\r\n",
    ending,
    permit,
  );
}

// A URL's user or password with its percent escapes decoded.
function unescaped(text: string): string {
  const bytes = new TextEncoder().encode(text);
  let out: u8[] = [];
  let i: usize = 0;
  while (i < bytes.length) {
    if (bytes[i] === 37 && i + 2 < bytes.length) {
      const n = parseInt(
        new TextDecoder().decode(bytes.slice((i + 1) as i64, (i + 3) as i64)),
        16,
      );
      if (n !== null) {
        out.push(n as u8);
        i += 3;
        continue;
      }
    }
    out.push(bytes[i]);
    i += 1;
  }
  return new TextDecoder().decode(out);
}

// A JSON string literal, for CONNECT's fields.
function quoted(s: string): string {
  return JSON.stringify(s);
}

// Connects to the first server that answers, signs in, and waits for the server to accept the
// CONNECT before giving the connection.
export async function connect(
  options: ConnectionOptions = {},
): Promise<NatsConnection> throws NatsError | TypeError | IoError | AbortError {
  const auth: Auth = {
    user: options.user ?? "",
    pass: options.pass ?? "",
    token: options.token ?? "",
    name: options.name ?? "",
  };
  const given = options.servers ?? "127.0.0.1:4222";
  let list: string[] = [];
  if (typeof given === "string") list.push(given);
  else for (const s of given) list.push(s.clone());
  let servers: Server[] = [];
  for (const s of list) servers.push(server(s));
  if (servers.length === 0)
    throw new TypeError("connect needs at least one NATS server");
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
    auth: auth.clone(),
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
  let last = new IoError("no NATS server answered");
  for (let i: usize = 0; i < servers.length; i++) {
    try {
      return await opened(servers[i], i, rc, handlers);
    } catch (e) {
      if (e instanceof IoError) last = e;
      else throw e;
    }
  }
  throw last;
}

type Auth = { user: string; pass: string; token: string; name: string };
type Dialed = { stream: TcpStream; buffer: ReadBuf; maxPayload: i64 };

async function dialNats(
  s: Ref<Server>,
  auth: Ref<Auth>,
): Promise<Dialed> throws NatsError | IoError | AbortError {
  const stream = await TcpStream.connect(s.host, s.port);
  let buffer: ReadBuf = { bytes: [], at: 0 };
  const first = await line(stream, buffer);
  if (first === null || !first.startsWith("INFO "))
    throw new IoError(
      "the server at " + s.host + ":" + String(s.port) + " doesn't speak NATS",
    );
  let info: Info = {};
  try {
    info = JSON.parse<Info>(first.slice(5));
  } catch (e) {
    throw new IoError("the NATS server's INFO can't be read: " + e.message);
  }
  if (s.tls || info.tls_required === true) {
    // Bytes read before the handshake came in plain text, from anyone on the network's path, and
    // would be taken as the server's messages over TLS.
    if (buffer.bytes.length > buffer.at)
      throw new IoError(
        "the NATS server at " +
          s.host +
          ":" +
          String(s.port) +
          " sent more than its INFO before the TLS handshake, which can't be trusted",
      );
    await __tlsClient(stream, s.host, "", new AbortController().signal);
  }
  let fields =
    '"verbose":false,"pedantic":false,"lang":"fish","version":"1","protocol":1,"headers":true,"no_responders":true';
  const user = s.user.length > 0 ? s.user : auth.user;
  const pass = s.user.length > 0 ? s.pass : auth.pass;
  if (user.length > 0)
    fields += ',"user":' + quoted(user) + ',"pass":' + quoted(pass);
  if (auth.token.length > 0) fields += ',"auth_token":' + quoted(auth.token);
  if (auth.name.length > 0) fields += ',"name":' + quoted(auth.name);
  await stream.write(
    new TextEncoder().encode("CONNECT {" + fields + "}\r\nPING\r\n"),
  );
  while (true) {
    const reply = await line(stream, buffer);
    if (reply === null)
      throw new IoError(
        "the NATS server closed the connection while connecting",
      );
    if (reply === "PONG") break;
    if (reply.startsWith("-ERR")) throw serverError(reply);
  }
  return {
    stream: stream,
    buffer: buffer,
    maxPayload: info.max_payload ?? 1048576,
  };
}

async function opened(
  s: Ref<Server>,
  serverIdx: usize,
  rc: Ref<ReconnectConfig>,
  handlers: Ref<
    ((state: ConnectionState, info: ConnectionStateInfo) => void)[]
  >,
): Promise<NatsConnection> throws NatsError | IoError | AbortError {
  const dialed = await dialNats(s, rc.auth);
  const writer: Writer = shared({
    gate: new Semaphore(1),
    stream: new Lock<TcpStream[]>([dialed.stream.clone()]),
  });
  const subs: Sub[] = [];
  const pending: Pending[] = [];
  const pongs: Waiter[] = [];
  const failures: string[] = [];
  let copiedHandlers: ((
    state: ConnectionState,
    info: ConnectionStateInfo,
  ) => void)[] = [];
  for (const h of handlers) copiedHandlers.push(h.clone());
  const state = shared<State>({
    subs: new Lock(subs),
    pending: new Lock(pending),
    pongs: new Lock(pongs),
    next: new Atomic<i64>(0),
    failure: new Lock(failures),
    prefix: "_INBOX." + crypto.randomUUID().replaceAll("-", ""),
    inboxSid: new Atomic<i64>(0),
    maxPayload: new Atomic<i64>(dialed.maxPayload),
    lifecycle: new Lock<Lifecycle>({
      connected: true,
      closing: false,
      closed: false,
      buffer: [],
    }),
    reconnect: rc.clone(),
    stateHandlers: new Lock(copiedHandlers),
    cancel: new AbortController(),
  });
  notifyState(state, "connected", { server: serverLabel(s) });
  const done = new Channel<boolean>(1);
  spawn(
    reading(
      dialed.stream,
      dialed.buffer,
      serverIdx,
      writer.clone(),
      state.clone(),
      done.clone(),
    ),
  );
  return new NatsConnection(writer, state, done);
}

function serverError(text: string): NatsError {
  let message = text.slice(4).trim();
  if (message.startsWith("'") && message.endsWith("'"))
    message = message.slice(1, (message.length as i64) - 1);
  return new NatsError(
    "the NATS server refused: " + message,
    message.toUpperCase().replaceAll(" ", "_"),
  );
}

type ReadBuf = { bytes: u8[]; at: usize };

function compact(buf: Mut<ReadBuf>): void {
  if (buf.at === buf.bytes.length) {
    buf.bytes = [];
    buf.at = 0;
  } else if (buf.at >= 65536 && buf.at * 2 >= buf.bytes.length) {
    buf.bytes = buf.bytes.slice(buf.at as i64);
    buf.at = 0;
  }
}

// The next CR LF ended line, taken out of the buffer, or null once the server has gone.
async function line(
  stream: Ref<TcpStream>,
  buffer: Mut<ReadBuf>,
): Promise<string | null> throws IoError | AbortError {
  let scan = buffer.at;
  while (true) {
    const n = buffer.bytes.length;
    while (scan + 1 < n) {
      if (buffer.bytes[scan] === 13 && buffer.bytes[scan + 1] === 10) {
        const text = new TextDecoder().decode(
          buffer.bytes.slice(buffer.at as i64, scan as i64),
        );
        buffer.at = scan + 2;
        compact(buffer);
        return text;
      }
      scan += 1;
    }
    const got = await stream.read(65536);
    if (got.length === 0) return null;
    for (const b of got) buffer.bytes.push(b);
  }
}

// The largest message a server may say is coming, far past any max_payload one is run with. The
// max_payload in INFO isn't the limit, as a server reloaded with a larger one may send past it.
const MAX_MESSAGE = 1073741824;

// Exactly n bytes and their CR LF, taken out of the buffer.
async function exactly(
  stream: Ref<TcpStream>,
  buffer: Mut<ReadBuf>,
  n: i64,
): Promise<u8[] | null> throws IoError | AbortError {
  while ((buffer.bytes.length as i64) - (buffer.at as i64) - 2 < n) {
    const got = await stream.read(65536);
    if (got.length === 0) return null;
    for (const b of got) buffer.bytes.push(b);
  }
  const start = buffer.at as i64;
  const out = buffer.bytes.slice(start, start + n);
  buffer.at = (start + n + 2) as usize;
  compact(buffer);
  return out;
}

// A header block's fields; a status line's code, as "NATS/1.0 503", under "Status".
function parseHeaders(block: Ref<u8[]>): Record<string, string> {
  let out: Record<string, string> = {};
  const lines = new TextDecoder().decode(block).split("\r\n");
  for (let i: usize = 0; i < lines.length; i++) {
    const l = lines[i];
    if (i === 0) {
      const parts = l.split(" ");
      if (parts.length > 1 && parts[1].length > 0) {
        out["Status"] = parts[1].clone();
        if (parts.length > 2) {
          out["Description"] = parts.slice(2).join(" ");
        }
      }
      continue;
    }
    const colon = l.indexOf(":");
    if (colon > 0) out[l.slice(0, colon).trim()] = l.slice(colon + 1).trim();
  }
  return out;
}

function replaySubsText(state: Ref<shared<State>>): string {
  let out = "";
  const inboxSid = state.inboxSid.load();
  if (inboxSid !== 0)
    out += "SUB " + state.prefix.clone() + ".* " + String(inboxSid) + "\r\n";
  const snap = state.subs.update((s): Sub[] => {
    let copy: Sub[] = [];
    for (const sub of s) copy.push(sub.clone());
    return copy;
  });
  for (const sub of snap) {
    const q = sub.queue;
    if (q === null) {
      out += "SUB " + sub.subject + " " + String(sub.sid) + "\r\n";
    } else {
      out += "SUB " + sub.subject + " " + q + " " + String(sub.sid) + "\r\n";
    }
    if (sub.left > 0)
      out += "UNSUB " + String(sub.sid) + " " + String(sub.left) + "\r\n";
  }
  return out;
}

async function reading(
  initialStream: TcpStream,
  initialBuffer: ReadBuf,
  initialServerIdx: usize,
  writer: Writer,
  state: shared<State>,
  done: Channel<boolean>,
): Promise<void> {
  let curStream = initialStream;
  let curBuffer = initialBuffer;
  let serverIdx = initialServerIdx;
  let failure = "";
  while (true) {
    failure = "";
    try {
      // A task of its own, so a panic over what the server sent still wakes everyone waiting.
      failure = await spawn(
        dispatch(
          curStream.clone(),
          curBuffer.clone(),
          writer.clone(),
          state.clone(),
        ),
      ).join();
    } catch (e) {
      failure = e.message;
    } finally {
      curStream.shutdown("both");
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
    endPongs(state);
    const prevServer = state.reconnect.servers[serverIdx].clone();
    notifyState(state, "disconnected", {
      server: serverLabel(prevServer),
      error: failure.length > 0 ? failure.clone() : "connection lost",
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
      const target = state.reconnect.servers[serverIdx].clone();
      notifyState(state, "reconnecting", {
        server: serverLabel(target),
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
        const auth = state.reconnect.auth.clone();
        const dialed = await dialNats(target, auth);
        dialedStream = dialed.stream.clone();
        if (state.lifecycle.update((l): boolean => l.closing)) {
          dialed.stream.shutdown("both");
          shouldBreak = true;
        } else {
          let flushErr = "";
          let closedMidRestore = false;
          {
            const _permit = await writer.gate.acquire();
            writer.stream.update((s) => {
              s[0] = dialed.stream.clone();
            });
            state.maxPayload.store(dialed.maxPayload);
            const replay = replaySubsText(state);
            if (replay.length > 0) {
              await dialed.stream.write(new TextEncoder().encode(replay));
            }
            const res = state.lifecycle.update(
              (l): { closing: boolean; queued: BufferedPublish[] } => {
                if (l.closing) return { closing: true, queued: [] };
                l.connected = true;
                return { closing: false, queued: l.buffer.splice(0) };
              },
            );
            if (res.closing) {
              dialed.stream.shutdown("both");
              closedMidRestore = true;
            } else {
              for (const item of res.queued) {
                if (flushErr.length > 0) {
                  item.done.trySend(flushErr.clone());
                  item.done.close();
                  continue;
                }
                try {
                  await dialed.stream.write(item.bytes.clone());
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
                dialed.stream.shutdown("both");
              }
            }
          }
          if (closedMidRestore) {
            shouldBreak = true;
          } else if (flushErr.length > 0) {
            failure = flushErr;
            continue;
          } else {
            curStream = dialed.stream;
            curBuffer.bytes = dialed.buffer.bytes;
            curBuffer.at = dialed.buffer.at;
            reconnected = true;
            notifyState(state, "reconnected", {
              server: serverLabel(target),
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

  const finalReason = failure.length > 0 ? failure : "closed";
  const leftover = state.lifecycle.update((l): BufferedPublish[] => {
    l.connected = false;
    l.closed = true;
    return l.buffer.splice(0);
  });
  for (const item of leftover) {
    item.done.trySend("the connection closed: " + finalReason);
    item.done.close();
  }
  state.failure.update((f) => f.push(finalReason.clone()));
  const subs = state.subs.update((s) => {
    let out: Channel<Msg>[] = [];
    while (s.length > 0) out.push(s.pop()!.inbox);
    return out;
  });
  for (const c of subs) c.close();
  const pending = state.pending.update((ps) => {
    let out: Channel<Msg>[] = [];
    while (ps.length > 0) out.push(ps.pop()!.answer);
    return out;
  });
  for (const a of pending) a.close();
  endPongs(state);
  notifyState(state, "closed", { error: finalReason });
  done.close();
}

// Reads the server's lines until it goes, handing out messages and answering PINGs; the error
// that ended it, or "" when the connection simply closed.
async function dispatch(
  stream: TcpStream,
  start: ReadBuf,
  writer: Writer,
  state: shared<State>,
): Promise<string> throws IoError | AbortError {
  let buffer = start;
  while (true) {
    const l = await line(stream, buffer);
    if (l === null) return "";
    if (l === "PING") {
      await send(writer, new TextEncoder().encode("PONG\r\n"));
      continue;
    }
    if (l === "PONG") {
      const waiter = state.pongs.update((ps): Waiter | null => {
        if (ps.length === 0) return null;
        const rest = ps.splice(1);
        const first = ps.pop()!;
        for (const p of rest) ps.push(p.clone());
        return first;
      });
      if (waiter !== null) {
        for (const c of waiter.ending) c.close();
        waiter.pong.trySend(true);
      }
      continue;
    }
    if (l.startsWith("-ERR")) {
      const e = serverError(l);
      // Only these leave the connection open; every other -ERR is followed by the server closing it.
      if (
        e.code.startsWith("INVALID_SUBJECT") ||
        e.code.startsWith("PERMISSIONS_VIOLATION")
      )
        continue;
      return e.message;
    }
    const headed = l.startsWith("HMSG ");
    if (!headed && !l.startsWith("MSG ")) continue;
    const parts = l.split(" ");
    const sized = headed ? 2 : 1;
    if ((parts.length as i64) < 3 + sized || (parts.length as i64) > 4 + sized)
      return "the server sent a message line this client can't read: " + l;
    const total = parseInt(parts[parts.length - 1]) ?? -1;
    const headerSize = headed ? (parseInt(parts[parts.length - 2]) ?? -1) : 0;
    if (
      total < 0 ||
      total > MAX_MESSAGE ||
      headerSize < 0 ||
      headerSize > total
    )
      return "the server sent a message line this client can't read: " + l;
    const body = await exactly(stream, buffer, total);
    if (body === null) return "";
    const subject = parts[1].clone();
    const sid = parseInt(parts[2]) ?? -1;
    const reply = (parts.length as i64) === 4 + sized ? parts[3].clone() : null;
    const headers = headed ? parseHeaders(body.slice(0, headerSize)) : null;
    const msg = new Msg(
      subject,
      sid,
      reply,
      body.slice(headerSize, total),
      headers,
      writer.clone(),
    );
    if (sid === state.inboxSid.load()) {
      const token = msg.subject.slice((state.prefix.length as i64) + 1);
      const answer = taken(state, token);
      if (answer !== null) answer.trySend(msg);
      continue;
    }
    const to = state.subs.update((s): Delivery | null => {
      for (let i: usize = 0; i < s.length; i++) {
        if (s[i].sid !== sid) continue;
        const found = s[i].inbox.clone();
        if (s[i].left > 0) s[i].left -= 1;
        const last = s[i].left === 0;
        if (last) {
          const rest = s.splice(i as i64);
          for (let j: usize = 1; j < rest.length; j++) s.push(rest[j].clone());
        }
        return { inbox: found, last: last };
      }
      return null;
    });
    if (to === null) continue;
    // Drop messages when a slow subscription's queue is full so it cannot stall the reader,
    // other subscriptions, PING/PONG, or unsubscribe on the same connection.
    to.inbox.trySend(msg);
    // A subscription that reached its max ends after its last message; one unsubscribed ends at
    // its PING's PONG instead.
    if (to.last) to.inbox.close();
  }
}

// JetStream client and management types.

export type JetStreamOptions = {
  apiPrefix?: string;
  domain?: string;
  timeout?: i64;
};

export type JsPublishOptions = {
  msgId?: string;
  expectStream?: string;
  expectLastMsgId?: string;
  expectLastSequence?: i64;
  expectLastSubjectSequence?: i64;
  headers?: Record<string, string>;
  timeout?: i64;
};

export type PubAck = {
  stream: string;
  seq: i64;
  duplicate?: boolean;
  domain?: string;
};

export type JsMsgInfo = {
  stream: string;
  consumer: string;
  delivered: i64;
  streamSeq: i64;
  consumerSeq: i64;
  timestampNanos: i64;
  pending: i64;
  domain?: string;
};

export type JsFetchOptions = {
  maxMessages?: i64;
  expires?: i64;
  noWait?: boolean;
};

export type JsConsumeOptions = {
  maxMessages?: i64;
  batch?: i64;
  expires?: i64;
  noWait?: boolean;
};

export type StreamConfig = {
  name: string;
  description?: string;
  subjects?: string[];
  retention?: string;
  max_consumers?: i64;
  max_msgs?: i64;
  max_bytes?: i64;
  max_age?: i64;
  max_msg_size?: i64;
  storage?: string;
  num_replicas?: i64;
  discard?: string;
  duplicate_window?: i64;
};

export type StreamState = {
  messages: i64;
  bytes: i64;
  first_seq: i64;
  last_seq: i64;
  consumer_count: i64;
};

export type StreamInfo = {
  config: StreamConfig;
  created: string;
  state: StreamState;
};

export type PurgeOptions = {
  filter?: string;
  seq?: i64;
  keep?: i64;
};

export type PurgeResponse = {
  success: boolean;
  purged: i64;
};

export type ConsumerConfig = {
  durable_name?: string;
  name?: string;
  description?: string;
  deliver_policy?: string;
  opt_start_seq?: i64;
  opt_start_time?: string;
  ack_policy?: string;
  ack_wait?: i64;
  max_deliver?: i64;
  filter_subject?: string;
  filter_subjects?: string[];
  replay_policy?: string;
  max_ack_pending?: i64;
  max_waiting?: i64;
  deliver_subject?: string;
  deliver_group?: string;
};

export type SequenceInfo = {
  consumer_seq: i64;
  stream_seq: i64;
};

export type ConsumerInfo = {
  stream_name: string;
  name: string;
  created: string;
  config: ConsumerConfig;
  delivered?: SequenceInfo;
  ack_floor?: SequenceInfo;
  num_ack_pending?: i64;
  num_redelivered?: i64;
  num_waiting?: i64;
  num_pending?: i64;
};

type JsApiError = {
  code?: i64;
  err_code?: i64;
  description?: string;
};

type PubAckWire = {
  stream?: string;
  seq?: i64;
  duplicate?: boolean;
  domain?: string;
  error?: JsApiError;
};

type StreamInfoWire = {
  config?: StreamConfig;
  created?: string;
  state?: StreamState;
  error?: JsApiError;
};

type StreamListWire = {
  total?: i64;
  offset?: i64;
  limit?: i64;
  streams?: StreamInfo[];
  error?: JsApiError;
};

type ConsumerInfoWire = {
  stream_name?: string;
  name?: string;
  created?: string;
  config?: ConsumerConfig;
  delivered?: SequenceInfo;
  ack_floor?: SequenceInfo;
  num_ack_pending?: i64;
  num_redelivered?: i64;
  num_waiting?: i64;
  num_pending?: i64;
  error?: JsApiError;
};

type ConsumerListWire = {
  total?: i64;
  offset?: i64;
  limit?: i64;
  consumers?: ConsumerInfo[];
  error?: JsApiError;
};

type DeleteWire = {
  success?: boolean;
  error?: JsApiError;
};

type PurgeWire = {
  success?: boolean;
  purged?: i64;
  error?: JsApiError;
};

type ConsumerCreateRequest = {
  stream_name: string;
  config: ConsumerConfig;
  action?: string;
};

type PullRequest = {
  batch: i64;
  expires?: i64;
  no_wait?: boolean;
};

type OffsetRequest = {
  offset: i64;
};

// Rejects empty names, whitespace, control characters, wildcards, dots, and path separators
// so stream, consumer, and domain names cannot inject extra subject tokens or protocol lines.
function checkedJsName(name: string, what: string): string throws NatsError {
  if (name.length === 0)
    throw new NatsError(
      "invalid JetStream " + what + " name: must not be empty",
      "BAD_SUBJECT",
    );
  const bytes = new TextEncoder().encode(name);
  for (const b of bytes) {
    if (
      b <= 32 ||
      b === 127 ||
      b === 46 ||
      b === 42 ||
      b === 62 ||
      b === 47 ||
      b === 92
    ) {
      throw new NatsError(
        "invalid JetStream " + what + " name: '" + name + "'",
        "BAD_SUBJECT",
      );
    }
  }
  return name;
}

function checkedHeaderValue(
  value: string,
  what: string,
): string throws NatsError {
  if (value.includes("\r") || value.includes("\n"))
    throw new NatsError(
      "invalid JetStream " + what + ": must not contain CR or LF",
      "BAD_SUBJECT",
    );
  return value;
}

function jsPrefix(options: Ref<JetStreamOptions>): string throws NatsError {
  const apiPrefix = options.apiPrefix;
  if (apiPrefix !== undefined && apiPrefix !== null) {
    if (
      apiPrefix.length === 0 ||
      apiPrefix.startsWith(".") ||
      apiPrefix.endsWith(".") ||
      apiPrefix.includes("..") ||
      apiPrefix.includes("*") ||
      apiPrefix.includes(">")
    ) {
      throw new NatsError(
        "invalid JetStream API prefix: '" + apiPrefix + "'",
        "BAD_SUBJECT",
      );
    }
    return checked(apiPrefix.clone(), "API prefix");
  }
  const domain = options.domain;
  if (domain !== undefined && domain !== null) {
    return "$JS." + checkedJsName(domain.clone(), "domain") + ".API";
  }
  return "$JS.API";
}

function jsApiError(err: Ref<JsApiError>): NatsError {
  const desc = err.description ?? "JetStream API error";
  const codeNum = err.err_code ?? err.code;
  const code = codeNum !== undefined ? String(codeNum) : "JS_ERROR";
  return new NatsError(desc.clone(), code);
}

function parseJsJson<T>(text: string, what: string): T throws NatsError {
  try {
    return JSON.parse<T>(text);
  } catch (e) {
    throw new NatsError(
      "invalid JetStream " + what + " JSON: " + e.message,
      "JS_BAD_RESPONSE",
    );
  }
}

function parseJsInt(token: string, reply: string): i64 throws NatsError {
  const n = parseInt(token);
  if (n === null)
    throw new NatsError(
      "invalid JetStream ACK reply subject: " + reply,
      "JS_BAD_REPLY",
    );
  return n;
}

// Parses $JS.ACK.<stream>.<consumer>.<delivered>.<streamSeq>.<consumerSeq>.<ts>.<pending>
// as well as the domain/account-prefixed form with 11 or 12 tokens.
function parseJsReply(reply: string | null): JsMsgInfo throws NatsError {
  if (reply === null)
    throw new NatsError(
      "JetStream message is missing its ACK reply subject",
      "JS_BAD_REPLY",
    );
  const parts = reply.split(".");
  if (parts.length < 9 || parts[0] !== "$JS" || parts[1] !== "ACK")
    throw new NatsError(
      "invalid JetStream ACK reply subject: " + reply,
      "JS_BAD_REPLY",
    );
  if (parts.length === 9) {
    return {
      stream: parts[2].clone(),
      consumer: parts[3].clone(),
      delivered: parseJsInt(parts[4].clone(), reply),
      streamSeq: parseJsInt(parts[5].clone(), reply),
      consumerSeq: parseJsInt(parts[6].clone(), reply),
      timestampNanos: parseJsInt(parts[7].clone(), reply),
      pending: parseJsInt(parts[8].clone(), reply),
    };
  }
  if (parts.length >= 11) {
    const dom = parts[2];
    return {
      domain: dom === "_" ? undefined : dom.clone(),
      stream: parts[4].clone(),
      consumer: parts[5].clone(),
      delivered: parseJsInt(parts[6].clone(), reply),
      streamSeq: parseJsInt(parts[7].clone(), reply),
      consumerSeq: parseJsInt(parts[8].clone(), reply),
      timestampNanos: parseJsInt(parts[9].clone(), reply),
      pending: parseJsInt(parts[10].clone(), reply),
    };
  }
  throw new NatsError(
    "invalid JetStream ACK reply subject: " + reply,
    "JS_BAD_REPLY",
  );
}

// Closes a fetch subscription's inbox and unsubscribes on the server if the batch deadline elapses.
async function expireSub(
  w: Writer,
  state: shared<State>,
  sid: i64,
  ms: i64,
): Promise<void> {
  await sleep(ms);
  const inbox = unsubscribed(state, sid);
  if (inbox === null) return;
  inbox.close();
  while (inbox.tryReceive() !== null) {}
  try {
    await send(w, new TextEncoder().encode("UNSUB " + String(sid) + "\r\n"));
  } catch (_e) {}
}

// A message delivered from a JetStream consumer, with parsed delivery metadata and ACK controls.
export class JsMsg {
  subject: string;
  reply: string | null;
  data: u8[];
  headers: Record<string, string> | null;
  info: JsMsgInfo;
  private nc: NatsConnection;

  constructor(
    subject: string,
    reply: string | null,
    data: u8[],
    headers: Record<string, string> | null,
    info: JsMsgInfo,
    nc: NatsConnection,
  ) {
    this.subject = subject;
    this.reply = reply;
    this.data = data;
    this.headers = headers;
    this.info = info;
    this.nc = nc;
  }

  string(this: Ref<this>): string {
    return new TextDecoder().decode(this.data);
  }

  header(this: Ref<this>, name: string): string | null {
    if (this.headers === null) return null;
    return this.headers[name] ?? null;
  }

  private ackReply(this: Ref<this>): string throws NatsError {
    const reply = this.reply;
    if (reply === null)
      throw new NatsError(
        "JetStream message has no ACK reply subject",
        "JS_NO_REPLY",
      );
    return reply.clone();
  }

  // Acknowledges the message (+ACK).
  async ack(
    this: Ref<this>,
  ): Promise<void> throws NatsError | IoError | AbortError {
    await this.nc.publish(this.ackReply(), "+ACK");
  }

  // Acknowledges the message and waits for the server to confirm (+ACK via request/reply).
  async ackSync(
    this: Ref<this>,
    timeout: i64 = 5000,
  ): Promise<void> throws NatsError | IoError | AbortError {
    await this.nc.request(this.ackReply(), "+ACK", { timeout: timeout });
  }

  // Negatively acknowledges the message (-NAK), optionally requesting a redelivery delay in ms.
  async nak(
    this: Ref<this>,
    delayMs?: i64,
  ): Promise<void> throws NatsError | IoError | AbortError {
    const reply = this.ackReply();
    if (delayMs !== undefined && delayMs !== null && delayMs > 0) {
      const ns = delayMs * 1000000;
      await this.nc.publish(reply, '-NAK {"delay":' + String(ns) + "}");
      return;
    }
    await this.nc.publish(reply, "-NAK");
  }

  // Signals that processing is still underway and resets the server's ack wait timer (+WPI).
  async inProgress(
    this: Ref<this>,
  ): Promise<void> throws NatsError | IoError | AbortError {
    await this.nc.publish(this.ackReply(), "+WPI");
  }

  // Terminates delivery of this message so it will not be redelivered (+TERM).
  async term(
    this: Ref<this>,
    reason?: string,
  ): Promise<void> throws NatsError | IoError | AbortError {
    const reply = this.ackReply();
    if (reason !== undefined && reason !== null && reason.length > 0) {
      await this.nc.publish(reply, "+TERM " + reason);
      return;
    }
    await this.nc.publish(reply, "+TERM");
  }
}

// JetStream client for publishing with acknowledgements and pulling messages from durable consumers.
export class JetStreamClient {
  private writer: Writer;
  private state: shared<State>;
  private done: Channel<boolean>;
  private prefix: string;
  private timeout: i64;

  constructor(
    writer: Writer,
    state: shared<State>,
    done: Channel<boolean>,
    prefix: string,
    timeout: i64,
  ) {
    this.writer = writer;
    this.state = state;
    this.done = done;
    this.prefix = prefix;
    this.timeout = timeout;
  }

  private conn(this: Ref<this>): NatsConnection {
    return new NatsConnection(
      this.writer.clone(),
      this.state.clone(),
      this.done.clone(),
    );
  }

  // Publishes a message to a JetStream stream and returns the server's PubAck.
  async publish(
    this: Ref<this>,
    subject: string,
    data: string | u8[] = "",
    options: JsPublishOptions = {},
  ): Promise<PubAck> throws NatsError | IoError | AbortError {
    const nc = this.conn();
    let headers: Record<string, string> = {};
    let hasHeaders = false;
    const given = options.headers;
    if (given !== undefined && given !== null) {
      for (const [k, v] of Object.entries(given)) {
        headers[checkedHeaderValue(k, "header key")] = checkedHeaderValue(
          v,
          "header value",
        );
        hasHeaders = true;
      }
    }
    const msgId = options.msgId;
    if (msgId !== undefined && msgId !== null) {
      headers["Nats-Msg-Id"] = checkedHeaderValue(msgId.clone(), "msgId");
      hasHeaders = true;
    }
    const expectStream = options.expectStream;
    if (expectStream !== undefined && expectStream !== null) {
      headers["Nats-Expected-Stream"] = checkedJsName(
        expectStream.clone(),
        "stream",
      );
      hasHeaders = true;
    }
    const expectLastMsgId = options.expectLastMsgId;
    if (expectLastMsgId !== undefined && expectLastMsgId !== null) {
      headers["Nats-Expected-Last-Msg-Id"] = checkedHeaderValue(
        expectLastMsgId.clone(),
        "expectLastMsgId",
      );
      hasHeaders = true;
    }
    const expectLastSequence = options.expectLastSequence;
    if (expectLastSequence !== undefined && expectLastSequence !== null) {
      headers["Nats-Expected-Last-Sequence"] = String(expectLastSequence);
      hasHeaders = true;
    }
    const expectLastSubjectSequence = options.expectLastSubjectSequence;
    if (
      expectLastSubjectSequence !== undefined &&
      expectLastSubjectSequence !== null
    ) {
      headers["Nats-Expected-Last-Subject-Sequence"] = String(
        expectLastSubjectSequence,
      );
      hasHeaders = true;
    }
    const timeout = options.timeout ?? this.timeout;
    const reqOpts: RequestOptions = hasHeaders
      ? { timeout: timeout, headers: headers }
      : { timeout: timeout };
    const reply = await nc.request(subject, data, reqOpts);
    const wire = parseJsJson<PubAckWire>(reply.string(), "PubAck");
    if (wire.error !== undefined && wire.error !== null)
      throw jsApiError(wire.error);
    const stream = wire.stream;
    const seq = wire.seq;
    if (
      stream === undefined ||
      stream === null ||
      seq === undefined ||
      seq === null
    ) {
      throw new NatsError(
        "invalid JetStream PubAck response: missing stream or seq",
        "JS_BAD_RESPONSE",
      );
    }
    return {
      stream: stream.clone(),
      seq: seq,
      duplicate: wire.duplicate,
      domain: wire.domain === undefined ? undefined : wire.domain.clone(),
    };
  }

  // Pulls a batch of up to maxMessages messages from a durable consumer.
  async fetch(
    this: Ref<this>,
    stream: string,
    consumer: string,
    options: JsFetchOptions = {},
  ): Promise<JsMsg[]> throws NatsError | IoError | AbortError {
    const s = checkedJsName(stream, "stream");
    const c = checkedJsName(consumer, "consumer");
    const maxMessages = options.maxMessages ?? 1;
    if (maxMessages < 1)
      throw new NatsError(
        "JetStream fetch maxMessages must be at least 1",
        "JS_INVALID_OPTION",
      );
    const noWait = options.noWait ?? false;
    const expiresMs = options.expires ?? this.timeout;
    const nc = this.conn();
    const token = String(this.state.next.add(1) + 1);
    const inbox = this.state.prefix.clone() + ".JS." + token;
    const sub = await nc.subscribe(inbox.clone());
    const deadlineMs = noWait ? this.timeout : expiresMs + 500;
    spawn(
      expireSub(this.writer.clone(), this.state.clone(), sub.sid, deadlineMs),
    );
    const req: PullRequest = noWait
      ? { batch: maxMessages, no_wait: true }
      : { batch: maxMessages, expires: expiresMs * 1000000 };
    const subject = this.prefix + ".CONSUMER.MSG.NEXT." + s + "." + c;
    let out: JsMsg[] = [];
    try {
      await nc.publish(subject, JSON.stringify(req), { reply: inbox });
      for await (const msg of sub.messages()) {
        const status = msg.header("Status");
        if (msg.reply === null && msg.data.length === 0 && status !== null) {
          if (status === "100") continue;
          if (status === "404" || status === "408") break;
          const desc =
            msg.header("Description") ?? "JetStream status " + status;
          throw new NatsError(desc, status);
        }
        const info = parseJsReply(msg.reply);
        out.push(
          new JsMsg(
            msg.subject,
            msg.reply,
            msg.data,
            msg.headers,
            info,
            this.conn(),
          ),
        );
        if ((out.length as i64) >= maxMessages) break;
      }
    } catch (e) {
      try {
        await sub.unsubscribe();
      } catch (_e) {}
      throw e;
    }
    try {
      await sub.unsubscribe();
    } catch (_e) {}
    return out;
  }

  // Streams messages from a durable pull consumer batch by batch.
  async *consume(
    this: Ref<this>,
    stream: string,
    consumer: string,
    options: JsConsumeOptions = {},
  ): AsyncGenerator<JsMsg> throws NatsError | IoError | AbortError {
    const s = checkedJsName(stream, "stream");
    const c = checkedJsName(consumer, "consumer");
    const maxTotal = options.maxMessages ?? 0;
    const batchSize = options.batch ?? 10;
    if (batchSize < 1)
      throw new NatsError(
        "JetStream consume batch must be at least 1",
        "JS_INVALID_OPTION",
      );
    const expires = options.expires ?? this.timeout;
    const noWait = options.noWait ?? false;
    let yielded: i64 = 0;
    while (true) {
      let want = batchSize;
      if (maxTotal > 0) {
        const left = maxTotal - yielded;
        if (left <= 0) return;
        if (left < want) want = left;
      }
      const msgs = await this.fetch(s.clone(), c.clone(), {
        maxMessages: want,
        expires: expires,
        noWait: noWait,
      });
      if (msgs.length === 0) {
        if (noWait) return;
        continue;
      }
      let batch = msgs;
      batch.reverse();
      while (batch.length > 0) {
        const m = batch.pop()!;
        yielded += 1;
        yield m;
        if (maxTotal > 0 && yielded >= maxTotal) return;
      }
    }
  }
}

// Manages JetStream streams via $JS.API.STREAM.* subjects.
export class StreamManager {
  private writer: Writer;
  private state: shared<State>;
  private done: Channel<boolean>;
  private prefix: string;
  private timeout: i64;

  constructor(
    writer: Writer,
    state: shared<State>,
    done: Channel<boolean>,
    prefix: string,
    timeout: i64,
  ) {
    this.writer = writer;
    this.state = state;
    this.done = done;
    this.prefix = prefix;
    this.timeout = timeout;
  }

  private conn(this: Ref<this>): NatsConnection {
    return new NatsConnection(
      this.writer.clone(),
      this.state.clone(),
      this.done.clone(),
    );
  }

  private async apiRequest(
    this: Ref<this>,
    subject: string,
    body: string = "",
  ): Promise<string> throws NatsError | IoError | AbortError {
    const nc = this.conn();
    const msg = await nc.request(subject, body, { timeout: this.timeout });
    return msg.string();
  }

  private parseStreamInfo(text: string): StreamInfo throws NatsError {
    const wire = parseJsJson<StreamInfoWire>(text, "stream response");
    if (wire.error !== undefined && wire.error !== null)
      throw jsApiError(wire.error);
    if (
      wire.config === undefined ||
      wire.created === undefined ||
      wire.state === undefined
    ) {
      throw new NatsError(
        "invalid JetStream stream info response",
        "JS_BAD_RESPONSE",
      );
    }
    return {
      config: wire.config,
      created: wire.created,
      state: wire.state,
    };
  }

  async add(
    this: Ref<this>,
    config: StreamConfig,
  ): Promise<StreamInfo> throws NatsError | IoError | AbortError {
    const name = checkedJsName(config.name.clone(), "stream");
    const subjects = config.subjects.clone();
    if (subjects !== undefined && subjects !== null) {
      for (const subj of subjects) checked(subj.clone(), "subject");
    }
    const text = await this.apiRequest(
      this.prefix + ".STREAM.CREATE." + name,
      JSON.stringify(config),
    );
    return this.parseStreamInfo(text);
  }

  async info(
    this: Ref<this>,
    name: string,
  ): Promise<StreamInfo> throws NatsError | IoError | AbortError {
    const s = checkedJsName(name, "stream");
    const text = await this.apiRequest(this.prefix + ".STREAM.INFO." + s, "{}");
    return this.parseStreamInfo(text);
  }

  async update(
    this: Ref<this>,
    name: string,
    config: StreamConfig,
  ): Promise<StreamInfo> throws NatsError | IoError | AbortError {
    const s = checkedJsName(name, "stream");
    checkedJsName(config.name.clone(), "stream");
    const subjects = config.subjects.clone();
    if (subjects !== undefined && subjects !== null) {
      for (const subj of subjects) checked(subj.clone(), "subject");
    }
    const text = await this.apiRequest(
      this.prefix + ".STREAM.UPDATE." + s,
      JSON.stringify(config),
    );
    return this.parseStreamInfo(text);
  }

  async delete(
    this: Ref<this>,
    name: string,
  ): Promise<boolean> throws NatsError | IoError | AbortError {
    const s = checkedJsName(name, "stream");
    const text = await this.apiRequest(
      this.prefix + ".STREAM.DELETE." + s,
      "{}",
    );
    const wire = parseJsJson<DeleteWire>(text, "delete response");
    if (wire.error !== undefined && wire.error !== null)
      throw jsApiError(wire.error);
    return wire.success === true;
  }

  async purge(
    this: Ref<this>,
    name: string,
    options: PurgeOptions = {},
  ): Promise<PurgeResponse> throws NatsError | IoError | AbortError {
    const s = checkedJsName(name, "stream");
    const filter = options.filter;
    if (filter !== undefined && filter !== null)
      checked(filter.clone(), "subject");
    const text = await this.apiRequest(
      this.prefix + ".STREAM.PURGE." + s,
      JSON.stringify(options),
    );
    const wire = parseJsJson<PurgeWire>(text, "purge response");
    if (wire.error !== undefined && wire.error !== null)
      throw jsApiError(wire.error);
    return {
      success: wire.success === true,
      purged: wire.purged ?? 0,
    };
  }

  async list(
    this: Ref<this>,
  ): Promise<StreamInfo[]> throws NatsError | IoError | AbortError {
    let out: StreamInfo[] = [];
    let offset: i64 = 0;
    while (true) {
      const req: OffsetRequest = { offset: offset };
      const text = await this.apiRequest(
        this.prefix + ".STREAM.LIST",
        JSON.stringify(req),
      );
      const wire = parseJsJson<StreamListWire>(text, "stream list");
      if (wire.error !== undefined && wire.error !== null)
        throw jsApiError(wire.error);
      const page = wire.streams;
      if (page === undefined || page === null || page.length === 0) break;
      const count = page.length as i64;
      for (const item of page) out.push(item.clone());
      offset += count;
      const total = wire.total ?? offset;
      if (offset >= total) break;
    }
    return out;
  }
}

// Manages JetStream consumers via $JS.API.CONSUMER.* subjects.
export class ConsumerManager {
  private writer: Writer;
  private state: shared<State>;
  private done: Channel<boolean>;
  private prefix: string;
  private timeout: i64;

  constructor(
    writer: Writer,
    state: shared<State>,
    done: Channel<boolean>,
    prefix: string,
    timeout: i64,
  ) {
    this.writer = writer;
    this.state = state;
    this.done = done;
    this.prefix = prefix;
    this.timeout = timeout;
  }

  private conn(this: Ref<this>): NatsConnection {
    return new NatsConnection(
      this.writer.clone(),
      this.state.clone(),
      this.done.clone(),
    );
  }

  private async apiRequest(
    this: Ref<this>,
    subject: string,
    body: string = "",
  ): Promise<string> throws NatsError | IoError | AbortError {
    const nc = this.conn();
    const msg = await nc.request(subject, body, { timeout: this.timeout });
    return msg.string();
  }

  private parseConsumerInfo(text: string): ConsumerInfo throws NatsError {
    const wire = parseJsJson<ConsumerInfoWire>(text, "consumer response");
    if (wire.error !== undefined && wire.error !== null)
      throw jsApiError(wire.error);
    if (
      wire.stream_name === undefined ||
      wire.name === undefined ||
      wire.created === undefined ||
      wire.config === undefined
    ) {
      throw new NatsError(
        "invalid JetStream consumer info response",
        "JS_BAD_RESPONSE",
      );
    }
    return {
      stream_name: wire.stream_name,
      name: wire.name,
      created: wire.created,
      config: wire.config,
      delivered: wire.delivered,
      ack_floor: wire.ack_floor,
      num_ack_pending: wire.num_ack_pending,
      num_redelivered: wire.num_redelivered,
      num_waiting: wire.num_waiting,
      num_pending: wire.num_pending,
    };
  }

  async add(
    this: Ref<this>,
    stream: string,
    config: ConsumerConfig,
  ): Promise<ConsumerInfo> throws NatsError | IoError | AbortError {
    const s = checkedJsName(stream, "stream");
    const durable = config.durable_name ?? config.name ?? "";
    let subject = this.prefix + ".CONSUMER.CREATE." + s;
    if (durable.length > 0) {
      subject += "." + checkedJsName(durable.clone(), "consumer");
    }
    const req: ConsumerCreateRequest = { stream_name: s, config: config };
    const text = await this.apiRequest(subject, JSON.stringify(req));
    return this.parseConsumerInfo(text);
  }

  async info(
    this: Ref<this>,
    stream: string,
    name: string,
  ): Promise<ConsumerInfo> throws NatsError | IoError | AbortError {
    const s = checkedJsName(stream, "stream");
    const c = checkedJsName(name, "consumer");
    const text = await this.apiRequest(
      this.prefix + ".CONSUMER.INFO." + s + "." + c,
      "{}",
    );
    return this.parseConsumerInfo(text);
  }

  async update(
    this: Ref<this>,
    stream: string,
    name: string,
    config: ConsumerConfig,
  ): Promise<ConsumerInfo> throws NatsError | IoError | AbortError {
    const s = checkedJsName(stream, "stream");
    const c = checkedJsName(name, "consumer");
    const req: ConsumerCreateRequest = {
      stream_name: s.clone(),
      config: config,
      action: "update",
    };
    const text = await this.apiRequest(
      this.prefix + ".CONSUMER.CREATE." + s + "." + c,
      JSON.stringify(req),
    );
    return this.parseConsumerInfo(text);
  }

  async delete(
    this: Ref<this>,
    stream: string,
    name: string,
  ): Promise<boolean> throws NatsError | IoError | AbortError {
    const s = checkedJsName(stream, "stream");
    const c = checkedJsName(name, "consumer");
    const text = await this.apiRequest(
      this.prefix + ".CONSUMER.DELETE." + s + "." + c,
      "{}",
    );
    const wire = parseJsJson<DeleteWire>(text, "delete response");
    if (wire.error !== undefined && wire.error !== null)
      throw jsApiError(wire.error);
    return wire.success === true;
  }

  async list(
    this: Ref<this>,
    stream: string,
  ): Promise<ConsumerInfo[]> throws NatsError | IoError | AbortError {
    const s = checkedJsName(stream, "stream");
    let out: ConsumerInfo[] = [];
    let offset: i64 = 0;
    while (true) {
      const req: OffsetRequest = { offset: offset };
      const text = await this.apiRequest(
        this.prefix + ".CONSUMER.LIST." + s,
        JSON.stringify(req),
      );
      const wire = parseJsJson<ConsumerListWire>(text, "consumer list");
      if (wire.error !== undefined && wire.error !== null)
        throw jsApiError(wire.error);
      const page = wire.consumers;
      if (page === undefined || page === null || page.length === 0) break;
      const count = page.length as i64;
      for (const item of page) out.push(item.clone());
      offset += count;
      const total = wire.total ?? offset;
      if (offset >= total) break;
    }
    return out;
  }
}

// JetStream management client exposing stream and consumer administration.
export class JetStreamManager {
  streams: StreamManager;
  consumers: ConsumerManager;

  constructor(
    writer: Writer,
    state: shared<State>,
    done: Channel<boolean>,
    prefix: string,
    timeout: i64,
  ) {
    this.streams = new StreamManager(
      writer.clone(),
      state.clone(),
      done.clone(),
      prefix.clone(),
      timeout,
    );
    this.consumers = new ConsumerManager(writer, state, done, prefix, timeout);
  }
}

// Options for NatsRoomAdapter.
// subject names the NATS subject shared by every copy of the service.
export type NatsRoomAdapterOptions = {
  subject?: string;
};

type __natsRoomState = {
  closed: boolean;
  sub: Subscription | null;
  done: Channel<boolean> | null;
};

// Cross-server WebSocket room adapter over std:nats publish and subscribe.
// Messages sent while the NATS link is down fail without buffering and increment droppedCount.
export class NatsRoomAdapter {
  #conn: NatsConnection;
  #subject: string;
  #shared: shared<{
    state: Lock<__natsRoomState>;
    dropped: Atomic<i64>;
  }>;

  constructor(conn: NatsConnection, options: NatsRoomAdapterOptions = {}) {
    this.#conn = conn;
    this.#subject = options.subject ?? "fish.ws.rooms";
    this.#shared = shared({
      state: new Lock<__natsRoomState>({
        closed: false,
        sub: null,
        done: null,
      }),
      dropped: new Atomic(0),
    });
  }

  get subject(): string {
    return this.#subject.clone();
  }

  get droppedCount(): i64 {
    return this.#shared.dropped.load();
  }

  async publish(
    this: Ref<this>,
    _room: string,
    payload: string,
  ): Promise<null | Error> {
    const sharedState = this.#shared.clone();
    const isClosed = sharedState.state.update((s): boolean => s.closed);
    if (isClosed) {
      sharedState.dropped.add(1);
      return new Error("NatsRoomAdapter is closed");
    }
    const conn = this.#conn.clone();
    const subject = this.#subject.clone();
    try {
      await conn.publish(subject, payload);
      return null;
    } catch (e) {
      sharedState.dropped.add(1);
      return new Error(e.message);
    }
  }

  async subscribe(
    this: Ref<this>,
    inbox: Channel<{ room: string; payload: string }>,
  ): Promise<null | Error> {
    const sharedState = this.#shared.clone();
    const isClosed = sharedState.state.update((s): boolean => s.closed);
    if (isClosed) return new Error("NatsRoomAdapter is closed");
    const conn = this.#conn.clone();
    const subject = this.#subject.clone();
    try {
      const sub = await conn.subscribe(subject);
      const done = new Channel<boolean>(1);
      const kept = sharedState.state.update((s): boolean => {
        if (s.closed) return false;
        s.sub = sub.clone();
        s.done = done.clone();
        return true;
      });
      if (!kept) {
        try {
          await sub.unsubscribe();
        } catch (_e) {}
        done.close();
        return new Error("NatsRoomAdapter is closed");
      }
      spawn(async () => {
        for await (const msg of sub.messages()) {
          inbox.trySend({ room: "", payload: msg.string() });
        }
        done.close();
      });
      return null;
    } catch (e) {
      return new Error(e.message);
    }
  }

  async close(this: Ref<this>): Promise<void> {
    const snap = this.#shared.state.update(
      (
        s,
      ): {
        sub: Subscription | null;
        done: Channel<boolean> | null;
      } => {
        s.closed = true;
        const sub = s.sub !== null ? s.sub!.clone() : null;
        const done = s.done !== null ? s.done!.clone() : null;
        s.sub = null;
        s.done = null;
        return { sub: sub, done: done };
      },
    );
    if (snap.sub !== null) {
      try {
        await snap.sub!.unsubscribe();
      } catch (_e) {}
    }
    if (snap.done !== null) {
      await snap.done!.receive();
    }
  }
}

export function natsRoomAdapter(
  conn: NatsConnection,
  options: NatsRoomAdapterOptions = {},
): NatsRoomAdapter {
  return new NatsRoomAdapter(conn, options);
}
