import { sha1 } from "crypto";

declare function fsh_rt_random_fill(at: MutPtr<u8>, count: usize): void;

// A reply as the server gives it: a status or bulk string, an integer, an array, or nil.
export type RedisReply = null | string | i64 | RedisReply[];

// One command's outcome inside a pipeline batch: either a value reply or a server error reply.
export type PipelineReply =
  { ok: true; value: RedisReply } | { ok: false; error: RedisError };

// An error reply from the server, as "WRONGTYPE Operation against a key ...": its message, and its
// first word as the code.
export class RedisError extends Error {
  code: string;
  constructor(message: string) {
    super(message);
    this.name = "RedisError";
    const space = message.indexOf(" ");
    this.code = space < 0 ? message : message.slice(0, space);
  }
}

// url is redis://[user:password@]host[:port][/database], or rediss:// over TLS; poolSize is how
// many connections the client keeps at most.
export type RedisClientOptions = { url?: string; poolSize?: i64 };
// SET's options: a lifetime in seconds or milliseconds, and setting only when the key is missing
// or only when it is there.
export type SetOptions = { EX?: i64; PX?: i64; NX?: boolean; XX?: boolean };
// A message published to a channel the subscriber listens on.
export type RedisMessage = { channel: string; message: string };
// Options for RedisClient.subscribe: an AbortSignal ends the subscription and closes its socket.
export type RedisSubscribeOptions = { signal?: AbortSignal };
// A sorted set member paired with its score.
export type ZMember = { score: f64; value: string };
// ZADD's options: add-only, update-only, score-comparison bounds, and counting changed scores.
export type ZAddOptions = {
  NX?: boolean;
  XX?: boolean;
  GT?: boolean;
  LT?: boolean;
  CH?: boolean;
};
// ZRANGE's options: reverse order, range mode (SCORE or LEX), and pagination limit.
export type ZRangeOptions = {
  REV?: boolean;
  BY?: "SCORE" | "LEX";
  LIMIT?: { offset: i64; count: i64 };
};
// ZRANGEBYSCORE's options: pagination limit.
export type ZRangeByScoreOptions = {
  LIMIT?: { offset: i64; count: i64 };
};
// One entry in a Redis stream: its ID and field-value map.
export type XStreamEntry = {
  id: string;
  message: Record<string, string>;
};
// A stream key and starting ID passed to XREAD or XREADGROUP.
export type XReadStream = {
  key: string;
  id: string;
};
// One stream's entries returned by XREAD or XREADGROUP.
export type XReadReply = {
  name: string;
  messages: XStreamEntry[];
};
export type XTrimStrategy = "MAXLEN" | "MINID";
export type XTrimModifier = "=" | "~";
// Trimming configuration for XADD.
export type XAddTrimOptions = {
  strategy?: XTrimStrategy;
  strategyModifier?: XTrimModifier;
  threshold: i64 | string;
  limit?: i64;
};
// XADD's options: skip creating missing streams, or trim while appending.
export type XAddOptions = {
  NOMKSTREAM?: boolean;
  TRIM?: XAddTrimOptions;
  MAXLEN?: i64;
};
// XRANGE and XREVRANGE's options.
export type XRangeOptions = {
  COUNT?: i64;
};
// XREAD's options: entry cap and optional blocking timeout in milliseconds.
export type XReadOptions = {
  COUNT?: i64;
  BLOCK?: i64;
};
// XTRIM's options: exact/approximate modifier and entry deletion cap.
export type XTrimOptions = {
  strategyModifier?: XTrimModifier;
  LIMIT?: i64;
};
// XGROUP CREATE's options.
export type XGroupCreateOptions = {
  MKSTREAM?: boolean;
};
// XREADGROUP's options: entry cap, optional blocking timeout in milliseconds, and NOACK.
export type XReadGroupOptions = {
  COUNT?: i64;
  BLOCK?: i64;
  NOACK?: boolean;
};
// One consumer's pending-entry count from XPENDING.
export type XPendingConsumer = {
  name: string;
  deliveriesCounter: i64;
};
// Summary reply from XPENDING key group.
export type XPendingReply = {
  pending: i64;
  firstId: string | null;
  lastId: string | null;
  consumers: XPendingConsumer[];
};
// XCLAIM's options.
export type XClaimOptions = {
  IDLE?: i64;
  TIME?: i64;
  RETRYCOUNT?: i64;
  FORCE?: boolean;
};

type Config = {
  host: string;
  port: i64;
  user: string;
  password: string;
  database: i64;
  tls: boolean;
  max: i64;
};

// One connection, holding what it read past the last reply.
class Conn {
  stream: TcpStream;
  buffer: u8[] = [];
  at: usize = 0;

  constructor(stream: TcpStream) {
    this.stream = stream;
  }

  // A connection to the server, signed in and on its database.
  static async open(
    c: Ref<Config>,
  ): Promise<Conn> throws RedisError | IoError | AbortError {
    const stream = await TcpStream.connect(c.host, c.port);
    if (c.tls)
      await __tlsClient(stream, c.host, "", new AbortController().signal);
    let conn = new Conn(stream);
    if (c.password.length > 0) {
      const auth: string[] =
        c.user.length > 0 ? ["AUTH", c.user, c.password] : ["AUTH", c.password];
      await conn.call(auth);
    }
    if (c.database !== 0) {
      const select: string[] = ["SELECT", String(c.database)];
      await conn.call(select);
    }
    return conn;
  }

  // Sends a command and reads its reply, an error reply thrown.
  async call(
    this: Mut<this>,
    args: Ref<string[]>,
  ): Promise<RedisReply> throws RedisError | IoError | AbortError {
    await this.stream.write(encode(args));
    const reply = await this.reply();
    if (reply instanceof RedisError) throw reply;
    return reply;
  }

  // Compacts the read buffer once enough consumed bytes have accumulated.
  compact(this: Mut<this>): void {
    if (this.at === this.buffer.length) {
      this.buffer = [];
      this.at = 0;
    } else if (this.at >= 65536 && this.at * 2 >= this.buffer.length) {
      this.buffer = this.buffer.slice(this.at as i64);
      this.at = 0;
    }
  }

  // Reads another chunk from the server, throwing when the connection ends early.
  async fill(
    this: Mut<this>,
    signal: AbortSignal | null = null,
  ): Promise<void> throws IoError | AbortError {
    let got: u8[];
    if (signal !== null) {
      got = await this.stream.read(65536, signal.clone());
    } else {
      got = await this.stream.read(65536);
    }
    if (got.length === 0)
      throw new IoError("the Redis server closed the connection");
    for (const b of got) this.buffer.push(b);
  }

  // The next reply, an error reply given rather than thrown, parsed incrementally across reads.
  async reply(
    this: Mut<this>,
    signal: AbortSignal | null = null,
  ): Promise<RedisReply | RedisError> throws IoError | AbortError {
    let stack: Frame[] = [];
    while (true) {
      let scan = this.at as i64;
      let end: i64 = -1;
      while (true) {
        end = lineEnd(this.buffer, scan);
        if (end >= 0) break;
        const n = this.buffer.length as i64;
        scan = n > (this.at as i64) ? n - 1 : (this.at as i64);
        await this.fill(signal !== null ? signal.clone() : null);
      }
      const pos = this.at as i64;
      const kind = this.buffer[pos as usize];
      const line = new TextDecoder().decode(this.buffer.slice(pos + 1, end));
      const next = end + 2;
      let value: RedisReply | RedisError = null;
      if (kind === 43) {
        this.at = next as usize;
        value = line;
      } else if (kind === 45) {
        this.at = next as usize;
        value = new RedisError(line);
      } else if (kind === 58) {
        this.at = next as usize;
        value = parseInt(line) ?? 0;
      } else if (kind === 36) {
        const n = parseInt(line) ?? -1;
        if (n > MAX_LENGTH)
          throw new IoError(
            "the Redis server sent a reply of length " +
              line +
              ", over the 1 GiB limit",
          );
        if (n < 0) {
          this.at = next as usize;
          value = null;
        } else {
          this.at = next as usize;
          this.compact();
          while ((this.buffer.length as i64) - (this.at as i64) - 2 < n)
            await this.fill(signal !== null ? signal.clone() : null);
          const start = this.at as i64;
          value = new TextDecoder().decode(this.buffer.slice(start, start + n));
          this.at = (start + n + 2) as usize;
        }
      } else if (kind === 42) {
        const n = parseInt(line) ?? -1;
        if (n > MAX_LENGTH)
          throw new IoError(
            "the Redis server sent a reply of length " +
              line +
              ", over the 1 GiB limit",
          );
        if ((stack.length as i64) >= MAX_DEPTH)
          throw new IoError(
            "the Redis server sent a reply nesting over " +
              String(MAX_DEPTH) +
              " deep",
          );
        this.at = next as usize;
        if (n < 0) {
          value = null;
        } else if (n === 0) {
          const empty: RedisReply[] = [];
          value = empty;
        } else {
          stack.push({ remaining: n, items: [], failed: null });
          this.compact();
          continue;
        }
      } else {
        this.at = next as usize;
        throw new IoError(
          "the Redis server sent a reply this client can't read, starting with byte " +
            String(kind as i64),
        );
      }
      this.compact();
      if (stack.length === 0) return value;
      while (true) {
        const top = stack.length - 1;
        if (value instanceof RedisError) stack[top].failed = value;
        else stack[top].items.push(value);
        stack[top].remaining -= 1;
        if (stack[top].remaining > 0) break;
        const done = stack.pop()!;
        const failed = done.failed;
        const completed: RedisReply | RedisError =
          failed !== null ? failed : done.items;
        if (stack.length === 0) return completed;
        value = completed;
      }
    }
  }
}

// Appends one command as RESP sends it (an array of bulk strings) into out.
function encodeInto(out: Mut<u8[]>, args: Ref<string[]>): void {
  for (const b of new TextEncoder().encode(
    "*" + String(args.length as i64) + "\r\n",
  ))
    out.push(b);
  for (const arg of args) {
    const bytes = new TextEncoder().encode(arg);
    for (const b of new TextEncoder().encode(
      "$" + String(bytes.length as i64) + "\r\n",
    ))
      out.push(b);
    for (const b of bytes) out.push(b);
    out.push(13);
    out.push(10);
  }
}

// A command as RESP sends it: an array of bulk strings.
function encode(args: Ref<string[]>): u8[] {
  let out: u8[] = [];
  encodeInto(out, args);
  return out;
}

// Serializes many commands into one contiguous RESP byte buffer for a single write.
function encodeBatch(commands: Ref<string[][]>): u8[] {
  let out: u8[] = [];
  for (const cmd of commands) encodeInto(out, cmd);
  return out;
}

type Frame = {
  remaining: i64;
  items: RedisReply[];
  failed: RedisError | null;
};

// Where the line starting at an index ends, at its CR, or -1 when its CR LF hasn't come yet.
function lineEnd(b: Ref<u8[]>, at: i64): i64 {
  for (let i = at; i + 1 < (b.length as i64); i++)
    if (b[i as usize] === 13 && b[(i + 1) as usize] === 10) return i;
  return -1;
}

// The largest string, or number of items in an array, a server may say is coming: twice the
// longest string Redis stores unless configured otherwise.
const MAX_LENGTH = 1073741824;

// Arrays nest no deeper than this, so a server can't run the client out of stack.
const MAX_DEPTH = 512;

// A redis:// or rediss:// URL as what to connect to.
function config(url: string, max: i64): Config throws TypeError {
  let u = new URL("redis://localhost");
  try {
    u = new URL(url);
  } catch (e) {
    // The URL itself isn't repeated, as it may hold a password.
    throw new TypeError("the Redis URL can't be read as a URL: " + e.message);
  }
  if (u.protocol !== "redis:" && u.protocol !== "rediss:")
    throw new TypeError(
      "a Redis URL starts with redis:// or rediss://, not " + u.protocol,
    );
  if (u.protocol === "redis:")
    __plainText(u.searchParams, "", "rediss:// for redis://");
  const port = u.port.length === 0 ? 6379 : (parseInt(u.port) ?? 6379);
  const path = u.pathname.startsWith("/") ? u.pathname.slice(1) : u.pathname;
  const database = path.length === 0 ? 0 : (parseInt(path) ?? -1);
  if (database < 0)
    throw new TypeError(
      "a Redis URL's path is the database's number, not " + __shown(path),
    );
  if (max < 1)
    throw new TypeError(
      "poolSize is a whole number of at least 1, not " + String(max),
    );
  const host = u.hostname.startsWith("[")
    ? u.hostname.slice(1, (u.hostname.length as i64) - 1)
    : u.hostname;
  return {
    host: host.length === 0 ? "localhost" : host,
    port: port,
    user: unescaped(u.username),
    password: unescaped(u.password),
    database: database,
    tls: u.protocol === "rediss:",
    max: max,
  };
}

type Shared = { gate: Semaphore; idle: Lock<Conn[]> };

// A client of one server, as node-redis's createClient gives: commands run on a pool of
// connections, at most poolSize, each running one command at a time; a connection that breaks is
// dropped and the next command opens another. Clones share the pool.
export class RedisClient {
  private config: Config;
  private state: shared<Shared>;

  constructor(config: Config) {
    const idle: Conn[] = [];
    this.state = shared<Shared>({
      gate: new Semaphore(config.max),
      idle: new Lock<Conn[]>(idle),
    });
    this.config = config;
  }

  // Opens a connection now, so a wrong address or password fails here rather than at the first command.
  async connect(
    this: Ref<this>,
  ): Promise<void> throws RedisError | IoError | AbortError {
    const conn = await Conn.open(this.config);
    this.state.idle.update((cs) => cs.push(conn));
  }

  // Any command, as its words, and the reply the server gives.
  async sendCommand(
    this: Ref<this>,
    args: string[],
  ): Promise<RedisReply> throws RedisError | IoError | AbortError {
    const cmd = args.length > 0 ? args[0].clone() : "";
    let traced = __traceCommand("redis", cmd);
    try {
      const state = this.state.clone();
      const _permit = await state.gate.acquire();
      const idle = state.idle.update((cs) => cs.pop());
      let conn: Conn;
      if (idle === null) conn = await Conn.open(this.config);
      else conn = idle;
      await conn.stream.write(encode(args));
      const reply = await conn.reply();
      // The server answered, so the connection is whole and goes back to the pool.
      state.idle.update((cs) => cs.push(conn));
      if (reply instanceof RedisError) throw reply;
      __traceDone(traced, null);
      return reply;
    } catch (e) {
      __traceDone(traced, e.message);
      throw e;
    }
  }

