declare function fsh_rt_random_fill(at: MutPtr<u8>, count: usize): void;

// Fills the array in place and gives it back. Web Crypto fills at most 65536 bytes a call.
export function getRandomValues(array: Mut<u8[]>): Mut<u8[]> {
  const n = array.length;
  assert(
    n <= 65536,
    "QuotaExceededError: getRandomValues fills at most 65536 bytes a call, not " +
      String(n) +
      "; fill a larger array in pieces",
  );
  if (n > 0)
    unsafe {
      fsh_rt_random_fill(mutPtrOf(array[0]), n);
    }
  return array;
}

export function randomBytes(size: i64): Buffer {
  assert(
    size >= 0,
    "randomBytes takes a size of 0 or more, not " + String(size),
  );
  let out: u8[] = new Array(size).fill(0 as u8);
  if (size > 0)
    unsafe {
      fsh_rt_random_fill(mutPtrOf(out[0]), size as usize);
    }
  return out;
}

// Node's randomInt: an integer in [min, max), or [0, max) given one bound, each equally likely.
// As in Node, the bounds are safe integers less than 2^48 apart, and 48-bit draws past the last
// whole multiple of the range are drawn again, so no value is favoured.
export function randomInt(min: i64, max?: i64): i64 {
  const lo = max === undefined ? 0 : min;
  const hi = max ?? min;
  const safe = 9007199254740991;
  assert(
    lo >= -safe && lo <= safe && hi >= -safe && hi <= safe,
    "RangeError: randomInt takes safe integers, not " +
      String(lo) +
      " and " +
      String(hi),
  );
  assert(
    hi > lo,
    "RangeError: randomInt's max must be greater than its min, not " +
      String(hi) +
      " with min " +
      String(lo),
  );
  const range = hi - lo;
  const whole = 281474976710656;
  assert(
    range < whole,
    "RangeError: randomInt's max - min must be less than 2^48, not " +
      String(range),
  );
  const limit = whole - (whole % range);
  let bytes: u8[] = [0, 0, 0, 0, 0, 0];
  let x = limit;
  while (x >= limit) {
    unsafe {
      fsh_rt_random_fill(mutPtrOf(bytes[0]), 6);
    }
    x = 0;
    for (const b of bytes) x = (x << 8) | (b as i64);
  }
  return lo + (x % range);
}

// A version 4 UUID, RFC 9562's: 122 random bits, then the version and variant in lowercase hex.
export function randomUUID(): string {
  let b = randomBytes(16);
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  return uuidText(b);
}

// The last version 7 UUID's millisecond and its 74 bits after the version and variant, rand_a's
// 12 then rand_b's 62, shared by every thread.
type V7Last = { ms: i64; a: i64; b: i64 };
const v7Last = new Lock<V7Last>({ ms: -1, a: 0, b: 0 });

// A version 7 UUID, RFC 9562's: the Unix time in milliseconds, then 74 random bits. Within one
// millisecond, or when the clock goes back, the random bits are the last UUID's plus one (the
// RFC's monotonic random), so UUIDs sort in the order they were made, on any thread.
export function randomUUIDv7(): string {
  const fresh = randomBytes(10);
  const now = Date.now();
  const t = v7Last.update((last): V7Last => {
    if (now > last.ms) {
      last.ms = now;
      last.a = ((fresh[0] as i64) << 4) | ((fresh[1] as i64) >> 4);
      last.b = (fresh[2] & 0x3f) as i64;
      for (let i: usize = 3; i < 10; i++)
        last.b = (last.b << 8) | (fresh[i] as i64);
    } else if (last.b < 0x3fffffffffffffff) {
      last.b += 1;
    } else {
      // 2^74 in one millisecond: carry into rand_a, then into the next millisecond.
      last.b = 0;
      if (last.a < 0xfff) last.a += 1;
      else {
        last.a = 0;
        last.ms += 1;
      }
    }
    return { ms: last.ms, a: last.a, b: last.b };
  });
  let b: u8[] = new Array(16).fill(0 as u8);
  for (let i: usize = 0; i < 6; i++)
    b[i] = ((t.ms >> ((40 - 8 * i) as i64)) & 255) as u8;
  b[6] = (0x70 | (t.a >> 8)) as u8;
  b[7] = (t.a & 255) as u8;
  b[8] = (0x80 | (t.b >> 56)) as u8;
  for (let i: usize = 9; i < 16; i++)
    b[i] = ((t.b >> ((8 * (15 - i)) as i64)) & 255) as u8;
  return uuidText(b);
}

