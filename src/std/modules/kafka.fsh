// An error code a broker answered with, as kafkajs's KafkaJSProtocolError gives it: the protocol's
// number, its name, and whether trying again may succeed. A response this client can't read is one
// too, with code -1.
export class KafkaError extends Error {
  code: i64;
  type: string;
  retriable: boolean;
  constructor(message: string, code: i64 = -1) {
    super(message);
    this.name = "KafkaError";
    this.code = code;
    this.type = errorName(code);
    this.retriable = RETRIABLE.includes(code);
  }
}

const RETRIABLE: i64[] = [3, 5, 6, 7, 14, 15, 16, 27];

function errorName(code: i64): string {
  if (code === 1) return "OFFSET_OUT_OF_RANGE";
  if (code === 2) return "CORRUPT_MESSAGE";
  if (code === 3) return "UNKNOWN_TOPIC_OR_PARTITION";
  if (code === 5) return "LEADER_NOT_AVAILABLE";
  if (code === 6) return "NOT_LEADER_OR_FOLLOWER";
  if (code === 7) return "REQUEST_TIMED_OUT";
  if (code === 10) return "MESSAGE_TOO_LARGE";
  if (code === 14) return "COORDINATOR_LOAD_IN_PROGRESS";
  if (code === 15) return "COORDINATOR_NOT_AVAILABLE";
  if (code === 16) return "NOT_COORDINATOR";
  if (code === 22) return "ILLEGAL_GENERATION";
  if (code === 25) return "UNKNOWN_MEMBER_ID";
  if (code === 26) return "INVALID_SESSION_TIMEOUT";
  if (code === 27) return "REBALANCE_IN_PROGRESS";
  if (code === 29) return "TOPIC_AUTHORIZATION_FAILED";
  if (code === 30) return "GROUP_AUTHORIZATION_FAILED";
  if (code === 87) return "INVALID_RECORD";
  return code < 0 ? "UNKNOWN" : "ERROR_" + String(code);
}

function failed(code: i64, what: string): KafkaError {
  return new KafkaError(
    what +
      ": the broker answered " +
      errorName(code) +
      " (" +
      String(code) +
      ")",
    code,
  );
}

// brokers are "host:port" to start from; the rest are found through them. ssl speaks TLS to each.
export type KafkaConfig = {
  clientId?: string;
  brokers: string[];
  ssl?: boolean;
};
// A message to produce: key and value as text or bytes, headers as text, and its partition when
// it isn't chosen from the key.
export type Message = {
  key?: string | u8[] | null;
  value: string | u8[] | null;
  headers?: Record<string, string>;
  partition?: i64;
  timestamp?: i64;
};
// acks is -1 for every in-sync replica (the default), 1 for the leader alone and 0 for none.
export type ProducerRecord = {
  topic: string;
  messages: Message[];
  acks?: i64;
  timeout?: i64;
};
export type TopicMessages = { topic: string; messages: Message[] };
export type ProducerBatch = {
  topicMessages: TopicMessages[];
  acks?: i64;
  timeout?: i64;
};
// Where a partition's share of a send went: its first offset, -1 with acks 0.
export type RecordMetadata = {
  topicName: string;
  partition: i64;
  errorCode: i64;
  baseOffset: i64;
};
export type ConsumerConfig = {
  groupId: string;
  sessionTimeout?: i64;
  heartbeatInterval?: i64;
  maxWaitTimeInMs?: i64;
  maxBytesPerPartition?: i64;
};
export type ConsumerSubscribeTopics = {
  topics: string[];
  fromBeginning?: boolean;
};
export type KafkaMessage = {
  offset: i64;
  key: u8[] | null;
  value: u8[] | null;
  headers: Record<string, string>;
  timestamp: i64;
};
export type EachMessagePayload = {
  topic: string;
  partition: i64;
  message: KafkaMessage;
};

const PRODUCE = 0;
const FETCH = 1;
const LIST_OFFSETS = 2;
const METADATA = 3;
const OFFSET_COMMIT = 8;
const OFFSET_FETCH = 9;
const FIND_COORDINATOR = 10;
const JOIN_GROUP = 11;
const HEARTBEAT = 12;
const SYNC_GROUP = 14;

function put16(out: Mut<u8[]>, n: i64) {
  out.push(((n >> 8) & 255) as u8);
  out.push((n & 255) as u8);
}

function put32(out: Mut<u8[]>, n: i64) {
  out.push(((n >> 24) & 255) as u8);
  out.push(((n >> 16) & 255) as u8);
  out.push(((n >> 8) & 255) as u8);
  out.push((n & 255) as u8);
}

function put64(out: Mut<u8[]>, n: i64) {
  put32(out, (n >> 32) & 0xffffffff);
  put32(out, n & 0xffffffff);
}

function putString(out: Mut<u8[]>, s: string) {
  const bytes = new TextEncoder().encode(s);
  put16(out, bytes.length as i64);
  for (const b of bytes) out.push(b);
}

function putBytes(out: Mut<u8[]>, bytes: Ref<u8[]>) {
  put32(out, bytes.length as i64);
  for (const b of bytes) out.push(b);
}

// A zigzag varint, as a record's fields are written.
function putVarint(out: Mut<u8[]>, n: i64) {
  let v = ((n << 1) ^ (n >> 63)) as u64;
  while (v >= 128) {
    out.push(((v & 127) | 128) as u8);
    v = v >> 7;
  }
  out.push(v as u8);
}

function putVarBytes(out: Mut<u8[]>, bytes: Ref<u8[] | null>) {
  if (bytes === null) {
    putVarint(out, -1);
    return;
  }
  putVarint(out, bytes.length as i64);
  for (const b of bytes) out.push(b);
}

// A response's fields read in order; running out of bytes is a KafkaError, not a panic.
class Reader {
  bytes: u8[];
  at: i64 = 0;

  constructor(bytes: u8[]) {
    this.bytes = bytes;
  }

  need(this: Ref<this>, n: i64): void throws KafkaError {
    if (n < 0 || n > (this.bytes.length as i64) - this.at)
      throw new KafkaError("the broker sent a response this client can't read");
  }

  int(this: Mut<this>, size: i64): i64 throws KafkaError {
    this.need(size);
    let v: u64 = 0;
    for (let i: i64 = 0; i < size; i++)
      v = (v << 8) | (this.bytes[(this.at + i) as usize] as u64);
    this.at += size;
    if (size === 8) return v as i64;
    const top = (1 as u64) << ((size * 8 - 1) as u64);
    return v >= top ? (v as i64) - (top as i64) * 2 : (v as i64);
  }

