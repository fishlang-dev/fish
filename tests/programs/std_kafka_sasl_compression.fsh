// expect: plain without tls: refused
// expect: plain bad pass: SASL_AUTHENTICATION_FAILED 58
// expect: plain ok: plain-msg
// expect: scram256 ok: s256-msg
// expect: scram256 mitm: rejected 58
// expect: scram512 ok: s512-msg
// expect: oauth ok: oauth-msg calls=4
// expect: oauth bad: rejected 58
// expect: gzip roundtrip: codec=1 v=gzip-hello-world-gzip-hello-world hdr=yes
// expect: snappy fetch: snappy-repeated-repeated-repeated!
// expect: lz4 fetch: lz4-repeated-repeated-repeated!
// expect: zstd fetch: zstd-hello-world-zstd-hello-world
// expect: bomb gzip: rejected
// expect: bomb snappy: rejected
// expect: bomb lz4: rejected
// expect: bomb zstd: rejected
// expect: plain nul: rejected
// expect: scram nul: rejected
// expect: consumer limit: rejected
// expect: lz4 overflow: rejected
// Tests std:kafka SASL authentication (PLAIN TLS guard, PLAIN, SCRAM-SHA-256, SCRAM-SHA-512,
// MITM server-signature check, OAUTHBEARER) and record batch compression/decompression
// (gzip produce+fetch, snappy/lz4/zstd fetch, and maxDecompressedBytes bomb rejection).
import { Kafka, KafkaError } from "std:kafka";
import { hmac, pbkdf2, sha256, sha512 } from "std:crypto";
import { gzip, zstdCompress } from "std:zlib";

class In {
  b: u8[];
  at: i64 = 0;
  constructor(b: u8[]) {
    this.b = b;
  }
  int(this: Mut<this>, size: i64): i64 {
    let v: u64 = 0;
    for (let i: i64 = 0; i < size; i++)
      v = (v << 8) | (this.b[(this.at + i) as usize] as u64);
    this.at += size;
    if (size === 8) return v as i64;
    const top = (1 as u64) << ((size * 8 - 1) as u64);
    return v >= top ? (v as i64) - (top as i64) * 2 : (v as i64);
  }
  string(this: Mut<this>): string | null {
    const n = this.int(2);
    if (n < 0) return null;
    const s = new TextDecoder().decode(this.b.slice(this.at, this.at + n));
    this.at += n;
    return s;
  }
  bytes(this: Mut<this>): u8[] {
    const n = this.int(4);
    if (n < 0) return [];
    const s = this.b.slice(this.at, this.at + n);
    this.at += n;
    return s;
  }
}

function put(out: Mut<u8[]>, size: i64, n: i64) {
  for (let i = size - 1; i >= 0; i--) out.push(((n >> (8 * i)) & 255) as u8);
}

function putString(out: Mut<u8[]>, s: string) {
  const b = new TextEncoder().encode(s);
  put(out, 2, b.length as i64);
  for (const x of b) out.push(x);
}

function putBytes(out: Mut<u8[]>, b: Ref<u8[]>) {
  put(out, 4, b.length as i64);
  for (const x of b) out.push(x);
}

function putVarint(out: Mut<u8[]>, n: i64) {
  let v = ((n << 1) ^ (n >> 63)) as u64;
  while (v >= 128) {
    out.push(((v & 127) | 128) as u8);
    v = v >> 7;
  }
  out.push(v as u8);
}

function putVarBytes(out: Mut<u8[]>, b: Ref<u8[] | null>) {
  if (b === null) {
    putVarint(out, -1);
    return;
  }
  putVarint(out, b.length as i64);
  for (const x of b) out.push(x);
}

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

function makeRecord(value: string): u8[] {
  let body: u8[] = [];
  body.push(0);
  putVarint(body, 0);
  putVarint(body, 0);
  putVarBytes(body, null);
  putVarBytes(body, new TextEncoder().encode(value));
  putVarint(body, 0);
  let out: u8[] = [];
  putVarint(out, body.length as i64);
  for (const x of body) out.push(x);
  return out;
}

function makeCompressedBatch(
  baseOffset: i64,
  codec: i64,
  payload: Ref<u8[]>,
): u8[] {
  let tail: u8[] = [];
  put(tail, 2, codec);
  put(tail, 4, 0);
  put(tail, 8, 1700000000000);
  put(tail, 8, 1700000000000);
  put(tail, 8, -1);
  put(tail, 2, -1);
  put(tail, 4, -1);
  put(tail, 4, 1);
  for (const x of payload) tail.push(x);
  let out: u8[] = [];
  put(out, 8, baseOffset);
  put(out, 4, (tail.length as i64) + 9);
  put(out, 4, -1);
  out.push(2);
  put(out, 4, crc32c(tail, 0));
  for (const x of tail) out.push(x);
  return out;
}

// Encodes a raw Snappy block with one literal and an optional trailing RLE copy.
function snappyVarint(out: Mut<u8[]>, n: i64) {
  let v = n;
  while (v >= 128) {
    out.push(((v & 127) | 128) as u8);
    v = v >> 7;
  }
  out.push(v as u8);
}