  async ping(
    this: Ref<this>,
  ): Promise<string> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["PING"]);
    return asText(reply);
  }

  // The string at a key, or null when there is none.
  async get(
    this: Ref<this>,
    key: string,
  ): Promise<string | null> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["GET", key]);
    if (reply === null) return null;
    return asText(reply);
  }

  // "OK", or null when NX or XX kept it from setting.
  async set(
    this: Ref<this>,
    key: string,
    value: string,
    options: SetOptions = {},
  ): Promise<string | null> throws RedisError | IoError | AbortError {
    let args: string[] = ["SET", key, value];
    const ex = options.EX;
    if (ex !== null) {
      args.push("EX");
      args.push(String(ex));
    }
    const px = options.PX;
    if (px !== null) {
      args.push("PX");
      args.push(String(px));
    }
    if (options.NX === true) args.push("NX");
    if (options.XX === true) args.push("XX");
    const reply = await this.sendCommand(args);
    if (reply === null) return null;
    return asText(reply);
  }

  // Values for multiple keys, null for any key that does not exist.
  async mGet(
    this: Ref<this>,
    keys: string[],
  ): Promise<(string | null)[]> throws RedisError | IoError | AbortError {
    if (keys.length === 0) return [];
    let args: string[] = ["MGET"];
    for (const k of keys) args.push(k);
    const reply = await this.sendCommand(args);
    return asOptionalStringArray(reply);
  }

  // Sets multiple key-value pairs atomically.
  async mSet(
    this: Ref<this>,
    entries: Record<string, string>,
  ): Promise<string> throws RedisError | IoError | AbortError {
    let args: string[] = ["MSET"];
    for (const [k, v] of Object.entries(entries)) {
      args.push(k);
      args.push(v);
    }
    if (args.length === 1) return "OK";
    const reply = await this.sendCommand(args);
    return asText(reply);
  }

  async incr(
    this: Ref<this>,
    key: string,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["INCR", key]);
    return asInteger(reply);
  }

  async incrBy(
    this: Ref<this>,
    key: string,
    by: i64,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["INCRBY", key, String(by)]);
    return asInteger(reply);
  }

  async decr(
    this: Ref<this>,
    key: string,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["DECR", key]);
    return asInteger(reply);
  }

  // How many of the keys there were to delete.
  async del(
    this: Ref<this>,
    keys: string | string[],
  ): Promise<i64> throws RedisError | IoError | AbortError {
    let args: string[] = ["DEL"];
    if (typeof keys === "string") args.push(keys);
    else for (const k of keys) args.push(k);
    const reply = await this.sendCommand(args);
    return asInteger(reply);
  }

  async exists(
    this: Ref<this>,
    key: string,
  ): Promise<boolean> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["EXISTS", key]);
    return asInteger(reply) === 1;
  }

  // Whether the key was there to be given a lifetime of seconds.
  async expire(
    this: Ref<this>,
    key: string,
    seconds: i64,
  ): Promise<boolean> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["EXPIRE", key, String(seconds)]);
    return asInteger(reply) === 1;
  }

  // Whether the key was there to be given a lifetime of milliseconds.
  async pExpire(
    this: Ref<this>,
    key: string,
    milliseconds: i64,
  ): Promise<boolean> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand([
      "PEXPIRE",
      key,
      String(milliseconds),
    ]);
    return asInteger(reply) === 1;
  }

  // Seconds the key has left, -1 when it has no lifetime and -2 when it isn't there.
  async ttl(
    this: Ref<this>,
    key: string,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["TTL", key]);
    return asInteger(reply);
  }

  // Milliseconds the key has left, -1 when it has no lifetime and -2 when it isn't there.
  async pTtl(
    this: Ref<this>,
    key: string,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["PTTL", key]);
    return asInteger(reply);
  }

  // Scripts

  // Runs a Lua script directly via EVAL.
  async eval(
    this: Ref<this>,
    script: string,
    keys: string[] = [],
    args: string[] = [],
  ): Promise<RedisReply> throws RedisError | IoError | AbortError {
    return await this.sendCommand(buildEvalArgs("EVAL", script, keys, args));
  }

  // Runs a cached Lua script by its SHA-1 hex digest via EVALSHA.
  async evalSha(
    this: Ref<this>,
    sha: string,
    keys: string[] = [],
    args: string[] = [],
  ): Promise<RedisReply> throws RedisError | IoError | AbortError {
    return await this.sendCommand(buildEvalArgs("EVALSHA", sha, keys, args));
  }

  // Loads a Lua script into the server's script cache and returns its SHA-1 hex digest.
  async scriptLoad(
    this: Ref<this>,
    script: string,
  ): Promise<string> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["SCRIPT", "LOAD", script]);
    return asText(reply);
  }

  // Runs a Lua script by its SHA-1 digest via EVALSHA on one pooled connection, falling back
  // to EVAL on that same connection if the server replies NOSCRIPT.
  async evalScript(
    this: Ref<this>,
    script: string,
    keys: string[] = [],
    args: string[] = [],
  ): Promise<RedisReply> throws RedisError | IoError | AbortError {
    const sha = scriptSha1(script.clone());
    return await this.evalScriptWithSha(script, sha, keys, args);
  }

  // Internal helper shared with RedisScript to avoid recomputing SHA-1 on every call.
  async evalScriptWithSha(
    this: Ref<this>,
    script: string,
    sha: string,
    keys: string[] = [],
    args: string[] = [],
  ): Promise<RedisReply> throws RedisError | IoError | AbortError {
    let traced = __traceCommand("redis", "EVALSHA");
    try {
      const state = this.state.clone();
      const _permit = await state.gate.acquire();
      const idle = state.idle.update((cs) => cs.pop());
      let conn: Conn;
      if (idle === null) conn = await Conn.open(this.config);
      else conn = idle;
      const shaCmd = buildEvalArgs("EVALSHA", sha, keys.clone(), args.clone());
      await conn.stream.write(encode(shaCmd));
      let reply = await conn.reply();
      if (reply instanceof RedisError && reply.code === "NOSCRIPT") {
        const evalCmd = buildEvalArgs("EVAL", script, keys, args);
        await conn.stream.write(encode(evalCmd));
        reply = await conn.reply();
      }
      state.idle.update((cs) => cs.push(conn));
      if (reply instanceof RedisError) throw reply;
      __traceDone(traced, null);
      return reply;
    } catch (e) {
      __traceDone(traced, e.message);
      throw e;
    }
  }

  // Pipelines, transactions, and optimistic locking

  // Starts a pipeline batch that sends all queued commands in one write on one pooled connection.
  pipeline(this: Ref<this>): RedisPipeline {
    return new RedisPipeline(this.config.clone(), this.state.clone());
  }

  // Starts a MULTI/EXEC transaction batch executed atomically on one pooled connection.
  multi(this: Ref<this>): RedisMulti {
    return new RedisMulti({
      kind: "pool",
      config: this.config.clone(),
      state: this.state.clone(),
    });
  }

  // Pins one pooled connection, issues WATCH on keys, runs fn with a session bound to that
  // connection, and always issues UNWATCH before returning the connection to the pool (or
  // discards it on I/O or cleanup failure so stale WATCH state never leaks).
  async watch<T, E = never>(
    this: Ref<this>,
    keys: string | string[],
    fn: (
      tx: RedisWatchSession,
    ) => Promise<T> throws E | RedisError | IoError | AbortError,
  ): Promise<T> throws E | RedisError | IoError | AbortError | TypeError {
    return await withWatch<T, E>(this, keys, fn);
  }

  // Internal pool handle used by withWatch.
  poolParts(this: Ref<this>): { config: Config; state: shared<Shared> } {
    return { config: this.config.clone(), state: this.state.clone() };
  }

  // How many subscribers got the message.
  async publish(
    this: Ref<this>,
    channel: string,
    message: string,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["PUBLISH", channel, message]);
    return asInteger(reply);
  }

  // The messages published to the channels, on a connection of their own that stays subscribed
  // until the loop over them ends or options.signal aborts.
  async *subscribe(
    this: Ref<this>,
    channels: string | string[],
    options: RedisSubscribeOptions = {},
  ): AsyncGenerator<RedisMessage> throws RedisError | IoError | AbortError {
    const signal = options.signal ?? null;
    if (signal !== null && signal.aborted) return;
    let conn = await Conn.open(this.config);
    let args: string[] = ["SUBSCRIBE"];
    if (typeof channels === "string") args.push(channels);
    else for (const c of channels) args.push(c);
    await conn.stream.write(encode(args));
    while (true) {
      if (signal !== null && signal.aborted) break;
      let reply: RedisReply | RedisError = null;
      try {
        reply = await conn.reply(signal !== null ? signal.clone() : null);
      } catch (e) {
        if (e instanceof AbortError && signal !== null && signal.aborted) break;
        throw e;
      }
      if (reply instanceof RedisError) throw reply;
      if (!Array.isArray(reply) || reply.length !== 3) continue;
      const kind = reply[0].clone();
      const channel = reply[1].clone();
      const message = reply[2].clone();
      if (
        kind === "message" &&
        typeof channel === "string" &&
        typeof message === "string"
      )
        yield { channel: channel, message: message };
    }
  }

  // Sends a single blocking command on a dedicated connection outside the pool so it never holds
  // a pooled permit. The connection is owned by this call and closed on return or error.
  private async sendDedicated(
    this: Ref<this>,
    args: string[],
  ): Promise<RedisReply> throws RedisError | IoError | AbortError {
    const cmd = args.length > 0 ? args[0].clone() : "";
    let traced = __traceCommand("redis", cmd);
    try {
      let conn = await Conn.open(this.config);
      await conn.stream.write(encode(args));
      const reply = await conn.reply();
      if (reply instanceof RedisError) throw reply;
      __traceDone(traced, null);
      return reply;
    } catch (e) {
      __traceDone(traced, e.message);
      throw e;
    }
  }

  // Hashes

  async hGet(
    this: Ref<this>,
    key: string,
    field: string,
  ): Promise<string | null> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["HGET", key, field]);
    return asOptionalText(reply);
  }

  async hSet(
    this: Ref<this>,
    key: string,
    fieldOrValues: string | Record<string, string>,
    value?: string,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    let args: string[] = ["HSET", key];
    if (typeof fieldOrValues === "string") {
      args.push(fieldOrValues);
      args.push(value ?? "");
    } else {
      for (const [f, v] of Object.entries(fieldOrValues)) {
        args.push(f);
        args.push(v);
      }
    }
    if (args.length === 2) return 0;
    const reply = await this.sendCommand(args);
    return asInteger(reply);
  }

  async hGetAll(
    this: Ref<this>,
    key: string,
  ): Promise<Record<string, string>> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["HGETALL", key]);
    return asStringRecord(reply);
  }

  async hDel(
    this: Ref<this>,
    key: string,
    fields: string | string[],
  ): Promise<i64> throws RedisError | IoError | AbortError {
    let args: string[] = ["HDEL", key];
    pushStrings(args, fields);
    if (args.length === 2) return 0;
    const reply = await this.sendCommand(args);
    return asInteger(reply);
  }

  async hExists(
    this: Ref<this>,
    key: string,
    field: string,
  ): Promise<boolean> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["HEXISTS", key, field]);
    return asInteger(reply) === 1;
  }

  async hIncrBy(
    this: Ref<this>,
    key: string,
    field: string,
    increment: i64,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand([
      "HINCRBY",
      key,
      field,
      String(increment),
    ]);
    return asInteger(reply);
  }

  async hIncrByFloat(
    this: Ref<this>,
    key: string,
    field: string,
    increment: f64,
  ): Promise<f64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand([
      "HINCRBYFLOAT",
      key,
      field,
      String(increment),
    ]);
    return asFloat(reply);
  }

  async hKeys(
    this: Ref<this>,
    key: string,
  ): Promise<string[]> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["HKEYS", key]);
    return asStringArray(reply);
  }

  async hVals(
    this: Ref<this>,
    key: string,
  ): Promise<string[]> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["HVALS", key]);
    return asStringArray(reply);
  }

  async hLen(
    this: Ref<this>,
    key: string,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["HLEN", key]);
    return asInteger(reply);
  }

  async hmGet(
    this: Ref<this>,
    key: string,
    fields: string | string[],
  ): Promise<(string | null)[]> throws RedisError | IoError | AbortError {
    let args: string[] = ["HMGET", key];
    pushStrings(args, fields);
    if (args.length === 2) return [];
    const reply = await this.sendCommand(args);
    return asOptionalStringArray(reply);
  }

  // Lists

  async lPush(
    this: Ref<this>,
    key: string,
    elements: string | string[],
  ): Promise<i64> throws RedisError | IoError | AbortError {
    let args: string[] = ["LPUSH", key];
    pushStrings(args, elements);
    if (args.length === 2) return await this.lLen(key);
    const reply = await this.sendCommand(args);
    return asInteger(reply);
  }

  async rPush(
    this: Ref<this>,
    key: string,
    elements: string | string[],
  ): Promise<i64> throws RedisError | IoError | AbortError {
    let args: string[] = ["RPUSH", key];
    pushStrings(args, elements);
    if (args.length === 2) return await this.lLen(key);
    const reply = await this.sendCommand(args);
    return asInteger(reply);
  }

  async lPop(
    this: Ref<this>,
    key: string,
  ): Promise<string | null> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["LPOP", key]);
    return asOptionalText(reply);
  }

  async rPop(
    this: Ref<this>,
    key: string,
  ): Promise<string | null> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["RPOP", key]);
    return asOptionalText(reply);
  }

  async lRange(
    this: Ref<this>,
    key: string,
    start: i64,
    stop: i64,
  ): Promise<string[]> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand([
      "LRANGE",
      key,
      String(start),
      String(stop),
    ]);
    return asStringArray(reply);
  }

  async lLen(
    this: Ref<this>,
    key: string,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["LLEN", key]);
    return asInteger(reply);
  }

  async lIndex(
    this: Ref<this>,
    key: string,
    index: i64,
  ): Promise<string | null> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["LINDEX", key, String(index)]);
    return asOptionalText(reply);
  }

  async lTrim(
    this: Ref<this>,
    key: string,
    start: i64,
    stop: i64,
  ): Promise<string> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand([
      "LTRIM",
      key,
      String(start),
      String(stop),
    ]);
    return asText(reply);
  }

  async lRem(
    this: Ref<this>,
    key: string,
    count: i64,
    element: string,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["LREM", key, String(count), element]);
    return asInteger(reply);
  }

  // Sets

  async sAdd(
    this: Ref<this>,
    key: string,
    members: string | string[],
  ): Promise<i64> throws RedisError | IoError | AbortError {
    let args: string[] = ["SADD", key];
    pushStrings(args, members);
    if (args.length === 2) return 0;
    const reply = await this.sendCommand(args);
    return asInteger(reply);
  }

  async sRem(
    this: Ref<this>,
    key: string,
    members: string | string[],
  ): Promise<i64> throws RedisError | IoError | AbortError {
    let args: string[] = ["SREM", key];
    pushStrings(args, members);
    if (args.length === 2) return 0;
    const reply = await this.sendCommand(args);
    return asInteger(reply);
  }

  async sMembers(
    this: Ref<this>,
    key: string,
  ): Promise<string[]> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["SMEMBERS", key]);
    return asStringArray(reply);
  }

  async sIsMember(
    this: Ref<this>,
    key: string,
    member: string,
  ): Promise<boolean> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["SISMEMBER", key, member]);
    return asInteger(reply) === 1;
  }

  async sCard(
    this: Ref<this>,
    key: string,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["SCARD", key]);
    return asInteger(reply);
  }

  async sInter(
    this: Ref<this>,
    keys: string | string[],
  ): Promise<string[]> throws RedisError | IoError | AbortError {
    let args: string[] = ["SINTER"];
    pushStrings(args, keys);
    if (args.length === 1) return [];
    const reply = await this.sendCommand(args);
    return asStringArray(reply);
  }

  async sUnion(
    this: Ref<this>,
    keys: string | string[],
  ): Promise<string[]> throws RedisError | IoError | AbortError {
    let args: string[] = ["SUNION"];
    pushStrings(args, keys);
    if (args.length === 1) return [];
    const reply = await this.sendCommand(args);
    return asStringArray(reply);
  }

  async sDiff(
    this: Ref<this>,
    keys: string | string[],
  ): Promise<string[]> throws RedisError | IoError | AbortError {
    let args: string[] = ["SDIFF"];
    pushStrings(args, keys);
    if (args.length === 1) return [];
    const reply = await this.sendCommand(args);
    return asStringArray(reply);
  }

  // Sorted Sets

  async zAdd(
    this: Ref<this>,
    key: string,
    members: ZMember | ZMember[],
    options: ZAddOptions = {},
  ): Promise<i64> throws RedisError | IoError | AbortError {
    if (Array.isArray(members) && members.length === 0) return 0;
    let args: string[] = ["ZADD", key];
    if (options.NX === true) args.push("NX");
    if (options.XX === true) args.push("XX");
    if (options.GT === true) args.push("GT");
    if (options.LT === true) args.push("LT");
    if (options.CH === true) args.push("CH");
    if (Array.isArray(members)) {
      for (const m of members) {
        args.push(String(m.score));
        args.push(m.value);
      }
    } else {
      args.push(String(members.score));
      args.push(members.value);
    }
    const reply = await this.sendCommand(args);
    return asInteger(reply);
  }

  async zRem(
    this: Ref<this>,
    key: string,
    members: string | string[],
  ): Promise<i64> throws RedisError | IoError | AbortError {
    let args: string[] = ["ZREM", key];
    pushStrings(args, members);
    if (args.length === 2) return 0;
    const reply = await this.sendCommand(args);
    return asInteger(reply);
  }

  async zScore(
    this: Ref<this>,
    key: string,
    member: string,
  ): Promise<f64 | null> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["ZSCORE", key, member]);
    return asOptionalFloat(reply);
  }

  async zRank(
    this: Ref<this>,
    key: string,
    member: string,
  ): Promise<i64 | null> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["ZRANK", key, member]);
    return asOptionalInteger(reply);
  }

  async zRevRank(
    this: Ref<this>,
    key: string,
    member: string,
  ): Promise<i64 | null> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["ZREVRANK", key, member]);
    return asOptionalInteger(reply);
  }

  async zRange(
    this: Ref<this>,
    key: string,
    min: i64 | string,
    max: i64 | string,
    options: ZRangeOptions = {},
  ): Promise<string[]> throws RedisError | IoError | AbortError {
    const args = zRangeArgs(key, min, max, options, false);
    const reply = await this.sendCommand(args);
    return asStringArray(reply);
  }

  async zRangeWithScores(
    this: Ref<this>,
    key: string,
    min: i64 | string,
    max: i64 | string,
    options: ZRangeOptions = {},
  ): Promise<ZMember[]> throws RedisError | IoError | AbortError {
    const args = zRangeArgs(key, min, max, options, true);
    const reply = await this.sendCommand(args);
    return asZMembers(reply);
  }

  async zRangeByScore(
    this: Ref<this>,
    key: string,
    min: f64 | string,
    max: f64 | string,
    options: ZRangeByScoreOptions = {},
  ): Promise<string[]> throws RedisError | IoError | AbortError {
    let args: string[] = [
      "ZRANGEBYSCORE",
      key,
      scoreBound(min),
      scoreBound(max),
    ];
    const limit = options.LIMIT;
    if (limit !== null) {
      args.push("LIMIT");
      args.push(String(limit.offset));
      args.push(String(limit.count));
    }
    const reply = await this.sendCommand(args);
    return asStringArray(reply);
  }

  async zCard(
    this: Ref<this>,
    key: string,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["ZCARD", key]);
    return asInteger(reply);
  }

  async zIncrBy(
    this: Ref<this>,
    key: string,
    increment: f64,
    member: string,
  ): Promise<f64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand([
      "ZINCRBY",
      key,
      String(increment),
      member,
    ]);
    return asFloat(reply);
  }

  async zRemRangeByRank(
    this: Ref<this>,
    key: string,
    start: i64,
    stop: i64,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand([
      "ZREMRANGEBYRANK",
      key,
      String(start),
      String(stop),
    ]);
    return asInteger(reply);
  }

  async zRemRangeByScore(
    this: Ref<this>,
    key: string,
    min: f64 | string,
    max: f64 | string,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand([
      "ZREMRANGEBYSCORE",
      key,
      scoreBound(min),
      scoreBound(max),
    ]);
    return asInteger(reply);
  }

  // Streams and Consumer Groups

  async xAdd(
    this: Ref<this>,
    key: string,
    id: string | null,
    message: Record<string, string>,
    options: XAddOptions = {},
  ): Promise<string | null> throws RedisError | IoError | AbortError {
    let args: string[] = ["XADD", key];
    if (options.NOMKSTREAM === true) args.push("NOMKSTREAM");
    const trim = options.TRIM;
    if (trim !== null) {
      args.push(trim.strategy ?? "MAXLEN");
      const mod = trim.strategyModifier;
      if (mod !== null) args.push(mod);
      args.push(intBound(trim.threshold));
      const lim = trim.limit;
      if (lim !== null) {
        args.push("LIMIT");
        args.push(String(lim));
      }
    } else {
      const maxlen = options.MAXLEN;
      if (maxlen !== null) {
        args.push("MAXLEN");
        args.push(String(maxlen));
      }
    }
    args.push(id === null || id.length === 0 ? "*" : id);
    for (const [f, v] of Object.entries(message)) {
      args.push(f);
      args.push(v);
    }
    const reply = await this.sendCommand(args);
    return asOptionalText(reply);
  }

  async xLen(
    this: Ref<this>,
    key: string,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["XLEN", key]);
    return asInteger(reply);
  }

  async xRange(
    this: Ref<this>,
    key: string,
    start: string,
    end: string,
    options: XRangeOptions = {},
  ): Promise<XStreamEntry[]> throws RedisError | IoError | AbortError {
    let args: string[] = ["XRANGE", key, start, end];
    const count = options.COUNT;
    if (count !== null) {
      args.push("COUNT");
      args.push(String(count));
    }
    const reply = await this.sendCommand(args);
    return asStreamEntries(reply);
  }

  async xRevRange(
    this: Ref<this>,
    key: string,
    end: string,
    start: string,
    options: XRangeOptions = {},
  ): Promise<XStreamEntry[]> throws RedisError | IoError | AbortError {
    let args: string[] = ["XREVRANGE", key, end, start];
    const count = options.COUNT;
    if (count !== null) {
      args.push("COUNT");
      args.push(String(count));
    }
    const reply = await this.sendCommand(args);
    return asStreamEntries(reply);
  }

  // Reads entries from one or more streams. When BLOCK is set, runs on a dedicated connection so
  // it never holds one of the pool's connections.
  async xRead(
    this: Ref<this>,
    streams: XReadStream | XReadStream[],
    options: XReadOptions = {},
  ): Promise<XReadReply[] | null> throws RedisError | IoError | AbortError {
    if (Array.isArray(streams) && streams.length === 0) return null;
    let args: string[] = ["XREAD"];
    const count = options.COUNT;
    if (count !== null) {
      args.push("COUNT");
      args.push(String(count));
    }
    const block = options.BLOCK;
    if (block !== null) {
      args.push("BLOCK");
      args.push(String(block));
    }
    pushReadStreams(args, streams);
    let reply: RedisReply;
    if (block !== null) reply = await this.sendDedicated(args);
    else reply = await this.sendCommand(args);
    return asXReadReply(reply);
  }

  async xDel(
    this: Ref<this>,
    key: string,
    ids: string | string[],
  ): Promise<i64> throws RedisError | IoError | AbortError {
    let args: string[] = ["XDEL", key];
    pushStrings(args, ids);
    if (args.length === 2) return 0;
    const reply = await this.sendCommand(args);
    return asInteger(reply);
  }

  async xTrim(
    this: Ref<this>,
    key: string,
    strategy: XTrimStrategy,
    threshold: i64 | string,
    options: XTrimOptions = {},
  ): Promise<i64> throws RedisError | IoError | AbortError {
    let args: string[] = ["XTRIM", key, strategy];
    const mod = options.strategyModifier;
    if (mod !== null) args.push(mod);
    args.push(intBound(threshold));
    const lim = options.LIMIT;
    if (lim !== null) {
      args.push("LIMIT");
      args.push(String(lim));
    }
    const reply = await this.sendCommand(args);
    return asInteger(reply);
  }

  async xGroupCreate(
    this: Ref<this>,
    key: string,
    group: string,
    id: string,
    options: XGroupCreateOptions = {},
  ): Promise<string> throws RedisError | IoError | AbortError {
    let args: string[] = ["XGROUP", "CREATE", key, group, id];
    if (options.MKSTREAM === true) args.push("MKSTREAM");
    const reply = await this.sendCommand(args);
    return asText(reply);
  }

  async xGroupDestroy(
    this: Ref<this>,
    key: string,
    group: string,
  ): Promise<boolean> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["XGROUP", "DESTROY", key, group]);
    return asInteger(reply) === 1;
  }

  // Reads entries as a consumer group member. When BLOCK is set, runs on a dedicated connection
  // so it never holds one of the pool's connections.
  async xReadGroup(
    this: Ref<this>,
    group: string,
    consumer: string,
    streams: XReadStream | XReadStream[],
    options: XReadGroupOptions = {},
  ): Promise<XReadReply[] | null> throws RedisError | IoError | AbortError {
    if (Array.isArray(streams) && streams.length === 0) return null;
    let args: string[] = ["XREADGROUP", "GROUP", group, consumer];
    const count = options.COUNT;
    if (count !== null) {
      args.push("COUNT");
      args.push(String(count));
    }
    const block = options.BLOCK;
    if (block !== null) {
      args.push("BLOCK");
      args.push(String(block));
    }
    if (options.NOACK === true) args.push("NOACK");
    pushReadStreams(args, streams);
    let reply: RedisReply;
    if (block !== null) reply = await this.sendDedicated(args);
    else reply = await this.sendCommand(args);
    return asXReadReply(reply);
  }

  async xAck(
    this: Ref<this>,
    key: string,
    group: string,
    ids: string | string[],
  ): Promise<i64> throws RedisError | IoError | AbortError {
    let args: string[] = ["XACK", key, group];
    pushStrings(args, ids);
    if (args.length === 3) return 0;
    const reply = await this.sendCommand(args);
    return asInteger(reply);
  }

  async xPending(
    this: Ref<this>,
    key: string,
    group: string,
  ): Promise<XPendingReply> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["XPENDING", key, group]);
    return asXPendingReply(reply);
  }

  async xClaim(
    this: Ref<this>,
    key: string,
    group: string,
    consumer: string,
    minIdleTime: i64,
    ids: string | string[],
    options: XClaimOptions = {},
  ): Promise<XStreamEntry[]> throws RedisError | IoError | AbortError {
    if (Array.isArray(ids) && ids.length === 0) return [];
    let args: string[] = ["XCLAIM", key, group, consumer, String(minIdleTime)];
    pushStrings(args, ids);
    const idle = options.IDLE;
    if (idle !== null) {
      args.push("IDLE");
      args.push(String(idle));
    }
    const time = options.TIME;
    if (time !== null) {
      args.push("TIME");
      args.push(String(time));
    }
    const retry = options.RETRYCOUNT;
    if (retry !== null) {
      args.push("RETRYCOUNT");
      args.push(String(retry));
    }
    if (options.FORCE === true) args.push("FORCE");
    const reply = await this.sendCommand(args);
    return asStreamEntries(reply);
  }

  // Closes the idle connections; a command after this opens new ones.
  close(this: Ref<this>) {
    this.state.idle.update((cs) => {
      while (cs.length > 0) cs.pop();
    });
  }
}

