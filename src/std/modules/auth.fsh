import { randomBytes } from "crypto";

declare function fsh_rt_crypto_sign(which: i64, key: Ptr<u8>, keyLength: i64, data: Ptr<u8>, length: i64, out: MutPtr<u8>): i64;
declare function fsh_rt_crypto_verify(which: i64, key: Ptr<u8>, keyLength: i64, data: Ptr<u8>, length: i64, sig: Ptr<u8>, sigLength: i64): i64;
declare function fsh_rt_crypto_kdf(kind: i64, password: Ptr<u8>, passwordLength: i64, salt: Ptr<u8>, saltLength: i64, a: i64, b: i64, c: i64, out: MutPtr<u8>, outLength: i64): i64;
declare function fsh_rt_crypto_missing(): Ptr<u8>;

export type JwtAlgorithm = "HS256" | "HS384" | "HS512" | "RS256" | "ES256" | "EdDSA";

// Why a token was refused, with a code to branch on: "malformed", "algorithm", "key",
// "signature", "expired", "notBefore", "audience", "issuer" or "claims".
export class JwtError {
  name: string = "JwtError";
  message: string;
  code: string;
  constructor(code: string, message: string) {
    this.code = code;
    this.message = message;
  }
}

// A stored password hash that can't be read, or a hash this OpenSSL can't make.
export class PasswordError {
  name: string = "PasswordError";
  message: string;
  constructor(message: string) {
    this.message = message;
  }
}

export type SignJwtOptions = { alg?: JwtAlgorithm; expiresIn?: i64; notBefore?: i64; audience?: string; issuer?: string; subject?: string };
export type VerifyJwtOptions = { algorithms: JwtAlgorithm[]; audience?: string; issuer?: string; clockTolerance?: i64 };

const __JWT_ALGORITHMS: JwtAlgorithm[] = ["HS256", "HS384", "HS512", "RS256", "ES256", "EdDSA"];

function __jwtNumber(alg: JwtAlgorithm): i64 {
  return __JWT_ALGORITHMS.indexOf(alg);
}

function __b64url(bytes: Ref<u8[]>): string {
  return bytes.toBase64({ alphabet: "base64url", omitPadding: true });
}

function __unb64url(text: string, what: string): u8[] throws JwtError {
  if (!/^[A-Za-z0-9_-]*$/.test(text)) throw new JwtError("malformed", "the token's " + what + " isn't base64url");
  try {
    return u8.fromBase64(text, { alphabet: "base64url" });
  } catch (e) {
    throw new JwtError("malformed", "the token's " + what + " isn't base64url");
  }
}

// A pointer is taken to an element, so an empty input is passed as one byte of length 0.
function __bytesOrOne(b: Ref<u8[]>): u8[] {
  return b.length === 0 ? [0 as u8] : b.clone();
}

function __cryptoMissing(): string {
  return unsafe { fromCString(fsh_rt_crypto_missing()) };
}

function __objectOf(text: string, what: string): Map<string, Json> throws JwtError {
  let v: Json = null;
  try {
    v = JSON.parse(text);
  } catch (e) {
    throw new JwtError(what === "claims" ? "claims" : "malformed", "the token's " + what + " isn't JSON: " + e.message);
  }
  if (v instanceof Map) return v;
  throw new JwtError(what === "claims" ? "claims" : "malformed", "the token's " + what + " must be a JSON object");
}

// Each claim the options give, set where the claims don't already have it.
function __withClaim(m: Mut<Map<string, Json>>, name: string, value: Json): void throws JwtError {
  if (m.has(name)) throw new JwtError("claims", "the claims already hold '" + name + "', which the options set too; give it in one place");
  m.set(name, value);
}