function snappyFlushLit(
  block: Mut<u8[]>,
  raw: Ref<u8[]>,
  litStart: i64,
  end: i64,
) {
  const n = end - litStart;
  if (n <= 0) return;
  if (n <= 60) {
    block.push(((n - 1) << 2) as u8);
  } else if (n <= 256) {
    block.push((60 << 2) as u8);
    block.push((n - 1) as u8);
  } else {
    block.push((61 << 2) as u8);
    block.push(((n - 1) & 255) as u8);
    block.push((((n - 1) >> 8) & 255) as u8);
  }
  for (let i = litStart; i < end; i++) block.push(raw[i as usize]);
}

// Encodes data as Kafka xerial-framed Snappy, using literal + back-reference copy for repeats.
function encodeXerialSnappy(raw: Ref<u8[]>): u8[] {
  let block: u8[] = [];
  const total = raw.length as i64;
  snappyVarint(block, total);
  // Emit a literal for raw[0..pos] and compress any repeated 9-byte pattern with a 1-byte copy.
  let pos: i64 = 0;
  let litStart: i64 = 0;
  while (pos < total) {
    let matched = false;
    if (pos >= 9 && pos + 9 <= total) {
      let same = true;
      for (let k: i64 = 0; k < 9; k++)
        if (raw[(pos + k) as usize] !== raw[(pos - 9 + k) as usize])
          same = false;
      if (same) {
        snappyFlushLit(block, raw, litStart, pos);
        // Copy 9 bytes from offset 9 using a 1-byte copy tag (kind=1, len=9 -> (9-4)=5).
        block.push(((5 << 2) | 1) as u8);
        block.push(9 as u8);
        pos += 9;
        litStart = pos;
        matched = true;
      }
    }
    if (!matched) pos += 1;
  }
  snappyFlushLit(block, raw, litStart, total);
  let xerial: u8[] = [0x82, 0x53, 0x4e, 0x41, 0x50, 0x50, 0x59, 0x00];
  put(xerial, 4, 1);
  put(xerial, 4, 1);
  put(xerial, 4, block.length as i64);
  for (const x of block) xerial.push(x);
  return xerial;
}

// Encodes a tiny Snappy bomb that claims 4096 bytes of 'A' via RLE copy.
function encodeSnappyBomb(): u8[] {
  let block: u8[] = [];
  snappyVarint(block, 4096);
  // 1-byte literal 'A'
  block.push(0 as u8);
  block.push(65 as u8);
  // Copy 64 bytes at offset 1, repeated 63 times + 63 bytes = 4095 bytes
  for (let i = 0; i < 63; i++) {
    block.push(((63 << 2) | 2) as u8);
    block.push(1 as u8);
    block.push(0 as u8);
  }
  block.push(((62 << 2) | 2) as u8);
  block.push(1 as u8);
  block.push(0 as u8);
  let xerial: u8[] = [0x82, 0x53, 0x4e, 0x41, 0x50, 0x50, 0x59, 0x00];
  put(xerial, 4, 1);
  put(xerial, 4, 1);
  put(xerial, 4, block.length as i64);
  for (const x of block) xerial.push(x);
  return xerial;
}

function lz4EmitLitLen(blk: Mut<u8[]>, n: i64, matchPart: i64) {
  const hi = n >= 15 ? 15 : n;
  blk.push(((hi << 4) | matchPart) as u8);
  if (n >= 15) {
    let rem = n - 15;
    while (rem >= 255) {
      blk.push(255 as u8);
      rem -= 255;
    }
    blk.push(rem as u8);
  }
}

// Encodes an LZ4 Frame Format stream with one compressed block containing literals + a match.
function encodeLz4Frame(raw: Ref<u8[]>): u8[] {
  let blk: u8[] = [];
  const total = raw.length as i64;
  // Find a 9-byte repeat if present, else emit literals only.
  let repeatAt: i64 = -1;
  for (let p: i64 = 9; p + 9 <= total; p++) {
    let same = true;
    for (let k: i64 = 0; k < 9; k++)
      if (raw[(p + k) as usize] !== raw[(p - 9 + k) as usize]) same = false;
    if (same) {
      repeatAt = p;
      break;
    }
  }
  if (repeatAt > 0) {
    // Sequence 1: literals 0..repeatAt, match 9 bytes at offset 9 (matchLen - 4 = 5).
    lz4EmitLitLen(blk, repeatAt, 5);
    for (let i: i64 = 0; i < repeatAt; i++) blk.push(raw[i as usize]);
    blk.push(9 as u8);
    blk.push(0 as u8);
    // Sequence 2: trailing literals (repeatAt + 9)..total, no match.
    const tailLen = total - (repeatAt + 9);
    lz4EmitLitLen(blk, tailLen, 0);
    for (let i = repeatAt + 9; i < total; i++) blk.push(raw[i as usize]);
  } else {
    lz4EmitLitLen(blk, total, 0);
    for (let i: i64 = 0; i < total; i++) blk.push(raw[i as usize]);
  }
  let frame: u8[] = [0x04, 0x22, 0x4d, 0x18];
  // FLG: version=01, B.Indep=1, C.Size=1 -> 0x68; BD: 0x40 (64KB)
  frame.push(0x68 as u8);
  frame.push(0x40 as u8);
  // 8-byte LE content size
  for (let i: i64 = 0; i < 8; i++) frame.push(((total >> (8 * i)) & 255) as u8);
  // HC placeholder (1 byte)
  frame.push(0x00 as u8);
  // 4-byte LE block size (MSB=0 -> compressed)
  const bs = blk.length as i64;
  for (let i: i64 = 0; i < 4; i++) frame.push(((bs >> (8 * i)) & 255) as u8);
  for (const x of blk) frame.push(x);
  // EndMark (4 zero bytes)
  frame.push(0);
  frame.push(0);
  frame.push(0);
  frame.push(0);
  return frame;
}