// Sixteen bytes as a UUID's text: lowercase hex, dashes after the 4th, 6th, 8th and 10th byte.
function uuidText(b: Ref<u8[]>): string {
  const digits = new TextEncoder().encode("0123456789abcdef");
  let out: u8[] = [];
  out.reserve(36);
  for (let i: usize = 0; i < 16; i++) {
    if (i === 4 || i === 6 || i === 8 || i === 10) out.push(45);
    out.push(digits[(b[i] >> 4) as usize]);
    out.push(digits[(b[i] & 15) as usize]);
  }
  return new TextDecoder().decode(out);
}

declare function fsh_rt_sha(
  which: i64,
  data: Ptr<u8>,
  length: i64,
  out: MutPtr<u8>,
): void;

// The hashes by Node's names; which is 1, 256, 384 or 512.
export type HashAlgorithm = "sha1" | "sha256" | "sha384" | "sha512";

function whichOf(algorithm: HashAlgorithm): i64 {
  return algorithm === "sha1"
    ? 1
    : algorithm === "sha256"
      ? 256
      : algorithm === "sha384"
        ? 384
        : 512;
}

function digestSize(which: i64): i64 {
  return which === 1 ? 20 : which / 8;
}

// HMAC pads the key to the hash's block.
function blockSize(which: i64): usize {
  return which >= 384 ? 128 : 64;
}

function shaOf(which: i64, data: Ref<u8[]>): u8[] {
  let out: u8[] = new Array(digestSize(which)).fill(0 as u8);
  if (data.length > 0) {
    unsafe {
      fsh_rt_sha(which, ptrOf(data[0]), data.length as i64, mutPtrOf(out[0]));
    }
  } else {
    // A pointer is taken to an element, so empty input is one byte of length 0.
    const none: u8[] = [0 as u8];
    unsafe {
      fsh_rt_sha(which, ptrOf(none[0]), 0, mutPtrOf(out[0]));
    }
  }
  return out;
}

export type CryptoEncoding =
  | "utf8"
  | "utf-8"
  | "ascii"
  | "latin1"
  | "binary"
  | "hex"
  | "base64"
  | "base64url";

function cryptoHexDigit(c: i64): i64 {
  if (c >= 48 && c <= 57) return c - 48;
  if (c >= 97 && c <= 102) return c - 87;
  if (c >= 65 && c <= 70) return c - 55;
  return -1;
}

function cryptoBase64Value(c: i64): i64 {
  if (c >= 65 && c <= 90) return c - 65;
  if (c >= 97 && c <= 122) return c - 71;
  if (c >= 48 && c <= 57) return c + 4;
  if (c === 43 || c === 45) return 62;
  if (c === 47 || c === 95) return 63;
  return -1;
}

export function __decodeText(s: string, encoding: CryptoEncoding): u8[] {
  if (encoding === "utf8" || encoding === "utf-8")
    return new TextEncoder().encode(s);
  let out: u8[] = [];
  if (encoding === "latin1" || encoding === "binary" || encoding === "ascii") {
    out.reserve(s.length as i64);
    for (let i: usize = 0; i < s.length; i++)
      out.push((s.charCodeAt(i) & 255) as u8);
    return out;
  }
  const text = new TextEncoder().encode(s);
  if (encoding === "hex") {
    let i: usize = 0;
    while (i + 1 < text.length) {
      const high = cryptoHexDigit(text[i] as i64);
      const low = cryptoHexDigit(text[i + 1] as i64);
      if (high < 0 || low < 0) break;
      out.push((high * 16 + low) as u8);
      i += 2;
    }
    return out;
  }
  let bits = 0;
  let count = 0;
  for (const c of text) {
    if (c === 61) break;
    const v = cryptoBase64Value(c as i64);
    if (v < 0) continue;
    bits = (bits << 6) | v;
    count++;
    if (count === 4) {
      out.push(((bits >> 16) & 255) as u8);
      out.push(((bits >> 8) & 255) as u8);
      out.push((bits & 255) as u8);
      bits = 0;
      count = 0;
    }
  }
  if (count > 1) {
    const shifted = bits << ((4 - count) * 6);
    out.push(((shifted >> 16) & 255) as u8);
    if (count > 2) out.push(((shifted >> 8) & 255) as u8);
  }
  return out;
}

export function __encodeBytes(
  bytes: Ref<u8[]>,
  encoding: CryptoEncoding,
): string {
  if (encoding === "hex") return bytes.toHex();
  if (encoding === "base64") return bytes.toBase64();
  if (encoding === "base64url")
    return bytes.toBase64({ alphabet: "base64url", omitPadding: true });
  if (encoding === "utf8" || encoding === "utf-8")
    return new TextDecoder().decode(bytes);
  let out: u8[] = [];
  out.reserve(bytes.length as i64);
  for (const b of bytes) {
    const c = encoding === "ascii" ? b & 127 : b;
    if (c < 128) out.push(c);
    else {
      out.push(192 | (c >> 6));
      out.push(128 | (c & 63));
    }
  }
  return new TextDecoder().decode(out);
}

