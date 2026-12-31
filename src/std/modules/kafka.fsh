import {
  hmac,
  pbkdf2,
  randomBytes,
  sha256,
  sha512,
  timingSafeEqual,
} from "std:crypto";
import { gunzip, gzip, ZlibError, zstdDecompress } from "std:zlib";

declare function fsh_rt_zstd_ready(): i64;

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
  if (code === 33) return "UNSUPPORTED_SASL_MECHANISM";
  if (code === 34) return "ILLEGAL_SASL_STATE";
  if (code === 58) return "SASL_AUTHENTICATION_FAILED";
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

// SASL authentication configuration for Kafka broker connections.
export type SaslPlainConfig = {
  mechanism: "plain";
  username: string;
  password: string;
  allowInsecurePlain?: boolean;
};
export type SaslScramConfig = {
  mechanism: "scram-sha-256" | "scram-sha-512";
  username: string;
  password: string;
};
export type SaslOauthBearerConfig = {
  mechanism: "oauthbearer";
  tokenProvider: () => Promise<string>;
  extensions?: Record<string, string>;
};
export type SaslConfig =
  SaslPlainConfig | SaslScramConfig | SaslOauthBearerConfig;

export type CompressionType = "none" | "gzip";

export type ProducerConfig = {
  compression?: CompressionType;
};

