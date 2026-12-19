declare function fsh_rt_crypto_aead(
  which: i64,
  seal: i64,
  key: Ptr<u8>,
  nonce: Ptr<u8>,
  aad: Ptr<u8>,
  aadLength: i64,
  data: Ptr<u8>,
  length: i64,
  out: MutPtr<u8>,
): i64;
declare function fsh_rt_crypto_missing(): Ptr<u8>;

export type AeadAlgorithm = "aes-256-gcm" | "chacha20-poly1305";

// What decrypt throws when the sealed bytes weren't made by encrypt with this key, algorithm and
// associated data, or were changed since.
export class DecryptError {
  name: string = "DecryptError";
  message: string;
  constructor(message: string) {
    this.message = message;
  }
}

// A pointer is taken to an element, so an empty input is one byte of length 0.
function oneOrMore(b: u8[]): u8[] {
  return b.length === 0 ? [0 as u8] : b;
}

function aeadKey(name: string, algorithm: AeadAlgorithm, key: Ref<u8[]>): void {
  assert(
    key.length === 32,
    name +
      " takes a 32-byte key for " +
      algorithm +
      ", not " +
      String(key.length) +
      " bytes; make one with crypto.randomBytes(32)",
  );
}

function aeadMissing(name: string): void {
  const why = unsafe { fromCString(fsh_rt_crypto_missing()) };
  assert(false, name + " needs OpenSSL: " + why);
}

// Seals data with AES-256-GCM or ChaCha20-Poly1305 under a 32-byte key, and binds the associated
// data to it without hiding it. The result is a random 12-byte nonce, the ciphertext and a 16-byte
// tag, which is what decrypt takes; a fresh nonce for each call keeps one key safe to reuse. A
// string is sealed as its UTF-8 bytes.
export function encrypt(
  algorithm: AeadAlgorithm,
  key: Ref<u8[]>,
  data: string | u8[],
  aad: string | u8[] = "",
): u8[] {
  aeadKey("encrypt", algorithm, key);
  const plain = bytesOf(data);
  const extra = bytesOf(aad);
  const length = plain.length as i64;
  const aadLength = extra.length as i64;
  let out = randomBytes(12);
  out.reserve(length + 28);
  let sealed: u8[] = new Array(length + 16).fill(0 as u8);
  const p = oneOrMore(plain);
  const a = oneOrMore(extra);
  const ok = unsafe {
    fsh_rt_crypto_aead(
      algorithm === "aes-256-gcm" ? 0 : 1,
      1,
      ptrOf(key[0]),
      ptrOf(out[0]),
      ptrOf(a[0]),
      aadLength,
      ptrOf(p[0]),
      length,
      mutPtrOf(sealed[0]),
    )
  };
  if (ok === -2) aeadMissing("encrypt");
  assert(ok === 1, "OpenSSL failed to encrypt with " + algorithm);
  for (const b of sealed) out.push(b);
  return out;
}

// The data encrypt sealed, given the same algorithm, key and associated data. Anything else,
// including sealed bytes changed in any way, throws a DecryptError and gives nothing back.
export function decrypt(
  algorithm: AeadAlgorithm,
  key: Ref<u8[]>,
  sealed: Ref<u8[]>,
  aad: string | u8[] = "",
): u8[] throws DecryptError {
  aeadKey("decrypt", algorithm, key);
  if (sealed.length < 28)
    throw new DecryptError(
      "the sealed data is " +
        String(sealed.length) +
        " bytes, shorter than a nonce and a tag; it wasn't made by encrypt",
    );
  const extra = bytesOf(aad);
  const aadLength = extra.length as i64;
  const a = oneOrMore(extra);
  const length = (sealed.length as i64) - 28;
  let out: u8[] = new Array(length === 0 ? 1 : length).fill(0 as u8);
  const ok = unsafe {
    fsh_rt_crypto_aead(
      algorithm === "aes-256-gcm" ? 0 : 1,
      0,
      ptrOf(key[0]),
      ptrOf(sealed[0]),
      ptrOf(a[0]),
      aadLength,
      ptrOf(sealed[12]),
      length,
      mutPtrOf(out[0]),
    )
  };
  if (ok === -2) aeadMissing("decrypt");
  if (ok !== 1)
    throw new DecryptError(
      "the data doesn't authenticate: the key, algorithm or associated data differ from encrypt's, or the data was changed",
    );
  return length === 0 ? [] : out;
}

