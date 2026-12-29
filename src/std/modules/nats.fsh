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

// servers are "host:port", "nats://[user:pass@]host:port" or "tls://host:port", tried in order;
// user and pass, or token, sign in when the URL doesn't.
export type ConnectionOptions = {
  servers?: string | string[];
  user?: string;
  pass?: string;
  token?: string;
  name?: string;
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

type Writer = shared<{ gate: Semaphore; stream: TcpStream }>;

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
  using whole = new Whole(w.stream.clone());
  try {
    await w.stream.write(bytes);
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

type Sub = { sid: i64; inbox: Channel<Msg>; left: i64 };
type Delivery = { inbox: Channel<Msg>; last: boolean };
// A request waiting for its answer. Whoever takes it out of the pending list, the reader with an
// answer or the timer, is the one to send on or close its channel, so neither meets a closed one.
type Pending = { token: string; answer: Channel<Msg> };
// A PING waiting for its PONG, and the subscriptions to end once it comes: the reader is their
// only sender, and the server sends nothing for them past the UNSUB the PING follows.
type Waiter = { pong: Channel<boolean>; ending: Channel<Msg>[] };
type State = {
  subs: Lock<Sub[]>;
  pending: Lock<Pending[]>;
  pongs: Lock<Waiter[]>;
  next: Atomic<i64>;
  failure: Lock<string[]>;
  prefix: string;
  inboxSid: Atomic<i64>;
  maxPayload: i64;
};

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
    if ((bytes.length as i64) > this.state.maxPayload)
      throw new NatsError(
        "the payload is " +
          String(bytes.length as i64) +
          " bytes, past the server's limit of " +
          String(this.state.maxPayload),
        "MAX_PAYLOAD_EXCEEDED",
      );
    const reply = options.reply;
    if (reply !== null && reply !== undefined) checked(reply, "reply subject");
    await send(
      this.writer,
      publishBytes(
        checked(subject, "subject"),
        bytes,
        reply ?? null,
        options.headers ?? null,
      ),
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
    const line =
      queue === null || queue === undefined
        ? "SUB " + subject + " " + String(sid) + "\r\n"
        : "SUB " +
          subject +
          " " +
          checked(queue, "queue group") +
          " " +
          String(sid) +
          "\r\n";
    let text = line;
    if (max > 0) text += "UNSUB " + String(sid) + " " + String(max) + "\r\n";
    const permit = await this.writer.gate.acquire();
    const sub: Sub = { sid: sid, inbox: inbox.clone(), left: max };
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
    this.writer.stream.shutdown("both");
    await this.done.receive();
  }

  // Resolves once the connection has closed, by close() or by the server; the server's error, or
  // "" when it gave none.
  async closed(this: Ref<this>): Promise<string> {
    await this.done.receive();
    return this.state.failure.update((f) => f.join(""));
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
  let last = new IoError("no NATS server answered");
  for (const s of servers) {
    try {
      return await opened(s, auth);
    } catch (e) {
      if (e instanceof IoError) last = e;
      else throw e;
    }
  }
  throw last;
}

type Auth = { user: string; pass: string; token: string; name: string };

async function opened(
  s: Ref<Server>,
  auth: Ref<Auth>,
): Promise<NatsConnection> throws NatsError | IoError | AbortError {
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
  const writer: Writer = shared({
    gate: new Semaphore(1),
    stream: stream.clone(),
  });
  const subs: Sub[] = [];
  const pending: Pending[] = [];
  const pongs: Waiter[] = [];
  const failures: string[] = [];
  const state = shared<State>({
    subs: new Lock(subs),
    pending: new Lock(pending),
    pongs: new Lock(pongs),
    next: new Atomic<i64>(0),
    failure: new Lock(failures),
    prefix: "_INBOX." + crypto.randomUUID().replaceAll("-", ""),
    inboxSid: new Atomic<i64>(0),
    maxPayload: info.max_payload ?? 1048576,
  });
  const done = new Channel<boolean>(1);
  spawn(reading(stream, buffer, writer.clone(), state.clone(), done.clone()));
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
      if (parts.length > 1 && parts[1].length > 0)
        out["Status"] = parts[1].clone();
      continue;
    }
    const colon = l.indexOf(":");
    if (colon > 0) out[l.slice(0, colon).trim()] = l.slice(colon + 1).trim();
  }
  return out;
}

async function reading(
  stream: TcpStream,
  buffer: ReadBuf,
  writer: Writer,
  state: shared<State>,
  done: Channel<boolean>,
): Promise<void> {
  let failure = "";
  try {
    // A task of its own, so a panic over what the server sent still wakes everyone waiting.
    failure = await spawn(
      dispatch(stream.clone(), buffer, writer, state.clone()),
    ).join();
  } catch (e) {
    failure = e.message;
  } finally {
    stream.shutdown("both");
  }
  state.failure.update((f) => f.push(failure.length > 0 ? failure : "closed"));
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
        await waiter.pong.send(true);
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
      if (answer !== null) await answer.send(msg);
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
    // ponytail: a full subscription stalls the reader, and with it every other subscription; a
    // per-subscription limit that drops and reports would keep the others going.
    await to.inbox.send(msg);
    // A subscription that reached its max ends after its last message; one unsubscribed ends at
    // its PING's PONG instead.
    if (to.last) to.inbox.close();
  }
}