export function __bytesOf(
  data: string | u8[],
  encoding?: CryptoEncoding,
): u8[] {
  if (typeof data !== "string") return data;
  const enc = encoding;
  if (enc === null) return new TextEncoder().encode(data);
  return __decodeText(data, enc);
}

// Symmetric secret key returned by createSecretKey and accepted by HMAC and AEAD ciphers.
export class SecretKeyObject {
  readonly type: "secret" = "secret";
  readonly symmetricKeySize: i64;
  #bytes: u8[];

  constructor(bytes: u8[]) {
    this.symmetricKeySize = bytes.length as i64;
    this.#bytes = bytes;
  }

  export(): Buffer;
  export(options: { format: "buffer" }): Buffer;
  export(options: { format: "jwk" }): { kty: string; k: string };
  export(
    options?: { format: "buffer" | "jwk" },
  ): Buffer | { kty: string; k: string } {
    const opts = options;
    if (opts !== null && opts.format === "jwk") {
      return {
        kty: "oct",
        k: this.#bytes.toBase64({ alphabet: "base64url", omitPadding: true }),
      };
    }
    return this.#bytes.clone();
  }

  clone(): SecretKeyObject {
    return new SecretKeyObject(this.#bytes.clone());
  }

  __bytes(): u8[] {
    return this.#bytes.clone();
  }
}

export function createSecretKey(
  key: string | u8[],
  encoding?: CryptoEncoding,
): SecretKeyObject {
  return new SecretKeyObject(__bytesOf(key, encoding));
}

export function __keyBytesOf(key: string | u8[] | SecretKeyObject): u8[] {
  if (key instanceof SecretKeyObject) return key.__bytes();
  return __bytesOf(key);
}

// A string is hashed as its UTF-8 bytes.
export function sha1(data: string | u8[]): u8[] {
  return shaOf(1, __bytesOf(data));
}

export function sha256(data: string | u8[]): u8[] {
  return shaOf(256, __bytesOf(data));
}

export function sha384(data: string | u8[]): u8[] {
  return shaOf(384, __bytesOf(data));
}

export function sha512(data: string | u8[]): u8[] {
  return shaOf(512, __bytesOf(data));
}

// RFC 2104's HMAC over any of the hashes.
export function hmac(
  algorithm: HashAlgorithm,
  key: string | u8[] | SecretKeyObject,
  data: string | u8[],
): u8[] {
  const which = whichOf(algorithm);
  const k = hmacKey(which, __keyBytesOf(key));
  let state = hmacStart(which, k);
  shaFeed(state, __bytesOf(data));
  return hmacEnd(which, k, state);
}

declare function fsh_rt_sha_start(which: i64, state: MutPtr<u8>): void;
declare function fsh_rt_sha_feed(
  state: MutPtr<u8>,
  data: Ptr<u8>,
  length: i64,
): void;
declare function fsh_rt_sha_end(state: Ptr<u8>, out: MutPtr<u8>): void;

// A hash taken in pieces, its state the runtime's 208 bytes, so input is hashed as it comes and
// never held.
function shaStart(which: i64): u8[] {
  let state: u8[] = new Array(208).fill(0 as u8);
  unsafe {
    fsh_rt_sha_start(which, mutPtrOf(state[0]));
  }
  return state;
}

function shaFeed(state: Mut<u8[]>, data: Ref<u8[]>): void {
  if (data.length > 0)
    unsafe {
      fsh_rt_sha_feed(mutPtrOf(state[0]), ptrOf(data[0]), data.length as i64);
    }
}

// The digest of what was fed so far, leaving the state as it was.
function shaEnd(which: i64, state: Ref<u8[]>): u8[] {
  let out: u8[] = new Array(digestSize(which)).fill(0 as u8);
  unsafe {
    fsh_rt_sha_end(ptrOf(state[0]), mutPtrOf(out[0]));
  }
  return out;
}

// The key padded to the hash's block, hashed first when it is longer.
function hmacKey(which: i64, key: u8[]): u8[] {
  const size = blockSize(which);
  let k = key.length > size ? shaOf(which, key) : key;
  while (k.length < size) k.push(0);
  return k;
}

// The inner hash, fed the key xor ipad, ready for the message.
function hmacStart(which: i64, k: Ref<u8[]>): u8[] {
  let pad = k.clone();
  for (let i: usize = 0; i < pad.length; i++) pad[i] = pad[i] ^ 0x36;
  let state = shaStart(which);
  shaFeed(state, pad);
  return state;
}

// The outer hash, of the key xor opad and then the inner hash's digest.
function hmacEnd(which: i64, k: Ref<u8[]>, inner: Ref<u8[]>): u8[] {
  let pad = k.clone();
  for (let i: usize = 0; i < pad.length; i++) pad[i] = pad[i] ^ 0x5c;
  let state = shaStart(which);
  shaFeed(state, pad);
  shaFeed(state, shaEnd(which, inner));
  return shaEnd(which, state);
}

// Node's one-shot crypto.hash, in the text encodings it gives; base64url is unpadded.
export function hash(
  algorithm: HashAlgorithm,
  data: string | u8[],
  encoding: CryptoEncoding = "hex",
): string {
  return __encodeBytes(shaOf(whichOf(algorithm), __bytesOf(data)), encoding);
}

// Node's createHash and createHmac: input taken in pieces, as update(a).update(b), each hashed as
// it comes, then digest gives the raw bytes, or text in one of CryptoEncoding's encodings.
export class Hash {
  #which: i64;
  // The padded key of an HMAC.
  #key: u8[] | null;
  #state: u8[];
  #defaultEncoding: CryptoEncoding | null;

