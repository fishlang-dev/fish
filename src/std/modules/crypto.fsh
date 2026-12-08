
declare function fsh_rt_random_fill(at: MutPtr<u8>, count: usize): void;

// Fills the array in place and gives it back. Web Crypto fills at most 65536 bytes a call.
export function getRandomValues(array: Mut<u8[]>): Mut<u8[]> {
  const n = array.length;
  assert(n <= 65536, "QuotaExceededError: getRandomValues fills at most 65536 bytes a call, not " + String(n) + "; fill a larger array in pieces");
  if (n > 0) unsafe { fsh_rt_random_fill(mutPtrOf(array[0]), n) };
  return array;
}

export function randomBytes(size: i64): Buffer {
  assert(size >= 0, "randomBytes takes a size of 0 or more, not " + String(size));
  let out: u8[] = new Array(size).fill(0 as u8);
  if (size > 0) unsafe { fsh_rt_random_fill(mutPtrOf(out[0]), size as usize) };
  return out;
}

// A version 4 UUID, RFC 9562's: 122 random bits, then the version and variant in lowercase hex.
export function randomUUID(): string {
  let b = randomBytes(16);
  b[6] = (b[6] & 0x0F) | 0x40;
  b[8] = (b[8] & 0x3F) | 0x80;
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

declare function fsh_rt_sha(which: i64, data: Ptr<u8>, length: i64, out: MutPtr<u8>): void;

// SHA-1 when which is 1, SHA-256 when it's 256.
function shaOf(which: i64, data: Ref<u8[]>): u8[] {
  let out: u8[] = new Array(which === 1 ? 20 : 32).fill(0 as u8);
  if (data.length > 0) {
    unsafe { fsh_rt_sha(which, ptrOf(data[0]), data.length as i64, mutPtrOf(out[0])) };
  } else {
    // A pointer is taken to an element, so empty input is one byte of length 0.
    const none: u8[] = [0 as u8];
    unsafe { fsh_rt_sha(which, ptrOf(none[0]), 0, mutPtrOf(out[0])) };
  }
  return out;
}

function bytesOf(data: string | u8[]): u8[] {
  return typeof data === "string" ? new TextEncoder().encode(data) : data;
}

// A string is hashed as its UTF-8 bytes.
export function sha1(data: string | u8[]): u8[] {
  return shaOf(1, bytesOf(data));
}

export function sha256(data: string | u8[]): u8[] {
  return shaOf(256, bytesOf(data));
}

// RFC 2104's HMAC over either hash, both of which take 64-byte blocks.
export function hmac(algorithm: "sha1" | "sha256", key: string | u8[], data: string | u8[]): u8[] {
  const which: i64 = algorithm === "sha1" ? 1 : 256;
  const k = hmacKey(which, bytesOf(key));
  let state = hmacStart(which, k);
  shaFeed(state, bytesOf(data));
  return hmacEnd(which, k, state);
}

declare function fsh_rt_sha_start(which: i64, state: MutPtr<u8>): void;
declare function fsh_rt_sha_feed(state: MutPtr<u8>, data: Ptr<u8>, length: i64): void;
declare function fsh_rt_sha_end(state: Ptr<u8>, out: MutPtr<u8>): void;

// A hash taken in pieces, its state the runtime's 112 bytes, so input is hashed as it comes and
// never held.
function shaStart(which: i64): u8[] {
  let state: u8[] = new Array(112).fill(0 as u8);
  unsafe { fsh_rt_sha_start(which, mutPtrOf(state[0])) };
  return state;
}

function shaFeed(state: Mut<u8[]>, data: Ref<u8[]>): void {
  if (data.length > 0) unsafe { fsh_rt_sha_feed(mutPtrOf(state[0]), ptrOf(data[0]), data.length as i64) };
}

// The digest of what was fed so far, leaving the state as it was.
function shaEnd(which: i64, state: Ref<u8[]>): u8[] {
  let out: u8[] = new Array(which === 1 ? 20 : 32).fill(0 as u8);
  unsafe { fsh_rt_sha_end(ptrOf(state[0]), mutPtrOf(out[0])) };
  return out;
}

// The key padded to the hashes' 64-byte block, hashed first when it is longer.
function hmacKey(which: i64, key: u8[]): u8[] {
  let k = key.length > 64 ? shaOf(which, key) : key;
  while (k.length < 64) k.push(0);
  return k;
}

// The inner hash, fed the key xor ipad, ready for the message.
function hmacStart(which: i64, k: Ref<u8[]>): u8[] {
  let pad = k.clone();
  for (let i: usize = 0; i < 64; i++) pad[i] = pad[i] ^ 0x36;
  let state = shaStart(which);
  shaFeed(state, pad);
  return state;
}

// The outer hash, of the key xor opad and then the inner hash's digest.
function hmacEnd(which: i64, k: Ref<u8[]>, inner: Ref<u8[]>): u8[] {
  let pad = k.clone();
  for (let i: usize = 0; i < 64; i++) pad[i] = pad[i] ^ 0x5C;
  let state = shaStart(which);
  shaFeed(state, pad);
  shaFeed(state, shaEnd(which, inner));
  return shaEnd(which, state);
}

// Node's one-shot crypto.hash, in the text encodings it gives; base64url is unpadded.
export function hash(algorithm: "sha1" | "sha256", data: string | u8[], encoding: "hex" | "base64" | "base64url" = "hex"): string {
  return encoded(shaOf(algorithm === "sha1" ? 1 : 256, bytesOf(data)), encoding);
}

function encoded(digest: Ref<u8[]>, encoding: "hex" | "base64" | "base64url"): string {
  if (encoding === "hex") return digest.toHex();
  return encoding === "base64" ? digest.toBase64() : digest.toBase64({ alphabet: "base64url", omitPadding: true });
}

// Node's createHash and createHmac: input taken in pieces, as update(a).update(b), each hashed as
// it comes, then digest gives the raw bytes, or text in one of hash's encodings.
export class Hash {
  #which: i64;
  // The padded key of an HMAC.
  #key: u8[] | null;
  #state: u8[];

  constructor(which: i64, key: u8[] | null, state: u8[]) {
    this.#which = which;
    this.#key = key;
    this.#state = state;
  }

  update(this: Mut<this>, data: string | u8[]): Mut<this> {
    shaFeed(this.#state, bytesOf(data));
    return this;
  }

  digest(): Buffer;
  digest(encoding: "hex" | "base64" | "base64url"): string;
  digest(encoding?: "hex" | "base64" | "base64url"): Buffer | string {
    const key: Ref<u8[] | null> = this.#key;
    const bytes = key !== null ? hmacEnd(this.#which, key, this.#state) : shaEnd(this.#which, this.#state);
    const e = encoding;
    if (e === null) return bytes;
    return encoded(bytes, e);
  }

  // A hash fed what this one has been, going on apart from it, as Node's hash.copy() does. An
  // HMAC's copy keeps its key.
  copy(): Hash {
    return new Hash(this.#which, this.#key.clone(), this.#state.clone());
  }
}

export function createHash(algorithm: "sha1" | "sha256"): Hash {
  const which: i64 = algorithm === "sha1" ? 1 : 256;
  return new Hash(which, null, shaStart(which));
}

export function createHmac(algorithm: "sha1" | "sha256", key: string | u8[]): Hash {
  const which: i64 = algorithm === "sha1" ? 1 : 256;
  const padded = hmacKey(which, bytesOf(key));
  const state = hmacStart(which, padded);
  return new Hash(which, padded, state);
}

// Node's timingSafeEqual: whether two byte arrays of the same length are equal, taking the same
// time wherever they differ, so comparing a secret leaks nothing of it. Different lengths panic,
// as Node throws a RangeError.
export function timingSafeEqual(a: Ref<u8[]>, b: Ref<u8[]>): boolean {
  assert(a.length === b.length, "RangeError: timingSafeEqual takes arrays of the same length, not " + String(a.length) + " and " + String(b.length));
  let diff: u8 = 0;
  for (let i: usize = 0; i < a.length; i++) diff = diff | (a[i] ^ b[i]);
  return diff === 0;
}