// Encodes an LZ4 frame that expands 1 byte into 4096 bytes without a Content Size header.
function encodeLz4Bomb(): u8[] {
  let blk: u8[] = [];
  // 1 literal 'A', then match offset=1, matchLen = 4 + 15 + 15*255 + 251 = 4095
  blk.push(((1 << 4) | 15) as u8);
  blk.push(65 as u8);
  blk.push(1 as u8);
  blk.push(0 as u8);
  let rem: i64 = 4095 - 19;
  while (rem >= 255) {
    blk.push(255 as u8);
    rem -= 255;
  }
  blk.push(rem as u8);
  let frame: u8[] = [0x04, 0x22, 0x4d, 0x18, 0x60, 0x40, 0x00];
  const bs = blk.length as i64;
  for (let i: i64 = 0; i < 4; i++) frame.push(((bs >> (8 * i)) & 255) as u8);
  for (const x of blk) frame.push(x);
  frame.push(0);
  frame.push(0);
  frame.push(0);
  frame.push(0);
  return frame;
}

type Log = { topic: string; partition: i64; batches: u8[][]; next: i64 };
type Group = {
  id: string;
  generation: i64;
  offsets: Map<string, i64>;
  assignment: u8[];
};
type Broker = {
  logs: Log[];
  groups: Group[];
  members: i64;
  lastProducedCodec: i64;
};
type Server = { port: i64; broker: Lock<Broker> };

type ConnAuth = {
  authed: boolean;
  mechanism: string;
  scramUser: string;
  scramFirstBare: string;
  scramServerFirst: string;
  scramSalt: u8[];
  scramIterations: i64;
  scramNonce: string;
};

async function startAuthBroker(): Promise<{
  port: i64;
  server: shared<Server>;
}> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const broker: Broker = {
    logs: [],
    groups: [],
    members: 0,
    lastProducedCodec: -1,
  };
  const srv = shared<Server>({ port: port, broker: new Lock(broker) });
  spawn(accepting(listener, srv.clone()));
  return { port: port, server: srv };
}

async function accepting(
  listener: TcpListener,
  server: shared<Server>,
): Promise<void> {
  while (true) {
    try {
      const conn = await listener.accept();
      spawn(serving(conn, server.clone()));
    } catch (e) {
      return;
    }
  }
}

function logOf(b: Mut<Broker>, topic: string, partition: i64): usize {
  for (let i: usize = 0; i < b.logs.length; i++)
    if (b.logs[i].topic === topic && b.logs[i].partition === partition)
      return i;
  b.logs.push({ topic: topic, partition: partition, batches: [], next: 0 });
  return b.logs.length - 1;
}

function groupOf(b: Mut<Broker>, id: string): usize {
  for (let i: usize = 0; i < b.groups.length; i++)
    if (b.groups[i].id === id) return i;
  b.groups.push({ id: id, generation: 0, offsets: new Map(), assignment: [] });
  return b.groups.length - 1;
}