// Computes the lowercase hex SHA-1 digest Redis uses for EVALSHA and SCRIPT LOAD.
export function scriptSha1(script: string): string {
  return sha1(script).toHex();
}

// A Lua script paired with its precomputed SHA-1 digest so repeated runs go straight to
// EVALSHA with transparent NOSCRIPT fallback to EVAL.
export class RedisScript {
  readonly source: string;
  readonly sha: string;

  constructor(source: string) {
    this.sha = scriptSha1(source.clone());
    this.source = source;
  }

  async run(
    this: Ref<this>,
    client: Ref<RedisClient>,
    keys: string[] = [],
    args: string[] = [],
  ): Promise<RedisReply> throws RedisError | IoError | AbortError {
    return await client.evalScriptWithSha(
      this.source.clone(),
      this.sha.clone(),
      keys,
      args,
    );
  }
}

// Wraps a Lua script with its precomputed SHA-1 digest for EVALSHA execution.
export function defineScript(source: string): RedisScript {
  return new RedisScript(source);
}

type WatchState = {
  conns: Conn[];
  dirty: boolean;
  closed: boolean;
};

type WatchHolder = {
  inner: Lock<WatchState>;
};

function takeWatchConn(
  holder: Ref<shared<WatchHolder>>,
): Conn throws RedisError {
  const conn = holder.inner.update((s): Conn | null => {
    if (s.closed || s.dirty) return null;
    return s.conns.pop();
  });
  if (conn === null)
    throw new RedisError(
      "ERR watch session connection is closed or unavailable",
    );
  return conn;
}

function putWatchConn(holder: Ref<shared<WatchHolder>>, conn: Conn): void {
  holder.inner.update((s) => {
    if (s.closed || s.dirty) return;
    s.conns.push(conn);
  });
}

function markWatchDirty(holder: Ref<shared<WatchHolder>>): void {
  holder.inner.update((s) => {
    s.dirty = true;
    while (s.conns.length > 0) s.conns.pop();
  });
}

async function finishWatch(
  holder: Ref<shared<WatchHolder>>,
  state: Ref<shared<Shared>>,
): Promise<void> {
  const taken = holder.inner.update((s): Conn | null => {
    s.closed = true;
    if (s.dirty) {
      while (s.conns.length > 0) s.conns.pop();
      return null;
    }
    return s.conns.pop();
  });
  if (taken === null) return;
  let conn = taken;
  try {
    await conn.stream.write(encode(["UNWATCH"]));
    const reply = await conn.reply();
    // Only reuse the connection when UNWATCH actually replied "OK"; an unclosed
    // MULTI replies "QUEUED" and must be discarded instead of poisoning the pool.
    if (reply === "OK") {
      state.idle.update((cs) => cs.push(conn));
    }
  } catch (_e) {
    // Discard the connection if UNWATCH fails so stale WATCH state never leaks.
  }
}

async function runWatchCallback<T, E = never>(
  holder: Ref<shared<WatchHolder>>,
  state: Ref<shared<Shared>>,
  fn: (
    tx: RedisWatchSession,
  ) => Promise<T> throws E | RedisError | IoError | AbortError,
): Promise<T> throws E | RedisError | IoError | AbortError {
  const session = new RedisWatchSession(holder.clone());
  try {
    const value = await fn(session);
    await finishWatch(holder, state);
    return value;
  } catch (e) {
    await finishWatch(holder, state);
    throw e;
  }
}

// Pins one pooled connection, issues WATCH on keys, runs fn with a session bound to that
// connection, and always issues UNWATCH before returning the connection to the pool (or
// discards it on I/O or cleanup failure so stale WATCH state never leaks).
export async function withWatch<T, E = never>(
  client: Ref<RedisClient>,
  keys: string | string[],
  fn: (
    tx: RedisWatchSession,
  ) => Promise<T> throws E | RedisError | IoError | AbortError,
): Promise<T> throws E | RedisError | IoError | AbortError | TypeError {
  let watchArgs: string[] = ["WATCH"];
  pushStrings(watchArgs, keys);
  if (watchArgs.length === 1)
    throw new TypeError("WATCH requires at least one key");
  const parts = client.poolParts();
  const state = parts.state;
  const _permit = await state.gate.acquire();
  const idle = state.idle.update((cs) => cs.pop());
  let conn: Conn;
  if (idle === null) conn = await Conn.open(parts.config);
  else conn = idle;
  await conn.stream.write(encode(watchArgs));
  const wReply = await conn.reply();
  if (wReply instanceof RedisError) {
    state.idle.update((cs) => cs.push(conn));
    throw wReply;
  }
  const holder = shared<WatchHolder>({
    inner: new Lock<WatchState>({
      conns: [conn],
      dirty: false,
      closed: false,
    }),
  });
  return await runWatchCallback<T, E>(holder, state, fn);
}

type MultiTarget =
  | { kind: "pool"; config: Config; state: shared<Shared> }
  | { kind: "watch"; holder: shared<WatchHolder> };

type MultiOutcome = {
  clean: boolean;
  aborted: boolean;
  values: RedisReply[];
  error: RedisError | null;
};

// Executes MULTI, all queued commands, and EXEC in one single write on conn, reading every
// reply in order so the connection stays synchronized when clean.
async function execMultiOnConn(
  conn: Mut<Conn>,
  commands: Ref<string[][]>,
): Promise<MultiOutcome> throws IoError | AbortError {
  let batch: string[][] = [["MULTI"]];
  for (const cmd of commands) batch.push(cmd.clone());
  batch.push(["EXEC"]);
  await conn.stream.write(encodeBatch(batch));
  const multiReply = await conn.reply();
  if (multiReply instanceof RedisError) {
    // Remaining pipelined replies are still in flight on the wire, so discard conn.
    return { clean: false, aborted: false, values: [], error: multiReply };
  }
  let queueError: RedisError | null = null;
  for (let i: usize = 0; i < commands.length; i++) {
    const r = await conn.reply();
    if (r instanceof RedisError && queueError === null) queueError = r;
  }
  const execReply = await conn.reply();
  if (execReply instanceof RedisError) {
    if (
      execReply.code === "EXECABORT" &&
      queueError !== null &&
      (queueError.code === "MOVED" ||
        queueError.code === "ASK" ||
        queueError.code === "READONLY" ||
        queueError.code === "LOADING" ||
        queueError.code === "CLUSTERDOWN" ||
        queueError.code === "TRYAGAIN")
    ) {
      return { clean: true, aborted: false, values: [], error: queueError };
    }
    return { clean: true, aborted: false, values: [], error: execReply };
  }
  if (execReply === null) {
    return { clean: true, aborted: true, values: [], error: null };
  }
  if (Array.isArray(execReply)) {
    if (queueError !== null) {
      return { clean: true, aborted: false, values: [], error: queueError };
    }
    return { clean: true, aborted: false, values: execReply, error: null };
  }
  return {
    clean: true,
    aborted: false,
    values: [],
    error: new RedisError("ERR unexpected reply to EXEC"),
  };
}

// A batch of commands sent in one write on a single pooled connection, returning each
// command's reply or RedisError in order without aborting subsequent replies.
export class RedisPipeline {
  private config: Config;
  private state: shared<Shared>;
  private commands: string[][] = [];

  constructor(config: Config, state: shared<Shared>) {
    this.config = config;
    this.state = state;
  }

  get length(): usize {
    return this.commands.length;
  }

  command(this: Mut<this>, args: string[]): Mut<this> {
    this.commands.push(args);
    return this;
  }

  ping(this: Mut<this>): Mut<this> {
    this.commands.push(["PING"]);
    return this;
  }

  get(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["GET", key]);
    return this;
  }

  set(
    this: Mut<this>,
    key: string,
    value: string,
    options: SetOptions = {},
  ): Mut<this> {
    this.commands.push(buildSetArgs(key, value, options));
    return this;
  }

  del(this: Mut<this>, keys: string | string[]): Mut<this> {
    this.commands.push(buildDelArgs(keys));
    return this;
  }

  incr(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["INCR", key]);
    return this;
  }

  incrBy(this: Mut<this>, key: string, by: i64): Mut<this> {
    this.commands.push(["INCRBY", key, String(by)]);
    return this;
  }

  decr(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["DECR", key]);
    return this;
  }

  expire(this: Mut<this>, key: string, seconds: i64): Mut<this> {
    this.commands.push(["EXPIRE", key, String(seconds)]);
    return this;
  }

  pExpire(this: Mut<this>, key: string, milliseconds: i64): Mut<this> {
    this.commands.push(["PEXPIRE", key, String(milliseconds)]);
    return this;
  }

  ttl(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["TTL", key]);
    return this;
  }

  pTtl(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["PTTL", key]);
    return this;
  }

  exists(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["EXISTS", key]);
    return this;
  }

  hSet(
    this: Mut<this>,
    key: string,
    fieldOrValues: string | Record<string, string>,
    value?: string,
  ): Mut<this> {
    const args = buildHSetArgs(key, fieldOrValues, value);
    if (args.length > 2) this.commands.push(args);
    return this;
  }

  hGet(this: Mut<this>, key: string, field: string): Mut<this> {
    this.commands.push(["HGET", key, field]);
    return this;
  }

  hDel(this: Mut<this>, key: string, fields: string | string[]): Mut<this> {
    let args: string[] = ["HDEL", key];
    pushStrings(args, fields);
    if (args.length > 2) this.commands.push(args);
    return this;
  }

  hGetAll(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["HGETALL", key]);
    return this;
  }

  hIncrBy(
    this: Mut<this>,
    key: string,
    field: string,
    increment: i64,
  ): Mut<this> {
    this.commands.push(["HINCRBY", key, field, String(increment)]);
    return this;
  }

  lPush(this: Mut<this>, key: string, elements: string | string[]): Mut<this> {
    let args: string[] = ["LPUSH", key];
    pushStrings(args, elements);
    if (args.length > 2) this.commands.push(args);
    return this;
  }

  rPush(this: Mut<this>, key: string, elements: string | string[]): Mut<this> {
    let args: string[] = ["RPUSH", key];
    pushStrings(args, elements);
    if (args.length > 2) this.commands.push(args);
    return this;
  }

  lPop(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["LPOP", key]);
    return this;
  }

  rPop(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["RPOP", key]);
    return this;
  }

  lRange(this: Mut<this>, key: string, start: i64, stop: i64): Mut<this> {
    this.commands.push(["LRANGE", key, String(start), String(stop)]);
    return this;
  }

  lLen(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["LLEN", key]);
    return this;
  }

  sAdd(this: Mut<this>, key: string, members: string | string[]): Mut<this> {
    let args: string[] = ["SADD", key];
    pushStrings(args, members);
    if (args.length > 2) this.commands.push(args);
    return this;
  }

  sRem(this: Mut<this>, key: string, members: string | string[]): Mut<this> {
    let args: string[] = ["SREM", key];
    pushStrings(args, members);
    if (args.length > 2) this.commands.push(args);
    return this;
  }

  sMembers(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["SMEMBERS", key]);
    return this;
  }

  sIsMember(this: Mut<this>, key: string, member: string): Mut<this> {
    this.commands.push(["SISMEMBER", key, member]);
    return this;
  }

  sCard(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["SCARD", key]);
    return this;
  }

  zAdd(
    this: Mut<this>,
    key: string,
    members: ZMember | ZMember[],
    options: ZAddOptions = {},
  ): Mut<this> {
    if (Array.isArray(members) && members.length === 0) return this;
    this.commands.push(buildZAddArgs(key, members, options));
    return this;
  }

  zRem(this: Mut<this>, key: string, members: string | string[]): Mut<this> {
    let args: string[] = ["ZREM", key];
    pushStrings(args, members);
    if (args.length > 2) this.commands.push(args);
    return this;
  }

  zScore(this: Mut<this>, key: string, member: string): Mut<this> {
    this.commands.push(["ZSCORE", key, member]);
    return this;
  }

  zRank(this: Mut<this>, key: string, member: string): Mut<this> {
    this.commands.push(["ZRANK", key, member]);
    return this;
  }

  zRange(
    this: Mut<this>,
    key: string,
    min: i64 | string,
    max: i64 | string,
    options: ZRangeOptions = {},
  ): Mut<this> {
    this.commands.push(zRangeArgs(key, min, max, options, false));
    return this;
  }

  zCard(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["ZCARD", key]);
    return this;
  }

  zIncrBy(
    this: Mut<this>,
    key: string,
    increment: f64,
    member: string,
  ): Mut<this> {
    this.commands.push(["ZINCRBY", key, String(increment), member]);
    return this;
  }

  zRemRangeByScore(
    this: Mut<this>,
    key: string,
    min: f64 | string,
    max: f64 | string,
  ): Mut<this> {
    this.commands.push([
      "ZREMRANGEBYSCORE",
      key,
      scoreBound(min),
      scoreBound(max),
    ]);
    return this;
  }

  publish(this: Mut<this>, channel: string, message: string): Mut<this> {
    this.commands.push(["PUBLISH", channel, message]);
    return this;
  }

  eval(
    this: Mut<this>,
    script: string,
    keys: string[] = [],
    args: string[] = [],
  ): Mut<this> {
    this.commands.push(buildEvalArgs("EVAL", script, keys, args));
    return this;
  }

  evalSha(
    this: Mut<this>,
    sha: string,
    keys: string[] = [],
    args: string[] = [],
  ): Mut<this> {
    this.commands.push(buildEvalArgs("EVALSHA", sha, keys, args));
    return this;
  }

  scriptLoad(this: Mut<this>, script: string): Mut<this> {
    this.commands.push(["SCRIPT", "LOAD", script]);
    return this;
  }

  // Writes all queued commands in one TCP write on one pooled connection and reads every
  // reply in order. On I/O or protocol error, discards the broken connection.
  async exec(
    this: Mut<this>,
  ): Promise<PipelineReply[]> throws RedisError | IoError | AbortError {
    const commands = this.commands.clone();
    this.commands = [];
    if (commands.length === 0) return [];
    let traced = __traceCommand("redis", "PIPELINE");
    try {
      const state = this.state.clone();
      const _permit = await state.gate.acquire();
      const idle = state.idle.update((cs) => cs.pop());
      let conn: Conn;
      if (idle === null) conn = await Conn.open(this.config);
      else conn = idle;
      await conn.stream.write(encodeBatch(commands));
      let results: PipelineReply[] = [];
      for (let i: usize = 0; i < commands.length; i++) {
        const r = await conn.reply();
        if (r instanceof RedisError) results.push({ ok: false, error: r });
        else results.push({ ok: true, value: r });
      }
      state.idle.update((cs) => cs.push(conn));
      __traceDone(traced, null);
      return results;
    } catch (e) {
      __traceDone(traced, e.message);
      throw e;
    }
  }
}

// A MULTI/EXEC transaction batch. Runs on one pooled connection, or on the pinned connection
// of a watch() session when created via tx.multi().
export class RedisMulti {
  private target: MultiTarget;
  private commands: string[][] = [];

  constructor(target: MultiTarget) {
    this.target = target;
  }

  get length(): usize {
    return this.commands.length;
  }

  command(this: Mut<this>, args: string[]): Mut<this> {
    this.commands.push(args);
    return this;
  }

  ping(this: Mut<this>): Mut<this> {
    this.commands.push(["PING"]);
    return this;
  }