// brokers are "host:port" to start from; the rest are found through them. ssl speaks TLS to each.
// sasl authenticates every new broker connection; PLAIN requires ssl unless allowInsecurePlain is
// true. maxDecompressedBytes caps decompressed record batches (default 16 MiB).
export type KafkaConfig = {
  clientId?: string;
  brokers: string[];
  ssl?: boolean;
  sasl?: SaslConfig;
  maxDecompressedBytes?: i64;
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
  compression?: CompressionType;
};
export type TopicMessages = { topic: string; messages: Message[] };
export type ProducerBatch = {
  topicMessages: TopicMessages[];
  acks?: i64;
  timeout?: i64;
  compression?: CompressionType;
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
  maxDecompressedBytes?: i64;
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
const SASL_HANDSHAKE = 17;
const SASL_AUTHENTICATE = 36;

const DEFAULT_MAX_DECOMPRESSED_BYTES: i64 = 16777216;
const MAX_SCRAM_ITERATIONS: i64 = 10000000;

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

type SaslState = {
  mechanism: "plain" | "scram-sha-256" | "scram-sha-512" | "oauthbearer";
  username: string;
  password: string;
  allowInsecurePlain: boolean;
  tokenProvider: (() => Promise<string>) | null;
  extensions: [string, string][];
};

function saslMechanismWire(
  mechanism: "plain" | "scram-sha-256" | "scram-sha-512" | "oauthbearer",
): string {
  if (mechanism === "plain") return "PLAIN";
  if (mechanism === "scram-sha-256") return "SCRAM-SHA-256";
  if (mechanism === "scram-sha-512") return "SCRAM-SHA-512";
  return "OAUTHBEARER";
}

function escapeScramName(name: string): string {
  return name.replaceAll("=", "=3D").replaceAll(",", "=2C");
}

function normalizeSasl(
  sasl: SaslConfig,
  ssl: boolean,
): shared<SaslState> throws TypeError {
  if (sasl.mechanism === "plain") {
    const allowInsecure = sasl.allowInsecurePlain === true;
    if (!ssl && !allowInsecure)
      throw new TypeError(
        "Kafka SASL PLAIN requires TLS (ssl: true); set allowInsecurePlain: true to send plaintext credentials without TLS",
      );
    if (sasl.username.includes("\x00") || sasl.password.includes("\x00"))
      throw new TypeError(
        "Kafka SASL PLAIN username and password must not contain NUL bytes",
      );
    return shared<SaslState>({
      mechanism: "plain",
      username: sasl.username,
      password: sasl.password,
      allowInsecurePlain: allowInsecure,
      tokenProvider: null,
      extensions: [],
    });
  }
  if (sasl.mechanism === "oauthbearer") {
    let exts: [string, string][] = [];
    if (sasl.extensions !== undefined) {
      for (const [k, v] of Object.entries(sasl.extensions)) {
        if (k.includes("\x01") || k.includes("\x00") || k.includes("="))
          throw new TypeError("invalid OAUTHBEARER extension key: '" + k + "'");
        if (v.includes("\x01") || v.includes("\x00"))
          throw new TypeError(
            "invalid OAUTHBEARER extension value for '" + k + "'",
          );
        exts.push([k, v]);
      }
    }
    return shared<SaslState>({
      mechanism: "oauthbearer",
      username: "",
      password: "",
      allowInsecurePlain: false,
      tokenProvider: sasl.tokenProvider,
      extensions: exts,
    });
  }
  if (sasl.username.includes("\x00") || sasl.password.includes("\x00"))
    throw new TypeError(
      "Kafka SASL SCRAM username and password must not contain NUL bytes",
    );
  return shared<SaslState>({
    mechanism: sasl.mechanism,
    username: sasl.username,
    password: sasl.password,
    allowInsecurePlain: false,
    tokenProvider: null,
    extensions: [],
  });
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

  // Sends one SaslAuthenticate v0 request and returns the broker's auth bytes.
  private async saslStep(
    this: Mut<this>,
    clientId: string,
    payload: Ref<u8[]>,
  ): Promise<u8[]> throws KafkaError | IoError | AbortError {
    let body: u8[] = [];
    putBytes(body, payload);
    let r = await this.request(SASL_AUTHENTICATE, 0, clientId, body, true);
    const error = r.i16();
    const message = r.string();
    const authBytes = r.bytesOrNull();
    if (error !== 0) {
      if (message.length > 0)
        throw new KafkaError(
          "SASL authentication failed: " +
            message +
            " (" +
            errorName(error) +
            ")",
          error,
        );
      throw failed(error, "SASL authentication");
    }
    return authBytes === null ? [] : authBytes;
  }

  // Runs SaslHandshake v1 followed by the configured SASL mechanism over SaslAuthenticate v0.
  async authenticate(
    this: Mut<this>,
    clientId: string,
    ssl: boolean,
    sasl: Ref<shared<SaslState>>,
  ): Promise<void> throws KafkaError | IoError | AbortError {
    if (sasl.mechanism === "plain" && !ssl && !sasl.allowInsecurePlain)
      throw new KafkaError(
        "Kafka SASL PLAIN requires TLS (ssl: true) unless allowInsecurePlain is true",
        58,
      );
    const wireMech = saslMechanismWire(sasl.mechanism);
    let handshake: u8[] = [];
    putString(handshake, wireMech);
    let hr = await this.request(SASL_HANDSHAKE, 1, clientId, handshake, true);
    const herr = hr.i16();
    const nm = hr.i32();
    let offered: string[] = [];
    for (let i: i64 = 0; i < nm; i++) offered.push(hr.string());
    if (herr !== 0) throw failed(herr, "SASL handshake for " + wireMech);
    if (offered.length > 0 && !offered.includes(wireMech))
      throw new KafkaError(
        "the Kafka broker does not support SASL mechanism " +
          wireMech +
          " (offered: " +
          offered.join(", ") +
          ")",
        33,
      );

    if (sasl.mechanism === "plain") {
      let auth: u8[] = [0 as u8];
      for (const b of new TextEncoder().encode(sasl.username)) auth.push(b);
      auth.push(0 as u8);
      for (const b of new TextEncoder().encode(sasl.password)) auth.push(b);
      await this.saslStep(clientId, auth);
      return;
    }

    if (sasl.mechanism === "oauthbearer") {
      const provider: Ref<(() => Promise<string>) | null> = sasl.tokenProvider;
      if (provider === null)
        throw new KafkaError(
          "OAUTHBEARER requires a tokenProvider callback",
          58,
        );
      const token = await provider();
      if (
        token.length === 0 ||
        token.includes("\x01") ||
        token.includes("\x00")
      )
        throw new KafkaError(
          "OAUTHBEARER tokenProvider returned an invalid token",
          58,
        );
      let msg = "n,,\x01auth=Bearer " + token + "\x01";
      for (const [k, v] of sasl.extensions) msg = msg + k + "=" + v + "\x01";
      msg = msg + "\x01";
      const msgBytes = new TextEncoder().encode(msg);
      const reply = await this.saslStep(clientId, msgBytes);
      if (reply.length > 0)
        throw new KafkaError(
          "OAUTHBEARER authentication rejected: " +
            new TextDecoder().decode(reply),
          58,
        );
      return;
    }

    // SCRAM-SHA-256 or SCRAM-SHA-512 (RFC 5802 / RFC 7677).
    const is512 = sasl.mechanism === "scram-sha-512";
    const digestLen: i64 = is512 ? 64 : 32;
    const nonce = randomBytes(24).toBase64();
    const clientFirstBare =
      "n=" + escapeScramName(sasl.username) + ",r=" + nonce;
    const clientFirst = "n,," + clientFirstBare;
    const clientFirstBytes = new TextEncoder().encode(clientFirst);
    const serverFirstBytes = await this.saslStep(clientId, clientFirstBytes);
    const serverFirst = new TextDecoder().decode(serverFirstBytes);

    let serverNonce = "";
    let saltText = "";
    let roundsText = "";
    let hasMandatoryExt = false;
    for (const part of serverFirst.split(",")) {
      if (part.startsWith("r=")) serverNonce = part.slice(2);
      else if (part.startsWith("s=")) saltText = part.slice(2);
      else if (part.startsWith("i=")) roundsText = part.slice(2);
      else if (part.startsWith("m=")) hasMandatoryExt = true;
    }
    if (hasMandatoryExt)
      throw new KafkaError(
        "the Kafka broker sent an unsupported SCRAM mandatory extension",
        58,
      );
    let roundsValid = roundsText.length > 0;
    for (let i: usize = 0; roundsValid && i < roundsText.length; i++) {
      const c = roundsText.charCodeAt(i) as i64;
      if (c < 48 || c > 57) roundsValid = false;
    }
    const rounds = roundsValid ? (parseInt(roundsText) ?? 0) : 0;
    let saltBytes: u8[] = [];
    if (saltText.length > 0) {
      try {
        saltBytes = u8.fromBase64(saltText);
      } catch (e) {
        saltBytes = [];
      }
    }
    if (
      !serverNonce.startsWith(nonce) ||
      serverNonce.length <= nonce.length ||
      saltBytes.length === 0 ||
      rounds <= 0
    )
      throw new KafkaError(
        "the Kafka broker sent a malformed SCRAM challenge",
        58,
      );
    if (rounds > MAX_SCRAM_ITERATIONS)
      throw new KafkaError(
        "the Kafka broker requested " +
          String(rounds) +
          " SCRAM iterations, more than the " +
          String(MAX_SCRAM_ITERATIONS) +
          " allowed",
        58,
      );

    const alg: "sha256" | "sha512" = is512 ? "sha512" : "sha256";
    const salted = await pbkdf2(
      sasl.password,
      saltBytes,
      rounds,
      digestLen,
      alg,
    );
    const clientKey = hmac(alg, salted.clone(), "Client Key");
    const storedKey = is512
      ? sha512(clientKey.clone())
      : sha256(clientKey.clone());
    const clientFinalWithoutProof = "c=biws,r=" + serverNonce;
    const authMessage =
      clientFirstBare + "," + serverFirst + "," + clientFinalWithoutProof;
    const clientSignature = hmac(alg, storedKey, authMessage);
    let proof: u8[] = [];
    for (let i: usize = 0; i < (digestLen as usize); i++)
      proof.push(clientKey[i] ^ clientSignature[i]);
    const clientFinal = clientFinalWithoutProof + ",p=" + proof.toBase64();

    const clientFinalBytes = new TextEncoder().encode(clientFinal);
    const serverFinalBytes = await this.saslStep(clientId, clientFinalBytes);
    const serverFinal = new TextDecoder().decode(serverFinalBytes);
    let serverVerifierB64 = "";
    let serverErr = "";
    for (const part of serverFinal.split(",")) {
      if (part.startsWith("v=")) serverVerifierB64 = part.slice(2);
      else if (part.startsWith("e=")) serverErr = part.slice(2);
    }
    if (serverErr.length > 0)
      throw new KafkaError("SCRAM authentication error: " + serverErr, 58);
    if (serverVerifierB64.length === 0)
      throw new KafkaError(
        "the Kafka broker sent no SCRAM server signature",
        58,
      );
    let serverVerifier: u8[];
    try {
      serverVerifier = u8.fromBase64(serverVerifierB64);
    } catch (e) {
      serverVerifier = [];
    }
    const serverKey = hmac(alg, salted, "Server Key");
    const expectedSignature = hmac(alg, serverKey, authMessage);
    if (
      serverVerifier.length !== expectedSignature.length ||
      !timingSafeEqual(serverVerifier, expectedSignature)
    )
      throw new KafkaError(
        "the Kafka broker's SCRAM server signature did not match",
        58,
      );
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
type Settings = {
  clientId: string;
  brokers: Address[];
  ssl: boolean;
  sasl: shared<SaslState> | null;
  maxDecompressedBytes: i64;
};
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
          let conn = await Conn.open(b, this.settings.ssl);
          const sasl: Ref<shared<SaslState> | null> = this.settings.sasl;
          if (sasl !== null)
            await conn.authenticate(
              this.settings.clientId,
              this.settings.ssl,
              sasl,
            );
          return conn;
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
    let conn = await Conn.open(to, this.settings.ssl);
    const sasl: Ref<shared<SaslState> | null> = this.settings.sasl;
    if (sasl !== null)
      await conn.authenticate(this.settings.clientId, this.settings.ssl, sasl);
    return conn;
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
    const ssl = config.ssl === true;
    const maxDecompressedBytes =
      config.maxDecompressedBytes ?? DEFAULT_MAX_DECOMPRESSED_BYTES;
    if (maxDecompressedBytes <= 0)
      throw new TypeError(
        "maxDecompressedBytes must be positive, not " +
          String(maxDecompressedBytes),
      );
    const sasl: shared<SaslState> | null =
      config.sasl !== undefined ? normalizeSasl(config.sasl, ssl) : null;
    this.settings = {
      clientId: config.clientId ?? "fish",
      brokers: brokers,
      ssl: ssl,
      sasl: sasl,
      maxDecompressedBytes: maxDecompressedBytes,
    };
  }

  producer(this: Ref<this>, config: ProducerConfig = {}): Producer {
    return new Producer(
      new Cluster(this.settings.clone()),
      config.compression ?? "none",
    );
  }

  consumer(this: Ref<this>, config: ConsumerConfig): Consumer throws TypeError {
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
async function recordBatch(
  e: Ref<Entry>,
  compression: CompressionType,
): Promise<u8[]> throws KafkaError {
  let attrs: i64 = 0;
  let payload: u8[];
  if (compression === "gzip") {
    attrs = 1;
    try {
      payload = await gzip(e.records.clone());
    } catch (err) {
      if (err instanceof ZlibError)
        throw new KafkaError(
          "gzip compressing a record batch failed: " + err.message,
          2,
        );
      throw new KafkaError("gzip compressing a record batch failed", 2);
    }
  } else {
    payload = e.records.clone();
  }
  let tail: u8[] = [];
  put16(tail, attrs);
  put32(tail, e.count - 1);
  put64(tail, e.first);
  put64(tail, e.last);
  put64(tail, -1);
  put16(tail, -1);
  put32(tail, -1);
  put32(tail, e.count);
  for (const b of payload) tail.push(b);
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
  private compression: CompressionType;

  constructor(cluster: Cluster, compression: CompressionType = "none") {
    this.cluster = cluster;
    this.compression = compression;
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
      compression: record.compression,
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
        await this.produce(
          entries,
          acks,
          batch.timeout ?? 30000,
          batch.compression ?? this.compression,
          attempt === 5,
        );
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
    compression: CompressionType,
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
          const batchBytes = await recordBatch(entries[i], compression);
          putBytes(body, batchBytes);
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
  private topics: string[];
  private fromBeginning: boolean;

  constructor(cluster: Cluster, config: ConsumerConfig) throws TypeError {
    if (
      config.maxDecompressedBytes !== undefined &&
      config.maxDecompressedBytes <= 0
    )
      throw new TypeError(
        "maxDecompressedBytes must be positive, not " +
          String(config.maxDecompressedBytes),
      );
    this.cluster = cluster;
    this.config = config;
    this.topics = [];
    this.fromBeginning = false;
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
              const limit =
                this.config.maxDecompressedBytes ??
                cluster.settings.maxDecompressedBytes;
              const next = await readBatches(
                records,
                topic,
                partition,
                positions[at as usize].offset,
                limit,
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

function le32(data: Ref<u8[]>, pos: i64): i64 {
  return (
    (data[pos as usize] as i64) |
    ((data[(pos + 1) as usize] as i64) << 8) |
    ((data[(pos + 2) as usize] as i64) << 16) |
    ((data[(pos + 3) as usize] as i64) << 24)
  );
}

function le64(data: Ref<u8[]>, pos: i64): i64 {
  let v: u64 = 0;
  for (let i: i64 = 0; i < 8; i++)
    v = v | ((data[(pos + i) as usize] as u64) << ((i * 8) as u64));
  return v as i64;
}

function be32(data: Ref<u8[]>, pos: i64): i64 {
  return (
    ((data[pos as usize] as i64) << 24) |
    ((data[(pos + 1) as usize] as i64) << 16) |
    ((data[(pos + 2) as usize] as i64) << 8) |
    (data[(pos + 3) as usize] as i64)
  );
}

// Decodes one raw Snappy block into out, enforcing maxDecompressedBytes before and during copies.
function decompressSnappyBlock(
  data: Ref<u8[]>,
  start: i64,
  end: i64,
  out: Mut<u8[]>,
  limit: i64,
): void throws KafkaError {
  let pos = start;
  let uncompressedLen: i64 = 0;
  let shift: i64 = 0;
  while (true) {
    if (pos >= end || shift > 28)
      throw new KafkaError("corrupt snappy record batch header", 2);
    const b = data[pos as usize] as i64;
    pos += 1;
    uncompressedLen = uncompressedLen | ((b & 127) << shift);
    if ((b & 128) === 0) break;
    shift += 7;
  }
  if (uncompressedLen < 0 || uncompressedLen > limit - (out.length as i64))
    throw new KafkaError(
      "snappy record batch exceeds maxDecompressedBytes limit of " +
        String(limit) +
        " bytes",
      2,
    );
  let written: i64 = 0;
  while (pos < end) {
    const tag = data[pos as usize] as i64;
    pos += 1;
    const kind = tag & 3;
    if (kind === 0) {
      const lenCode = tag >> 2;
      let litLen: i64;
      if (lenCode < 60) {
        litLen = lenCode + 1;
      } else {
        const extra = lenCode - 59;
        if (pos + extra > end)
          throw new KafkaError("corrupt snappy literal length", 2);
        let v: i64 = 0;
        for (let i: i64 = 0; i < extra; i++)
          v = v | ((data[(pos + i) as usize] as i64) << (i * 8));
        pos += extra;
        litLen = v + 1;
      }
      if (
        litLen <= 0 ||
        litLen > end - pos ||
        litLen > uncompressedLen - written ||
        litLen > limit - (out.length as i64)
      )
        throw new KafkaError("corrupt snappy literal exceeds bounds", 2);
      for (let i: i64 = 0; i < litLen; i++) out.push(data[(pos + i) as usize]);
      pos += litLen;
      written += litLen;
    } else {
      let copyLen: i64;
      let offset: i64;
      if (kind === 1) {
        if (pos + 1 > end)
          throw new KafkaError("corrupt snappy 1-byte copy", 2);
        copyLen = ((tag >> 2) & 7) + 4;
        offset = (((tag >> 5) & 7) << 8) | (data[pos as usize] as i64);
        pos += 1;
      } else if (kind === 2) {
        if (pos + 2 > end)
          throw new KafkaError("corrupt snappy 2-byte copy", 2);
        copyLen = (tag >> 2) + 1;
        offset =
          (data[pos as usize] as i64) |
          ((data[(pos + 1) as usize] as i64) << 8);
        pos += 2;
      } else {
        if (pos + 4 > end)
          throw new KafkaError("corrupt snappy 4-byte copy", 2);
        copyLen = (tag >> 2) + 1;
        offset = le32(data, pos);
        pos += 4;
      }
      if (
        offset <= 0 ||
        offset > written ||
        copyLen <= 0 ||
        copyLen > uncompressedLen - written ||
        copyLen > limit - (out.length as i64)
      )
        throw new KafkaError("corrupt snappy copy exceeds bounds", 2);
      for (let i: i64 = 0; i < copyLen; i++) {
        const b = out[((out.length as i64) - offset) as usize];
        out.push(b);
      }
      written += copyLen;
    }
  }
  if (written !== uncompressedLen)
    throw new KafkaError("snappy record batch length mismatch", 2);
}

// Decodes Kafka's xerial snappy-java framing or a raw Snappy block, capped at limit bytes.
function decompressSnappy(data: Ref<u8[]>, limit: i64): u8[] throws KafkaError {
  let out: u8[] = [];
  const len = data.length as i64;
  const isXerial =
    len >= 16 &&
    data[0] === 0x82 &&
    data[1] === 0x53 &&
    data[2] === 0x4e &&
    data[3] === 0x41 &&
    data[4] === 0x50 &&
    data[5] === 0x50 &&
    data[6] === 0x59 &&
    data[7] === 0x00;
  if (isXerial) {
    let pos: i64 = 16;
    while (pos < len) {
      if (pos + 4 > len)
        throw new KafkaError("truncated xerial snappy chunk header", 2);
      const chunkLen = be32(data, pos);
      pos += 4;
      if (chunkLen < 0 || pos + chunkLen > len)
        throw new KafkaError("corrupt xerial snappy chunk length", 2);
      decompressSnappyBlock(data, pos, pos + chunkLen, out, limit);
      pos += chunkLen;
    }
    return out;
  }
  decompressSnappyBlock(data, 0, len, out, limit);
  return out;
}

// Decodes an LZ4 Frame Format stream (with optional skippable frames), capped at limit bytes.
function decompressLz4Frame(
  data: Ref<u8[]>,
  limit: i64,
): u8[] throws KafkaError {
  let out: u8[] = [];
  const len = data.length as i64;
  let pos: i64 = 0;
  while (pos < len) {
    if (pos + 4 > len) throw new KafkaError("truncated lz4 frame header", 2);
    const magic = le32(data, pos);
    pos += 4;
    if (magic >= 0x184d2a50 && magic <= 0x184d2a5f) {
      if (pos + 4 > len)
        throw new KafkaError("truncated lz4 skippable frame", 2);
      const skip = le32(data, pos);
      pos += 4;
      if (skip < 0 || pos + skip > len)
        throw new KafkaError("corrupt lz4 skippable frame size", 2);
      pos += skip;
      continue;
    }
    if (magic !== 0x184d2204)
      throw new KafkaError("invalid lz4 frame magic", 2);
    if (pos + 2 > len)
      throw new KafkaError("truncated lz4 frame descriptor", 2);
    const flg = data[pos as usize] as i64;
    pos += 2;
    if (flg >> 6 !== 1 || (flg & 0x02) !== 0)
      throw new KafkaError("unsupported lz4 frame flags", 2);
    const bIndep = (flg & 0x20) !== 0;
    const bChecksum = (flg & 0x10) !== 0;
    const hasContentSize = (flg & 0x08) !== 0;
    const cChecksum = (flg & 0x04) !== 0;
    const hasDictId = (flg & 0x01) !== 0;
    let expectedFrameSize: i64 = -1;
    if (hasContentSize) {
      if (pos + 8 > len) throw new KafkaError("truncated lz4 content size", 2);
      expectedFrameSize = le64(data, pos);
      pos += 8;
      if (
        expectedFrameSize < 0 ||
        expectedFrameSize > limit - (out.length as i64)
      )
        throw new KafkaError(
          "lz4 record batch exceeds maxDecompressedBytes limit of " +
            String(limit) +
            " bytes",
          2,
        );
    }
    if (hasDictId)
      throw new KafkaError(
        "lz4 record batch with preset dictionary is not supported",
        2,
      );
    if (pos + 1 > len) throw new KafkaError("truncated lz4 header checksum", 2);
    pos += 1;
    const frameStartOut = out.length as i64;
    while (true) {
      if (pos + 4 > len) throw new KafkaError("truncated lz4 block size", 2);
      const rawSize = le32(data, pos);
      pos += 4;
      if (rawSize === 0) break;
      const uncompressed = (rawSize & 0x80000000) !== 0;
      const blockSize = rawSize & 0x7fffffff;
      if (blockSize < 0 || blockSize > len - pos)
        throw new KafkaError("corrupt lz4 block size", 2);
      const blockEnd = pos + blockSize;
      if (uncompressed) {
        if (blockSize > limit - (out.length as i64))
          throw new KafkaError(
            "lz4 record batch exceeds maxDecompressedBytes limit of " +
              String(limit) +
              " bytes",
            2,
          );
        for (let i: i64 = 0; i < blockSize; i++)
          out.push(data[(pos + i) as usize]);
        pos = blockEnd;
      } else {
        const blockStartOut = out.length as i64;
        let bpos = pos;
        while (bpos < blockEnd) {
          const token = data[bpos as usize] as i64;
          bpos += 1;
          let litLen = token >> 4;
          if (litLen === 15) {
            while (true) {
              if (bpos >= blockEnd)
                throw new KafkaError("corrupt lz4 literal length", 2);
              const extra = data[bpos as usize] as i64;
              bpos += 1;
              if (extra > limit - (out.length as i64) - litLen)
                throw new KafkaError(
                  "lz4 record batch exceeds maxDecompressedBytes limit of " +
                    String(limit) +
                    " bytes",
                  2,
                );
              litLen += extra;
              if (extra !== 255) break;
            }
          }
          if (litLen < 0 || litLen > blockEnd - bpos)
            throw new KafkaError("corrupt lz4 literal length", 2);
          if (litLen > limit - (out.length as i64))
            throw new KafkaError(
              "lz4 record batch exceeds maxDecompressedBytes limit of " +
                String(limit) +
                " bytes",
              2,
            );
          for (let i: i64 = 0; i < litLen; i++)
            out.push(data[(bpos + i) as usize]);
          bpos += litLen;
          if (bpos === blockEnd) break;
          if (bpos + 2 > blockEnd)
            throw new KafkaError("corrupt lz4 match offset", 2);
          const offset =
            (data[bpos as usize] as i64) |
            ((data[(bpos + 1) as usize] as i64) << 8);
          bpos += 2;
          const avail = bIndep
            ? (out.length as i64) - blockStartOut
            : (out.length as i64) - frameStartOut;
          if (offset <= 0 || offset > avail)
            throw new KafkaError("corrupt lz4 match offset", 2);
          let matchLen = (token & 15) + 4;
          if ((token & 15) === 15) {
            while (true) {
              if (bpos >= blockEnd)
                throw new KafkaError("corrupt lz4 match length", 2);
              const extra = data[bpos as usize] as i64;
              bpos += 1;
              if (extra > limit - (out.length as i64) - matchLen)
                throw new KafkaError(
                  "lz4 record batch exceeds maxDecompressedBytes limit of " +
                    String(limit) +
                    " bytes",
                  2,
                );
              matchLen += extra;
              if (extra !== 255) break;
            }
          }
          if (matchLen > limit - (out.length as i64))
            throw new KafkaError(
              "lz4 record batch exceeds maxDecompressedBytes limit of " +
                String(limit) +
                " bytes",
              2,
            );
          for (let i: i64 = 0; i < matchLen; i++) {
            const b = out[((out.length as i64) - offset) as usize];
            out.push(b);
          }
        }
        pos = blockEnd;
      }
      if (bChecksum) {
        if (pos + 4 > len)
          throw new KafkaError("truncated lz4 block checksum", 2);
        pos += 4;
      }
    }
    if (cChecksum) {
      if (pos + 4 > len)
        throw new KafkaError("truncated lz4 content checksum", 2);
      pos += 4;
    }
    if (
      hasContentSize &&
      (out.length as i64) - frameStartOut !== expectedFrameSize
    )
      throw new KafkaError("lz4 record batch content size mismatch", 2);
  }
  return out;
}

async function decompressBatch(
  codec: i64,
  compressed: u8[],
  limit: i64,
): Promise<u8[]> throws KafkaError {
  if (codec === 1) {
    try {
      return await gunzip(compressed, { maxOutputLength: limit });
    } catch (e) {
      if (e instanceof ZlibError && e.code === "ERR_BUFFER_TOO_LARGE")
        throw new KafkaError(
          "gzip record batch exceeds maxDecompressedBytes limit of " +
            String(limit) +
            " bytes",
          2,
        );
      throw new KafkaError(
        "gzip decompressing a record batch failed: " + e.message,
        2,
      );
    }
  }
  if (codec === 2) return decompressSnappy(compressed, limit);
  if (codec === 3) return decompressLz4Frame(compressed, limit);
  if (codec === 4) {
    if (unsafe { fsh_rt_zstd_ready() } !== 1)
      throw new KafkaError(
        "zstd decompression is not available in this build",
        2,
      );
    try {
      return await zstdDecompress(compressed, { maxOutputLength: limit });
    } catch (e) {
      if (e instanceof ZlibError && e.code === "ERR_BUFFER_TOO_LARGE")
        throw new KafkaError(
          "zstd record batch exceeds maxDecompressedBytes limit of " +
            String(limit) +
            " bytes",
          2,
        );
      throw new KafkaError(
        "zstd decompressing a record batch failed: " + e.message,
        2,
      );
    }
  }
  throw new KafkaError(
    "a record batch is compressed with unsupported codec " + String(codec),
    2,
  );
}

// The messages in a fetch's record batches from an offset on. A batch cut short at the end, as a
// fetch's size limit leaves one, is passed over until the next fetch.
async function readBatches(
  bytes: u8[],
  topic: string,
  partition: i64,
  from: i64,
  maxDecompressedBytes: i64,
  out: Mut<EachMessagePayload[]>,
): Promise<i64> throws KafkaError {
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
    const codec = attributes & 7;
    if (codec === 0) {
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
        throw new KafkaError(
          "the broker sent a response this client can't read",
        );
    } else {
      const compressed = r.bytes.slice(r.at, end);
      const plain = await decompressBatch(
        codec,
        compressed,
        maxDecompressedBytes,
      );
      let rr = new Reader(plain);
      for (let i = 0; i < count; i++) {
        rr.varint();
        rr.i8();
        const tsDelta = rr.varint();
        const offset = base + rr.varint();
        const key = rr.varBytes();
        const value = rr.varBytes();
        let headers: Record<string, string> = {};
        const nh = rr.varint();
        for (let h = 0; h < nh; h++) {
          const k = rr.varBytes();
          const v = rr.varBytes();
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
    }
    r.at = end;
  }
  return next;
}