async function handleSasl(
  key: i64,
  r: Mut<In>,
  auth: Mut<ConnAuth>,
  out: Mut<u8[]>,
): Promise<i64> {
  if (key === 17) {
    const mech = r.string() ?? "";
    const supported = [
      "PLAIN",
      "SCRAM-SHA-256",
      "SCRAM-SHA-512",
      "OAUTHBEARER",
    ];
    const ok = supported.includes(mech);
    put(out, 2, ok ? 0 : 33);
    put(out, 4, supported.length as i64);
    for (const m of supported) putString(out, m);
    if (ok) auth.mechanism = mech;
    return 0;
  }
  const payload = r.bytes();
  if (auth.mechanism === "PLAIN") {
    const parts = new TextDecoder().decode(payload).split("\x00");
    if (parts.length === 3 && parts[1] === "alice" && parts[2] === "secret") {
      auth.authed = true;
      put(out, 2, 0);
      put(out, 2, -1);
      putBytes(out, []);
    } else {
      put(out, 2, 58);
      putString(out, "bad plain credentials");
      putBytes(out, []);
    }
    return 0;
  }
  if (auth.mechanism === "OAUTHBEARER") {
    const text = new TextDecoder().decode(payload);
    if (text === "n,,\x01auth=Bearer tok-valid\x01\x01") {
      auth.authed = true;
      put(out, 2, 0);
      put(out, 2, -1);
      putBytes(out, []);
    } else {
      put(out, 2, 58);
      putString(out, "invalid oauth token");
      putBytes(out, new TextEncoder().encode('{"status":"invalid_token"}'));
    }
    return 0;
  }
  if (
    auth.mechanism === "SCRAM-SHA-256" ||
    auth.mechanism === "SCRAM-SHA-512"
  ) {
    const is512 = auth.mechanism === "SCRAM-SHA-512";
    const alg: "sha256" | "sha512" = is512 ? "sha512" : "sha256";
    const digestLen: i64 = is512 ? 64 : 32;
    const msg = new TextDecoder().decode(payload);
    if (auth.scramServerFirst.length === 0) {
      if (!msg.startsWith("n,,")) {
        put(out, 2, 58);
        putString(out, "missing gs2 header");
        putBytes(out, []);
        return 0;
      }
      const bare = msg.slice(3);
      let user = "";
      let cnonce = "";
      for (const p of bare.split(",")) {
        if (p.startsWith("n=")) user = p.slice(2);
        else if (p.startsWith("r=")) cnonce = p.slice(2);
      }
      const salt = new TextEncoder().encode("0123456789abcdef");
      const snonce = cnonce + "server-nonce-42";
      const iters: i64 = 4096;
      const serverFirst =
        "r=" + snonce + ",s=" + salt.toBase64() + ",i=" + String(iters);
      auth.scramUser = user;
      auth.scramFirstBare = bare;
      auth.scramServerFirst = serverFirst;
      auth.scramSalt = salt;
      auth.scramIterations = iters;
      auth.scramNonce = snonce;
      put(out, 2, 0);
      put(out, 2, -1);
      putBytes(out, new TextEncoder().encode(serverFirst));
      return 0;
    }
    // Second SCRAM step: verify ClientProof and return ServerSignature.
    const idx = msg.lastIndexOf(",p=");
    if (idx < 0) {
      put(out, 2, 58);
      putString(out, "missing proof");
      putBytes(out, []);
      return 0;
    }
    const withoutProof = msg.slice(0, idx);
    const proofB64 = msg.slice(idx + 3);
    let proof: u8[];
    try {
      proof = u8.fromBase64(proofB64);
    } catch (e) {
      put(out, 2, 58);
      putString(out, "bad base64 proof");
      putBytes(out, []);
      return 0;
    }
    const expectedPass = "secret";
    const salted = await pbkdf2(
      expectedPass,
      auth.scramSalt.clone(),
      auth.scramIterations,
      digestLen,
      alg,
    );
    const clientKey = hmac(alg, salted.clone(), "Client Key");
    const storedKey = is512
      ? sha512(clientKey.clone())
      : sha256(clientKey.clone());
    const authMessage =
      auth.scramFirstBare + "," + auth.scramServerFirst + "," + withoutProof;
    const clientSig = hmac(alg, storedKey.clone(), authMessage);
    let recoveredKey: u8[] = [];
    for (let i: usize = 0; i < (digestLen as usize); i++)
      recoveredKey.push(proof[i] ^ clientSig[i]);
    const recoveredStored = is512 ? sha512(recoveredKey) : sha256(recoveredKey);
    let ok = recoveredStored.length === storedKey.length;
    for (let i: usize = 0; ok && i < storedKey.length; i++)
      if (recoveredStored[i] !== storedKey[i]) ok = false;
    if (!ok) {
      put(out, 2, 58);
      putString(out, "bad scram proof");
      putBytes(out, []);
      return 0;
    }
    const serverKey = hmac(alg, salted, "Server Key");
    let serverSig = hmac(alg, serverKey, authMessage);
    // For user "mitm", tamper with ServerSignature to test client-side MITM detection.
    if (auth.scramUser === "mitm") serverSig[0] = serverSig[0] ^ 0xff;
    auth.authed = true;
    put(out, 2, 0);
    put(out, 2, -1);
    putBytes(out, new TextEncoder().encode("v=" + serverSig.toBase64()));
    return 0;
  }
  put(out, 2, 34);
  putString(out, "illegal sasl state");
  putBytes(out, []);
  return 0;
}