  get(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["GET", key]);
    return this;
  }

  set(
    this: Mut<this>,
    key: string,
    value: string,
    options: SetOptions = {},
  ): Mut<this> {
    this.commands.push(buildSetArgs(key, value, options));
    return this;
  }

  del(this: Mut<this>, keys: string | string[]): Mut<this> {
    this.commands.push(buildDelArgs(keys));
    return this;
  }

  incr(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["INCR", key]);
    return this;
  }

  incrBy(this: Mut<this>, key: string, by: i64): Mut<this> {
    this.commands.push(["INCRBY", key, String(by)]);
    return this;
  }

  decr(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["DECR", key]);
    return this;
  }

  expire(this: Mut<this>, key: string, seconds: i64): Mut<this> {
    this.commands.push(["EXPIRE", key, String(seconds)]);
    return this;
  }

  pExpire(this: Mut<this>, key: string, milliseconds: i64): Mut<this> {
    this.commands.push(["PEXPIRE", key, String(milliseconds)]);
    return this;
  }

  ttl(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["TTL", key]);
    return this;
  }

  pTtl(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["PTTL", key]);
    return this;
  }

  exists(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["EXISTS", key]);
    return this;
  }

  hSet(
    this: Mut<this>,
    key: string,
    fieldOrValues: string | Record<string, string>,
    value?: string,
  ): Mut<this> {
    const args = buildHSetArgs(key, fieldOrValues, value);
    if (args.length > 2) this.commands.push(args);
    return this;
  }

  hGet(this: Mut<this>, key: string, field: string): Mut<this> {
    this.commands.push(["HGET", key, field]);
    return this;
  }

  hDel(this: Mut<this>, key: string, fields: string | string[]): Mut<this> {
    let args: string[] = ["HDEL", key];
    pushStrings(args, fields);
    if (args.length > 2) this.commands.push(args);
    return this;
  }

  hGetAll(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["HGETALL", key]);
    return this;
  }

  hIncrBy(
    this: Mut<this>,
    key: string,
    field: string,
    increment: i64,
  ): Mut<this> {
    this.commands.push(["HINCRBY", key, field, String(increment)]);
    return this;
  }

  lPush(this: Mut<this>, key: string, elements: string | string[]): Mut<this> {
    let args: string[] = ["LPUSH", key];
    pushStrings(args, elements);
    if (args.length > 2) this.commands.push(args);
    return this;
  }

  rPush(this: Mut<this>, key: string, elements: string | string[]): Mut<this> {
    let args: string[] = ["RPUSH", key];
    pushStrings(args, elements);
    if (args.length > 2) this.commands.push(args);
    return this;
  }

  lPop(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["LPOP", key]);
    return this;
  }

  rPop(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["RPOP", key]);
    return this;
  }

  lRange(this: Mut<this>, key: string, start: i64, stop: i64): Mut<this> {
    this.commands.push(["LRANGE", key, String(start), String(stop)]);
    return this;
  }

  lLen(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["LLEN", key]);
    return this;
  }

  sAdd(this: Mut<this>, key: string, members: string | string[]): Mut<this> {
    let args: string[] = ["SADD", key];
    pushStrings(args, members);
    if (args.length > 2) this.commands.push(args);
    return this;
  }

  sRem(this: Mut<this>, key: string, members: string | string[]): Mut<this> {
    let args: string[] = ["SREM", key];
    pushStrings(args, members);
    if (args.length > 2) this.commands.push(args);
    return this;
  }

  sMembers(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["SMEMBERS", key]);
    return this;
  }

  sIsMember(this: Mut<this>, key: string, member: string): Mut<this> {
    this.commands.push(["SISMEMBER", key, member]);
    return this;
  }

  sCard(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["SCARD", key]);
    return this;
  }

  zAdd(
    this: Mut<this>,
    key: string,
    members: ZMember | ZMember[],
    options: ZAddOptions = {},
  ): Mut<this> {
    if (Array.isArray(members) && members.length === 0) return this;
    this.commands.push(buildZAddArgs(key, members, options));
    return this;
  }

  zRem(this: Mut<this>, key: string, members: string | string[]): Mut<this> {
    let args: string[] = ["ZREM", key];
    pushStrings(args, members);
    if (args.length > 2) this.commands.push(args);
    return this;
  }

  zScore(this: Mut<this>, key: string, member: string): Mut<this> {
    this.commands.push(["ZSCORE", key, member]);
    return this;
  }

  zRank(this: Mut<this>, key: string, member: string): Mut<this> {
    this.commands.push(["ZRANK", key, member]);
    return this;
  }

  zRange(
    this: Mut<this>,
    key: string,
    min: i64 | string,
    max: i64 | string,
    options: ZRangeOptions = {},
  ): Mut<this> {
    this.commands.push(zRangeArgs(key, min, max, options, false));
    return this;
  }

  zCard(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["ZCARD", key]);
    return this;
  }

  zIncrBy(
    this: Mut<this>,
    key: string,
    increment: f64,
    member: string,
  ): Mut<this> {
    this.commands.push(["ZINCRBY", key, String(increment), member]);
    return this;
  }

  zRemRangeByScore(
    this: Mut<this>,
    key: string,
    min: f64 | string,
    max: f64 | string,
  ): Mut<this> {
    this.commands.push([
      "ZREMRANGEBYSCORE",
      key,
      scoreBound(min),
      scoreBound(max),
    ]);
    return this;
  }

  publish(this: Mut<this>, channel: string, message: string): Mut<this> {
    this.commands.push(["PUBLISH", channel, message]);
    return this;
  }

  eval(
    this: Mut<this>,
    script: string,
    keys: string[] = [],
    args: string[] = [],
  ): Mut<this> {
    this.commands.push(buildEvalArgs("EVAL", script, keys, args));
    return this;
  }

  evalSha(
    this: Mut<this>,
    sha: string,
    keys: string[] = [],
    args: string[] = [],
  ): Mut<this> {
    this.commands.push(buildEvalArgs("EVALSHA", sha, keys, args));
    return this;
  }

  scriptLoad(this: Mut<this>, script: string): Mut<this> {
    this.commands.push(["SCRIPT", "LOAD", script]);
    return this;
  }

  // Runs MULTI + queued commands + EXEC in one batch, returning the EXEC reply array, or
  // null when a watched key changed and Redis aborted the transaction.
  async exec(
    this: Mut<this>,
  ): Promise<RedisReply[] | null> throws RedisError | IoError | AbortError {
    const commands = this.commands.clone();
    this.commands = [];
    let traced = __traceCommand("redis", "MULTI");
    try {
      if (this.target.kind === "pool") {
        if (commands.length === 0) {
          __traceDone(traced, null);
          return [];
        }
        const state = this.target.state.clone();
        const _permit = await state.gate.acquire();
        const idle = state.idle.update((cs) => cs.pop());
        let conn: Conn;
        if (idle === null) conn = await Conn.open(this.target.config);
        else conn = idle;
        const outcome = await execMultiOnConn(conn, commands);
        if (outcome.clean) state.idle.update((cs) => cs.push(conn));
        if (outcome.error !== null) throw outcome.error;
        __traceDone(traced, null);
        if (outcome.aborted) return null;
        return outcome.values;
      } else {
        const holder = this.target.holder.clone();
        let conn = takeWatchConn(holder);
        let outcome: MultiOutcome;
        try {
          outcome = await execMultiOnConn(conn, commands);
        } catch (e) {
          markWatchDirty(holder);
          throw e;
        }
        if (outcome.clean) putWatchConn(holder, conn);
        else markWatchDirty(holder);
        if (outcome.error !== null) throw outcome.error;
        __traceDone(traced, null);
        if (outcome.aborted) return null;
        return outcome.values;
      }
    } catch (e) {
      __traceDone(traced, e.message);
      throw e;
    }
  }
}

// A session pinned to one pooled connection inside RedisClient.watch(). Reads, additional
// WATCH/UNWATCH commands, and multi().exec() all execute on that same connection.
export class RedisWatchSession {
  private holder: shared<WatchHolder>;

  constructor(holder: shared<WatchHolder>) {
    this.holder = holder;
  }

  async sendCommand(
    this: Ref<this>,
    args: string[],
  ): Promise<RedisReply> throws RedisError | IoError | AbortError {
    let conn = takeWatchConn(this.holder);
    let reply: RedisReply | RedisError;
    try {
      await conn.stream.write(encode(args));
      reply = await conn.reply();
    } catch (e) {
      markWatchDirty(this.holder);
      throw e;
    }
    putWatchConn(this.holder, conn);
    if (reply instanceof RedisError) throw reply;
    return reply;
  }

  async watch(
    this: Ref<this>,
    keys: string | string[],
  ): Promise<string> throws RedisError | IoError | AbortError | TypeError {
    let args: string[] = ["WATCH"];
    pushStrings(args, keys);
    if (args.length === 1)
      throw new TypeError("WATCH requires at least one key");
    const reply = await this.sendCommand(args);
    return asText(reply);
  }

  async unwatch(
    this: Ref<this>,
  ): Promise<string> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["UNWATCH"]);
    return asText(reply);
  }

  async get(
    this: Ref<this>,
    key: string,
  ): Promise<string | null> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["GET", key]);
    return asOptionalText(reply);
  }

  async set(
    this: Ref<this>,
    key: string,
    value: string,
    options: SetOptions = {},
  ): Promise<string | null> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(buildSetArgs(key, value, options));
    return asOptionalText(reply);
  }

  async del(
    this: Ref<this>,
    keys: string | string[],
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(buildDelArgs(keys));
    return asInteger(reply);
  }

  async incr(
    this: Ref<this>,
    key: string,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["INCR", key]);
    return asInteger(reply);
  }

  async incrBy(
    this: Ref<this>,
    key: string,
    by: i64,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["INCRBY", key, String(by)]);
    return asInteger(reply);
  }

  async decr(
    this: Ref<this>,
    key: string,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["DECR", key]);
    return asInteger(reply);
  }

  async exists(
    this: Ref<this>,
    key: string,
  ): Promise<boolean> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["EXISTS", key]);
    return asInteger(reply) === 1;
  }

  async ttl(
    this: Ref<this>,
    key: string,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["TTL", key]);
    return asInteger(reply);
  }

  async pTtl(
    this: Ref<this>,
    key: string,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["PTTL", key]);
    return asInteger(reply);
  }

  async eval(
    this: Ref<this>,
    script: string,
    keys: string[] = [],
    args: string[] = [],
  ): Promise<RedisReply> throws RedisError | IoError | AbortError {
    return await this.sendCommand(buildEvalArgs("EVAL", script, keys, args));
  }

  async evalSha(
    this: Ref<this>,
    sha: string,
    keys: string[] = [],
    args: string[] = [],
  ): Promise<RedisReply> throws RedisError | IoError | AbortError {
    return await this.sendCommand(buildEvalArgs("EVALSHA", sha, keys, args));
  }

  async evalScript(
    this: Ref<this>,
    script: string,
    keys: string[] = [],
    args: string[] = [],
  ): Promise<RedisReply> throws RedisError | IoError | AbortError {
    const sha = scriptSha1(script.clone());
    let conn = takeWatchConn(this.holder);
    let reply: RedisReply | RedisError;
    try {
      const shaCmd = buildEvalArgs("EVALSHA", sha, keys.clone(), args.clone());
      await conn.stream.write(encode(shaCmd));
      reply = await conn.reply();
      if (reply instanceof RedisError && reply.code === "NOSCRIPT") {
        const evalCmd = buildEvalArgs("EVAL", script, keys, args);
        await conn.stream.write(encode(evalCmd));
        reply = await conn.reply();
      }
    } catch (e) {
      markWatchDirty(this.holder);
      throw e;
    }
    putWatchConn(this.holder, conn);
    if (reply instanceof RedisError) throw reply;
    return reply;
  }

  // Starts a MULTI/EXEC transaction on this watched connection.
  multi(this: Ref<this>): RedisMulti {
    return new RedisMulti({ kind: "watch", holder: this.holder.clone() });
  }
}

// Raised by withRedisLock when the lock is held and wait is false, or when timeoutMs elapses.
export class RedisLockBusyError extends Error {
  lockName: string;
  constructor(message: string, lockName: string) {
    super(message);
    this.name = "RedisLockBusyError";
    this.lockName = lockName;
  }
}

// Options for withRedisLock and tryWithRedisLock.
// ttlMs defaults to 30000; renewEveryMs defaults to ttlMs / 3 (minimum 1).
// wait defaults to true; retryDelayMs defaults to 50; keyPrefix defaults to "lock:".
// timeoutMs bounds how long acquisition retries when wait is true (0 or omitted means no limit).
export type RedisLockOptions = {
  ttlMs?: i64;
  renewEveryMs?: i64;
  wait?: boolean;
  timeoutMs?: i64;
  retryDelayMs?: i64;
  keyPrefix?: string;
  signal?: AbortSignal;
};

// Atomic compare-and-pexpire script: extends TTL only if the lock key still holds our token.
const REDIS_LOCK_RENEW_LUA =
  'if redis.call("GET", KEYS[1]) == ARGV[1] then return redis.call("PEXPIRE", KEYS[1], ARGV[2]) else return 0 end';

// Atomic compare-and-del script: deletes the lock key only if it still holds our token.
const REDIS_LOCK_RELEASE_LUA =
  'if redis.call("GET", KEYS[1]) == ARGV[1] then return redis.call("DEL", KEYS[1]) else return 0 end';

function randomLockToken(): string {
  let bytes: u8[] = new Array(16).fill(0 as u8);
  unsafe {
    fsh_rt_random_fill(mutPtrOf(bytes[0]), 16 as usize);
  }
  return bytes.toHex();
}

type ValidatedRedisLock = {
  key: string;
  ttlMs: i64;
  renewEveryMs: i64;
  wait: boolean;
  timeoutMs: i64;
  retryDelayMs: i64;
};

function validateRedisLockOptions(
  name: string,
  options: Ref<RedisLockOptions>,
  forceNoWait: boolean,
): ValidatedRedisLock throws TypeError {
  if (name.length === 0)
    throw new TypeError("Redis lock name must not be empty");
  const ttlMs = options.ttlMs ?? 30000;
  if (ttlMs < 1)
    throw new TypeError(
      "ttlMs must be at least 1 millisecond, not " + String(ttlMs),
    );
  const defaultRenew: i64 = ttlMs >= 3 ? ttlMs / 3 : 1;
  const renewEveryMs = options.renewEveryMs ?? defaultRenew;
  if (renewEveryMs < 1)
    throw new TypeError(
      "renewEveryMs must be at least 1 millisecond, not " +
        String(renewEveryMs),
    );
  if (options.renewEveryMs !== undefined && renewEveryMs >= ttlMs)
    throw new TypeError(
      "renewEveryMs (" +
        String(renewEveryMs) +
        ") must be less than ttlMs (" +
        String(ttlMs) +
        ")",
    );
  const timeoutMs = options.timeoutMs ?? 0;
  if (timeoutMs < 0)
    throw new TypeError(
      "timeoutMs must be a non-negative number of milliseconds, not " +
        String(timeoutMs),
    );
  const retryDelayMs = options.retryDelayMs ?? 50;
  if (retryDelayMs < 1)
    throw new TypeError(
      "retryDelayMs must be at least 1 millisecond, not " +
        String(retryDelayMs),
    );
  const prefix = options.keyPrefix ?? "lock:";
  return {
    key: prefix + name,
    ttlMs: ttlMs,
    renewEveryMs: renewEveryMs,
    wait: forceNoWait ? false : options.wait !== false,
    timeoutMs: timeoutMs,
    retryDelayMs: retryDelayMs,
  };
}

async function renewRedisLock(
  client: RedisClient,
  key: string,
  token: string,
  ttlMs: i64,
  renewEveryMs: i64,
  stop: AbortSignal,
  lockAbort: AbortController,
): Promise<void> {
  while (!stop.aborted) {
    try {
      await sleep(renewEveryMs, stop.clone());
    } catch (_e) {
      return;
    }
    if (stop.aborted) return;
    try {
      const reply = await client.sendCommand([
        "EVAL",
        REDIS_LOCK_RENEW_LUA,
        "1",
        key.clone(),
        token.clone(),
        String(ttlMs),
      ]);
      if (stop.aborted) return;
      if (typeof reply !== "number" || reply !== 1) {
        lockAbort.abort("Redis lock '" + key + "' was lost before renewal");
        return;
      }
    } catch (e) {
      if (stop.aborted) return;
      lockAbort.abort("Redis lock renewal failed: " + e.message);
      return;
    }
  }
}

async function acquireRedisLockToken(
  client: Ref<RedisClient>,
  cfg: Ref<ValidatedRedisLock>,
  token: string,
  callerSignal: Ref<AbortSignal | undefined>,
): Promise<boolean> throws RedisError | IoError | AbortError {
  const deadline: i64 = cfg.timeoutMs > 0 ? Date.now() + cfg.timeoutMs : 0;
  while (true) {
    if (callerSignal !== undefined && callerSignal.aborted) {
      throw new AbortError(callerSignal.reason ?? "aborted");
    }
    const setReply = await client.set(cfg.key.clone(), token.clone(), {
      NX: true,
      PX: cfg.ttlMs,
    });
    if (setReply === "OK") return true;
    if (!cfg.wait) return false;
    let delay = cfg.retryDelayMs;
    if (deadline > 0) {
      const remaining = deadline - Date.now();
      if (remaining <= 0) return false;
      if (remaining < delay) delay = remaining;
    }
    if (callerSignal !== undefined) {
      await sleep(delay, callerSignal.clone());
    } else {
      await sleep(delay);
    }
  }
}

async function releaseRedisLockKey(
  client: Ref<RedisClient>,
  key: string,
  token: string,
): Promise<void> {
  try {
    await client.sendCommand(["EVAL", REDIS_LOCK_RELEASE_LUA, "1", key, token]);
  } catch (_e) {
    // Best-effort release: if Redis is unreachable, TTL expires the key.
  }
}

async function runUnderRedisLock<T, E = never>(
  client: Ref<RedisClient>,
  key: string,
  token: string,
  ttlMs: i64,
  renewEveryMs: i64,
  fn: (signal: AbortSignal) => Promise<T> throws E,
  callerSignal: Ref<AbortSignal | undefined>,
): Promise<T> throws E {
  const stopRenew = new AbortController();
  const lockAbort = new AbortController();
  const lockSignal = lockAbort.signal.clone();
  const renewer = spawn(
    renewRedisLock(
      client.clone(),
      key.clone(),
      token.clone(),
      ttlMs,
      renewEveryMs,
      stopRenew.signal.clone(),
      lockAbort,
    ),
  );
  const fnSignal =
    callerSignal !== undefined
      ? AbortSignal.any([lockSignal, callerSignal.clone()])
      : lockSignal;
  try {
    const value = await fn(fnSignal);
    stopRenew.abort();
    await renewer;
    await releaseRedisLockKey(client, key, token);
    return value;
  } catch (e) {
    stopRenew.abort();
    await renewer;
    await releaseRedisLockKey(client, key, token);
    throw e;
  }
}

// Runs fn while holding a TTL-based distributed lock in Redis.
// Acquires atomically via SET key token NX PX ttlMs with a random 128-bit token, renews the
// TTL in the background via atomic Lua compare-and-pexpire (aborting fn's AbortSignal if
// renewal fails or the token is lost), and releases in finally via atomic Lua compare-and-del
// so another holder's lock is never deleted.
//
// Consistency note: Redis TTL locks provide a weaker guarantee than Postgres session advisory
// locks (std:postgres withLock). A process pause or network partition longer than ttlMs can
// allow the key to expire while fn is still running, letting another server acquire the lock
// before this holder observes the failed renewal. Prefer Postgres advisory locks when strict
// session-bound mutual exclusion is needed, or pair Redis locks with idempotent operations.
export async function withRedisLock<T, E = never>(
  client: Ref<RedisClient>,
  name: string,
  fn: (signal: AbortSignal) => Promise<T> throws E,
  options: RedisLockOptions = {},
): Promise<T> throws
  E | RedisLockBusyError | RedisError | IoError | AbortError | TypeError {
  const cfg = validateRedisLockOptions(name, options, false);
  const token = randomLockToken();
  const acquired = await acquireRedisLockToken(
    client,
    cfg,
    token,
    options.signal,
  );
  if (!acquired) {
    if (cfg.wait && cfg.timeoutMs > 0) {
      throw new RedisLockBusyError(
        "timed out after " +
          String(cfg.timeoutMs) +
          "ms waiting for Redis lock '" +
          name +
          "'",
        name,
      );
    }
    throw new RedisLockBusyError(
      "Redis lock '" + name + "' is already held",
      name,
    );
  }
  return await runUnderRedisLock<T, E>(
    client,
    cfg.key,
    token,
    cfg.ttlMs,
    cfg.renewEveryMs,
    fn,
    options.signal,
  );
}

// Non-blocking variant of withRedisLock: attempts SET NX PX once and returns null if busy.
export async function tryWithRedisLock<T, E = never>(
  client: Ref<RedisClient>,
  name: string,
  fn: (signal: AbortSignal) => Promise<T> throws E,
  options: RedisLockOptions = {},
): Promise<T | null> throws E | RedisError | IoError | AbortError | TypeError {
  const cfg = validateRedisLockOptions(name, options, true);
  const token = randomLockToken();
  const acquired = await acquireRedisLockToken(
    client,
    cfg,
    token,
    options.signal,
  );
  if (!acquired) return null;
  return await runUnderRedisLock<T, E>(
    client,
    cfg.key,
    token,
    cfg.ttlMs,
    cfg.renewEveryMs,
    fn,
    options.signal,
  );
}