  i8(this: Mut<this>): i64 throws KafkaError {
    return this.int(1);
  }
  i16(this: Mut<this>): i64 throws KafkaError {
    return this.int(2);
  }
  i32(this: Mut<this>): i64 throws KafkaError {
    return this.int(4);
  }
  i64(this: Mut<this>): i64 throws KafkaError {
    return this.int(8);
  }

  raw(this: Mut<this>, n: i64): u8[] throws KafkaError {
    this.need(n);
    const out = this.bytes.slice(this.at, this.at + n);
    this.at += n;
    return out;
  }

  string(this: Mut<this>): string throws KafkaError {
    const n = this.i16();
    if (n < 0) return "";
    const bytes = this.raw(n);
    return new TextDecoder().decode(bytes);
  }

  bytesOrNull(this: Mut<this>): u8[] | null throws KafkaError {
    const n = this.i32();
    if (n < 0) return null;
    return this.raw(n);
  }

  varint(this: Mut<this>): i64 throws KafkaError {
    let v: u64 = 0;
    let shift: u64 = 0;
    while (true) {
      this.need(1);
      const b = this.bytes[this.at as usize] as u64;
      this.at += 1;
      if (shift > 63)
        throw new KafkaError(
          "the broker sent a response this client can't read",
        );
      v = v | ((b & 127) << shift);
      if (b < 128) break;
      shift += 7;
    }
    return ((v >> 1) as i64) ^ (0 - ((v & 1) as i64));
  }

  varBytes(this: Mut<this>): u8[] | null throws KafkaError {
    const n = this.varint();
    if (n < 0) return null;
    return this.raw(n);
  }
}

function text(b: Ref<u8[] | null>): string {
  return b === null ? "" : new TextDecoder().decode(b);
}

// CRC-32C, the Castagnoli polynomial a v2 record batch is checked with.
// ponytail: the table is built per batch; a module-level table would save 2 KB of work a call.
function crc32c(b: Ref<u8[]>, from: i64): i64 {
  let table: u64[] = [];
  for (let n: u64 = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++)
      c = (c & 1) !== 0 ? (c >> 1) ^ 0x82f63b78 : c >> 1;
    table.push(c);
  }
  let crc: u64 = 0xffffffff;
  for (let i = from; i < (b.length as i64); i++)
    crc = table[((crc ^ (b[i as usize] as u64)) & 255) as usize] ^ (crc >> 8);
  return (crc ^ 0xffffffff) as i64;
}

function mul32(a: u64, b: u64): u64 {
  return (a * b) & 0xffffffff;
}

// The 32-bit murmur2 hash Kafka's default partitioner takes of a key, as Java's client computes it.
function murmur2(data: Ref<u8[]>): u64 {
  const m: u64 = 0x5bd1e995;
  const length = data.length as i64;
  let h: u64 = (0x9747b28c as u64) ^ (length as u64);
  let i: i64 = 0;
  while (i + 4 <= length) {
    let k =
      (data[i as usize] as u64) |
      ((data[(i + 1) as usize] as u64) << 8) |
      ((data[(i + 2) as usize] as u64) << 16) |
      ((data[(i + 3) as usize] as u64) << 24);
    k = mul32(k, m);
    k = k ^ (k >> 24);
    k = mul32(k, m);
    h = mul32(h, m) ^ k;
    i += 4;
  }
  const left = length - i;
  if (left === 3) h = h ^ ((data[(i + 2) as usize] as u64) << 16);
  if (left >= 2) h = h ^ ((data[(i + 1) as usize] as u64) << 8);
  if (left >= 1) h = mul32(h ^ (data[i as usize] as u64), m);
  h = h ^ (h >> 13);
  h = mul32(h, m);
  return h ^ (h >> 15);
}

// The partition Kafka's default partitioner gives a key among a topic's partitions.
export function partitionForKey(key: string | u8[], partitions: i64): i64 {
  const bytes = typeof key === "string" ? new TextEncoder().encode(key) : key;
  return ((murmur2(bytes) & 0x7fffffff) as i64) % partitions;
}

function asBytes(v: Ref<string | u8[] | null | undefined>): u8[] | null {
  if (v === null || v === undefined) return null;
  if (typeof v === "string") return new TextEncoder().encode(v);
  return v.clone();
}

type Address = { node: i64; host: string; port: i64 };

// A "host:port" broker, or a TypeError.
function address(text: string): Address throws TypeError {
  const colon = text.lastIndexOf(":");
  const port = colon < 0 ? null : parseInt(text.slice(colon + 1));
  if (colon <= 0 || port === null || port < 1 || port > 65535)
    throw new TypeError("a Kafka broker is 'host:port', not '" + text + "'");
  let host = text.slice(0, colon);
  if (host.startsWith("[") && host.endsWith("]"))
    host = host.slice(1, (host.length as i64) - 1);
  return { node: -1, host: host, port: port };
}

// One connection to a broker, answering one request at a time.
class Conn {
  node: i64;
  stream: TcpStream;
  buffer: u8[] = [];
  next: i64 = 1;

  constructor(node: i64, stream: TcpStream) {
    this.node = node;
    this.stream = stream;
  }

  static async open(
    to: Ref<Address>,
    ssl: boolean,
  ): Promise<Conn> throws IoError | AbortError {
    const stream = await TcpStream.connect(to.host, to.port);
    if (ssl)
      await __tlsClient(stream, to.host, "", new AbortController().signal);
    return new Conn(to.node, stream);
  }