async function serving(conn: TcpStream, server: shared<Server>): Promise<void> {
  let buffer: u8[] = [];
  let auth: ConnAuth = {
    authed: false,
    mechanism: "",
    scramUser: "",
    scramFirstBare: "",
    scramServerFirst: "",
    scramSalt: [],
    scramIterations: 0,
    scramNonce: "",
  };
  try {
    while (true) {
      while (
        buffer.length < 4 ||
        (buffer.length as i64) < 4 + new In(buffer.slice(0, 4)).int(4)
      ) {
        const got = await conn.read(65536);
        if (got.length === 0) return;
        for (const b of got) buffer.push(b);
      }
      const size = new In(buffer.slice(0, 4)).int(4);
      const rest = buffer.splice(4 + size);
      let r = new In(buffer.slice(4, 4 + size));
      buffer = rest;
      const key = r.int(2);
      r.int(2);
      const id = r.int(4);
      r.string();
      let body: u8[] = [];
      let reply: i64;
      if (key === 17 || key === 36) {
        reply = await handleSasl(key, r, auth, body);
      } else if (!auth.authed) {
        // Unauthenticated non-SASL request is rejected by closing the connection.
        return;
      } else {
        reply = server.broker.update((b) =>
          answer(b, key, r, server.port, body),
        );
      }
      if (key === 1 && reply === 0) await sleep(20);
      if (reply < 0) continue;
      let out: u8[] = [];
      put(out, 4, (body.length as i64) + 4);
      put(out, 4, id);
      for (const x of body) out.push(x);
      await conn.write(out);
    }
  } catch (e) {
    return;
  }
}

function answer(
  b: Mut<Broker>,
  key: i64,
  r: Mut<In>,
  port: i64,
  out: Mut<u8[]>,
): i64 {
  if (key === 3) {
    let topics: string[] = [];
    const n = r.int(4);
    for (let i = 0; i < n; i++) topics.push(r.string() ?? "");
    put(out, 4, 0);
    put(out, 4, 1);
    put(out, 4, 0);
    putString(out, "127.0.0.1");
    put(out, 4, port);
    put(out, 2, -1);
    put(out, 2, -1);
    put(out, 4, 0);
    put(out, 4, topics.length as i64);
    for (const t of topics) {
      put(out, 2, 0);
      putString(out, t);
      out.push(0);
      put(out, 4, 1);
      put(out, 2, 0);
      put(out, 4, 0);
      put(out, 4, 0);
      put(out, 4, 1);
      put(out, 4, 0);
      put(out, 4, 1);
      put(out, 4, 0);
    }
    return 0;
  }
  if (key === 0) {
    r.string();
    const acks = r.int(2);
    r.int(4);
    const nt = r.int(4);
    let body: u8[] = [];
    put(body, 4, nt);
    for (let i = 0; i < nt; i++) {
      const topic = r.string() ?? "";
      putString(body, topic);
      const np = r.int(4);
      put(body, 4, np);
      for (let j = 0; j < np; j++) {
        const partition = r.int(4);
        let batch = r.bytes();
        b.lastProducedCodec = new In(batch.slice(21, 23)).int(2) & 7;
        let log = logOf(b, topic, partition);
        const base = b.logs[log].next;
        const count = new In(batch.slice(57, 61)).int(4);
        let fixed: u8[] = [];
        put(fixed, 8, base);
        for (let k: usize = 0; k < 8; k++) batch[k] = fixed[k];
        b.logs[log].batches.push(batch);
        b.logs[log].next = base + count;
        put(body, 4, partition);
        put(body, 2, 0);
        put(body, 8, base);
        put(body, 8, -1);
      }
    }
    put(body, 4, 0);
    if (acks === 0) return -1;
    for (const x of body) out.push(x);
    return 0;
  }
  if (key === 10) {
    r.string();
    put(out, 4, 0);
    put(out, 2, 0);
    put(out, 2, -1);
    put(out, 4, 0);
    putString(out, "127.0.0.1");
    put(out, 4, port);
    return 0;
  }
  if (key === 11) {
    const group = groupOf(b, r.string() ?? "");
    r.int(4);
    r.int(4);
    let member = r.string() ?? "";
    r.string();
    r.int(4);
    r.string();
    const meta = r.bytes();
    if (member.length === 0) {
      b.members += 1;
      member = "m-" + String(b.members);
    }
    b.groups[group].generation += 1;
    put(out, 4, 0);
    put(out, 2, 0);
    put(out, 4, b.groups[group].generation);
    putString(out, "range");
    putString(out, member);
    putString(out, member);
    put(out, 4, 1);
    putString(out, member);
    putBytes(out, meta);
    return 0;
  }
  if (key === 14) {
    const group = groupOf(b, r.string() ?? "");
    r.int(4);
    r.string();
    const n = r.int(4);
    for (let i = 0; i < n; i++) {
      r.string();
      b.groups[group].assignment = r.bytes();
    }
    put(out, 4, 0);
    put(out, 2, 0);
    putBytes(out, b.groups[group].assignment);
    return 0;
  }
  if (key === 12) {
    put(out, 4, 0);
    put(out, 2, 0);
    return 0;
  }
  if (key === 9) {
    const group = groupOf(b, r.string() ?? "");
    const nt = r.int(4);
    put(out, 4, nt);
    for (let i = 0; i < nt; i++) {
      const topic = r.string() ?? "";
      putString(out, topic);
      const np = r.int(4);
      put(out, 4, np);
      for (let j = 0; j < np; j++) {
        const p = r.int(4);
        put(out, 4, p);
        put(out, 8, b.groups[group].offsets.get(topic + "/" + String(p)) ?? -1);
        putString(out, "");
        put(out, 2, 0);
      }
    }
    return 0;
  }
  if (key === 8) {
    const group = groupOf(b, r.string() ?? "");
    r.int(4);
    r.string();
    r.int(8);
    const nt = r.int(4);
    put(out, 4, nt);
    for (let i = 0; i < nt; i++) {
      const topic = r.string() ?? "";
      putString(out, topic);
      const np = r.int(4);
      put(out, 4, np);
      for (let j = 0; j < np; j++) {
        const p = r.int(4);
        const offset = r.int(8);
        r.string();
        b.groups[group].offsets.set(topic + "/" + String(p), offset);
        put(out, 4, p);
        put(out, 2, 0);
      }
    }
    return 0;
  }
  if (key === 2) {
    r.int(4);
    const nt = r.int(4);
    put(out, 4, nt);
    for (let i = 0; i < nt; i++) {
      const topic = r.string() ?? "";
      putString(out, topic);
      const np = r.int(4);
      put(out, 4, np);
      for (let j = 0; j < np; j++) {
        const p = r.int(4);
        const when = r.int(8);
        const log = logOf(b, topic, p);
        put(out, 4, p);
        put(out, 2, 0);
        put(out, 8, -1);
        put(out, 8, when === -2 ? 0 : b.logs[log].next);
      }
    }
    return 0;
  }
  if (key === 1) {
    r.int(4);
    r.int(4);
    r.int(4);
    r.int(4);
    r.int(1);
    const nt = r.int(4);
    let sent: i64 = 0;
    put(out, 4, 0);
    put(out, 4, nt);
    for (let i = 0; i < nt; i++) {
      const topic = r.string() ?? "";
      putString(out, topic);
      const np = r.int(4);
      put(out, 4, np);
      for (let j = 0; j < np; j++) {
        const p = r.int(4);
        const from = r.int(8);
        r.int(4);
        const log = logOf(b, topic, p);
        let records: u8[] = [];
        for (const batch of b.logs[log].batches) {
          const base = new In(batch.slice(0, 8)).int(8);
          const count = new In(batch.slice(57, 61)).int(4);
          if (base + count <= from) continue;
          for (const x of batch) records.push(x);
        }
        sent += records.length as i64;
        put(out, 4, p);
        put(out, 2, 0);
        put(out, 8, b.logs[log].next);
        put(out, 8, b.logs[log].next);
        put(out, 4, 0);
        putBytes(out, records);
      }
    }
    return sent;
  }
  return -1;
}