export function createClient(
  options: RedisClientOptions = {},
): RedisClient throws TypeError {
  return new RedisClient(
    config(options.url ?? "redis://localhost:6379", options.poolSize ?? 10),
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

function asText(reply: RedisReply): string throws RedisError {
  if (typeof reply === "string") return reply;
  throw new RedisError("ERR the server's reply isn't a string");
}

function asOptionalText(reply: RedisReply): string | null throws RedisError {
  if (reply === null) return null;
  return asText(reply);
}

function asInteger(reply: RedisReply): i64 throws RedisError {
  if (typeof reply === "number") return reply;
  throw new RedisError("ERR the server's reply isn't an integer");
}

function asOptionalInteger(reply: RedisReply): i64 | null throws RedisError {
  if (reply === null) return null;
  return asInteger(reply);
}

function asFloat(reply: RedisReply): f64 throws RedisError {
  const text = asText(reply);
  if (text === "inf" || text === "+inf") return 1.0 / 0.0;
  if (text === "-inf") return -1.0 / 0.0;
  const n = parseFloat(text);
  if (n === null) throw new RedisError("ERR the server's reply isn't a number");
  return n;
}

function asOptionalFloat(reply: RedisReply): f64 | null throws RedisError {
  if (reply === null) return null;
  return asFloat(reply);
}

function asArray(reply: RedisReply): RedisReply[] throws RedisError {
  if (Array.isArray(reply)) return reply;
  throw new RedisError("ERR the server's reply isn't an array");
}

function asStringArray(reply: RedisReply): string[] throws RedisError {
  const arr = asArray(reply);
  let out: string[] = [];
  for (const item of arr) out.push(asText(item.clone()));
  return out;
}

function asOptionalStringArray(
  reply: RedisReply,
): (string | null)[] throws RedisError {
  const arr = asArray(reply);
  let out: (string | null)[] = [];
  for (const item of arr) out.push(asOptionalText(item.clone()));
  return out;
}

function asStringRecord(
  reply: RedisReply,
): Record<string, string> throws RedisError {
  const arr = asArray(reply);
  let out: Record<string, string> = {};
  let i: usize = 0;
  while (i + 1 < arr.length) {
    const k = asText(arr[i].clone());
    const v = asText(arr[i + 1].clone());
    out[k] = v;
    i += 2;
  }
  return out;
}

function asZMembers(reply: RedisReply): ZMember[] throws RedisError {
  const arr = asArray(reply);
  let out: ZMember[] = [];
  let i: usize = 0;
  while (i + 1 < arr.length) {
    const value = asText(arr[i].clone());
    const score = asFloat(arr[i + 1].clone());
    out.push({ score: score, value: value });
    i += 2;
  }
  return out;
}

function asStreamEntries(reply: RedisReply): XStreamEntry[] throws RedisError {
  const arr = asArray(reply);
  let out: XStreamEntry[] = [];
  for (const item of arr) {
    if (item === null) continue;
    const pair = asArray(item.clone());
    if (pair.length < 2)
      throw new RedisError("ERR malformed stream entry reply");
    const id = asText(pair[0].clone());
    const rawFields = pair[1].clone();
    const message: Record<string, string> =
      rawFields === null ? {} : asStringRecord(rawFields);
    out.push({ id: id, message: message });
  }
  return out;
}

function asXReadReply(
  reply: RedisReply,
): XReadReply[] | null throws RedisError {
  if (reply === null) return null;
  const arr = asArray(reply);
  let out: XReadReply[] = [];
  for (const item of arr) {
    const pair = asArray(item.clone());
    if (pair.length < 2)
      throw new RedisError("ERR malformed stream read reply");
    const name = asText(pair[0].clone());
    const messages = asStreamEntries(pair[1].clone());
    out.push({ name: name, messages: messages });
  }
  return out;
}

function asXPendingReply(reply: RedisReply): XPendingReply throws RedisError {
  const arr = asArray(reply);
  if (arr.length < 4) throw new RedisError("ERR malformed XPENDING reply");
  const pending = asInteger(arr[0].clone());
  const firstId = asOptionalText(arr[1].clone());
  const lastId = asOptionalText(arr[2].clone());
  let consumers: XPendingConsumer[] = [];
  const rawConsumers = arr[3].clone();
  if (rawConsumers !== null) {
    const list = asArray(rawConsumers);
    for (const item of list) {
      const pair = asArray(item.clone());
      if (pair.length < 2)
        throw new RedisError("ERR malformed XPENDING consumer entry");
      const name = asText(pair[0].clone());
      const rawCount = pair[1].clone();
      let deliveries: i64;
      if (typeof rawCount === "number") deliveries = rawCount;
      else if (typeof rawCount === "string")
        deliveries = parseInt(rawCount) ?? 0;
      else throw new RedisError("ERR malformed XPENDING consumer count");
      consumers.push({ name: name, deliveriesCounter: deliveries });
    }
  }
  return {
    pending: pending,
    firstId: firstId,
    lastId: lastId,
    consumers: consumers,
  };
}

function pushStrings(args: Mut<string[]>, items: string | string[]): void {
  if (typeof items === "string") args.push(items);
  else for (const s of items) args.push(s);
}

function intBound(v: i64 | string): string {
  if (typeof v === "string") return v;
  return String(v);
}

function scoreBound(v: f64 | string): string {
  if (typeof v === "string") return v;
  return String(v);
}

function zRangeArgs(
  key: string,
  min: i64 | string,
  max: i64 | string,
  options: ZRangeOptions,
  withScores: boolean,
): string[] {
  let args: string[] = ["ZRANGE", key, intBound(min), intBound(max)];
  const by = options.BY;
  if (by === "SCORE") args.push("BYSCORE");
  else if (by === "LEX") args.push("BYLEX");
  if (options.REV === true) args.push("REV");
  const limit = options.LIMIT;
  if (limit !== null) {
    args.push("LIMIT");
    args.push(String(limit.offset));
    args.push(String(limit.count));
  }
  if (withScores) args.push("WITHSCORES");
  return args;
}

function pushReadStreams(
  args: Mut<string[]>,
  streams: XReadStream | XReadStream[],
): void {
  args.push("STREAMS");
  if (Array.isArray(streams)) {
    for (const s of streams) args.push(s.key);
    for (const s of streams) args.push(s.id);
  } else {
    args.push(streams.key);
    args.push(streams.id);
  }
}

function buildSetArgs(
  key: string,
  value: string,
  options: SetOptions,
): string[] {
  let args: string[] = ["SET", key, value];
  const ex = options.EX;
  if (ex !== null) {
    args.push("EX");
    args.push(String(ex));
  }
  const px = options.PX;
  if (px !== null) {
    args.push("PX");
    args.push(String(px));
  }
  if (options.NX === true) args.push("NX");
  if (options.XX === true) args.push("XX");
  return args;
}

function buildDelArgs(keys: string | string[]): string[] {
  let args: string[] = ["DEL"];
  pushStrings(args, keys);
  return args;
}

function buildHSetArgs(
  key: string,
  fieldOrValues: string | Record<string, string>,
  value?: string,
): string[] {
  let args: string[] = ["HSET", key];
  if (typeof fieldOrValues === "string") {
    args.push(fieldOrValues);
    args.push(value ?? "");
  } else {
    for (const [f, v] of Object.entries(fieldOrValues)) {
      args.push(f);
      args.push(v);
    }
  }
  return args;
}

function buildZAddArgs(
  key: string,
  members: ZMember | ZMember[],
  options: ZAddOptions,
): string[] {
  let args: string[] = ["ZADD", key];
  if (options.NX === true) args.push("NX");
  if (options.XX === true) args.push("XX");
  if (options.GT === true) args.push("GT");
  if (options.LT === true) args.push("LT");
  if (options.CH === true) args.push("CH");
  if (Array.isArray(members)) {
    for (const m of members) {
      args.push(String(m.score));
      args.push(m.value);
    }
  } else {
    args.push(String(members.score));
    args.push(members.value);
  }
  return args;
}

function buildEvalArgs(
  cmd: string,
  scriptOrSha: string,
  keys: string[],
  args: string[],
): string[] {
  let out: string[] = [cmd, scriptOrSha, String(keys.length as i64)];
  for (const k of keys) out.push(k);
  for (const a of args) out.push(a);
  return out;
}

// Options for RedisRoomAdapter.
// channel names the Redis pub/sub channel shared by every copy of the service.
export type RedisRoomAdapterOptions = {
  channel?: string;
};

type __redisRoomState = {
  closed: boolean;
  stopper: AbortController;
  done: Channel<boolean> | null;
};

// Cross-server WebSocket room adapter over std:redis PUBLISH and SUBSCRIBE.
// Messages sent while the Redis link is down fail without buffering and increment droppedCount.
// close() aborts the underlying SUBSCRIBE read signal and waits for the subscriber task and
// dedicated socket to exit cleanly.
export class RedisRoomAdapter {
  #client: RedisClient;
  #channel: string;
  #shared: shared<{
    state: Lock<__redisRoomState>;
    dropped: Atomic<i64>;
  }>;

  constructor(client: RedisClient, options: RedisRoomAdapterOptions = {}) {
    this.#client = client;
    this.#channel = options.channel ?? "fish:ws:rooms";
    this.#shared = shared({
      state: new Lock<__redisRoomState>({
        closed: false,
        stopper: new AbortController(),
        done: null,
      }),
      dropped: new Atomic(0),
    });
  }

  get channel(): string {
    return this.#channel.clone();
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
      return new Error("RedisRoomAdapter is closed");
    }
    const client = this.#client.clone();
    const channel = this.#channel.clone();
    try {
      await client.publish(channel, payload);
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
    const done = new Channel<boolean>(1);
    const stop = this.#shared.state.update((s): AbortSignal | null => {
      if (s.closed) return null;
      s.done = done.clone();
      return s.stopper.signal;
    });
    if (stop === null) {
      done.close();
      return new Error("RedisRoomAdapter is closed");
    }
    const client = this.#client.clone();
    const channel = this.#channel.clone();
    const stopSig = stop!;
    spawn(async () => {
      try {
        for await (const msg of client.subscribe(channel, {
          signal: stopSig.clone(),
        })) {
          if (stopSig.aborted) break;
          inbox.trySend({ room: "", payload: msg.message });
        }
      } catch (_e) {}
      done.close();
    });
    return null;
  }

  async close(this: Ref<this>): Promise<void> {
    const snap = this.#shared.state.update(
      (
        s,
      ): {
        stopper: AbortController;
        done: Channel<boolean> | null;
      } => {
        s.closed = true;
        const done = s.done !== null ? s.done!.clone() : null;
        s.done = null;
        return { stopper: s.stopper.clone(), done: done };
      },
    );
    snap.stopper.abort();
    if (snap.done !== null) {
      await snap.done!.receive();
    }
  }
}

export function redisRoomAdapter(
  client: RedisClient,
  options: RedisRoomAdapterOptions = {},
): RedisRoomAdapter {
  return new RedisRoomAdapter(client, options);
}

// ============================================================================
// Redis Cluster and Sentinel
// ============================================================================

const CLUSTER_SLOT_COUNT: i64 = 16384;

// Computes the Redis Cluster hash slot (0..16383) using CRC-16/XMODEM (poly 0x1021, init 0).
// If the key contains a non-empty {hashtag} (first '{' and first '}' after it), only the
// substring between them is hashed.
export function hashSlot(key: string): i64 {
  const bytes = new TextEncoder().encode(key);
  const len = bytes.length as i64;
  let start: i64 = 0;
  let end: i64 = len;
  let openIdx: i64 = -1;
  for (let i: i64 = 0; i < len; i++) {
    if (bytes[i as usize] === 123) {
      openIdx = i;
      break;
    }
  }
  if (openIdx >= 0) {
    let closeIdx: i64 = -1;
    for (let i: i64 = openIdx + 1; i < len; i++) {
      if (bytes[i as usize] === 125) {
        closeIdx = i;
        break;
      }
    }
    if (closeIdx > openIdx + 1) {
      start = openIdx + 1;
      end = closeIdx;
    }
  }
  let crc: i64 = 0;
  for (let i: i64 = start; i < end; i++) {
    crc = crc ^ ((bytes[i as usize] as i64) << 8);
    for (let b: i64 = 0; b < 8; b++) {
      if ((crc & 0x8000) !== 0) {
        crc = ((crc << 1) ^ 0x1021) & 0xffff;
      } else {
        crc = (crc << 1) & 0xffff;
      }
    }
  }
  return crc & 16383;
}

// A host and port pair identifying a Redis server or Sentinel node.
export type RedisNodeAddress = {
  host: string;
  port: i64;
};

// Options for connectCluster / RedisCluster.
export type RedisClusterOptions = {
  user?: string;
  password?: string;
  tls?: boolean;
  poolSize?: i64;
  maxRedirects?: i64;
};

// Options for connectSentinel / RedisSentinel.
export type RedisSentinelOptions = {
  sentinels: (string | RedisNodeAddress)[];
  masterName: string;
  user?: string;
  password?: string;
  sentinelUser?: string;
  sentinelPassword?: string;
  db?: i64;
  tls?: boolean;
  poolSize?: i64;
  verifyRole?: boolean;
};

type ParsedNode = {
  host: string;
  port: i64;
  user: string;
  password: string;
  tls: boolean;
};

function nodeKey(host: string, port: i64): string {
  if (host.includes(":") && !host.startsWith("[")) {
    return "[" + host + "]:" + String(port);
  }
  return host + ":" + String(port);
}

function parseHostPort(
  spec: string,
  defaultPort: i64,
): RedisNodeAddress throws TypeError {
  const trimmed = spec.trim();
  if (trimmed.length === 0)
    throw new TypeError("Redis node address must not be empty");
  if (trimmed.startsWith("[")) {
    const closeBracket = trimmed.indexOf("]");
    if (closeBracket < 0)
      throw new TypeError("invalid IPv6 Redis node address: " + trimmed);
    const host = trimmed.slice(1, closeBracket);
    if (host.length === 0)
      throw new TypeError("Redis node host must not be empty");
    const rest = trimmed.slice(closeBracket + 1);
    if (rest.length === 0) return { host: host, port: defaultPort };
    if (!rest.startsWith(":"))
      throw new TypeError("invalid Redis node address: " + trimmed);
    const port = parseInt(rest.slice(1));
    if (port === null || port < 1 || port > 65535)
      throw new TypeError("invalid Redis node port in: " + trimmed);
    return { host: host, port: port };
  }
  const colon = trimmed.lastIndexOf(":");
  if (colon < 0) return { host: trimmed, port: defaultPort };
  const host = trimmed.slice(0, colon);
  if (host.length === 0)
    throw new TypeError("Redis node host must not be empty");
  const port = parseInt(trimmed.slice(colon + 1));
  if (port === null || port < 1 || port > 65535)
    throw new TypeError("invalid Redis node port in: " + trimmed);
  return { host: host, port: port };
}

function parseNodeInput(
  input: string | RedisNodeAddress,
  defaultPort: i64,
  defaultUser: string,
  defaultPassword: string,
  defaultTls: boolean,
): ParsedNode throws TypeError {
  if (typeof input === "string") {
    if (input.startsWith("redis://") || input.startsWith("rediss://")) {
      const cfg = config(input, 1);
      return {
        host: cfg.host,
        port: cfg.port,
        user: cfg.user.length > 0 ? cfg.user : defaultUser,
        password: cfg.password.length > 0 ? cfg.password : defaultPassword,
        tls: cfg.tls || defaultTls,
      };
    }
    const addr = parseHostPort(input, defaultPort);
    return {
      host: addr.host,
      port: addr.port,
      user: defaultUser,
      password: defaultPassword,
      tls: defaultTls,
    };
  }
  if (input.host.length === 0)
    throw new TypeError("Redis node host must not be empty");
  if (input.port < 1 || input.port > 65535)
    throw new TypeError("invalid Redis node port: " + String(input.port));
  return {
    host: input.host.clone(),
    port: input.port,
    user: defaultUser,
    password: defaultPassword,
    tls: defaultTls,
  };
}

// Validates that all keys in a command or batch map to the same hash slot.
// Returns -1 when keys is empty; otherwise returns the shared slot or throws a CROSSSLOT RedisError
// naming the conflicting keys and their slots.
function assertSameSlot(keys: Ref<string[]>): i64 throws RedisError {
  if (keys.length === 0) return -1;
  const firstKey = keys[0];
  const firstSlot = hashSlot(firstKey.clone());
  for (let i: usize = 1; i < keys.length; i++) {
    const k = keys[i];
    const s = hashSlot(k.clone());
    if (s !== firstSlot) {
      throw new RedisError(
        "CROSSSLOT Keys in request don't hash to the same slot: '" +
          firstKey +
          "' (slot " +
          String(firstSlot) +
          ") and '" +
          k +
          "' (slot " +
          String(s) +
          ")",
      );
    }
  }
  return firstSlot;
}

// Extracts the key arguments from a Redis command for cluster slot routing and cross-slot checks.
function extractCommandKeys(args: Ref<string[]>): string[] {
  if (args.length === 0) return [];
  const cmd = args[0].toUpperCase();
  if (
    cmd === "PING" ||
    cmd === "ECHO" ||
    cmd === "QUIT" ||
    cmd === "AUTH" ||
    cmd === "HELLO" ||
    cmd === "SELECT" ||
    cmd === "INFO" ||
    cmd === "TIME" ||
    cmd === "DBSIZE" ||
    cmd === "CLUSTER" ||
    cmd === "COMMAND" ||
    cmd === "CONFIG" ||
    cmd === "CLIENT" ||
    cmd === "SCRIPT" ||
    cmd === "ROLE" ||
    cmd === "SENTINEL" ||
    cmd === "MULTI" ||
    cmd === "EXEC" ||
    cmd === "DISCARD" ||
    cmd === "UNWATCH" ||
    cmd === "ASKING" ||
    cmd === "PUBLISH" ||
    cmd === "SUBSCRIBE" ||
    cmd === "UNSUBSCRIBE"
  ) {
    return [];
  }
  if (
    cmd === "DEL" ||
    cmd === "UNLINK" ||
    cmd === "EXISTS" ||
    cmd === "MGET" ||
    cmd === "WATCH" ||
    cmd === "TOUCH" ||
    cmd === "SINTER" ||
    cmd === "SUNION" ||
    cmd === "SDIFF" ||
    cmd === "PFCOUNT" ||
    cmd === "SINTERSTORE" ||
    cmd === "SUNIONSTORE" ||
    cmd === "SDIFFSTORE"
  ) {
    let out: string[] = [];
    for (let i: usize = 1; i < args.length; i++) out.push(args[i].clone());
    return out;
  }
  if (cmd === "MSET" || cmd === "MSETNX") {
    let out: string[] = [];
    let i: usize = 1;
    while (i < args.length) {
      out.push(args[i].clone());
      i += 2;
    }
    return out;
  }
  if (
    cmd === "EVAL" ||
    cmd === "EVALSHA" ||
    cmd === "EVAL_RO" ||
    cmd === "EVALSHA_RO" ||
    cmd === "FCALL" ||
    cmd === "FCALL_RO"
  ) {
    if (args.length < 3) return [];
    const numKeys = parseInt(args[2]) ?? 0;
    let out: string[] = [];
    for (let i: i64 = 0; i < numKeys; i++) {
      const idx = (3 + i) as usize;
      if (idx < args.length) out.push(args[idx].clone());
    }
    return out;
  }
  if (
    cmd === "RENAME" ||
    cmd === "RENAMENX" ||
    cmd === "COPY" ||
    cmd === "SMOVE" ||
    cmd === "LMOVE" ||
    cmd === "BLMOVE" ||
    cmd === "RPOPLPUSH" ||
    cmd === "BRPOPLPUSH"
  ) {
    let out: string[] = [];
    if (args.length >= 2) out.push(args[1].clone());
    if (args.length >= 3) out.push(args[2].clone());
    return out;
  }
  if (cmd === "ZUNIONSTORE" || cmd === "ZINTERSTORE" || cmd === "ZDIFFSTORE") {
    let out: string[] = [];
    if (args.length >= 2) out.push(args[1].clone());
    if (args.length >= 3) {
      const numKeys = parseInt(args[2]) ?? 0;
      for (let i: i64 = 0; i < numKeys; i++) {
        const idx = (3 + i) as usize;
        if (idx < args.length) out.push(args[idx].clone());
      }
    }
    return out;
  }
  if (cmd === "ZUNION" || cmd === "ZINTER" || cmd === "ZDIFF") {
    let out: string[] = [];
    if (args.length >= 2) {
      const numKeys = parseInt(args[1]) ?? 0;
      for (let i: i64 = 0; i < numKeys; i++) {
        const idx = (2 + i) as usize;
        if (idx < args.length) out.push(args[idx].clone());
      }
    }
    return out;
  }
  if (cmd === "XREAD" || cmd === "XREADGROUP") {
    let streamsIdx: i64 = -1;
    for (let i: usize = 1; i < args.length; i++) {
      if (args[i].toUpperCase() === "STREAMS") {
        streamsIdx = i as i64;
        break;
      }
    }
    if (streamsIdx < 0) return [];
    const restCount = (args.length as i64) - streamsIdx - 1;
    const keyCount = restCount / 2;
    let out: string[] = [];
    for (let i: i64 = 0; i < keyCount; i++) {
      out.push(args[(streamsIdx + 1 + i) as usize].clone());
    }
    return out;
  }
  if (cmd === "XGROUP") {
    if (args.length >= 3) return [args[2].clone()];
    return [];
  }
  if (cmd === "BITOP") {
    let out: string[] = [];
    for (let i: usize = 2; i < args.length; i++) out.push(args[i].clone());
    return out;
  }
  if (args.length >= 2) return [args[1].clone()];
  return [];
}