  // Sends a request and gives its response after the correlation id, or nothing when the broker
  // sends none, as with acks 0.
  async request(
    this: Mut<this>,
    key: i64,
    version: i64,
    clientId: string,
    body: Ref<u8[]>,
    reply: boolean,
  ): Promise<Reader> throws KafkaError | IoError | AbortError {
    const id = this.next;
    this.next += 1;
    let head: u8[] = [];
    put16(head, key);
    put16(head, version);
    put32(head, id);
    putString(head, clientId);
    let out: u8[] = [];
    put32(out, (head.length + body.length) as i64);
    for (const b of head) out.push(b);
    for (const b of body) out.push(b);
    await this.stream.write(out);
    if (!reply) return new Reader([]);
    while (true) {
      if (this.buffer.length >= 4) {
        let sized = new Reader(this.buffer.slice(0, 4));
        const size = sized.i32();
        if (size < 4)
          throw new KafkaError(
            "the broker sent a response this client can't read",
          );
        if ((this.buffer.length as i64) >= 4 + size) {
          const rest = this.buffer.splice(4 + size);
          let r = new Reader(this.buffer.slice(4, 4 + size));
          this.buffer = rest;
          if (r.i32() !== id)
            throw new KafkaError(
              "the broker answered a request this client didn't send",
            );
          return r;
        }
      }
      const got = await this.stream.read(65536);
      if (got.length === 0)
        throw new IoError("the Kafka broker closed the connection");
      for (const b of got) this.buffer.push(b);
    }
  }
}

// What metadata says of a topic: its error, and each partition's leader by partition number.
type Topic = { name: string; error: i64; leaders: i64[] };
type Meta = { brokers: Address[]; topics: Topic[] };
type Settings = { clientId: string; brokers: Address[]; ssl: boolean };
type Shared = {
  meta: Lock<Meta>;
  idle: Lock<Conn[]>;
  turns: Lock<Map<string, i64>>;
};

// Connections to a cluster's brokers, kept idle between requests, and what metadata said of it.
// Clones share both.
class Cluster {
  settings: Settings;
  state: shared<Shared>;

  constructor(settings: Settings) {
    const meta: Meta = { brokers: [], topics: [] };
    const idle: Conn[] = [];
    this.state = shared<Shared>({
      meta: new Lock<Meta>(meta),
      idle: new Lock<Conn[]>(idle),
      turns: new Lock<Map<string, i64>>(new Map()),
    });
    this.settings = settings;
  }

  // A connection to a broker by node id, idle or new; node -1 is any broker, a bootstrap one
  // when none is open.
  // An idle connection to a broker by node id, or to any broker for node -1.
  private idleOf(this: Ref<this>, node: i64): Conn | null {
    return this.state.idle.update((cs): Conn | null => {
      for (let i: usize = 0; i < cs.length; i++) {
        if (node < 0 || cs[i].node === node) {
          const rest = cs.splice(i as i64);
          const found = rest[0].clone();
          for (let j: usize = 1; j < rest.length; j++) cs.push(rest[j].clone());
          return found;
        }
      }
      return null;
    });
  }

  // A new connection to a broker by node id; node -1 is the first bootstrap broker that answers.
  private async open(
    this: Ref<this>,
    node: i64,
  ): Promise<Conn> throws KafkaError | IoError | AbortError {
    if (node < 0) {
      let last = new IoError("no Kafka broker was given");
      for (const b of this.settings.brokers) {
        try {
          return await Conn.open(b, this.settings.ssl);
        } catch (e) {
          if (e instanceof IoError) last = e;
          else throw e;
        }
      }
      throw last;
    }
    const to = this.state.meta.update((m): Address | null => {
      for (const b of m.brokers)
        if (b.node === node)
          return { node: b.node, host: b.host, port: b.port };
      return null;
    });
    if (to === null)
      throw new KafkaError("metadata names no broker " + String(node));
    return await Conn.open(to, this.settings.ssl);
  }

  // A request to a broker, its connection kept for the next one once it has answered.
  async call(
    this: Ref<this>,
    node: i64,
    key: i64,
    version: i64,
    body: Ref<u8[]>,
    reply: boolean = true,
  ): Promise<Reader> throws KafkaError | IoError | AbortError {
    while (true) {
      const idle = this.idleOf(node);
      if (idle === null) break;
      let kept = idle;
      // Drop connections the broker already closed while idle before sending anything on them.
      if (kept.buffer.length > 0 || !kept.stream.isQuiet()) continue;
      try {
        const r = await kept.request(
          key,
          version,
          this.settings.clientId,
          body,
          reply,
        );
        this.state.idle.update((cs) => cs.push(kept));
        return r;
      } catch (e) {
        // Non-idempotent PRODUCE is never retried after an I/O error on a live connection, because
        // the broker may already have appended the batch before closing.
        if (!(e instanceof IoError) || key === PRODUCE) throw e;
        break;
      }
    }
    let conn = await this.open(node);
    const r = await conn.request(
      key,
      version,
      this.settings.clientId,
      body,
      reply,
    );
    this.state.idle.update((cs) => cs.push(conn));
    return r;
  }

  // Asks for the topics' partitions and leaders, creating a topic the broker allows to be.
  async refresh(
    this: Ref<this>,
    topics: Ref<string[]>,
  ): Promise<void> throws KafkaError | IoError | AbortError {
    let body: u8[] = [];
    put32(body, topics.length as i64);
    for (const t of topics) putString(body, t);
    body.push(1);
    let r = await this.call(-1, METADATA, 4, body);
    r.i32();
    let brokers: Address[] = [];
    const nb = r.i32();
    for (let i = 0; i < nb; i++) {
      const node = r.i32();
      const host = r.string();
      const port = r.i32();
      r.string();
      brokers.push({ node: node, host: host, port: port });
    }
    r.string();
    r.i32();
    let found: Topic[] = [];
    const nt = r.i32();
    for (let i = 0; i < nt; i++) {
      const error = r.i16();
      const name = r.string();
      r.i8();
      let leaders: i64[] = [];
      const np = r.i32();
      // Each takes 18 bytes at least, so a count the reply can't hold is refused before the list of
      // leaders grows to it.
      if (np > 0) r.need(np * 18);
      for (let j = 0; j < np; j++) {
        r.i16();
        const index = r.i32();
        // Partitions are numbered from 0 up to their count.
        if (index < 0 || index >= np)
          throw new KafkaError(
            "the broker sent a response this client can't read",
          );
        const leader = r.i32();
        for (let k = 0; k < 2; k++) {
          const n = r.i32();
          for (let x = 0; x < n; x++) r.i32();
        }
        while ((leaders.length as i64) <= index) leaders.push(-1);
        leaders[index as usize] = leader;
      }
      found.push({ name: name, error: error, leaders: leaders });
    }
    this.state.meta.update((m) => {
      if (brokers.length > 0) m.brokers = brokers.clone();
      for (const t of found) {
        let kept: Topic[] = [];
        for (const old of m.topics)
          if (old.name !== t.name) kept.push(old.clone());
        kept.push(t.clone());
        m.topics = kept;
      }
    });
  }