function text(b: Ref<u8[] | null>): string {
  return b === null ? "null" : new TextDecoder().decode(b);
}

async function readOne(
  kafka: Ref<Kafka>,
  topic: string,
  groupId: string,
  maxBytes?: i64,
): Promise<{ value: string; hdr: string }> throws
  KafkaError | IoError | AbortError | TypeError {
  let c = kafka.consumer({
    groupId: groupId,
    maxWaitTimeInMs: 50,
    maxDecompressedBytes: maxBytes,
  });
  await c.subscribe({ topics: [topic], fromBeginning: true });
  for await (const p of c.messages()) {
    return {
      value: text(p.message.value),
      hdr: p.message.headers["enc"] ?? "-",
    };
  }
  return { value: "", hdr: "-" };
}

async function main(): Promise<void> throws
  IoError | AbortError | KafkaError | TypeError {
  const { port, server } = await startAuthBroker();
  const brokerAddr = "127.0.0.1:" + String(port);

  // 1. PLAIN without TLS must be refused unless allowInsecurePlain: true.
  try {
    new Kafka({
      brokers: [brokerAddr],
      sasl: { mechanism: "plain", username: "alice", password: "secret" },
    });
    console.log("plain without tls: UNEXPECTEDLY ALLOWED");
  } catch (e) {
    console.log("plain without tls: refused");
  }

  // 2. PLAIN with wrong password rejected by broker.
  const badPlain = new Kafka({
    brokers: [brokerAddr],
    sasl: {
      mechanism: "plain",
      username: "alice",
      password: "wrong",
      allowInsecurePlain: true,
    },
  });
  try {
    const bp = badPlain.producer();
    await bp.connect();
  } catch (e) {
    if (e instanceof KafkaError) console.log("plain bad pass:", e.type, e.code);
  }

  // 3. PLAIN with allowInsecurePlain: true succeeds.
  const plainKafka = new Kafka({
    brokers: [brokerAddr],
    sasl: {
      mechanism: "plain",
      username: "alice",
      password: "secret",
      allowInsecurePlain: true,
    },
  });
  const pp = plainKafka.producer();
  await pp.send({ topic: "t-plain", messages: [{ value: "plain-msg" }] });
  const gotPlain = await readOne(plainKafka, "t-plain", "g-plain");
  console.log("plain ok:", gotPlain.value);

  // 4. SCRAM-SHA-256 full handshake + produce/fetch.
  const scram256 = new Kafka({
    brokers: [brokerAddr],
    sasl: {
      mechanism: "scram-sha-256",
      username: "alice",
      password: "secret",
    },
  });
  const p256 = scram256.producer();
  await p256.send({ topic: "t-s256", messages: [{ value: "s256-msg" }] });
  const got256 = await readOne(scram256, "t-s256", "g-s256");
  console.log("scram256 ok:", got256.value);

  // 5. SCRAM-SHA-256 MITM (bad ServerSignature) rejected.
  const mitm = new Kafka({
    brokers: [brokerAddr],
    sasl: {
      mechanism: "scram-sha-256",
      username: "mitm",
      password: "secret",
    },
  });
  try {
    const mp = mitm.producer();
    await mp.connect();
  } catch (e) {
    if (e instanceof KafkaError) console.log("scram256 mitm: rejected", e.code);
  }

  // 6. SCRAM-SHA-512 full handshake + produce/fetch.
  const scram512 = new Kafka({
    brokers: [brokerAddr],
    sasl: {
      mechanism: "scram-sha-512",
      username: "alice",
      password: "secret",
    },
  });
  const p512 = scram512.producer();
  await p512.send({ topic: "t-s512", messages: [{ value: "s512-msg" }] });
  const got512 = await readOne(scram512, "t-s512", "g-s512");
  console.log("scram512 ok:", got512.value);

  // 7. OAUTHBEARER with async tokenProvider callback.
  const calls = shared<{ lock: Lock<{ n: i64 }> }>({
    lock: new Lock<{ n: i64 }>({ n: 0 }),
  });
  const callsForProvider = calls.clone();
  const validToken: () => Promise<string> = async (): Promise<string> => {
    callsForProvider.lock.update((c) => {
      c.n += 1;
    });
    return "tok-valid";
  };
  const oauthKafka = new Kafka({
    brokers: [brokerAddr],
    sasl: {
      mechanism: "oauthbearer",
      tokenProvider: validToken,
    },
  });
  const op = oauthKafka.producer();
  await op.send({ topic: "t-oauth", messages: [{ value: "oauth-msg" }] });
  const gotOauth = await readOne(oauthKafka, "t-oauth", "g-oauth");
  const nCalls = calls.lock.update((c) => c.n);
  console.log("oauth ok:", gotOauth.value, "calls=" + String(nCalls));

  // 8. OAUTHBEARER bad token rejected.
  const expiredToken: () => Promise<string> = async (): Promise<string> =>
    "tok-expired";
  const badOauth = new Kafka({
    brokers: [brokerAddr],
    sasl: {
      mechanism: "oauthbearer",
      tokenProvider: expiredToken,
    },
  });
  try {
    const bop = badOauth.producer();
    await bop.connect();
  } catch (e) {
    if (e instanceof KafkaError) console.log("oauth bad: rejected", e.code);
  }

  // 9. Gzip produce + fetch round-trip.
  const gzipHeaders: Record<string, string> = { enc: "yes" };
  const gp = scram256.producer();
  await gp.send({
    topic: "t-gzip",
    compression: "gzip",
    messages: [
      {
        value: "gzip-hello-world-gzip-hello-world",
        headers: gzipHeaders,
      },
    ],
  });
  const producedCodec = server.broker.update((b) => b.lastProducedCodec);
  const gotGzip = await readOne(scram256, "t-gzip", "g-gzip");
  console.log(
    "gzip roundtrip:",
    "codec=" + String(producedCodec),
    "v=" + gotGzip.value,
    "hdr=" + gotGzip.hdr,
  );

  // 10. Snappy fetch decompression (xerial framing with literal + copy).
  const snappyRec = makeRecord("snappy-repeated-repeated-repeated!");
  const snappyBatch = makeCompressedBatch(0, 2, encodeXerialSnappy(snappyRec));
  server.broker.update((b) => {
    const log = logOf(b, "t-snappy", 0);
    b.logs[log].batches.push(snappyBatch.clone());
    b.logs[log].next = 1;
  });
  const gotSnappy = await readOne(scram256, "t-snappy", "g-snappy");
  console.log("snappy fetch:", gotSnappy.value);

  // 11. LZ4 fetch decompression (LZ4 frame with literal + back-reference match).
  const lz4Rec = makeRecord("lz4-repeated-repeated-repeated!");
  const lz4Batch = makeCompressedBatch(0, 3, encodeLz4Frame(lz4Rec));
  server.broker.update((b) => {
    const log = logOf(b, "t-lz4", 0);
    b.logs[log].batches.push(lz4Batch.clone());
    b.logs[log].next = 1;
  });
  const gotLz4 = await readOne(scram256, "t-lz4", "g-lz4");
  console.log("lz4 fetch:", gotLz4.value);

  // 12. Zstd fetch decompression.
  const zstdRec = makeRecord("zstd-hello-world-zstd-hello-world");
  let zstdPayload: u8[];
  try {
    zstdPayload = await zstdCompress(zstdRec);
  } catch (e) {
    throw new KafkaError("zstd compress failed in test", 2);
  }
  const zstdBatch = makeCompressedBatch(0, 4, zstdPayload);
  server.broker.update((b) => {
    const log = logOf(b, "t-zstd", 0);
    b.logs[log].batches.push(zstdBatch.clone());
    b.logs[log].next = 1;
  });
  const gotZstd = await readOne(scram256, "t-zstd", "g-zstd");
  console.log("zstd fetch:", gotZstd.value);

  // 13. Decompression bomb rejection across all 4 codecs with maxDecompressedBytes: 64.
  const bigStr = "A".repeat(4096);
  const bigRec = makeRecord(bigStr);
  let gzipBombPayload: u8[];
  let zstdBombPayload: u8[];
  try {
    gzipBombPayload = await gzip(bigRec.clone());
    zstdBombPayload = await zstdCompress(bigRec.clone());
  } catch (e) {
    throw new KafkaError("compress bomb failed in test", 2);
  }
  const gzipBomb = makeCompressedBatch(0, 1, gzipBombPayload);
  const snappyBomb = makeCompressedBatch(0, 2, encodeSnappyBomb());
  const lz4Bomb = makeCompressedBatch(0, 3, encodeLz4Bomb());
  const zstdBomb = makeCompressedBatch(0, 4, zstdBombPayload);
  server.broker.update((b) => {
    const l1 = logOf(b, "bomb-gzip", 0);
    b.logs[l1].batches.push(gzipBomb.clone());
    b.logs[l1].next = 1;
    const l2 = logOf(b, "bomb-snappy", 0);
    b.logs[l2].batches.push(snappyBomb.clone());
    b.logs[l2].next = 1;
    const l3 = logOf(b, "bomb-lz4", 0);
    b.logs[l3].batches.push(lz4Bomb.clone());
    b.logs[l3].next = 1;
    const l4 = logOf(b, "bomb-zstd", 0);
    b.logs[l4].batches.push(zstdBomb.clone());
    b.logs[l4].next = 1;
  });
  for (const name of ["gzip", "snappy", "lz4", "zstd"]) {
    try {
      await readOne(scram256, "bomb-" + name, "g-bomb-" + name, 64);
      console.log("bomb " + name + ": UNEXPECTEDLY ALLOWED");
    } catch (e) {
      if (e instanceof KafkaError && e.message.includes("maxDecompressedBytes"))
        console.log("bomb " + name + ": rejected");
      else console.log("bomb " + name + ": wrong error " + e.message);
    }
  }

  // 14. SASL PLAIN and SCRAM reject NUL bytes in username or password.
  try {
    new Kafka({
      brokers: [brokerAddr],
      sasl: {
        mechanism: "plain",
        username: "al\x00ice",
        password: "secret",
        allowInsecurePlain: true,
      },
    });
    console.log("plain nul: UNEXPECTEDLY ALLOWED");
  } catch (e) {
    console.log("plain nul: rejected");
  }
  try {
    new Kafka({
      brokers: [brokerAddr],
      sasl: {
        mechanism: "scram-sha-256",
        username: "alice",
        password: "sec\x00ret",
      },
    });
    console.log("scram nul: UNEXPECTEDLY ALLOWED");
  } catch (e) {
    console.log("scram nul: rejected");
  }

  // 15. Consumer rejects non-positive maxDecompressedBytes.
  try {
    scram256.consumer({ groupId: "g-bad-limit", maxDecompressedBytes: 0 });
    console.log("consumer limit: UNEXPECTEDLY ALLOWED");
  } catch (e) {
    console.log("consumer limit: rejected");
  }

  // 16. LZ4 multi-frame overflow guard: frame 1 produces 1 byte, frame 2 declares i64::MAX.
  let lz4Overflow: u8[] = encodeLz4Frame([65 as u8]);
  // Frame 2: magic + FLG(0x68: C.Size) + BD(0x40) + 8-byte LE i64::MAX + HC(0) + EndMark
  const f2: u8[] = [
    0x04, 0x22, 0x4d, 0x18, 0x68, 0x40, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
    0xff, 0x7f, 0x00, 0x00, 0x00, 0x00, 0x00,
  ];
  for (const b of f2) lz4Overflow.push(b);
  const lz4OverflowBatch = makeCompressedBatch(0, 3, lz4Overflow);
  server.broker.update((b) => {
    const log = logOf(b, "bomb-lz4-overflow", 0);
    b.logs[log].batches.push(lz4OverflowBatch.clone());
    b.logs[log].next = 1;
  });
  try {
    await readOne(scram256, "bomb-lz4-overflow", "g-bomb-overflow", 64);
    console.log("lz4 overflow: UNEXPECTEDLY ALLOWED");
  } catch (e) {
    if (e instanceof KafkaError && e.message.includes("maxDecompressedBytes"))
      console.log("lz4 overflow: rejected");
    else console.log("lz4 overflow: wrong error " + e.message);
  }
}