type ClusterRedirect = {
  kind: "MOVED" | "ASK";
  slot: i64;
  host: string;
  port: i64;
};

function parseClusterRedirect(err: Ref<RedisError>): ClusterRedirect | null {
  if (err.code !== "MOVED" && err.code !== "ASK") return null;
  const parts = err.message.split(" ");
  if (parts.length < 3) return null;
  const slot = parseInt(parts[1]);
  if (slot === null || slot < 0 || slot >= CLUSTER_SLOT_COUNT) return null;
  try {
    const addr = parseHostPort(parts[2], 6379);
    return {
      kind: err.code === "MOVED" ? "MOVED" : "ASK",
      slot: slot,
      host: addr.host,
      port: addr.port,
    };
  } catch (_e) {
    return null;
  }
}

type SlotRange = {
  start: i64;
  end: i64;
  host: string;
  port: i64;
};

function parseClusterSlotsReply(
  reply: RedisReply,
  fallbackHost: string,
): SlotRange[] throws RedisError {
  const entries = asArray(reply);
  let ranges: SlotRange[] = [];
  for (const entry of entries) {
    const row = asArray(entry.clone());
    if (row.length < 3) continue;
    const start = asInteger(row[0].clone());
    const end = asInteger(row[1].clone());
    const master = asArray(row[2].clone());
    if (master.length < 2) continue;
    const rawHost = asText(master[0].clone());
    const host = rawHost.length === 0 ? fallbackHost.clone() : rawHost;
    const port = asInteger(master[1].clone());
    if (port < 1 || port > 65535) continue;
    ranges.push({ start: start, end: end, host: host, port: port });
  }
  return ranges;
}

function parseClusterShardsReply(
  reply: RedisReply,
  fallbackHost: string,
): SlotRange[] throws RedisError {
  const shards = asArray(reply);
  let ranges: SlotRange[] = [];
  for (const shard of shards) {
    const kv = asArray(shard.clone());
    let slotPairs: i64[] = [];
    let masterHost = "";
    let masterPort: i64 = -1;
    let i: usize = 0;
    while (i + 1 < kv.length) {
      const k = asText(kv[i].clone());
      const v = kv[i + 1].clone();
      if (k === "slots") {
        const sArr = asArray(v);
        for (const sItem of sArr) slotPairs.push(asInteger(sItem.clone()));
      } else if (k === "nodes") {
        const nArr = asArray(v);
        for (const nodeItem of nArr) {
          const nKv = asArray(nodeItem.clone());
          let role = "";
          let endpoint = "";
          let ip = "";
          let port: i64 = -1;
          let j: usize = 0;
          while (j + 1 < nKv.length) {
            const nk = asText(nKv[j].clone());
            const nv = nKv[j + 1].clone();
            if (nk === "role" && typeof nv === "string") role = nv;
            else if (nk === "endpoint" && typeof nv === "string") endpoint = nv;
            else if (nk === "ip" && typeof nv === "string") ip = nv;
            else if (nk === "port" && typeof nv === "number") port = nv;
            j += 2;
          }
          if (role === "master" && port >= 1 && port <= 65535) {
            masterHost =
              endpoint.length > 0
                ? endpoint
                : ip.length > 0
                  ? ip
                  : fallbackHost.clone();
            masterPort = port;
            break;
          }
        }
      }
      i += 2;
    }
    if (masterPort >= 1 && masterPort <= 65535) {
      let p: usize = 0;
      while (p + 1 < slotPairs.length) {
        ranges.push({
          start: slotPairs[p],
          end: slotPairs[p + 1],
          host: masterHost.clone(),
          port: masterPort,
        });
        p += 2;
      }
    }
  }
  return ranges;
}

// Sends ASKING followed by cmd on the same pooled connection of client.
async function sendAskingOnClient(
  client: Ref<RedisClient>,
  args: Ref<string[]>,
): Promise<RedisReply> throws RedisError | IoError | AbortError {
  const parts = client.poolParts();
  const state = parts.state;
  const _permit = await state.gate.acquire();
  const idle = state.idle.update((cs) => cs.pop());
  let conn: Conn;
  if (idle === null) conn = await Conn.open(parts.config);
  else conn = idle;
  const batch: string[][] = [["ASKING"], args.clone()];
  await conn.stream.write(encodeBatch(batch));
  const askReply = await conn.reply();
  const cmdReply = await conn.reply();
  state.idle.update((cs) => cs.push(conn));
  if (askReply instanceof RedisError) throw askReply;
  if (cmdReply instanceof RedisError) throw cmdReply;
  return cmdReply;
}

// Sends ASKING followed by EVALSHA (with NOSCRIPT fallback to EVAL) on the same pooled connection.
async function sendAskingEvalScriptOnClient(
  client: Ref<RedisClient>,
  script: string,
  sha: string,
  keys: string[],
  args: string[],
): Promise<RedisReply> throws RedisError | IoError | AbortError {
  const parts = client.poolParts();
  const state = parts.state;
  const _permit = await state.gate.acquire();
  const idle = state.idle.update((cs) => cs.pop());
  let conn: Conn;
  if (idle === null) conn = await Conn.open(parts.config);
  else conn = idle;
  const shaCmd = buildEvalArgs("EVALSHA", sha, keys.clone(), args.clone());
  await conn.stream.write(encodeBatch([["ASKING"], shaCmd]));
  const askReply = await conn.reply();
  let reply = await conn.reply();
  if (
    !(askReply instanceof RedisError) &&
    reply instanceof RedisError &&
    reply.code === "NOSCRIPT"
  ) {
    const evalCmd = buildEvalArgs("EVAL", script, keys, args);
    await conn.stream.write(encodeBatch([["ASKING"], evalCmd]));
    const askReply2 = await conn.reply();
    reply = await conn.reply();
    if (askReply2 instanceof RedisError) {
      state.idle.update((cs) => cs.push(conn));
      throw askReply2;
    }
  }
  state.idle.update((cs) => cs.push(conn));
  if (askReply instanceof RedisError) throw askReply;
  if (reply instanceof RedisError) throw reply;
  return reply;
}

// Executes a pipeline batch on client, optionally prepending ASKING before each command
// on the same connection (since ASKING is one-shot outside MULTI).
async function execPipelineOnClient(
  client: Ref<RedisClient>,
  commands: Ref<string[][]>,
  asking: boolean,
): Promise<PipelineReply[]> throws RedisError | IoError | AbortError {
  const parts = client.poolParts();
  const state = parts.state;
  const _permit = await state.gate.acquire();
  const idle = state.idle.update((cs) => cs.pop());
  let conn: Conn;
  if (idle === null) conn = await Conn.open(parts.config);
  else conn = idle;
  let wire: string[][] = [];
  for (const cmd of commands) {
    if (asking) wire.push(["ASKING"]);
    wire.push(cmd.clone());
  }
  await conn.stream.write(encodeBatch(wire));
  let askErr: RedisError | null = null;
  let results: PipelineReply[] = [];
  for (let i: usize = 0; i < commands.length; i++) {
    if (asking) {
      const askReply = await conn.reply();
      if (askReply instanceof RedisError && askErr === null) askErr = askReply;
    }
    const r = await conn.reply();
    if (r instanceof RedisError) results.push({ ok: false, error: r });
    else results.push({ ok: true, value: r });
  }
  state.idle.update((cs) => cs.push(conn));
  if (askErr !== null) throw askErr;
  return results;
}

// Executes a MULTI/EXEC batch on client, optionally prepending ASKING on the same connection.
async function execMultiOnClient(
  client: Ref<RedisClient>,
  commands: Ref<string[][]>,
  asking: boolean,
): Promise<RedisReply[] | null> throws RedisError | IoError | AbortError {
  const parts = client.poolParts();
  const state = parts.state;
  const _permit = await state.gate.acquire();
  const idle = state.idle.update((cs) => cs.pop());
  let conn: Conn;
  if (idle === null) conn = await Conn.open(parts.config);
  else conn = idle;
  if (asking) {
    await conn.stream.write(encode(["ASKING"]));
    const askReply = await conn.reply();
    if (askReply instanceof RedisError) {
      state.idle.update((cs) => cs.push(conn));
      throw askReply;
    }
  }
  const outcome = await execMultiOnConn(conn, commands);
  if (outcome.clean) state.idle.update((cs) => cs.push(conn));
  if (outcome.error !== null) throw outcome.error;
  if (outcome.aborted) return null;
  return outcome.values;
}

type ClusterState = {
  slots: string[];
  nodes: Map<string, RedisClient>;
  nodeAddrs: Map<string, RedisNodeAddress>;
  seeds: RedisNodeAddress[];
  closed: boolean;
};

type ClusterShared = {
  lock: Lock<ClusterState>;
};

// A Redis Cluster client that routes each command to its key's slot owner, follows MOVED
// and ASK redirections, and refuses cross-slot multi-key commands or batches before sending.
export class RedisCluster {
  private user: string;
  private password: string;
  private tls: boolean;
  private poolSize: i64;
  private maxRedirects: i64;
  private state: shared<ClusterShared>;

  constructor(
    seeds: RedisNodeAddress[],
    user: string,
    password: string,
    tls: boolean,
    poolSize: i64,
    maxRedirects: i64,
  ) {
    let slots: string[] = [];
    for (let i: i64 = 0; i < CLUSTER_SLOT_COUNT; i++) slots.push("");
    let nodeAddrs = new Map<string, RedisNodeAddress>();
    for (const s of seeds) {
      nodeAddrs.set(nodeKey(s.host, s.port), {
        host: s.host.clone(),
        port: s.port,
      });
    }
    this.user = user;
    this.password = password;
    this.tls = tls;
    this.poolSize = poolSize;
    this.maxRedirects = maxRedirects;
    this.state = shared<ClusterShared>({
      lock: new Lock<ClusterState>({
        slots: slots,
        nodes: new Map<string, RedisClient>(),
        nodeAddrs: nodeAddrs,
        seeds: seeds,
        closed: false,
      }),
    });
  }

  private makeNodeConfig(this: Ref<this>, host: string, port: i64): Config {
    return {
      host: host,
      port: port,
      user: this.user.clone(),
      password: this.password.clone(),
      database: 0,
      tls: this.tls,
      max: this.poolSize,
    };
  }

  private getOrCreateClient(
    this: Ref<this>,
    host: string,
    port: i64,
  ): RedisClient throws RedisError {
    const key = nodeKey(host, port);
    const cfg = this.makeNodeConfig(host.clone(), port);
    const existing = this.state.lock.update((s): RedisClient | null => {
      if (s.closed) return null;
      if (!s.nodeAddrs.has(key)) {
        s.nodeAddrs.set(key.clone(), { host: host.clone(), port: port });
      }
      const found = s.nodes.get(key);
      if (found !== null) return found.clone();
      const client = new RedisClient(cfg);
      s.nodes.set(key.clone(), client.clone());
      return client;
    });
    if (existing === null)
      throw new RedisError("ERR RedisCluster client is closed");
    return existing;
  }

  private getClientByKey(
    this: Ref<this>,
    key: string,
  ): RedisClient throws RedisError {
    const addr = this.state.lock.update((s): RedisNodeAddress | null => {
      if (s.closed) return null;
      const found = s.nodeAddrs.get(key);
      if (found !== null) return { host: found.host.clone(), port: found.port };
      return null;
    });
    if (addr === null) {
      try {
        const parsed = parseHostPort(key, 6379);
        return this.getOrCreateClient(parsed.host, parsed.port);
      } catch (_e) {
        throw new RedisError("ERR unknown cluster node " + key);
      }
    }
    return this.getOrCreateClient(addr.host, addr.port);
  }

  // Returns the currently cached owner ("host:port") for a hash slot, or null if unassigned.
  slotOwner(this: Ref<this>, slot: i64): string | null {
    if (slot < 0 || slot >= CLUSTER_SLOT_COUNT) return null;
    return this.state.lock.update((s): string | null => {
      const owner = s.slots[slot as usize];
      return owner.length === 0 ? null : owner.clone();
    });
  }

  // Queries known nodes (or seeds) for CLUSTER SLOTS (falling back to CLUSTER SHARDS)
  // and updates the 16384-slot routing table.
  async refreshSlots(
    this: Ref<this>,
  ): Promise<void> throws RedisError | IoError | AbortError {
    const candidates = this.state.lock.update((s): RedisNodeAddress[] => {
      let out: RedisNodeAddress[] = [];
      let seen = new Set<string>();
      for (const [k, addr] of s.nodeAddrs.entries()) {
        if (!seen.has(k)) {
          seen.add(k.clone());
          out.push({ host: addr.host.clone(), port: addr.port });
        }
      }
      for (const seed of s.seeds) {
        const k = nodeKey(seed.host, seed.port);
        if (!seen.has(k)) {
          seen.add(k);
          out.push({ host: seed.host.clone(), port: seed.port });
        }
      }
      return out;
    });
    let lastErr: RedisError | IoError | AbortError | null = null;
    for (const addr of candidates) {
      try {
        const client = this.getOrCreateClient(addr.host.clone(), addr.port);
        let ranges: SlotRange[] = [];
        try {
          const reply = await client.sendCommand(["CLUSTER", "SLOTS"]);
          ranges = parseClusterSlotsReply(reply, addr.host.clone());
        } catch (slotErr) {
          if (slotErr instanceof RedisError) {
            const shardReply = await client.sendCommand(["CLUSTER", "SHARDS"]);
            ranges = parseClusterShardsReply(shardReply, addr.host.clone());
          } else {
            throw slotErr;
          }
        }
        if (ranges.length === 0) {
          lastErr = new RedisError("ERR CLUSTER SLOTS returned no slot ranges");
          continue;
        }
        this.state.lock.update((s) => {
          for (const r of ranges) {
            const k = nodeKey(r.host, r.port);
            s.nodeAddrs.set(k.clone(), {
              host: r.host.clone(),
              port: r.port,
            });
            let lo = r.start < 0 ? 0 : r.start;
            let hi =
              r.end >= CLUSTER_SLOT_COUNT ? CLUSTER_SLOT_COUNT - 1 : r.end;
            for (let slot = lo; slot <= hi; slot++) {
              s.slots[slot as usize] = k.clone();
            }
          }
        });
        return;
      } catch (e) {
        lastErr = e;
      }
    }
    if (lastErr !== null) {
      throw lastErr;
    }
    throw new RedisError("ERR failed to refresh Redis Cluster slots");
  }

  private async resolveNodeForSlot(
    this: Ref<this>,
    slot: i64,
  ): Promise<string> throws RedisError | IoError | AbortError {
    let target = this.state.lock.update((s): string => {
      if (s.closed) return "";
      if (slot >= 0 && slot < CLUSTER_SLOT_COUNT) {
        const owner = s.slots[slot as usize];
        if (owner.length > 0) return owner.clone();
      }
      if (slot < 0) {
        for (const [k, _addr] of s.nodeAddrs.entries()) return k.clone();
        if (s.seeds.length > 0)
          return nodeKey(s.seeds[0].host, s.seeds[0].port);
      }
      return "";
    });
    if (target.length > 0) return target;
    await this.refreshSlots();
    target = this.state.lock.update((s): string => {
      if (slot >= 0 && slot < CLUSTER_SLOT_COUNT) {
        const owner = s.slots[slot as usize];
        if (owner.length > 0) return owner.clone();
      }
      for (const [k, _addr] of s.nodeAddrs.entries()) return k.clone();
      if (s.seeds.length > 0) return nodeKey(s.seeds[0].host, s.seeds[0].port);
      return "";
    });
    if (target.length === 0)
      throw new RedisError("ERR no Redis Cluster node available for slot");
    return target;
  }

  private applyMoved(this: Ref<this>, redir: Ref<ClusterRedirect>): string {
    const key = nodeKey(redir.host, redir.port);
    this.state.lock.update((s) => {
      s.nodeAddrs.set(key.clone(), {
        host: redir.host.clone(),
        port: redir.port,
      });
      if (redir.slot >= 0 && redir.slot < CLUSTER_SLOT_COUNT) {
        s.slots[redir.slot as usize] = key.clone();
      }
    });
    return key;
  }

  // Sends an arbitrary Redis command, routing to its key's slot owner and following MOVED/ASK.
  async sendCommand(
    this: Ref<this>,
    args: string[],
  ): Promise<RedisReply> throws RedisError | IoError | AbortError {
    const keys = extractCommandKeys(args);
    const slot = assertSameSlot(keys);
    return await this.sendToSlot(slot, args);
  }

  // Alias for sendCommand.
  async command(
    this: Ref<this>,
    args: string[],
  ): Promise<RedisReply> throws RedisError | IoError | AbortError {
    return await this.sendCommand(args);
  }

  async sendToSlot(
    this: Ref<this>,
    slot: i64,
    args: string[],
  ): Promise<RedisReply> throws RedisError | IoError | AbortError {
    let targetKey = await this.resolveNodeForSlot(slot);
    let asking = false;
    let attempt: i64 = 0;
    while (true) {
      try {
        const client = this.getClientByKey(targetKey.clone());
        if (asking) {
          return await sendAskingOnClient(client, args);
        }
        return await client.sendCommand(args.clone());
      } catch (e) {
        if (e instanceof RedisError) {
          const redir = parseClusterRedirect(e);
          if (redir === null || attempt >= this.maxRedirects) throw e;
          attempt += 1;
          if (redir.kind === "MOVED") {
            targetKey = this.applyMoved(redir);
            try {
              await this.refreshSlots();
            } catch (_refreshErr) {}
            // Keep the explicit MOVED owner if topology refresh returned stale data.
            this.applyMoved(redir);
            asking = false;
          } else {
            // ASK: route this single attempt with ASKING without updating the slot table.
            this.getOrCreateClient(redir.host.clone(), redir.port);
            targetKey = nodeKey(redir.host, redir.port);
            asking = true;
          }
          continue;
        }
        if (e instanceof IoError && attempt < this.maxRedirects) {
          attempt += 1;
          asking = false;
          try {
            await this.refreshSlots();
            targetKey = await this.resolveNodeForSlot(slot);
            continue;
          } catch (_refreshErr) {
            throw e;
          }
        }
        throw e;
      }
    }
  }