  // A topic as metadata last gave it, or null when it hasn't been asked about.
  topic(this: Ref<this>, name: string): Topic | null {
    return this.state.meta.update((m): Topic | null => {
      for (const t of m.topics) if (t.name === name) return t.clone();
      return null;
    });
  }

  // A topic's partitions and leaders, asked for when they aren't known or have no leader; its
  // error when it has one that waiting won't mend.
  async partitions(
    this: Ref<this>,
    name: string,
  ): Promise<i64[]> throws KafkaError | IoError | AbortError {
    for (let attempt = 0; attempt < 8; attempt++) {
      const known = this.topic(name);
      if (
        known !== null &&
        known.error === 0 &&
        known.leaders.length > 0 &&
        !known.leaders.includes(-1)
      )
        return known.leaders;
      if (
        known !== null &&
        known.error !== 0 &&
        !RETRIABLE.includes(known.error)
      )
        throw failed(known.error, "topic '" + name + "'");
      if (attempt > 0) await sleep(50 * attempt);
      const names: string[] = [name.clone()];
      await this.refresh(names);
    }
    const last = this.topic(name);
    throw failed(
      last === null ? 3 : last.error === 0 ? 5 : last.error,
      "topic '" + name + "'",
    );
  }

  // The partition a key-less message goes to next, taking turns.
  turn(this: Ref<this>, topic: string, partitions: i64): i64 {
    return this.state.turns.update((t) => {
      const n = t.get(topic) ?? 0;
      t.set(topic, n + 1);
      return n % partitions;
    });
  }

  close(this: Ref<this>) {
    this.state.idle.update((cs) => {
      while (cs.length > 0) cs.pop();
    });
  }
}

// A client of one cluster, as kafkajs's Kafka gives: producers and consumers made from it.
export class Kafka {
  private settings: Settings;

  constructor(config: KafkaConfig) throws TypeError {
    let brokers: Address[] = [];
    for (const b of config.brokers) brokers.push(address(b));
    if (brokers.length === 0)
      throw new TypeError("a Kafka client needs at least one broker");
    this.settings = {
      clientId: config.clientId ?? "fish",
      brokers: brokers,
      ssl: config.ssl === true,
    };
  }

  producer(this: Ref<this>): Producer {
    return new Producer(new Cluster(this.settings.clone()));
  }

  consumer(this: Ref<this>, config: ConsumerConfig): Consumer {
    return new Consumer(new Cluster(this.settings.clone()), config);
  }
}

// One partition's share of a send: its records as a batch is written, and how it went.
type Entry = {
  topic: string;
  partition: i64;
  records: u8[];
  count: i64;
  first: i64;
  last: i64;
  done: boolean;
  error: i64;
  baseOffset: i64;
};

// A v2 record batch around records already written, offsets from 0.
function recordBatch(e: Ref<Entry>): u8[] {
  let tail: u8[] = [];
  put16(tail, 0);
  put32(tail, e.count - 1);
  put64(tail, e.first);
  put64(tail, e.last);
  put64(tail, -1);
  put16(tail, -1);
  put32(tail, -1);
  put32(tail, e.count);
  for (const b of e.records) tail.push(b);
  let out: u8[] = [];
  put64(out, 0);
  put32(out, (tail.length as i64) + 9);
  put32(out, -1);
  out.push(2);
  put32(out, crc32c(tail, 0));
  for (const b of tail) out.push(b);
  return out;
}

// One record, as a batch holds it.
function record(m: Ref<Message>, delta: i64, at: i64, first: i64): u8[] {
  let body: u8[] = [];
  body.push(0);
  putVarint(body, at - first);
  putVarint(body, delta);
  putVarBytes(body, asBytes(m.key));
  putVarBytes(body, asBytes(m.value));
  const none: Record<string, string> = {};
  const pairs = Object.entries(m.headers ?? none);
  putVarint(body, pairs.length as i64);
  for (const [k, v] of pairs) {
    putVarBytes(body, new TextEncoder().encode(k));
    putVarBytes(body, new TextEncoder().encode(v));
  }
  let out: u8[] = [];
  putVarint(out, body.length as i64);
  for (const b of body) out.push(b);
  return out;
}

// Produces messages, as kafkajs's producer: a send's messages go as one batch per partition and
// one request per leader. Clones share connections.
export class Producer {
  private cluster: Cluster;

  constructor(cluster: Cluster) {
    this.cluster = cluster;
  }

  // Reaches a broker now, so a wrong address fails here rather than at the first send.
  async connect(
    this: Ref<this>,
  ): Promise<void> throws KafkaError | IoError | AbortError {
    const none: string[] = [];
    await this.cluster.refresh(none);
  }

  async send(
    this: Ref<this>,
    record: ProducerRecord,
  ): Promise<RecordMetadata[]> throws KafkaError | IoError | AbortError {
    return await this.sendBatch({
      topicMessages: [{ topic: record.topic, messages: record.messages }],
      acks: record.acks,
      timeout: record.timeout,
    });
  }