declare function fsh_rt_crypto_key(
  op: i64,
  kind: i64,
  isPrivate: i64,
  data: Ptr<u8>,
  length: i64,
  out: MutPtr<u8>,
  cap: i64,
): i64;
declare function fsh_rt_crypto_key_sign(
  pem: Ptr<u8>,
  pemLength: i64,
  data: Ptr<u8>,
  length: i64,
  out: MutPtr<u8>,
): i64;
declare function fsh_rt_crypto_key_verify(
  pem: Ptr<u8>,
  pemLength: i64,
  data: Ptr<u8>,
  length: i64,
  sig: Ptr<u8>,
  sigLength: i64,
): i64;

export type KeyType = "ed25519" | "ec";

// RFC 7517's JSON form of a key: OKP on Ed25519 with x, or EC on P-256 with x and y, each
// base64url; d is the private part.
export type JsonWebKey = {
  kty: string;
  crv: string;
  x: string;
  y?: string;
  d?: string;
};

// What createPrivateKey and createPublicKey throw for a key they can't read.
export class KeyError {
  name: string = "KeyError";
  message: string;
  constructor(message: string) {
    this.message = message;
  }
}

function keyMissing(name: string): void {
  const why = unsafe { fromCString(fsh_rt_crypto_missing()) };
  assert(false, name + " needs OpenSSL: " + why);
}

// The runtime's key call on bytes in, giving what it wrote, or null when in wasn't a key.
function keyCall(
  name: string,
  op: i64,
  kind: i64,
  isPrivate: boolean,
  input: Ref<u8[]>,
): u8[] | null {
  const given = oneOrMore(input.clone());
  let out: u8[] = new Array(1024).fill(0 as u8);
  const n = unsafe {
    fsh_rt_crypto_key(
      op,
      kind,
      isPrivate ? 1 : 0,
      ptrOf(given[0]),
      input.length as i64,
      mutPtrOf(out[0]),
      1024,
    )
  };
  if (n === -2) keyMissing(name);
  if (n < 0) return null;
  return out.slice(0, n);
}