  async execClusterPipeline(
    this: Ref<this>,
    commands: string[][],
  ): Promise<PipelineReply[]> throws RedisError | IoError | AbortError {
    if (commands.length === 0) return [];
    let allKeys: string[] = [];
    for (const cmd of commands) {
      for (const k of extractCommandKeys(cmd)) allKeys.push(k);
    }
    const slot = assertSameSlot(allKeys);
    let targetKey = await this.resolveNodeForSlot(slot);
    let asking = false;
    let attempt: i64 = 0;
    while (true) {
      try {
        const client = this.getClientByKey(targetKey.clone());
        const replies = await execPipelineOnClient(client, commands, asking);
        // If any reply in the batch is a MOVED/ASK redirect, follow it up to maxRedirects.
        let foundRedir: ClusterRedirect | null = null;
        for (const r of replies) {
          if (!r.ok) {
            const redir = parseClusterRedirect(r.error);
            if (redir !== null) {
              foundRedir = redir;
              break;
            }
          }
        }
        if (foundRedir !== null && attempt < this.maxRedirects) {
          attempt += 1;
          if (foundRedir.kind === "MOVED") {
            targetKey = this.applyMoved(foundRedir);
            try {
              await this.refreshSlots();
            } catch (_refreshErr) {}
            this.applyMoved(foundRedir);
            asking = false;
          } else {
            this.getOrCreateClient(foundRedir.host.clone(), foundRedir.port);
            targetKey = nodeKey(foundRedir.host, foundRedir.port);
            asking = true;
          }
          continue;
        }
        return replies;
      } catch (e) {
        if (e instanceof IoError && attempt < this.maxRedirects) {
          attempt += 1;
          asking = false;
          try {
            await this.refreshSlots();
            targetKey = await this.resolveNodeForSlot(slot);
            continue;
          } catch (_refreshErr) {
            throw e;
          }
        }
        throw e;
      }
    }
  }

  async execClusterMulti(
    this: Ref<this>,
    commands: string[][],
  ): Promise<RedisReply[] | null> throws RedisError | IoError | AbortError {
    if (commands.length === 0) return [];
    let allKeys: string[] = [];
    for (const cmd of commands) {
      for (const k of extractCommandKeys(cmd)) allKeys.push(k);
    }
    const slot = assertSameSlot(allKeys);
    let targetKey = await this.resolveNodeForSlot(slot);
    let asking = false;
    let attempt: i64 = 0;
    while (true) {
      try {
        const client = this.getClientByKey(targetKey.clone());
        return await execMultiOnClient(client, commands, asking);
      } catch (e) {
        if (e instanceof RedisError) {
          const redir = parseClusterRedirect(e);
          if (redir === null || attempt >= this.maxRedirects) throw e;
          attempt += 1;
          if (redir.kind === "MOVED") {
            targetKey = this.applyMoved(redir);
            try {
              await this.refreshSlots();
            } catch (_refreshErr) {}
            this.applyMoved(redir);
            asking = false;
          } else {
            this.getOrCreateClient(redir.host.clone(), redir.port);
            targetKey = nodeKey(redir.host, redir.port);
            asking = true;
          }
          continue;
        }
        if (e instanceof IoError && attempt < this.maxRedirects) {
          attempt += 1;
          asking = false;
          try {
            await this.refreshSlots();
            targetKey = await this.resolveNodeForSlot(slot);
            continue;
          } catch (_refreshErr) {
            throw e;
          }
        }
        throw e;
      }
    }
  }

  async ping(
    this: Ref<this>,
  ): Promise<string> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["PING"]);
    return asText(reply);
  }

  async get(
    this: Ref<this>,
    key: string,
  ): Promise<string | null> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["GET", key]);
    return asOptionalText(reply);
  }

  async set(
    this: Ref<this>,
    key: string,
    value: string,
    options: SetOptions = {},
  ): Promise<string | null> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(buildSetArgs(key, value, options));
    return asOptionalText(reply);
  }

  async mGet(
    this: Ref<this>,
    keys: string[],
  ): Promise<(string | null)[]> throws RedisError | IoError | AbortError {
    if (keys.length === 0) return [];
    let args: string[] = ["MGET"];
    for (const k of keys) args.push(k);
    const reply = await this.sendCommand(args);
    return asOptionalStringArray(reply);
  }

  async mSet(
    this: Ref<this>,
    entries: Record<string, string>,
  ): Promise<string> throws RedisError | IoError | AbortError {
    let args: string[] = ["MSET"];
    for (const [k, v] of Object.entries(entries)) {
      args.push(k);
      args.push(v);
    }
    if (args.length === 1) return "OK";
    const reply = await this.sendCommand(args);
    return asText(reply);
  }

  async del(
    this: Ref<this>,
    keys: string | string[],
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const args = buildDelArgs(keys);
    if (args.length === 1) return 0;
    const reply = await this.sendCommand(args);
    return asInteger(reply);
  }

  async exists(
    this: Ref<this>,
    keys: string | string[],
  ): Promise<i64> throws RedisError | IoError | AbortError {
    let args: string[] = ["EXISTS"];
    pushStrings(args, keys);
    if (args.length === 1) return 0;
    const reply = await this.sendCommand(args);
    return asInteger(reply);
  }

  async incr(
    this: Ref<this>,
    key: string,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["INCR", key]);
    return asInteger(reply);
  }

  async incrBy(
    this: Ref<this>,
    key: string,
    by: i64,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["INCRBY", key, String(by)]);
    return asInteger(reply);
  }

  async decr(
    this: Ref<this>,
    key: string,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["DECR", key]);
    return asInteger(reply);
  }

  async expire(
    this: Ref<this>,
    key: string,
    seconds: i64,
  ): Promise<boolean> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["EXPIRE", key, String(seconds)]);
    return asInteger(reply) === 1;
  }

  async pExpire(
    this: Ref<this>,
    key: string,
    milliseconds: i64,
  ): Promise<boolean> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand([
      "PEXPIRE",
      key,
      String(milliseconds),
    ]);
    return asInteger(reply) === 1;
  }

  async ttl(
    this: Ref<this>,
    key: string,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["TTL", key]);
    return asInteger(reply);
  }

  async pTtl(
    this: Ref<this>,
    key: string,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["PTTL", key]);
    return asInteger(reply);
  }

  async hSet(
    this: Ref<this>,
    key: string,
    fieldOrValues: string | Record<string, string>,
    value?: string,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const args = buildHSetArgs(key, fieldOrValues, value);
    if (args.length === 2) return 0;
    const reply = await this.sendCommand(args);
    return asInteger(reply);
  }

  async hGet(
    this: Ref<this>,
    key: string,
    field: string,
  ): Promise<string | null> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["HGET", key, field]);
    return asOptionalText(reply);
  }

  async hGetAll(
    this: Ref<this>,
    key: string,
  ): Promise<Record<string, string>> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["HGETALL", key]);
    return asStringRecord(reply);
  }

  async hDel(
    this: Ref<this>,
    key: string,
    fields: string | string[],
  ): Promise<i64> throws RedisError | IoError | AbortError {
    let args: string[] = ["HDEL", key];
    pushStrings(args, fields);
    if (args.length === 2) return 0;
    const reply = await this.sendCommand(args);
    return asInteger(reply);
  }

  async lPush(
    this: Ref<this>,
    key: string,
    elements: string | string[],
  ): Promise<i64> throws RedisError | IoError | AbortError {
    let args: string[] = ["LPUSH", key];
    pushStrings(args, elements);
    if (args.length === 2) return await this.lLen(key);
    const reply = await this.sendCommand(args);
    return asInteger(reply);
  }

  async rPush(
    this: Ref<this>,
    key: string,
    elements: string | string[],
  ): Promise<i64> throws RedisError | IoError | AbortError {
    let args: string[] = ["RPUSH", key];
    pushStrings(args, elements);
    if (args.length === 2) return await this.lLen(key);
    const reply = await this.sendCommand(args);
    return asInteger(reply);
  }

  async lRange(
    this: Ref<this>,
    key: string,
    start: i64,
    stop: i64,
  ): Promise<string[]> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand([
      "LRANGE",
      key,
      String(start),
      String(stop),
    ]);
    return asStringArray(reply);
  }

  async lLen(
    this: Ref<this>,
    key: string,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["LLEN", key]);
    return asInteger(reply);
  }

  async sAdd(
    this: Ref<this>,
    key: string,
    members: string | string[],
  ): Promise<i64> throws RedisError | IoError | AbortError {
    let args: string[] = ["SADD", key];
    pushStrings(args, members);
    if (args.length === 2) return 0;
    const reply = await this.sendCommand(args);
    return asInteger(reply);
  }

  async sMembers(
    this: Ref<this>,
    key: string,
  ): Promise<string[]> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["SMEMBERS", key]);
    return asStringArray(reply);
  }

  async zAdd(
    this: Ref<this>,
    key: string,
    members: ZMember | ZMember[],
    options: ZAddOptions = {},
  ): Promise<i64> throws RedisError | IoError | AbortError {
    if (Array.isArray(members) && members.length === 0) return 0;
    const reply = await this.sendCommand(buildZAddArgs(key, members, options));
    return asInteger(reply);
  }

  async zRange(
    this: Ref<this>,
    key: string,
    min: i64 | string,
    max: i64 | string,
    options: ZRangeOptions = {},
  ): Promise<string[]> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(
      zRangeArgs(key, min, max, options, false),
    );
    return asStringArray(reply);
  }

  async eval(
    this: Ref<this>,
    script: string,
    keys: string[] = [],
    args: string[] = [],
  ): Promise<RedisReply> throws RedisError | IoError | AbortError {
    const slot = assertSameSlot(keys);
    return await this.sendToSlot(
      slot,
      buildEvalArgs("EVAL", script, keys, args),
    );
  }

  async evalSha(
    this: Ref<this>,
    sha: string,
    keys: string[] = [],
    args: string[] = [],
  ): Promise<RedisReply> throws RedisError | IoError | AbortError {
    const slot = assertSameSlot(keys);
    return await this.sendToSlot(
      slot,
      buildEvalArgs("EVALSHA", sha, keys, args),
    );
  }

  async evalScript(
    this: Ref<this>,
    script: string,
    keys: string[] = [],
    args: string[] = [],
  ): Promise<RedisReply> throws RedisError | IoError | AbortError {
    const slot = assertSameSlot(keys);
    const sha = scriptSha1(script.clone());
    let targetKey = await this.resolveNodeForSlot(slot);
    let asking = false;
    let attempt: i64 = 0;
    while (true) {
      try {
        const client = this.getClientByKey(targetKey.clone());
        if (asking) {
          return await sendAskingEvalScriptOnClient(
            client,
            script.clone(),
            sha.clone(),
            keys.clone(),
            args.clone(),
          );
        }
        return await client.evalScriptWithSha(
          script.clone(),
          sha.clone(),
          keys.clone(),
          args.clone(),
        );
      } catch (e) {
        if (e instanceof RedisError) {
          const redir = parseClusterRedirect(e);
          if (redir === null || attempt >= this.maxRedirects) throw e;
          attempt += 1;
          if (redir.kind === "MOVED") {
            targetKey = this.applyMoved(redir);
            try {
              await this.refreshSlots();
            } catch (_refreshErr) {}
            this.applyMoved(redir);
            asking = false;
          } else {
            this.getOrCreateClient(redir.host.clone(), redir.port);
            targetKey = nodeKey(redir.host, redir.port);
            asking = true;
          }
          continue;
        }
        if (e instanceof IoError && attempt < this.maxRedirects) {
          attempt += 1;
          asking = false;
          try {
            await this.refreshSlots();
            targetKey = await this.resolveNodeForSlot(slot);
            continue;
          } catch (_refreshErr) {
            throw e;
          }
        }
        throw e;
      }
    }
  }

  // Starts a pipeline batch bound to this cluster. All keys in the batch must map to one slot.
  pipeline(this: Ref<this>): RedisClusterPipeline {
    return new RedisClusterPipeline(this.clone());
  }

  // Starts a MULTI/EXEC batch bound to this cluster. All keys in the batch must map to one slot.
  multi(this: Ref<this>): RedisClusterMulti {
    return new RedisClusterMulti(this.clone());
  }

  // Closes all per-node connection pools cleanly.
  close(this: Ref<this>): void {
    const clients = this.state.lock.update((s): RedisClient[] => {
      s.closed = true;
      let out: RedisClient[] = [];
      for (const [_k, c] of s.nodes.entries()) out.push(c.clone());
      s.nodes.clear();
      return out;
    });
    for (const c of clients) c.close();
  }
}

// Pipeline builder for RedisCluster. Refuses cross-slot batches before sending.
export class RedisClusterPipeline {
  private cluster: RedisCluster;
  private commands: string[][] = [];

  constructor(cluster: RedisCluster) {
    this.cluster = cluster;
  }

  get length(): usize {
    return this.commands.length;
  }

  command(this: Mut<this>, args: string[]): Mut<this> {
    this.commands.push(args);
    return this;
  }

  ping(this: Mut<this>): Mut<this> {
    this.commands.push(["PING"]);
    return this;
  }

  get(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["GET", key]);
    return this;
  }

  set(
    this: Mut<this>,
    key: string,
    value: string,
    options: SetOptions = {},
  ): Mut<this> {
    this.commands.push(buildSetArgs(key, value, options));
    return this;
  }

  mGet(this: Mut<this>, keys: string[]): Mut<this> {
    if (keys.length === 0) return this;
    let args: string[] = ["MGET"];
    for (const k of keys) args.push(k);
    this.commands.push(args);
    return this;
  }

  mSet(this: Mut<this>, entries: Record<string, string>): Mut<this> {
    let args: string[] = ["MSET"];
    for (const [k, v] of Object.entries(entries)) {
      args.push(k);
      args.push(v);
    }
    if (args.length > 1) this.commands.push(args);
    return this;
  }

  del(this: Mut<this>, keys: string | string[]): Mut<this> {
    const args = buildDelArgs(keys);
    if (args.length > 1) this.commands.push(args);
    return this;
  }

  incr(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["INCR", key]);
    return this;
  }

  incrBy(this: Mut<this>, key: string, by: i64): Mut<this> {
    this.commands.push(["INCRBY", key, String(by)]);
    return this;
  }

  decr(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["DECR", key]);
    return this;
  }

  expire(this: Mut<this>, key: string, seconds: i64): Mut<this> {
    this.commands.push(["EXPIRE", key, String(seconds)]);
    return this;
  }

  hSet(
    this: Mut<this>,
    key: string,
    fieldOrValues: string | Record<string, string>,
    value?: string,
  ): Mut<this> {
    const args = buildHSetArgs(key, fieldOrValues, value);
    if (args.length > 2) this.commands.push(args);
    return this;
  }

  hGet(this: Mut<this>, key: string, field: string): Mut<this> {
    this.commands.push(["HGET", key, field]);
    return this;
  }

  lPush(this: Mut<this>, key: string, elements: string | string[]): Mut<this> {
    let args: string[] = ["LPUSH", key];
    pushStrings(args, elements);
    if (args.length > 2) this.commands.push(args);
    return this;
  }

  sAdd(this: Mut<this>, key: string, members: string | string[]): Mut<this> {
    let args: string[] = ["SADD", key];
    pushStrings(args, members);
    if (args.length > 2) this.commands.push(args);
    return this;
  }

  zAdd(
    this: Mut<this>,
    key: string,
    members: ZMember | ZMember[],
    options: ZAddOptions = {},
  ): Mut<this> {
    if (Array.isArray(members) && members.length === 0) return this;
    this.commands.push(buildZAddArgs(key, members, options));
    return this;
  }

  eval(
    this: Mut<this>,
    script: string,
    keys: string[] = [],
    args: string[] = [],
  ): Mut<this> {
    this.commands.push(buildEvalArgs("EVAL", script, keys, args));
    return this;
  }

  evalSha(
    this: Mut<this>,
    sha: string,
    keys: string[] = [],
    args: string[] = [],
  ): Mut<this> {
    this.commands.push(buildEvalArgs("EVALSHA", sha, keys, args));
    return this;
  }

  async exec(
    this: Mut<this>,
  ): Promise<PipelineReply[]> throws RedisError | IoError | AbortError {
    const commands = this.commands.clone();
    this.commands = [];
    return await this.cluster.execClusterPipeline(commands);
  }
}

// MULTI/EXEC builder for RedisCluster. Refuses cross-slot transactions before sending.
export class RedisClusterMulti {
  private cluster: RedisCluster;
  private commands: string[][] = [];

  constructor(cluster: RedisCluster) {
    this.cluster = cluster;
  }

  get length(): usize {
    return this.commands.length;
  }

  command(this: Mut<this>, args: string[]): Mut<this> {
    this.commands.push(args);
    return this;
  }

  ping(this: Mut<this>): Mut<this> {
    this.commands.push(["PING"]);
    return this;
  }

  get(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["GET", key]);
    return this;
  }

  set(
    this: Mut<this>,
    key: string,
    value: string,
    options: SetOptions = {},
  ): Mut<this> {
    this.commands.push(buildSetArgs(key, value, options));
    return this;
  }

  mGet(this: Mut<this>, keys: string[]): Mut<this> {
    if (keys.length === 0) return this;
    let args: string[] = ["MGET"];
    for (const k of keys) args.push(k);
    this.commands.push(args);
    return this;
  }

  mSet(this: Mut<this>, entries: Record<string, string>): Mut<this> {
    let args: string[] = ["MSET"];
    for (const [k, v] of Object.entries(entries)) {
      args.push(k);
      args.push(v);
    }
    if (args.length > 1) this.commands.push(args);
    return this;
  }

  del(this: Mut<this>, keys: string | string[]): Mut<this> {
    const args = buildDelArgs(keys);
    if (args.length > 1) this.commands.push(args);
    return this;
  }

  incr(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["INCR", key]);
    return this;
  }

  incrBy(this: Mut<this>, key: string, by: i64): Mut<this> {
    this.commands.push(["INCRBY", key, String(by)]);
    return this;
  }

  decr(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["DECR", key]);
    return this;
  }

  expire(this: Mut<this>, key: string, seconds: i64): Mut<this> {
    this.commands.push(["EXPIRE", key, String(seconds)]);
    return this;
  }

  hSet(
    this: Mut<this>,
    key: string,
    fieldOrValues: string | Record<string, string>,
    value?: string,
  ): Mut<this> {
    const args = buildHSetArgs(key, fieldOrValues, value);
    if (args.length > 2) this.commands.push(args);
    return this;
  }

  hGet(this: Mut<this>, key: string, field: string): Mut<this> {
    this.commands.push(["HGET", key, field]);
    return this;
  }

  lPush(this: Mut<this>, key: string, elements: string | string[]): Mut<this> {
    let args: string[] = ["LPUSH", key];
    pushStrings(args, elements);
    if (args.length > 2) this.commands.push(args);
    return this;
  }

  sAdd(this: Mut<this>, key: string, members: string | string[]): Mut<this> {
    let args: string[] = ["SADD", key];
    pushStrings(args, members);
    if (args.length > 2) this.commands.push(args);
    return this;
  }

  zAdd(
    this: Mut<this>,
    key: string,
    members: ZMember | ZMember[],
    options: ZAddOptions = {},
  ): Mut<this> {
    if (Array.isArray(members) && members.length === 0) return this;
    this.commands.push(buildZAddArgs(key, members, options));
    return this;
  }

  eval(
    this: Mut<this>,
    script: string,
    keys: string[] = [],
    args: string[] = [],
  ): Mut<this> {
    this.commands.push(buildEvalArgs("EVAL", script, keys, args));
    return this;
  }

  evalSha(
    this: Mut<this>,
    sha: string,
    keys: string[] = [],
    args: string[] = [],
  ): Mut<this> {
    this.commands.push(buildEvalArgs("EVALSHA", sha, keys, args));
    return this;
  }

  async exec(
    this: Mut<this>,
  ): Promise<RedisReply[] | null> throws RedisError | IoError | AbortError {
    const commands = this.commands.clone();
    this.commands = [];
    return await this.cluster.execClusterMulti(commands);
  }
}