  async sendBatch(
    this: Ref<this>,
    batch: ProducerBatch,
  ): Promise<RecordMetadata[]> throws KafkaError | IoError | AbortError {
    const acks = batch.acks ?? -1;
    if (acks !== -1 && acks !== 0 && acks !== 1)
      throw new KafkaError("acks is -1, 0 or 1, not " + String(acks));
    let destination = "";
    if (batch.topicMessages.length === 1) {
      destination = batch.topicMessages[0].topic.clone();
    } else if (batch.topicMessages.length > 1) {
      let seen: string[] = [];
      for (const tm of batch.topicMessages) {
        if (!seen.includes(tm.topic)) seen.push(tm.topic.clone());
      }
      destination = seen.join(",");
    }
    let traced = __traceMessaging("kafka", "publish", destination);
    try {
      const now = Date.now();
      let entries: Entry[] = [];
      for (const tm of batch.topicMessages) {
        const leaders = await this.cluster.partitions(tm.topic);
        const count = leaders.length as i64;
        for (const m of tm.messages) {
          const key = asBytes(m.key);
          let p = m.partition ?? -1;
          if (p < 0)
            p =
              key === null
                ? this.cluster.turn(tm.topic, count)
                : partitionForKey(key, count);
          if (p >= count)
            throw new KafkaError(
              "topic '" +
                tm.topic +
                "' has " +
                String(count) +
                " partitions, so none numbered " +
                String(p),
              3,
            );
          let at = -1;
          for (let i: usize = 0; i < entries.length; i++)
            if (entries[i].topic === tm.topic && entries[i].partition === p)
              at = i as i64;
          if (at < 0) {
            const ts = m.timestamp ?? now;
            entries.push({
              topic: tm.topic,
              partition: p,
              records: [],
              count: 0,
              first: ts,
              last: ts,
              done: false,
              error: 0,
              baseOffset: -1,
            });
            at = (entries.length as i64) - 1;
          }
          const ts = m.timestamp ?? now;
          const one = record(
            m,
            entries[at as usize].count,
            ts,
            entries[at as usize].first,
          );
          for (const b of one) entries[at as usize].records.push(b);
          entries[at as usize].count += 1;
          if (ts > entries[at as usize].last) entries[at as usize].last = ts;
        }
      }
      for (let attempt = 0; attempt < 6; attempt++) {
        let pending = false;
        for (const e of entries) if (!e.done) pending = true;
        if (!pending) break;
        if (attempt > 0) {
          await sleep(100 * attempt);
          let names: string[] = [];
          for (const e of entries)
            if (!e.done && !names.includes(e.topic)) names.push(e.topic);
          await this.cluster.refresh(names);
        }
        await this.produce(entries, acks, batch.timeout ?? 30000, attempt === 5);
      }
      let out: RecordMetadata[] = [];
      for (const e of entries) {
        if (e.error !== 0)
          throw failed(
            e.error,
            "producing to '" + e.topic + "' partition " + String(e.partition),
          );
        out.push({
          topicName: e.topic,
          partition: e.partition,
          errorCode: 0,
          baseOffset: e.baseOffset,
        });
      }
      __traceDone(traced, null);
      return out;
    } catch (e) {
      __traceDone(traced, e.message);
      throw e;
    }
  }

  // One Produce request to each leader of the entries not yet done; a retriable error leaves its
  // entry for the next round unless this is the last.
  private async produce(
    this: Ref<this>,
    entries: Mut<Entry[]>,
    acks: i64,
    timeout: i64,
    last: boolean,
  ): Promise<void> throws KafkaError | IoError | AbortError {
    let leaders: i64[] = [];
    for (let i: usize = 0; i < entries.length; i++) {
      if (entries[i].done) continue;
      const known = this.cluster.topic(entries[i].topic);
      const leader =
        known === null || (known.leaders.length as i64) <= entries[i].partition
          ? -1
          : known.leaders[entries[i].partition as usize];
      if (leader < 0) {
        entries[i].error = 5;
        continue;
      }
      if (!leaders.includes(leader)) leaders.push(leader);
    }
    for (const leader of leaders) {
      let picked: usize[] = [];
      for (let i: usize = 0; i < entries.length; i++) {
        const known = this.cluster.topic(entries[i].topic);
        const p = entries[i].partition;
        if (
          !entries[i].done &&
          known !== null &&
          (known.leaders.length as i64) > p &&
          known.leaders[p as usize] === leader
        )
          picked.push(i);
      }
      let topics: string[] = [];
      for (const i of picked)
        if (!topics.includes(entries[i].topic))
          topics.push(entries[i].topic.clone());
      let body: u8[] = [];
      put16(body, -1);
      put16(body, acks);
      put32(body, timeout);
      put32(body, topics.length as i64);
      for (const t of topics) {
        putString(body, t);
        let n: i64 = 0;
        for (const i of picked) if (entries[i].topic === t) n += 1;
        put32(body, n);
        for (const i of picked) {
          if (entries[i].topic !== t) continue;
          put32(body, entries[i].partition);
          putBytes(body, recordBatch(entries[i]));
        }
      }
      let r = await this.cluster.call(leader, PRODUCE, 3, body, acks !== 0);
      if (acks === 0) {
        for (const i of picked) entries[i].done = true;
        continue;
      }
      const nt = r.i32();
      for (let x = 0; x < nt; x++) {
        const name = r.string();
        const np = r.i32();
        for (let y = 0; y < np; y++) {
          const partition = r.i32();
          const error = r.i16();
          const base = r.i64();
          r.i64();
          for (const i of picked) {
            if (entries[i].topic !== name || entries[i].partition !== partition)
              continue;
            entries[i].error = error;
            entries[i].baseOffset = base;
            if (error === 0 || last || !RETRIABLE.includes(error))
              entries[i].done = true;
          }
        }
      }
    }
  }

  // Closes the idle connections; a send after this opens new ones.
  async disconnect(this: Ref<this>): Promise<void> {
    this.cluster.close();
  }
}

// What the group's leader hands a member: partitions of each topic.
type Assigned = { topic: string; partitions: i64[] };
// Where a consumer is in one partition.
type Position = { topic: string; partition: i64; offset: i64; committed: i64 };
type Membership = { memberId: string; generation: i64; coordinator: i64 };

// The range assignor: each topic's partitions split into runs, one per member subscribed to it in
// member id order, the first members taking one more when they don't divide evenly.
function rangeAssign(
  members: Ref<[string, string[]][]>,
  partitionCounts: Ref<Map<string, i64>>,
): Map<string, Assigned[]> {
  let out = new Map<string, Assigned[]>();
  let topics: string[] = [];
  for (const [_, ts] of members)
    for (const t of ts) if (!topics.includes(t)) topics.push(t.clone());
  topics.sort();
  for (const t of topics) {
    let ids: string[] = [];
    for (const [id, ts] of members) if (ts.includes(t)) ids.push(id.clone());
    ids.sort();
    const n = partitionCounts.get(t) ?? 0;
    const each = n / (ids.length as i64);
    const extra = n % (ids.length as i64);
    for (let i: i64 = 0; i < (ids.length as i64); i++) {
      const start = i * each + (i < extra ? i : extra);
      const size = each + (i < extra ? 1 : 0);
      let parts: i64[] = [];
      for (let p = start; p < start + size; p++) parts.push(p);
      const had = out.get(ids[i as usize]);
      let mine: Assigned[] = had === null ? [] : had;
      mine.push({ topic: t.clone(), partitions: parts });
      out.set(ids[i as usize].clone(), mine);
    }
  }
  return out;
}