// A signed token for the claims, which serialize as a JSON object. HS algorithms take the shared
// secret; RS256, ES256 and EdDSA take a PEM private key.
export function signJwt<T>(claims: Ref<T>, key: string | u8[], options?: SignJwtOptions): string throws JwtError {
  const alg: JwtAlgorithm = options?.alg ?? "HS256";
  let m = __objectOf(JSON.stringify(claims), "claims");
  const now = Date.now() / 1000;
  if (!m.has("iat")) m.set("iat", now as f64);
  const expiresIn = options?.expiresIn;
  if (expiresIn !== undefined) __withClaim(m, "exp", (now + expiresIn) as f64);
  const notBefore = options?.notBefore;
  if (notBefore !== undefined) __withClaim(m, "nbf", (now + notBefore) as f64);
  const audience = options?.audience;
  if (audience !== undefined) __withClaim(m, "aud", audience);
  const issuer = options?.issuer;
  if (issuer !== undefined) __withClaim(m, "iss", issuer);
  const subject = options?.subject;
  if (subject !== undefined) __withClaim(m, "sub", subject);
  const enc = new TextEncoder();
  const input = __b64url(enc.encode('{"alg":"' + alg + '","typ":"JWT"}')) + "." + __b64url(enc.encode(JSON.stringify(m)));
  const k: u8[] = typeof key === "string" ? enc.encode(key) : key;
  if (k.length === 0) throw new JwtError("key", "signJwt needs a non-empty key");
  const data = enc.encode(input);
  let out: u8[] = new Array(1024).fill(0 as u8);
  const n = unsafe { fsh_rt_crypto_sign(__jwtNumber(alg), ptrOf(k[0]), k.length as i64, ptrOf(data[0]), data.length as i64, mutPtrOf(out[0])) };
  if (n === -2) throw new JwtError("key", "JWT signing needs OpenSSL: " + __cryptoMissing());
  if (n < 0) throw new JwtError("key", alg.startsWith("HS") ? "OpenSSL couldn't sign with the secret" : "the key isn't a PEM private key " + alg + " signs with (" + (alg === "RS256" ? "RSA of 2048 bits or more" : alg === "ES256" ? "EC on P-256" : "Ed25519") + ")");
  return input + "." + __b64url(out.slice(0, n));
}

function __numberClaim(m: Ref<Map<string, Json>>, name: string): f64 | null throws JwtError {
  const v = m.get(name);
  if (v === null) return null;
  if (typeof v === "number") return v;
  throw new JwtError("claims", "the token's '" + name + "' claim isn't a number of seconds");
}

// The token's claims as T, once its signature checks under the key with one of the algorithms
// given, it hasn't expired, and its audience and issuer are the ones asked for. HS algorithms
// take the shared secret; RS256, ES256 and EdDSA a PEM public key.
export function verifyJwt<T>(token: string, key: string | u8[], options: VerifyJwtOptions): T throws JwtError {
  const parts = token.split(".");
  if (parts.length !== 3) throw new JwtError("malformed", "a JWT has three parts separated by '.', this has " + String(parts.length));
  const dec = new TextDecoder();
  const header = __objectOf(dec.decode(__unb64url(parts[0], "header")), "header");
  const named = header.get("alg");
  if (typeof named !== "string") throw new JwtError("malformed", "the token's header names no 'alg'");
  let alg: JwtAlgorithm | null = null;
  for (const a of options.algorithms) if (a === named) alg = a;
  if (alg === null) throw new JwtError("algorithm", "the token is signed with '" + named + "', which isn't one of the algorithms allowed: " + options.algorithms.join(", "));
  if (header.has("crit")) throw new JwtError("malformed", "the token's header has critical extensions, which verifyJwt doesn't know");
  const enc = new TextEncoder();
  const k: u8[] = typeof key === "string" ? enc.encode(key) : key;
  if (k.length === 0) throw new JwtError("key", "verifyJwt needs a non-empty key");
  const data = enc.encode(parts[0] + "." + parts[1]);
  const raw = __unb64url(parts[2], "signature");
  const sig = __bytesOrOne(raw);
  const ok = unsafe { fsh_rt_crypto_verify(__jwtNumber(alg!), ptrOf(k[0]), k.length as i64, ptrOf(data[0]), data.length as i64, ptrOf(sig[0]), raw.length as i64) };
  if (ok === -2) throw new JwtError("key", "JWT verification needs OpenSSL: " + __cryptoMissing());
  if (ok === -1) throw new JwtError("key", "the key isn't a PEM public key " + alg! + " verifies with");
  if (ok !== 1) throw new JwtError("signature", "the token's signature doesn't match");
  const payload = dec.decode(__unb64url(parts[1], "payload"));
  const claims = __objectOf(payload, "claims");
  const now = (Date.now() as f64) / 1000.0;
  const tolerance = (options.clockTolerance ?? 0) as f64;
  const exp = __numberClaim(claims, "exp");
  if (exp !== null && now >= exp + tolerance) throw new JwtError("expired", "the token expired at " + String(exp));
  const nbf = __numberClaim(claims, "nbf");
  if (nbf !== null && now + tolerance < nbf) throw new JwtError("notBefore", "the token isn't valid before " + String(nbf));
  const audience = options.audience;
  if (audience !== undefined) {
    const aud = claims.get("aud");
    let found = false;
    if (typeof aud === "string") found = aud === audience;
    else if (Array.isArray(aud)) for (const a of aud) if (typeof a === "string" && a === audience) found = true;
    if (!found) throw new JwtError("audience", "the token isn't for the audience '" + audience + "'");
  }
  const issuer = options.issuer;
  if (issuer !== undefined) {
    const iss = claims.get("iss");
    if (typeof iss !== "string" || iss !== issuer) throw new JwtError("issuer", "the token wasn't issued by '" + issuer + "'");
  }
  try {
    return JSON.parse<T>(payload);
  } catch (e) {
    throw new JwtError("claims", "the token's claims don't fit the type asked for: " + e.message);
  }
}