function textOf(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

// Node's KeyObject for the two signing keys, Ed25519 and ECDSA on P-256, held as PEM.
export class KeyObject {
  readonly type: "private" | "public";
  readonly asymmetricKeyType: KeyType;
  #pem: string;

  constructor(
    type: "private" | "public",
    asymmetricKeyType: KeyType,
    pem: string,
  ) {
    this.type = type;
    this.asymmetricKeyType = asymmetricKeyType;
    this.#pem = pem;
  }

  // The key as PEM, PKCS #8 for a private key and SPKI for a public one, or as a JWK.
  export(options: { format: "pem" }): string;
  export(options: { format: "jwk" }): JsonWebKey;
  export(options: { format: "pem" | "jwk" }): string | JsonWebKey {
    if (options.format === "pem") return this.#pem;
    const ec = this.asymmetricKeyType === "ec";
    const raw = keyCall(
      "KeyObject.export",
      3,
      ec ? 1 : 0,
      this.type === "private",
      new TextEncoder().encode(this.#pem),
    )!;
    const part = (at: i64): string =>
      raw
        .slice(at, at + 32)
        .toBase64({ alphabet: "base64url", omitPadding: true });
    let jwk: JsonWebKey = {
      kty: ec ? "EC" : "OKP",
      crv: ec ? "P-256" : "Ed25519",
      x: part(0),
    };
    if (ec) jwk.y = part(32);
    if (this.type === "private") jwk.d = part(ec ? 64 : 32);
    return jwk;
  }

  // The key as PEM, for this module's own calls.
  __pem(): string {
    return this.#pem;
  }
}

const KEY_TYPES: KeyType[] = ["ed25519", "ec"];

// A new key pair: "ed25519", or "ec" on the P-256 curve, which Node also names prime256v1.
export function generateKeyPairSync(
  type: KeyType,
  options?: { namedCurve: string },
): { publicKey: KeyObject; privateKey: KeyObject } {
  const curve = options?.namedCurve ?? "";
  assert(
    type === "ed25519" || curve === "P-256" || curve === "prime256v1",
    'generateKeyPairSync makes EC keys on P-256 only; give { namedCurve: "P-256" }, not \'' +
      curve +
      "'",
  );
  const none: u8[] = [];
  const kind = KEY_TYPES.indexOf(type);
  const pem = keyCall("generateKeyPairSync", 0, kind, true, none)!;
  const pub = keyCall("generateKeyPairSync", 2, kind, true, pem)!;
  return {
    publicKey: new KeyObject("public", type, textOf(pub)),
    privateKey: new KeyObject("private", type, textOf(pem)),
  };
}

function jwkPart(name: string, part: string | undefined): u8[] throws KeyError {
  if (part === undefined || !/^[A-Za-z0-9_-]{43}$/.test(part))
    throw new KeyError("the JWK's '" + name + "' isn't 32 bytes of base64url");
  try {
    return u8.fromBase64(part, { alphabet: "base64url" });
  } catch (e) {
    throw new KeyError("the JWK's '" + name + "' isn't 32 bytes of base64url");
  }
}

// A JWK's key as PEM, checked to be on its curve and, when private, to match its public part.
function fromJwk(
  name: string,
  jwk: Ref<JsonWebKey>,
  isPrivate: boolean,
): KeyObject throws KeyError {
  const ec = jwk.kty === "EC" && jwk.crv === "P-256";
  if (!ec && !(jwk.kty === "OKP" && jwk.crv === "Ed25519"))
    throw new KeyError(
      name +
        " reads JWKs of kty OKP on Ed25519 or EC on P-256, not " +
        jwk.kty +
        " on " +
        jwk.crv,
    );
  if (isPrivate && jwk.d === undefined)
    throw new KeyError(name + " needs a JWK with its private part 'd'");
  let raw = jwkPart("x", jwk.x);
  if (ec) for (const b of jwkPart("y", jwk.y)) raw.push(b);
  if (isPrivate) for (const b of jwkPart("d", jwk.d)) raw.push(b);
  const pem = keyCall(name, 4, ec ? 1 : 0, isPrivate, raw);
  if (pem === null)
    throw new KeyError(
      "the JWK isn't a valid " +
        jwk.crv +
        " key" +
        (isPrivate
          ? ": its private part doesn't match x" + (ec ? " and y" : "")
          : ""),
    );
  return new KeyObject(
    isPrivate ? "private" : "public",
    ec ? "ec" : "ed25519",
    textOf(pem),
  );
}

// Node's createPrivateKey: an Ed25519 or P-256 private key from PEM (PKCS #8, or SEC 1 for EC),
// or from a JWK given as { key, format: "jwk" }. An encrypted PEM key is refused.
export function createPrivateKey(
  key: string | { key: JsonWebKey; format: "jwk" },
): KeyObject throws KeyError {
  if (typeof key !== "string")
    return fromJwk("createPrivateKey", key.key, true);
  const read = keyCall(
    "createPrivateKey",
    1,
    0,
    true,
    new TextEncoder().encode(key),
  );
  if (read === null)
    throw new KeyError(
      "createPrivateKey reads an unencrypted PEM private key on Ed25519 or P-256, and this isn't one",
    );
  return new KeyObject(
    "private",
    KEY_TYPES[read[0] as usize],
    textOf(read.slice(1)),
  );
}

// Node's createPublicKey: an Ed25519 or P-256 public key from PEM, or the public half of a PEM
// private key, from a JWK given as { key, format: "jwk" }, or from a private KeyObject.
export function createPublicKey(
  key: string | { key: JsonWebKey; format: "jwk" } | KeyObject,
): KeyObject throws KeyError {
  if (key instanceof KeyObject) {
    if (key.type === "public")
      return new KeyObject("public", key.asymmetricKeyType, key.__pem());
    const pub = keyCall(
      "createPublicKey",
      2,
      0,
      true,
      new TextEncoder().encode(key.__pem()),
    )!;
    return new KeyObject("public", key.asymmetricKeyType, textOf(pub));
  }
  if (typeof key !== "string")
    return fromJwk("createPublicKey", key.key, false);
  const bytes = new TextEncoder().encode(key);
  const read = keyCall("createPublicKey", 1, 0, false, bytes);
  if (read !== null)
    return new KeyObject(
      "public",
      KEY_TYPES[read[0] as usize],
      textOf(read.slice(1)),
    );
  const whole = keyCall("createPublicKey", 1, 0, true, bytes);
  if (whole === null)
    throw new KeyError(
      "createPublicKey reads a PEM public or unencrypted private key on Ed25519 or P-256, and this isn't one",
    );
  const pub = keyCall("createPublicKey", 2, 0, true, whole.slice(1))!;
  return new KeyObject("public", KEY_TYPES[whole[0] as usize], textOf(pub));
}

// Ed25519 hashes inside its signature, so takes no algorithm, as Node's null; ECDSA takes SHA-256.
function signingCheck(
  name: string,
  algorithm: "sha256" | null,
  key: Ref<KeyObject>,
): void {
  const ec = key.asymmetricKeyType === "ec";
  assert(
    ec || algorithm === null,
    name +
      " with an Ed25519 key takes null for the algorithm, since Ed25519 hashes inside its signature",
  );
}

// Node's crypto.sign: data's signature under a private key, Ed25519's 64 bytes or ECDSA's over
// SHA-256 in DER, as Node gives it. A string is signed as its UTF-8 bytes.
export function sign(
  algorithm: "sha256" | null,
  data: string | u8[],
  key: Ref<KeyObject>,
): Buffer {
  signingCheck("sign", algorithm, key);
  assert(
    key.type === "private",
    "sign takes a private key, and this one is public",
  );
  const pem = new TextEncoder().encode(key.__pem());
  const plain = bytesOf(data);
  const p = oneOrMore(plain.clone());
  let out: u8[] = new Array(80).fill(0 as u8);
  const n = unsafe {
    fsh_rt_crypto_key_sign(
      ptrOf(pem[0]),
      pem.length as i64,
      ptrOf(p[0]),
      plain.length as i64,
      mutPtrOf(out[0]),
    )
  };
  if (n === -2) keyMissing("sign");
  assert(
    n > 0,
    "OpenSSL failed to sign with the " + key.asymmetricKeyType + " key",
  );
  return out.slice(0, n);
}

// Node's crypto.verify: whether signature is data's under the key, a public key or the public half
// of a private one.
export function verify(
  algorithm: "sha256" | null,
  data: string | u8[],
  key: Ref<KeyObject>,
  signature: Ref<u8[]>,
): boolean {
  signingCheck("verify", algorithm, key);
  const pub =
    key.type === "public"
      ? key.__pem()
      : textOf(
          keyCall("verify", 2, 0, true, new TextEncoder().encode(key.__pem()))!,
        );
  const pem = new TextEncoder().encode(pub);
  const plain = bytesOf(data);
  const p = oneOrMore(plain.clone());
  const s = oneOrMore(signature.clone());
  const ok = unsafe {
    fsh_rt_crypto_key_verify(
      ptrOf(pem[0]),
      pem.length as i64,
      ptrOf(p[0]),
      plain.length as i64,
      ptrOf(s[0]),
      signature.length as i64,
    )
  };
  if (ok === -2) keyMissing("verify");
  return ok === 1;
}

declare function fsh_rt_crypto_derive(
  kind: i64,
  digest: i64,
  key: Ptr<u8>,
  keyLength: i64,
  salt: Ptr<u8>,
  saltLength: i64,
  info: Ptr<u8>,
  infoLength: i64,
  rounds: i64,
  out: MutPtr<u8>,
  outLength: i64,
): i64;

export type KdfDigest = "sha1" | "sha256" | "sha384" | "sha512";

const KDF_DIGESTS: KdfDigest[] = ["sha1", "sha256", "sha384", "sha512"];
const KDF_SIZES: i64[] = [20, 32, 48, 64];
const INT_MAX: i64 = 2147483647;

// PBKDF2 (kind 0) or HKDF (1) through the runtime, the checks each makes done first.
function derive(
  name: string,
  kind: i64,
  digest: KdfDigest,
  key: Ref<u8[]>,
  salt: Ref<u8[]>,
  info: Ref<u8[]>,
  rounds: i64,
  keylen: i64,
): u8[] {
  assert(
    keylen >= 0 && keylen <= INT_MAX,
    "RangeError: " +
      name +
      " takes a keylen from 0 to 2147483647, not " +
      String(keylen),
  );
  if (keylen === 0) return [];
  const k = oneOrMore(key.clone());
  const s = oneOrMore(salt.clone());
  const i = oneOrMore(info.clone());
  let out: u8[] = new Array(keylen).fill(0 as u8);
  const ok = unsafe {
    fsh_rt_crypto_derive(
      kind,
      KDF_DIGESTS.indexOf(digest),
      ptrOf(k[0]),
      key.length as i64,
      ptrOf(s[0]),
      salt.length as i64,
      ptrOf(i[0]),
      info.length as i64,
      rounds,
      mutPtrOf(out[0]),
      keylen,
    )
  };
  if (ok === -2) keyMissing(name);
  assert(ok === 1, "OpenSSL failed to derive a key with " + name);
  return out;
}

function pbkdf2Of(
  password: string | u8[],
  salt: string | u8[],
  iterations: i64,
  keylen: i64,
  digest: KdfDigest,
): Buffer {
  assert(
    iterations >= 1 && iterations <= INT_MAX,
    "RangeError: pbkdf2 takes iterations from 1 to 2147483647, not " +
      String(iterations),
  );
  const none: u8[] = [];
  return derive(
    "pbkdf2",
    0,
    digest,
    bytesOf(password),
    bytesOf(salt),
    none,
    iterations,
    keylen,
  );
}

function hkdfOf(
  digest: KdfDigest,
  ikm: string | u8[],
  salt: string | u8[],
  info: string | u8[],
  keylen: i64,
): Buffer {
  const most = 255 * KDF_SIZES[KDF_DIGESTS.indexOf(digest) as usize];
  assert(
    keylen <= most,
    "RangeError: hkdf with " +
      digest +
      " derives at most " +
      String(most) +
      " bytes, 255 times the digest's size, not " +
      String(keylen),
  );
  const extra = bytesOf(info);
  assert(
    extra.length <= 1024,
    "RangeError: hkdf takes info of at most 1024 bytes, not " +
      String(extra.length),
  );
  return derive(
    "hkdf",
    1,
    digest,
    bytesOf(ikm),
    bytesOf(salt),
    extra,
    0,
    keylen,
  );
}

// Node's pbkdf2Sync: RFC 8018's PBKDF2 over HMAC with the digest, keylen bytes from the password
// and salt after the given iterations. A string is taken as its UTF-8 bytes.
@blocking
export function pbkdf2Sync(
  password: string | u8[],
  salt: string | u8[],
  iterations: i64,
  keylen: i64,
  digest: KdfDigest,
): Buffer {
  return pbkdf2Of(password, salt, iterations, keylen, digest);
}

// The same key derived on the blocking pool and awaited, where Node's pbkdf2 takes a callback.
export async function pbkdf2(
  password: string | u8[],
  salt: string | u8[],
  iterations: i64,
  keylen: i64,
  digest: KdfDigest,
): Promise<Buffer> {
  const key = await spawnBlocking(() =>
    pbkdf2Of(password, salt, iterations, keylen, digest),
  );
  return key;
}

// Node's hkdfSync: RFC 5869's HKDF, keylen bytes extracted from the input key material with the
// salt and expanded with info. Node gives an ArrayBuffer; here the bytes are a Buffer.
export function hkdfSync(
  digest: KdfDigest,
  ikm: string | u8[],
  salt: string | u8[],
  info: string | u8[],
  keylen: i64,
): Buffer {
  return hkdfOf(digest, ikm, salt, info, keylen);
}

// The same key derived on the blocking pool and awaited, where Node's hkdf takes a callback.
export async function hkdf(
  digest: KdfDigest,
  ikm: string | u8[],
  salt: string | u8[],
  info: string | u8[],
  keylen: i64,
): Promise<Buffer> {
  const key = await spawnBlocking(() =>
    hkdfOf(digest, ikm, salt, info, keylen),
  );
  return key;
}