// ConsumerProtocolAssignment v0, as a group's leader sends each member its share.
function assignmentBytes(assigned: Ref<Assigned[]>): u8[] {
  let out: u8[] = [];
  put16(out, 0);
  put32(out, assigned.length as i64);
  for (const a of assigned) {
    putString(out, a.topic);
    put32(out, a.partitions.length as i64);
    for (const p of a.partitions) put32(out, p);
  }
  put32(out, -1);
  return out;
}

// Reads a group by its id as kafkajs's consumer does: joining it, taking the partitions it is
// given, and reading on from the offsets the group committed.
export class Consumer {
  private cluster: Cluster;
  private config: ConsumerConfig;
  private topics: string[] = [];
  private fromBeginning: boolean = false;

  constructor(cluster: Cluster, config: ConsumerConfig) {
    this.cluster = cluster;
    this.config = config;
  }

  async connect(
    this: Ref<this>,
  ): Promise<void> throws KafkaError | IoError | AbortError {
    const none: string[] = [];
    await this.cluster.refresh(none);
  }

  // Adds topics to read; fromBeginning starts a partition the group has no offset for at its
  // earliest message rather than at the next one produced.
  async subscribe(
    this: Mut<this>,
    subscription: ConsumerSubscribeTopics,
  ): Promise<void> {
    for (const t of subscription.topics)
      if (!this.topics.includes(t)) this.topics.push(t.clone());
    if (subscription.fromBeginning === true) this.fromBeginning = true;
  }

  // The group's messages as they come, each partition's in offset order. A partition's offsets are
  // committed before the next fetch, so a message handed out and not yet committed when the loop
  // stops comes again to the group's next reader.
  async *messages(
    this: Ref<this>,
  ): AsyncGenerator<EachMessagePayload> throws
    KafkaError | IoError | AbortError {
    if (this.topics.length === 0)
      throw new KafkaError(
        "a consumer reads the topics it subscribed to, and none were given",
      );
    const cluster = this.cluster.clone();
    const groupId = this.config.groupId.clone();
    const heartbeat = this.config.heartbeatInterval ?? 3000;
    const maxWait = this.config.maxWaitTimeInMs ?? 5000;
    const maxBytes = this.config.maxBytesPerPartition ?? 1048576;
    let member: Membership = { memberId: "", generation: -1, coordinator: -1 };
    while (true) {
      let positions = await this.join(cluster, member);
      let beat = Date.now();
      let rejoin = false;
      while (!rejoin) {
        const commit = await this.commit(cluster, member, positions);
        if (commit !== 0) {
          rejoin = this.rejoining(commit, member);
          if (!rejoin)
            throw failed(commit, "committing group '" + groupId + "'");
          break;
        }
        if (Date.now() - beat >= heartbeat) {
          let body: u8[] = [];
          putString(body, groupId);
          put32(body, member.generation);
          putString(body, member.memberId);
          let r = await cluster.call(member.coordinator, HEARTBEAT, 1, body);
          r.i32();
          const error = r.i16();
          beat = Date.now();
          if (error !== 0) {
            rejoin = this.rejoining(error, member);
            if (!rejoin)
              throw failed(error, "heartbeat to group '" + groupId + "'");
            break;
          }
        }
        let got = await this.fetch(cluster, positions, maxWait, maxBytes);
        got.reverse();
        while (got.length > 0) {
          const p = got.pop()!;
          const topic = p.topic.clone();
          const partition = p.partition;
          const next = p.message.offset + 1;
          yield p;
          for (let i: usize = 0; i < positions.length; i++) {
            if (
              positions[i].topic === topic &&
              positions[i].partition === partition
            )
              positions[i].offset = next;
          }
        }
      }
    }
  }

  // Whether an error from the coordinator means joining again, forgetting the member id when the
  // group no longer knows it.
  private rejoining(
    this: Ref<this>,
    error: i64,
    member: Mut<Membership>,
  ): boolean {
    if (error === 25 || error === 22) member.memberId = "";
    if (error === 15 || error === 16) member.coordinator = -1;
    return (
      error === 27 ||
      error === 25 ||
      error === 22 ||
      error === 15 ||
      error === 16 ||
      error === 14
    );
  }

  // Joins the group, waiting out coordinator moves, and gives where each assigned partition
  // starts.
  private async join(
    this: Ref<this>,
    cluster: Ref<Cluster>,
    member: Mut<Membership>,
  ): Promise<Position[]> throws KafkaError | IoError | AbortError {
    const groupId = this.config.groupId;
    for (let attempt = 0; attempt < 20; attempt++) {
      if (attempt > 0) await sleep(attempt < 5 ? 100 * attempt : 500);
      if (member.coordinator < 0) {
        let body: u8[] = [];
        putString(body, groupId);
        body.push(0);
        let r = await cluster.call(-1, FIND_COORDINATOR, 1, body);
        r.i32();
        const error = r.i16();
        r.string();
        const node = r.i32();
        const host = r.string();
        const port = r.i32();
        if (error !== 0) {
          if (RETRIABLE.includes(error)) continue;
          throw failed(error, "finding group '" + groupId + "'s coordinator");
        }
        cluster.state.meta.update((m) => {
          let there = false;
          for (const b of m.brokers) if (b.node === node) there = true;
          if (!there)
            m.brokers.push({ node: node, host: host.clone(), port: port });
        });
        member.coordinator = node;
      }
      let sub: u8[] = [];
      put16(sub, 0);
      put32(sub, this.topics.length as i64);
      for (const t of this.topics) putString(sub, t);
      put32(sub, -1);
      let body: u8[] = [];
      putString(body, groupId);
      put32(body, this.config.sessionTimeout ?? 30000);
      put32(body, 60000);
      putString(body, member.memberId);
      putString(body, "consumer");
      put32(body, 1);
      putString(body, "range");
      putBytes(body, sub);
      let r = await cluster.call(member.coordinator, JOIN_GROUP, 2, body);
      r.i32();
      const error = r.i16();
      const generation = r.i32();
      r.string();
      const leader = r.string();
      const memberId = r.string();
      let members: [string, string[]][] = [];
      const nm = r.i32();
      for (let i = 0; i < nm; i++) {
        const id = r.string();
        const meta = r.bytesOrNull();
        let topics: string[] = [];
        if (meta !== null) {
          let mr = new Reader(meta);
          mr.i16();
          const nt = mr.i32();
          for (let j = 0; j < nt; j++) topics.push(mr.string());
        }
        members.push([id, topics]);
      }
      if (error !== 0) {
        if (this.rejoining(error, member)) continue;
        throw failed(error, "joining group '" + groupId + "'");
      }
      member.memberId = memberId;
      member.generation = generation;
      let shares: [string, u8[]][] = [];
      if (leader === memberId) {
        let counts = new Map<string, i64>();
        for (const [_, ts] of members) {
          for (const t of ts) {
            if (counts.has(t)) continue;
            const leaders = await cluster.partitions(t);
            counts.set(t.clone(), leaders.length as i64);
          }
        }
        const plan = rangeAssign(members, counts);
        for (const [id, _] of members) {
          const share = plan.get(id);
          const none: Assigned[] = [];
          shares.push([
            id.clone(),
            assignmentBytes(share === null ? none : share),
          ]);
        }
      }
      let sync: u8[] = [];
      putString(sync, groupId);
      put32(sync, generation);
      putString(sync, memberId);
      put32(sync, shares.length as i64);
      for (const [id, bytes] of shares) {
        putString(sync, id);
        putBytes(sync, bytes);
      }
      let sr = await cluster.call(member.coordinator, SYNC_GROUP, 1, sync);
      sr.i32();
      const syncError = sr.i16();
      const mine = sr.bytesOrNull();
      if (syncError !== 0) {
        if (this.rejoining(syncError, member)) continue;
        throw failed(syncError, "syncing group '" + groupId + "'");
      }
      let assigned: Assigned[] = [];
      if (mine !== null && mine.length > 0) {
        let ar = new Reader(mine);
        ar.i16();
        const nt = ar.i32();
        for (let i = 0; i < nt; i++) {
          const topic = ar.string();
          let parts: i64[] = [];
          const np = ar.i32();
          for (let j = 0; j < np; j++) parts.push(ar.i32());
          assigned.push({ topic: topic, partitions: parts });
        }
      }
      return await this.starts(cluster, member.coordinator, assigned);
    }
    throw new KafkaError(
      "couldn't join group '" +
        groupId +
        "': its coordinator kept moving or rebalancing",
      15,
    );
  }