function __kdf(kind: i64, password: string, salt: Ref<u8[]>, a: i64, b: i64, c: i64, length: i64): u8[] throws PasswordError {
  const pw = new TextEncoder().encode(password);
  const p = __bytesOrOne(pw);
  let out: u8[] = new Array(length).fill(0 as u8);
  const ok = unsafe { fsh_rt_crypto_kdf(kind, ptrOf(p[0]), pw.length as i64, ptrOf(salt[0]), salt.length as i64, a, b, c, mutPtrOf(out[0]), length) };
  if (ok === -2) throw new PasswordError("password hashing needs OpenSSL: " + __cryptoMissing());
  if (ok === -1) throw new PasswordError("argon2id needs OpenSSL 3.2 or newer; upgrade it and build the program again");
  if (ok !== 1) throw new PasswordError("OpenSSL refused the hash's parameters");
  return out;
}

// An argon2id hash of the password as a PHC string, with OWASP's minimum parameters (19 MiB, two
// passes, one lane) and a random 16-byte salt. It runs on the blocking pool.
export async function hashPassword(password: string): Promise<string> throws PasswordError {
  const made = await spawnBlocking(() => __hashPassword(password));
  return made;
}

// The same hash made on the calling thread, for code with no runtime running, such as a CLI tool;
// in an async function it holds its worker for the whole hash, so use hashPassword there.
@blocking
export function hashPasswordSync(password: string): string throws PasswordError {
  return __hashPassword(password);
}

function __hashPassword(password: string): string throws PasswordError {
  const salt = randomBytes(16);
  const hash = __kdf(0, password, salt, 19456, 2, 1, 32);
  return "$argon2id$v=19$m=19456,t=2,p=1$" + salt.toBase64({ omitPadding: true }) + "$" + hash.toBase64({ omitPadding: true });
}

// Whether the password is the one hashed, for argon2id and scrypt PHC strings. Run on the
// blocking pool, the comparison taking the same time wherever the bytes differ.
export async function verifyPassword(password: string, hash: string): Promise<boolean> throws PasswordError {
  const same = await spawnBlocking(() => __verifyPassword(password, hash));
  return same;
}

// The same check made on the calling thread, for code with no runtime running; in an async
// function use verifyPassword.
@blocking
export function verifyPasswordSync(password: string, hash: string): boolean throws PasswordError {
  return __verifyPassword(password, hash);
}

function __phcParams(text: string, names: string[]): i64[] throws PasswordError {
  let out: i64[] = [];
  const parts = text.split(",");
  if (parts.length !== names.length) throw new PasswordError("the hash's parameters aren't " + names.join(", "));
  for (let i: usize = 0; i < names.length; i++) {
    const kv = parts[i].split("=");
    const n = kv.length === 2 && kv[0] === names[i] && /^[0-9]{1,10}$/.test(kv[1]) ? parseInt(kv[1]) : null;
    if (n === null) throw new PasswordError("the hash's parameters aren't " + names.join(", "));
    out.push(n);
  }
  return out;
}

function __phcBytes(text: string): u8[] throws PasswordError {
  if (!/^[A-Za-z0-9+/]+$/.test(text)) throw new PasswordError("the hash's salt or digest isn't base64");
  try {
    return u8.fromBase64(text);
  } catch (e) {
    throw new PasswordError("the hash's salt or digest isn't base64");
  }
}

function __verifyPassword(password: string, hash: string): boolean throws PasswordError {
  const f = hash.split("$");
  let kind: i64 = 0;
  let a: i64 = 0;
  let b: i64 = 0;
  let c: i64 = 0;
  let salt: u8[] = [];
  let want: u8[] = [];
  if (f.length === 6 && f[0] === "" && f[1] === "argon2id" && f[2] === "v=19") {
    const p = __phcParams(f[3], ["m", "t", "p"]);
    if (p[0] < 8 || p[0] > 4194304 || p[1] < 1 || p[1] > 1000 || p[2] < 1 || p[2] > 255) throw new PasswordError("the argon2id hash's parameters are out of range");
    a = p[0];
    b = p[1];
    c = p[2];
    salt = __phcBytes(f[4]);
    want = __phcBytes(f[5]);
  } else if (f.length === 5 && f[0] === "" && f[1] === "scrypt") {
    kind = 1;
    const p = __phcParams(f[2], ["ln", "r", "p"]);
    if (p[0] < 1 || p[0] > 24 || p[1] < 1 || p[1] > 64 || p[2] < 1 || p[2] > 64) throw new PasswordError("the scrypt hash's parameters are out of range");
    a = 1 << p[0];
    b = p[1];
    c = p[2];
    salt = __phcBytes(f[3]);
    want = __phcBytes(f[4]);
  } else throw new PasswordError("the hash isn't an argon2id or scrypt PHC string");
  if (salt.length < 8 || want.length < 16 || want.length > 128) throw new PasswordError("the hash's salt or digest is too short");
  const got = __kdf(kind, password, salt, a, b, c, want.length as i64);
  let diff: u8 = 0;
  for (let i: usize = 0; i < want.length; i++) diff = diff | (got[i] ^ want[i]);
  return diff === 0;
}

