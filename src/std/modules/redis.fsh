declare function fsh_rt_random_fill(at: MutPtr<u8>, count: usize): void;

// A reply as the server gives it: a status or bulk string, an integer, an array, or nil.
export type RedisReply = null | string | i64 | RedisReply[];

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
  async fill(this: Mut<this>): Promise<void> throws IoError | AbortError {
    const got = await this.stream.read(65536);
    if (got.length === 0)
      throw new IoError("the Redis server closed the connection");
    for (const b of got) this.buffer.push(b);
  }

  // The next reply, an error reply given rather than thrown, parsed incrementally across reads.
  async reply(
    this: Mut<this>,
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
        await this.fill();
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
            await this.fill();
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
        value = new RedisError(
          "ERR the server sent a reply this client can't read, starting with byte " +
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

// A command as RESP sends it: an array of bulk strings.
function encode(args: Ref<string[]>): u8[] {
  let out = new TextEncoder().encode("*" + String(args.length as i64) + "\r\n");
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

  // Seconds the key has left, -1 when it has no lifetime and -2 when it isn't there.
  async ttl(
    this: Ref<this>,
    key: string,
  ): Promise<i64> throws RedisError | IoError | AbortError {
    const reply = await this.sendCommand(["TTL", key]);
    return asInteger(reply);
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
  // until the loop over them ends.
  async *subscribe(
    this: Ref<this>,
    channels: string | string[],
  ): AsyncGenerator<RedisMessage> throws RedisError | IoError | AbortError {
    let conn = await Conn.open(this.config);
    let args: string[] = ["SUBSCRIBE"];
    if (typeof channels === "string") args.push(channels);
    else for (const c of channels) args.push(c);
    await conn.stream.write(encode(args));
    while (true) {
      const reply = await conn.reply();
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