  // Where each assigned partition starts: the group's committed offset, else the earliest or
  // latest one.
  private async starts(
    this: Ref<this>,
    cluster: Ref<Cluster>,
    coordinator: i64,
    assigned: Ref<Assigned[]>,
  ): Promise<Position[]> throws KafkaError | IoError | AbortError {
    let out: Position[] = [];
    if (assigned.length === 0) return out;
    let body: u8[] = [];
    putString(body, this.config.groupId);
    put32(body, assigned.length as i64);
    for (const a of assigned) {
      putString(body, a.topic);
      put32(body, a.partitions.length as i64);
      for (const p of a.partitions) put32(body, p);
    }
    let r = await cluster.call(coordinator, OFFSET_FETCH, 1, body);
    const nt = r.i32();
    for (let i = 0; i < nt; i++) {
      const topic = r.string();
      const np = r.i32();
      for (let j = 0; j < np; j++) {
        const partition = r.i32();
        const offset = r.i64();
        r.string();
        const error = r.i16();
        if (partition < 0)
          throw new KafkaError(
            "the broker sent a response this client can't read",
          );
        if (error !== 0)
          throw failed(
            error,
            "reading group '" + this.config.groupId + "'s offsets",
          );
        out.push({
          topic: topic.clone(),
          partition: partition,
          offset: offset,
          committed: offset,
        });
      }
    }
    for (let i: usize = 0; i < out.length; i++) {
      if (out[i].offset >= 0) continue;
      const at = await this.listOffset(cluster, out[i].topic, out[i].partition);
      out[i].offset = at;
    }
    return out;
  }

  // A partition's earliest offset, or its next one, as fromBeginning says.
  private async listOffset(
    this: Ref<this>,
    cluster: Ref<Cluster>,
    topic: string,
    partition: i64,
  ): Promise<i64> throws KafkaError | IoError | AbortError {
    let leaders = await cluster.partitions(topic);
    if (partition >= (leaders.length as i64)) {
      const names: string[] = [topic.clone()];
      await cluster.refresh(names);
      leaders = await cluster.partitions(topic);
    }
    if (partition >= (leaders.length as i64))
      throw failed(3, "topic '" + topic + "' partition " + String(partition));
    let body: u8[] = [];
    put32(body, -1);
    put32(body, 1);
    putString(body, topic);
    put32(body, 1);
    put32(body, partition);
    put64(body, this.fromBeginning ? -2 : -1);
    let r = await cluster.call(
      leaders[partition as usize],
      LIST_OFFSETS,
      1,
      body,
    );
    r.i32();
    r.string();
    r.i32();
    r.i32();
    const error = r.i16();
    r.i64();
    const offset = r.i64();
    if (error !== 0)
      throw failed(
        error,
        "listing offsets of '" + topic + "' partition " + String(partition),
      );
    return offset;
  }

  // Commits each partition read past its last commit; the error the coordinator gave, or 0.
  private async commit(
    this: Ref<this>,
    cluster: Ref<Cluster>,
    member: Ref<Membership>,
    positions: Mut<Position[]>,
  ): Promise<i64> throws KafkaError | IoError | AbortError {
    let moved: usize[] = [];
    for (let i: usize = 0; i < positions.length; i++)
      if (positions[i].offset !== positions[i].committed) moved.push(i);
    if (moved.length === 0) return 0;
    let topics: string[] = [];
    for (const i of moved)
      if (!topics.includes(positions[i].topic))
        topics.push(positions[i].topic.clone());
    let body: u8[] = [];
    putString(body, this.config.groupId);
    put32(body, member.generation);
    putString(body, member.memberId);
    put64(body, -1);
    put32(body, topics.length as i64);
    for (const t of topics) {
      putString(body, t);
      let n: i64 = 0;
      for (const i of moved) if (positions[i].topic === t) n += 1;
      put32(body, n);
      for (const i of moved) {
        if (positions[i].topic !== t) continue;
        put32(body, positions[i].partition);
        put64(body, positions[i].offset);
        put16(body, -1);
      }
    }
    let r = await cluster.call(member.coordinator, OFFSET_COMMIT, 2, body);
    const nt = r.i32();
    for (let i = 0; i < nt; i++) {
      r.string();
      const np = r.i32();
      for (let j = 0; j < np; j++) {
        r.i32();
        const error = r.i16();
        if (error !== 0) return error;
      }
    }
    for (const i of moved) positions[i].committed = positions[i].offset;
    return 0;
  }