  // Makes the state itself, since C reads and writes it as one the runtime made.
  constructor(
    algorithm: HashAlgorithm,
    key?: string | u8[] | SecretKeyObject,
  ) {
    const which = whichOf(algorithm);
    this.#which = which;
    const padded: u8[] | null =
      key === undefined ? null : hmacKey(which, __keyBytesOf(key));
    this.#state = padded === null ? shaStart(which) : hmacStart(which, padded);
    this.#key = padded;
    this.#defaultEncoding = null;
  }

  __setDefaultEncoding(this: Mut<this>, encoding: CryptoEncoding): void {
    this.#defaultEncoding = encoding;
  }

  update(
    this: Mut<this>,
    data: string | u8[],
    inputEncoding?: CryptoEncoding,
  ): Mut<this> {
    const enc = inputEncoding;
    const effective = enc !== null ? enc : this.#defaultEncoding;
    const bytes =
      effective !== null ? __bytesOf(data, effective) : __bytesOf(data);
    shaFeed(this.#state, bytes);
    return this;
  }

  digest(): Buffer;
  digest(encoding: CryptoEncoding): string;
  digest(encoding?: CryptoEncoding): Buffer | string {
    const key: Ref<u8[] | null> = this.#key;
    const bytes =
      key !== null
        ? hmacEnd(this.#which, key, this.#state)
        : shaEnd(this.#which, this.#state);
    const e = encoding;
    if (e === null) return bytes;
    return __encodeBytes(bytes, e);
  }

  // A hash fed what this one has been, going on apart from it, as Node's hash.copy() does. An
  // HMAC's copy keeps its key.
  copy(): Hash {
    let c = new Hash("sha1");
    c.#which = this.#which;
    c.#key = this.#key.clone();
    c.#state = this.#state.clone();
    c.#defaultEncoding = this.#defaultEncoding;
    return c;
  }
}

export class Hmac extends Hash {
  constructor(
    algorithm: HashAlgorithm,
    key: string | u8[] | SecretKeyObject,
  ) {
    super(algorithm, __keyBytesOf(key));
  }
}

export function createHash(
  algorithm: HashAlgorithm,
  options?: { encoding?: CryptoEncoding; defaultEncoding?: CryptoEncoding },
): Hash {
  let h = new Hash(algorithm);
  const enc = options?.defaultEncoding ?? options?.encoding;
  if (enc !== undefined) h.__setDefaultEncoding(enc);
  return h;
}

export function createHmac(
  algorithm: HashAlgorithm,
  key: string | u8[] | SecretKeyObject,
  options?: { encoding?: CryptoEncoding; defaultEncoding?: CryptoEncoding },
): Hmac {
  let h = new Hmac(algorithm, key);
  const enc = options?.defaultEncoding ?? options?.encoding;
  if (enc !== undefined) h.__setDefaultEncoding(enc);
  return h;
}

// Node's timingSafeEqual: whether two byte arrays of the same length are equal, taking the same
// time wherever they differ, so comparing a secret leaks nothing of it. Different lengths panic,
// as Node throws a RangeError.
export function timingSafeEqual(a: Ref<u8[]>, b: Ref<u8[]>): boolean {
  assert(
    a.length === b.length,
    "RangeError: timingSafeEqual takes arrays of the same length, not " +
      String(a.length) +
      " and " +
      String(b.length),
  );
  let diff: u8 = 0;
  for (let i: usize = 0; i < a.length; i++) diff = diff | (a[i] ^ b[i]);
  return diff === 0;
}