// Connects to a Redis Cluster from one or more seed nodes and populates the slot routing table.
export async function connectCluster(
  nodes: (string | RedisNodeAddress)[],
  options: RedisClusterOptions = {},
): Promise<RedisCluster> throws RedisError | IoError | AbortError | TypeError {
  if (nodes.length === 0)
    throw new TypeError("connectCluster requires at least one seed node");
  const poolSize = options.poolSize ?? 10;
  if (poolSize < 1)
    throw new TypeError(
      "poolSize is a whole number of at least 1, not " + String(poolSize),
    );
  const maxRedirects = options.maxRedirects ?? 5;
  if (maxRedirects < 0)
    throw new TypeError(
      "maxRedirects must be non-negative, not " + String(maxRedirects),
    );
  let user = options.user ?? "";
  let password = options.password ?? "";
  let tls = options.tls === true;
  let seeds: RedisNodeAddress[] = [];
  for (const n of nodes) {
    const parsed = parseNodeInput(
      n.clone(),
      6379,
      user.clone(),
      password.clone(),
      tls,
    );
    if (user.length === 0 && parsed.user.length > 0) user = parsed.user;
    if (password.length === 0 && parsed.password.length > 0)
      password = parsed.password;
    if (!tls && parsed.tls) tls = true;
    seeds.push({ host: parsed.host, port: parsed.port });
  }
  const cluster = new RedisCluster(
    seeds,
    user,
    password,
    tls,
    poolSize,
    maxRedirects,
  );
  await cluster.refreshSlots();
  return cluster;
}

// ============================================================================
// Redis Sentinel
// ============================================================================

type SentinelState = {
  masterAddr: RedisNodeAddress | null;
  client: RedisClient | null;
  closed: boolean;
};

type SentinelShared = {
  lock: Lock<SentinelState>;
};

function isFailoverRedisError(e: Ref<RedisError>): boolean {
  return (
    e.code === "READONLY" ||
    e.code === "LOADING" ||
    e.code === "CLUSTERDOWN" ||
    e.code === "TRYAGAIN"
  );
}

function isFailoverError(e: Ref<RedisError | IoError | AbortError>): boolean {
  if (e instanceof IoError) return true;
  if (e instanceof RedisError) return isFailoverRedisError(e);
  return false;
}

// A Redis client backed by Sentinel discovery and automatic failover following.
// Queries the configured Sentinel nodes in order to find the current primary, verifies its
// role, and on connection loss or READONLY re-discovers the new primary and retries once.
export class RedisSentinel {
  private sentinels: RedisNodeAddress[];
  private masterName: string;
  private user: string;
  private password: string;
  private sentinelUser: string;
  private sentinelPassword: string;
  private db: i64;
  private tls: boolean;
  private poolSize: i64;
  private verifyRole: boolean;
  private state: shared<SentinelShared>;

  constructor(
    sentinels: RedisNodeAddress[],
    masterName: string,
    user: string,
    password: string,
    sentinelUser: string,
    sentinelPassword: string,
    db: i64,
    tls: boolean,
    poolSize: i64,
    verifyRole: boolean,
  ) {
    this.sentinels = sentinels;
    this.masterName = masterName;
    this.user = user;
    this.password = password;
    this.sentinelUser = sentinelUser;
    this.sentinelPassword = sentinelPassword;
    this.db = db;
    this.tls = tls;
    this.poolSize = poolSize;
    this.verifyRole = verifyRole;
    this.state = shared<SentinelShared>({
      lock: new Lock<SentinelState>({
        masterAddr: null,
        client: null,
        closed: false,
      }),
    });
  }

  // Returns the address of the currently connected primary, or null if not connected.
  currentMaster(this: Ref<this>): RedisNodeAddress | null {
    return this.state.lock.update((s): RedisNodeAddress | null => {
      if (s.masterAddr === null) return null;
      return { host: s.masterAddr.host.clone(), port: s.masterAddr.port };
    });
  }

  // Queries sentinels in order for the current primary, connects to it, verifies its role,
  // and swaps it in cleanly (closing any previous primary client).
  async discoverMaster(
    this: Ref<this>,
  ): Promise<RedisClient> throws RedisError | IoError | AbortError {
    const isClosed = this.state.lock.update((s): boolean => s.closed);
    if (isClosed) throw new RedisError("ERR RedisSentinel client is closed");
    let lastErr: RedisError | IoError | AbortError | null = null;
    for (const sentinel of this.sentinels) {
      try {
        const sCfg: Config = {
          host: sentinel.host.clone(),
          port: sentinel.port,
          user: this.sentinelUser.clone(),
          password: this.sentinelPassword.clone(),
          database: 0,
          tls: this.tls,
          max: 1,
        };
        let conn = await Conn.open(sCfg);
        const query: string[] = [
          "SENTINEL",
          "get-master-addr-by-name",
          this.masterName.clone(),
        ];
        const reply = await conn.call(query);
        if (reply === null) {
          lastErr = new RedisError(
            "ERR sentinel does not know master '" + this.masterName + "'",
          );
          continue;
        }
        const pair = asArray(reply);
        if (pair.length < 2) {
          lastErr = new RedisError(
            "ERR malformed SENTINEL get-master-addr-by-name reply",
          );
          continue;
        }
        const host = asText(pair[0].clone());
        const portVal = pair[1].clone();
        let port: i64 = 0;
        if (typeof portVal === "string") port = parseInt(portVal) ?? 0;
        else if (typeof portVal === "number") port = portVal;
        if (host.length === 0 || port < 1 || port > 65535) {
          lastErr = new RedisError(
            "ERR invalid master address returned by sentinel",
          );
          continue;
        }
        const mCfg: Config = {
          host: host.clone(),
          port: port,
          user: this.user.clone(),
          password: this.password.clone(),
          database: this.db,
          tls: this.tls,
          max: this.poolSize,
        };
        const candidate = new RedisClient(mCfg);
        await candidate.connect();
        if (this.verifyRole) {
          try {
            const roleReply = await candidate.sendCommand(["ROLE"]);
            const roleArr = asArray(roleReply);
            if (roleArr.length > 0) {
              const role = asText(roleArr[0].clone());
              if (role !== "master") {
                candidate.close();
                lastErr = new RedisError(
                  "ERR sentinel candidate " +
                    nodeKey(host, port) +
                    " has role '" +
                    role +
                    "', expected 'master'",
                );
                continue;
              }
            }
          } catch (roleErr) {
            if (
              roleErr instanceof RedisError &&
              roleErr.message.toLowerCase().includes("unknown command")
            ) {
              // Server does not implement ROLE; proceed with the connected primary.
            } else {
              candidate.close();
              throw roleErr;
            }
          }
        }
        const old = this.state.lock.update((s): RedisClient | null => {
          if (s.closed) return candidate.clone();
          const prev = s.client !== null ? s.client.clone() : null;
          s.masterAddr = { host: host.clone(), port: port };
          s.client = candidate.clone();
          return prev;
        });
        if (old !== null) old.close();
        const closedNow = this.state.lock.update((s): boolean => s.closed);
        if (closedNow) {
          candidate.close();
          throw new RedisError("ERR RedisSentinel client is closed");
        }
        return candidate;
      } catch (e) {
        lastErr = e;
      }
    }
    if (lastErr !== null) {
      throw lastErr;
    }
    throw new RedisError(
      "ERR failed to discover master '" + this.masterName + "' from sentinels",
    );
  }

  private async activeClient(
    this: Ref<this>,
  ): Promise<RedisClient> throws RedisError | IoError | AbortError {
    const existing = this.state.lock.update((s): RedisClient | null => {
      if (s.closed) return null;
      return s.client !== null ? s.client.clone() : null;
    });
    if (existing !== null) return existing;
    return await this.discoverMaster();
  }

  // Sends a command to the active primary; on connection loss or READONLY, re-discovers
  // the primary through Sentinel and retries once.
  async sendCommand(
    this: Ref<this>,
    args: string[],
  ): Promise<RedisReply> throws RedisError | IoError | AbortError {
    const client = await this.activeClient();
    try {
      return await client.sendCommand(args.clone());
    } catch (e) {
      if (!isFailoverError(e)) throw e;
      const nextClient = await this.discoverMaster();
      return await nextClient.sendCommand(args);
    }
  }

  // Alias for sendCommand.
  async command(
    this: Ref<this>,
    args: string[],
  ): Promise<RedisReply> throws RedisError | IoError | AbortError {
    return await this.sendCommand(args);
  }

  async execSentinelPipeline(
    this: Ref<this>,
    commands: string[][],
  ): Promise<PipelineReply[]> throws RedisError | IoError | AbortError {
    if (commands.length === 0) return [];
    const client = await this.activeClient();
    try {
      const replies = await execPipelineOnClient(client, commands, false);
      let hasReadonly = false;
      for (const r of replies) {
        if (!r.ok && isFailoverRedisError(r.error)) {
          hasReadonly = true;
          break;
        }
      }
      if (!hasReadonly) return replies;
      const nextClient = await this.discoverMaster();
      return await execPipelineOnClient(nextClient, commands, false);
    } catch (e) {
      if (!isFailoverError(e)) throw e;
      const nextClient = await this.discoverMaster();
      return await execPipelineOnClient(nextClient, commands, false);
    }
  }

  async execSentinelMulti(
    this: Ref<this>,
    commands: string[][],
  ): Promise<RedisReply[] | null> throws RedisError | IoError | AbortError {
    if (commands.length === 0) return [];
    const client = await this.activeClient();
    try {
      return await execMultiOnClient(client, commands, false);
    } catch (e) {
      if (!isFailoverError(e)) throw e;
      const nextClient = await this.discoverMaster();
      return await execMultiOnClient(nextClient, commands, false);
    }
  }

  async ping(
    this: Ref<this>,
  ): Promise<string> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["PING"]);
    return asText(reply);
  }

  async get(
    this: Ref<this>,
    key: string,
  ): Promise<string | null> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["GET", key]);
    return asOptionalText(reply);
  }

  async set(
    this: Ref<this>,
    key: string,
    value: string,
    options: SetOptions = {},
  ): Promise<string | null> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(buildSetArgs(key, value, options));
    return asOptionalText(reply);
  }

  async mGet(
    this: Ref<this>,
    keys: string[],
  ): Promise<(string | null)[]> throws RedisError | IoError | AbortError {
    if (keys.length === 0) return [];
    let args: string[] = ["MGET"];
    for (const k of keys) args.push(k);
    const reply = await this.sendCommand(args);
    return asOptionalStringArray(reply);
  }

  async mSet(
    this: Ref<this>,
    entries: Record<string, string>,
  ): Promise<string> throws RedisError | IoError | AbortError {
    let args: string[] = ["MSET"];
    for (const [k, v] of Object.entries(entries)) {
      args.push(k);
      args.push(v);
    }
    if (args.length === 1) return "OK";
    const reply = await this.sendCommand(args);
    return asText(reply);
  }

  async del(
    this: Ref<this>,
    keys: string | string[],
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const args = buildDelArgs(keys);
    if (args.length === 1) return 0;
    const reply = await this.sendCommand(args);
    return asInteger(reply);
  }

  async exists(
    this: Ref<this>,
    keys: string | string[],
  ): Promise<i64> throws RedisError | IoError | AbortError {
    let args: string[] = ["EXISTS"];
    pushStrings(args, keys);
    if (args.length === 1) return 0;
    const reply = await this.sendCommand(args);
    return asInteger(reply);
  }

  async incr(
    this: Ref<this>,
    key: string,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["INCR", key]);
    return asInteger(reply);
  }

  async incrBy(
    this: Ref<this>,
    key: string,
    by: i64,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["INCRBY", key, String(by)]);
    return asInteger(reply);
  }

  async decr(
    this: Ref<this>,
    key: string,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["DECR", key]);
    return asInteger(reply);
  }

  async expire(
    this: Ref<this>,
    key: string,
    seconds: i64,
  ): Promise<boolean> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["EXPIRE", key, String(seconds)]);
    return asInteger(reply) === 1;
  }

  async hSet(
    this: Ref<this>,
    key: string,
    fieldOrValues: string | Record<string, string>,
    value?: string,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const args = buildHSetArgs(key, fieldOrValues, value);
    if (args.length === 2) return 0;
    const reply = await this.sendCommand(args);
    return asInteger(reply);
  }

  async hGet(
    this: Ref<this>,
    key: string,
    field: string,
  ): Promise<string | null> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["HGET", key, field]);
    return asOptionalText(reply);
  }

  async lPush(
    this: Ref<this>,
    key: string,
    elements: string | string[],
  ): Promise<i64> throws RedisError | IoError | AbortError {
    let args: string[] = ["LPUSH", key];
    pushStrings(args, elements);
    if (args.length === 2) {
      const lenReply = await this.sendCommand(["LLEN", key]);
      return asInteger(lenReply);
    }
    const reply = await this.sendCommand(args);
    return asInteger(reply);
  }

  async sAdd(
    this: Ref<this>,
    key: string,
    members: string | string[],
  ): Promise<i64> throws RedisError | IoError | AbortError {
    let args: string[] = ["SADD", key];
    pushStrings(args, members);
    if (args.length === 2) return 0;
    const reply = await this.sendCommand(args);
    return asInteger(reply);
  }

  async zAdd(
    this: Ref<this>,
    key: string,
    members: ZMember | ZMember[],
    options: ZAddOptions = {},
  ): Promise<i64> throws RedisError | IoError | AbortError {
    if (Array.isArray(members) && members.length === 0) return 0;
    const reply = await this.sendCommand(buildZAddArgs(key, members, options));
    return asInteger(reply);
  }

  async eval(
    this: Ref<this>,
    script: string,
    keys: string[] = [],
    args: string[] = [],
  ): Promise<RedisReply> throws RedisError | IoError | AbortError {
    return await this.sendCommand(buildEvalArgs("EVAL", script, keys, args));
  }

  async evalSha(
    this: Ref<this>,
    sha: string,
    keys: string[] = [],
    args: string[] = [],
  ): Promise<RedisReply> throws RedisError | IoError | AbortError {
    return await this.sendCommand(buildEvalArgs("EVALSHA", sha, keys, args));
  }

  async evalScript(
    this: Ref<this>,
    script: string,
    keys: string[] = [],
    args: string[] = [],
  ): Promise<RedisReply> throws RedisError | IoError | AbortError {
    const sha = scriptSha1(script.clone());
    const client = await this.activeClient();
    try {
      return await client.evalScriptWithSha(
        script.clone(),
        sha.clone(),
        keys.clone(),
        args.clone(),
      );
    } catch (e) {
      if (!isFailoverError(e)) throw e;
      const nextClient = await this.discoverMaster();
      return await nextClient.evalScriptWithSha(script, sha, keys, args);
    }
  }

  pipeline(this: Ref<this>): RedisSentinelPipeline {
    return new RedisSentinelPipeline(this.clone());
  }

  multi(this: Ref<this>): RedisSentinelMulti {
    return new RedisSentinelMulti(this.clone());
  }

  close(this: Ref<this>): void {
    const prev = this.state.lock.update((s): RedisClient | null => {
      s.closed = true;
      s.masterAddr = null;
      const c = s.client !== null ? s.client.clone() : null;
      s.client = null;
      return c;
    });
    if (prev !== null) prev.close();
  }
}

// Pipeline builder for RedisSentinel. Follows failover on connection loss or READONLY.
export class RedisSentinelPipeline {
  private sentinel: RedisSentinel;
  private commands: string[][] = [];

  constructor(sentinel: RedisSentinel) {
    this.sentinel = sentinel;
  }

  get length(): usize {
    return this.commands.length;
  }

  command(this: Mut<this>, args: string[]): Mut<this> {
    this.commands.push(args);
    return this;
  }

  get(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["GET", key]);
    return this;
  }

  set(
    this: Mut<this>,
    key: string,
    value: string,
    options: SetOptions = {},
  ): Mut<this> {
    this.commands.push(buildSetArgs(key, value, options));
    return this;
  }

  del(this: Mut<this>, keys: string | string[]): Mut<this> {
    const args = buildDelArgs(keys);
    if (args.length > 1) this.commands.push(args);
    return this;
  }

  incr(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["INCR", key]);
    return this;
  }

  async exec(
    this: Mut<this>,
  ): Promise<PipelineReply[]> throws RedisError | IoError | AbortError {
    const commands = this.commands.clone();
    this.commands = [];
    return await this.sentinel.execSentinelPipeline(commands);
  }
}

// MULTI/EXEC builder for RedisSentinel. Follows failover on connection loss or READONLY.
export class RedisSentinelMulti {
  private sentinel: RedisSentinel;
  private commands: string[][] = [];

  constructor(sentinel: RedisSentinel) {
    this.sentinel = sentinel;
  }

  get length(): usize {
    return this.commands.length;
  }

  command(this: Mut<this>, args: string[]): Mut<this> {
    this.commands.push(args);
    return this;
  }

  get(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["GET", key]);
    return this;
  }

  set(
    this: Mut<this>,
    key: string,
    value: string,
    options: SetOptions = {},
  ): Mut<this> {
    this.commands.push(buildSetArgs(key, value, options));
    return this;
  }

  del(this: Mut<this>, keys: string | string[]): Mut<this> {
    const args = buildDelArgs(keys);
    if (args.length > 1) this.commands.push(args);
    return this;
  }

  incr(this: Mut<this>, key: string): Mut<this> {
    this.commands.push(["INCR", key]);
    return this;
  }

  async exec(
    this: Mut<this>,
  ): Promise<RedisReply[] | null> throws RedisError | IoError | AbortError {
    const commands = this.commands.clone();
    this.commands = [];
    return await this.sentinel.execSentinelMulti(commands);
  }
}

// Connects to a Redis primary discovered through Sentinel and follows failovers automatically.
export async function connectSentinel(
  options: RedisSentinelOptions,
): Promise<RedisSentinel> throws RedisError | IoError | AbortError | TypeError {
  if (options.sentinels.length === 0)
    throw new TypeError("connectSentinel requires at least one sentinel node");
  if (options.masterName.length === 0)
    throw new TypeError("connectSentinel requires a non-empty masterName");
  const poolSize = options.poolSize ?? 10;
  if (poolSize < 1)
    throw new TypeError(
      "poolSize is a whole number of at least 1, not " + String(poolSize),
    );
  const db = options.db ?? 0;
  if (db < 0)
    throw new TypeError("db must be a non-negative integer, not " + String(db));
  const tls = options.tls === true;
  const user = options.user ?? "";
  const password = options.password ?? "";
  const sentinelUser = options.sentinelUser ?? "";
  const sentinelPassword = options.sentinelPassword ?? "";
  const verifyRole = options.verifyRole !== false;
  let sentinels: RedisNodeAddress[] = [];
  for (const s of options.sentinels) {
    const parsed = parseNodeInput(
      s.clone(),
      26379,
      sentinelUser.clone(),
      sentinelPassword.clone(),
      tls,
    );
    sentinels.push({ host: parsed.host, port: parsed.port });
  }
  const client = new RedisSentinel(
    sentinels,
    options.masterName,
    user,
    password,
    sentinelUser,
    sentinelPassword,
    db,
    tls,
    poolSize,
    verifyRole,
  );
  await client.discoverMaster();
  return client;
}