  // One fetch from each leader of the partitions, giving their messages from each position on.
  private async fetch(
    this: Ref<this>,
    cluster: Ref<Cluster>,
    positions: Mut<Position[]>,
    maxWait: i64,
    maxBytes: i64,
  ): Promise<EachMessagePayload[]> throws KafkaError | IoError | AbortError {
    let out: EachMessagePayload[] = [];
    if (positions.length === 0) {
      await sleep(maxWait);
      return out;
    }
    let leaders: i64[] = [];
    let leaderOf: i64[] = [];
    for (const p of positions) {
      const ls = await cluster.partitions(p.topic);
      const l =
        (ls.length as i64) > p.partition ? ls[p.partition as usize] : -1;
      leaderOf.push(l);
      if (!leaders.includes(l)) leaders.push(l);
    }
    for (const leader of leaders) {
      let topics: string[] = [];
      for (let i: usize = 0; i < positions.length; i++)
        if (leaderOf[i] === leader && !topics.includes(positions[i].topic))
          topics.push(positions[i].topic.clone());
      let body: u8[] = [];
      put32(body, -1);
      put32(body, maxWait);
      put32(body, 1);
      put32(body, 52428800);
      body.push(0);
      put32(body, topics.length as i64);
      for (const t of topics) {
        putString(body, t);
        let n: i64 = 0;
        for (let i: usize = 0; i < positions.length; i++)
          if (leaderOf[i] === leader && positions[i].topic === t) n += 1;
        put32(body, n);
        for (let i: usize = 0; i < positions.length; i++) {
          if (leaderOf[i] !== leader || positions[i].topic !== t) continue;
          put32(body, positions[i].partition);
          put64(body, positions[i].offset);
          put32(body, maxBytes);
        }
      }
      let traced = __traceMessaging("kafka", "receive", topics.join(","));
      try {
        let r = await cluster.call(leader, FETCH, 4, body);
        r.i32();
        const nt = r.i32();
        for (let i = 0; i < nt; i++) {
          const topic = r.string();
          const np = r.i32();
          for (let j = 0; j < np; j++) {
            const partition = r.i32();
            const error = r.i16();
            r.i64();
            r.i64();
            const aborted = r.i32();
            for (let k = 0; k < aborted; k++) {
              r.i64();
              r.i64();
            }
            const records = r.bytesOrNull();
            let at: i64 = -1;
            for (let x: usize = 0; x < positions.length; x++)
              if (
                positions[x].topic === topic &&
                positions[x].partition === partition
              )
                at = x as i64;
            if (at < 0) continue;
            if (error === 1) {
              const reset = await this.listOffset(cluster, topic, partition);
              positions[at as usize].offset = reset;
              continue;
            }
            if (error !== 0) {
              if (RETRIABLE.includes(error)) {
                const names: string[] = [topic.clone()];
                await cluster.refresh(names);
                continue;
              }
              throw failed(
                error,
                "fetching '" + topic + "' partition " + String(partition),
              );
            }
            if (records !== null) {
              const before = out.length;
              const next = readBatches(
                records,
                topic,
                partition,
                positions[at as usize].offset,
                out,
              );
              if (out.length === before && next > positions[at as usize].offset)
                positions[at as usize].offset = next;
            }
          }
        }
        __traceDone(traced, null);
      } catch (e) {
        __traceDone(traced, e.message);
        throw e;
      }
    }
    return out;
  }
}

// The messages in a fetch's record batches from an offset on. A batch cut short at the end, as a
// fetch's size limit leaves one, is passed over until the next fetch.
function readBatches(
  bytes: u8[],
  topic: string,
  partition: i64,
  from: i64,
  out: Mut<EachMessagePayload[]>,
): i64 throws KafkaError {
  let r = new Reader(bytes);
  let next = from;
  while ((r.bytes.length as i64) - r.at >= 61) {
    const base = r.i64();
    const length = r.i32();
    if ((r.bytes.length as i64) - r.at < length) return next;
    const end = r.at + length;
    r.i32();
    const magic = r.i8();
    if (magic !== 2)
      throw new KafkaError(
        "a record batch is in format " +
          String(magic) +
          ", and this client reads format 2",
        2,
      );
    // The fields up to the first record take 49 bytes; less would read the same batch again.
    if (length < 49)
      throw new KafkaError("the broker sent a response this client can't read");
    const crc = r.i32() & 0xffffffff;
    if (crc32c(r.bytes.slice(r.at, end), 0) !== crc)
      throw new KafkaError("a record batch fails its CRC-32C check", 2);
    const attributes = r.i16();
    const lastOffsetDelta = r.i32();
    const firstTimestamp = r.i64();
    r.i64();
    r.i64();
    r.i16();
    r.i32();
    const count = r.i32();
    if (
      lastOffsetDelta >= 0 &&
      base <= 9223372036854775807 - lastOffsetDelta - 1
    ) {
      const batchEnd = base + lastOffsetDelta + 1;
      if (batchEnd > next) next = batchEnd;
    }
    if ((attributes & 32) !== 0) {
      r.at = end;
      continue;
    }
    if ((attributes & 7) !== 0)
      throw new KafkaError(
        "a record batch is compressed with codec " +
          String(attributes & 7) +
          ", and this client reads only uncompressed batches",
        2,
      );
    for (let i = 0; i < count; i++) {
      r.varint();
      r.i8();
      const tsDelta = r.varint();
      const offset = base + r.varint();
      const key = r.varBytes();
      const value = r.varBytes();
      let headers: Record<string, string> = {};
      const nh = r.varint();
      for (let h = 0; h < nh; h++) {
        const k = r.varBytes();
        const v = r.varBytes();
        headers[text(k)] = text(v);
      }
      if (offset < from) continue;
      out.push({
        topic: topic.clone(),
        partition: partition,
        message: {
          offset: offset,
          key: key,
          value: value,
          headers: headers,
          timestamp: firstTimestamp + tsDelta,
        },
      });
    }
    // Records that run into the next batch would be read again as its own.
    if (r.at > end)
      throw new KafkaError("the broker sent a response this client can't read");
    r.at = end;
  }
  return next;
}