// RSA, P-256 and Ed25519 JWKs as PEM public keys, SPKI in DER as RFC 5280 lays it out.
export type Jwk = { kty: string; crv?: string; x?: string; y?: string; n?: string; e?: string; kid?: string; alg?: string; use?: string };

export class JwkError {
  name: string = "JwkError";
  message: string;
  constructor(message: string) {
    this.message = message;
  }
}

function __jwkBytes(name: string, part: string | null): u8[] throws JwkError {
  if (part === null || !/^[A-Za-z0-9_-]+$/.test(part)) throw new JwkError("the JWK's '" + name + "' isn't base64url");
  try {
    return u8.fromBase64(part, { alphabet: "base64url" });
  } catch (e) {
    throw new JwkError("the JWK's '" + name + "' isn't base64url");
  }
}

// A DER element: its tag, its length, then its bytes.
function __der(tag: i64, body: Ref<u8[]>): u8[] {
  const n = body.length as i64;
  let out: u8[] = [tag as u8];
  if (n < 128) out.push(n as u8);
  else if (n < 256) {
    out.push(129 as u8);
    out.push(n as u8);
  } else {
    out.push(130 as u8);
    out.push((n >> 8) as u8);
    out.push((n & 255) as u8);
  }
  for (const b of body) out.push(b);
  return out;
}

// A positive INTEGER: leading zeros dropped, and one added when the top bit is set.
function __derUint(bytes: Ref<u8[]>): u8[] {
  let at: usize = 0;
  while (at + 1 < bytes.length && bytes[at] === 0) at++;
  let body: u8[] = [];
  if ((bytes[at] & 128) !== 0) body.push(0 as u8);
  for (let i = at; i < bytes.length; i++) body.push(bytes[i]);
  return __der(2, body);
}

function __hex(text: string): u8[] {
  let out: u8[] = [];
  for (let i: i64 = 0; i < (text.length as i64); i += 2) out.push(parseInt(text.slice(i, i + 2), 16)! as u8);
  return out;
}

// The JWK's public key as PEM: RSA from n and e, EC on P-256 from x and y, OKP on Ed25519 from x.
export function jwkToPem(jwk: Jwk): string throws JwkError {
  let spki: u8[] = [];
  if (jwk.kty === "RSA") {
    const n = __jwkBytes("n", jwk.n);
    const e = __jwkBytes("e", jwk.e);
    if (n.length < 256) throw new JwkError("the JWK's RSA key has under 2048 bits");
    let both = __derUint(n);
    for (const b of __derUint(e)) both.push(b);
    let bits: u8[] = [0 as u8];
    for (const b of __der(48, both)) bits.push(b);
    spki = __hex("300d06092a864886f70d0101010500");
    for (const b of __der(3, bits)) spki.push(b);
    spki = __der(48, spki);
  } else if (jwk.kty === "EC" && jwk.crv === "P-256") {
    const x = __jwkBytes("x", jwk.x);
    const y = __jwkBytes("y", jwk.y);
    if (x.length !== 32 || y.length !== 32) throw new JwkError("the JWK's P-256 x and y are 32 bytes each");
    spki = __hex("3059301306072a8648ce3d020106082a8648ce3d03010703420004");
    for (const b of x) spki.push(b);
    for (const b of y) spki.push(b);
  } else if (jwk.kty === "OKP" && jwk.crv === "Ed25519") {
    const x = __jwkBytes("x", jwk.x);
    if (x.length !== 32) throw new JwkError("the JWK's Ed25519 x is 32 bytes");
    spki = __hex("302a300506032b6570032100");
    for (const b of x) spki.push(b);
  } else throw new JwkError("the JWK is kty RSA, EC on P-256 or OKP on Ed25519, not " + jwk.kty + (jwk.crv !== null ? " on " + jwk.crv! : ""));
  const text = spki.toBase64();
  let pem = "-----BEGIN PUBLIC KEY-----\n";
  for (let i: i64 = 0; i < (text.length as i64); i += 64) pem = pem + text.slice(i, i + 64) + "\n";
  return pem + "-----END PUBLIC KEY-----\n";
}
