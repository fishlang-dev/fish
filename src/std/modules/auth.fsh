import { hmac, randomBytes, timingSafeEqual } from "crypto";

declare function fsh_rt_crypto_sign(
  which: i64,
  key: Ptr<u8>,
  keyLength: i64,
  data: Ptr<u8>,
  length: i64,
  out: MutPtr<u8>,
): i64;
declare function fsh_rt_crypto_verify(
  which: i64,
  key: Ptr<u8>,
  keyLength: i64,
  data: Ptr<u8>,
  length: i64,
  sig: Ptr<u8>,
  sigLength: i64,
): i64;
declare function fsh_rt_crypto_kdf(
  kind: i64,
  password: Ptr<u8>,
  passwordLength: i64,
  salt: Ptr<u8>,
  saltLength: i64,
  a: i64,
  b: i64,
  c: i64,
  out: MutPtr<u8>,
  outLength: i64,
): i64;
declare function fsh_rt_crypto_missing(): Ptr<u8>;

export type JwtAlgorithm =
  "HS256" | "HS384" | "HS512" | "RS256" | "ES256" | "EdDSA";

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

export type SignJwtOptions = {
  alg?: JwtAlgorithm;
  expiresIn?: i64;
  notBefore?: i64;
  audience?: string;
  issuer?: string;
  subject?: string;
};
export type VerifyJwtOptions = {
  algorithms: JwtAlgorithm[];
  audience?: string;
  issuer?: string;
  clockTolerance?: i64;
};

const __JWT_ALGORITHMS: JwtAlgorithm[] = [
  "HS256",
  "HS384",
  "HS512",
  "RS256",
  "ES256",
  "EdDSA",
];

function __jwtNumber(alg: JwtAlgorithm): i64 {
  return __JWT_ALGORITHMS.indexOf(alg);
}

function __b64url(bytes: Ref<u8[]>): string {
  return bytes.toBase64({ alphabet: "base64url", omitPadding: true });
}

function __unb64url(text: string, what: string): u8[] throws JwtError {
  if (!/^[A-Za-z0-9_-]*$/.test(text))
    throw new JwtError("malformed", "the token's " + what + " isn't base64url");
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

function __objectOf(
  text: string,
  what: string,
): Map<string, Json> throws JwtError {
  let v: Json = null;
  try {
    v = JSON.parse(text);
  } catch (e) {
    throw new JwtError(
      what === "claims" ? "claims" : "malformed",
      "the token's " + what + " isn't JSON: " + e.message,
    );
  }
  if (v instanceof Map) return v;
  throw new JwtError(
    what === "claims" ? "claims" : "malformed",
    "the token's " + what + " must be a JSON object",
  );
}

// Each claim the options give, set where the claims don't already have it.
function __withClaim(
  m: Mut<Map<string, Json>>,
  name: string,
  value: Json,
): void throws JwtError {
  if (m.has(name))
    throw new JwtError(
      "claims",
      "the claims already hold '" +
        name +
        "', which the options set too; give it in one place",
    );
  m.set(name, value);
}

// A signed token for the claims, which serialize as a JSON object. HS algorithms take the shared
// secret; RS256, ES256 and EdDSA take a PEM private key.
export function signJwt<T>(
  claims: Ref<T>,
  key: string | u8[],
  options?: SignJwtOptions,
): string throws JwtError {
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
  const input =
    __b64url(enc.encode('{"alg":"' + alg + '","typ":"JWT"}')) +
    "." +
    __b64url(enc.encode(JSON.stringify(m)));
  const k: u8[] = typeof key === "string" ? enc.encode(key) : key;
  if (k.length === 0)
    throw new JwtError("key", "signJwt needs a non-empty key");
  const data = enc.encode(input);
  let out: u8[] = new Array(1024).fill(0 as u8);
  const n = unsafe {
    fsh_rt_crypto_sign(
      __jwtNumber(alg),
      ptrOf(k[0]),
      k.length as i64,
      ptrOf(data[0]),
      data.length as i64,
      mutPtrOf(out[0]),
    )
  };
  if (n === -2)
    throw new JwtError(
      "key",
      "JWT signing needs OpenSSL: " + __cryptoMissing(),
    );
  if (n < 0)
    throw new JwtError(
      "key",
      alg.startsWith("HS")
        ? "OpenSSL couldn't sign with the secret"
        : "the key isn't a PEM private key " +
            alg +
            " signs with (" +
            (alg === "RS256"
              ? "RSA of 2048 bits or more"
              : alg === "ES256"
                ? "EC on P-256"
                : "Ed25519") +
            ")",
    );
  return input + "." + __b64url(out.slice(0, n));
}

function __numberClaim(
  m: Ref<Map<string, Json>>,
  name: string,
): f64 | null throws JwtError {
  const v = m.get(name);
  if (v === null) return null;
  if (typeof v === "number") return v;
  throw new JwtError(
    "claims",
    "the token's '" + name + "' claim isn't a number of seconds",
  );
}

// The token's claims as T, once its signature checks under the key with one of the algorithms
// given, it hasn't expired, and its audience and issuer are the ones asked for. HS algorithms
// take the shared secret; RS256, ES256 and EdDSA a PEM public key.
export function verifyJwt<T>(
  token: string,
  key: string | u8[],
  options: VerifyJwtOptions,
): T throws JwtError {
  const parts = token.split(".");
  if (parts.length !== 3)
    throw new JwtError(
      "malformed",
      "a JWT has three parts separated by '.', this has " +
        String(parts.length),
    );
  const dec = new TextDecoder();
  const header = __objectOf(
    dec.decode(__unb64url(parts[0], "header")),
    "header",
  );
  const named = header.get("alg");
  if (typeof named !== "string")
    throw new JwtError("malformed", "the token's header names no 'alg'");
  let alg: JwtAlgorithm | null = null;
  for (const a of options.algorithms) if (a === named) alg = a;
  if (alg === null)
    throw new JwtError(
      "algorithm",
      "the token is signed with '" +
        named +
        "', which isn't one of the algorithms allowed: " +
        options.algorithms.join(", "),
    );
  if (header.has("crit"))
    throw new JwtError(
      "malformed",
      "the token's header has critical extensions, which verifyJwt doesn't know",
    );
  const enc = new TextEncoder();
  const k: u8[] = typeof key === "string" ? enc.encode(key) : key;
  if (k.length === 0)
    throw new JwtError("key", "verifyJwt needs a non-empty key");
  const data = enc.encode(parts[0] + "." + parts[1]);
  const raw = __unb64url(parts[2], "signature");
  const sig = __bytesOrOne(raw);
  const ok = unsafe {
    fsh_rt_crypto_verify(
      __jwtNumber(alg!),
      ptrOf(k[0]),
      k.length as i64,
      ptrOf(data[0]),
      data.length as i64,
      ptrOf(sig[0]),
      raw.length as i64,
    )
  };
  if (ok === -2)
    throw new JwtError(
      "key",
      "JWT verification needs OpenSSL: " + __cryptoMissing(),
    );
  if (ok === -1)
    throw new JwtError(
      "key",
      "the key isn't a PEM public key " + alg! + " verifies with",
    );
  if (ok !== 1)
    throw new JwtError("signature", "the token's signature doesn't match");
  const payload = dec.decode(__unb64url(parts[1], "payload"));
  const claims = __objectOf(payload, "claims");
  const now = (Date.now() as f64) / 1000.0;
  const tolerance = (options.clockTolerance ?? 0) as f64;
  const exp = __numberClaim(claims, "exp");
  if (exp !== null && now >= exp + tolerance)
    throw new JwtError("expired", "the token expired at " + String(exp));
  const nbf = __numberClaim(claims, "nbf");
  if (nbf !== null && now + tolerance < nbf)
    throw new JwtError(
      "notBefore",
      "the token isn't valid before " + String(nbf),
    );
  const audience = options.audience;
  if (audience !== undefined) {
    const aud = claims.get("aud");
    let found = false;
    if (typeof aud === "string") found = aud === audience;
    else if (Array.isArray(aud))
      for (const a of aud)
        if (typeof a === "string" && a === audience) found = true;
    if (!found)
      throw new JwtError(
        "audience",
        "the token isn't for the audience '" + audience + "'",
      );
  }
  const issuer = options.issuer;
  if (issuer !== undefined) {
    const iss = claims.get("iss");
    if (typeof iss !== "string" || iss !== issuer)
      throw new JwtError(
        "issuer",
        "the token wasn't issued by '" + issuer + "'",
      );
  }
  try {
    return JSON.parse<T>(payload);
  } catch (e) {
    throw new JwtError(
      "claims",
      "the token's claims don't fit the type asked for: " + e.message,
    );
  }
}

function __kdf(
  kind: i64,
  password: string,
  salt: Ref<u8[]>,
  a: i64,
  b: i64,
  c: i64,
  length: i64,
): u8[] throws PasswordError {
  const pw = new TextEncoder().encode(password);
  const p = __bytesOrOne(pw);
  let out: u8[] = new Array(length).fill(0 as u8);
  const ok = unsafe {
    fsh_rt_crypto_kdf(
      kind,
      ptrOf(p[0]),
      pw.length as i64,
      ptrOf(salt[0]),
      salt.length as i64,
      a,
      b,
      c,
      mutPtrOf(out[0]),
      length,
    )
  };
  if (ok === -2)
    throw new PasswordError(
      "password hashing needs OpenSSL: " + __cryptoMissing(),
    );
  if (ok === -1)
    throw new PasswordError(
      "argon2id needs OpenSSL 3.2 or newer; upgrade it and build the program again",
    );
  if (ok !== 1)
    throw new PasswordError("OpenSSL refused the hash's parameters");
  return out;
}

// An argon2id hash of the password as a PHC string, with OWASP's minimum parameters (19 MiB, two
// passes, one lane) and a random 16-byte salt. It runs on the blocking pool.
export async function hashPassword(
  password: string,
): Promise<string> throws PasswordError {
  const made = await spawnBlocking(() => __hashPassword(password));
  return made;
}

// The same hash made on the calling thread, for code with no runtime running, such as a CLI tool;
// in an async function it holds its worker for the whole hash, so use hashPassword there.
@blocking
export function hashPasswordSync(
  password: string,
): string throws PasswordError {
  return __hashPassword(password);
}

function __hashPassword(password: string): string throws PasswordError {
  const salt = randomBytes(16);
  const hash = __kdf(0, password, salt, 19456, 2, 1, 32);
  return (
    "$argon2id$v=19$m=19456,t=2,p=1$" +
    salt.toBase64({ omitPadding: true }) +
    "$" +
    hash.toBase64({ omitPadding: true })
  );
}

// Whether the password is the one hashed, for argon2id and scrypt PHC strings. Run on the
// blocking pool, the comparison taking the same time wherever the bytes differ.
export async function verifyPassword(
  password: string,
  hash: string,
): Promise<boolean> throws PasswordError {
  const same = await spawnBlocking(() => __verifyPassword(password, hash));
  return same;
}

// The same check made on the calling thread, for code with no runtime running; in an async
// function use verifyPassword.
@blocking
export function verifyPasswordSync(
  password: string,
  hash: string,
): boolean throws PasswordError {
  return __verifyPassword(password, hash);
}

function __phcParams(
  text: string,
  names: string[],
): i64[] throws PasswordError {
  let out: i64[] = [];
  const parts = text.split(",");
  if (parts.length !== names.length)
    throw new PasswordError("the hash's parameters aren't " + names.join(", "));
  for (let i: usize = 0; i < names.length; i++) {
    const kv = parts[i].split("=");
    const n =
      kv.length === 2 && kv[0] === names[i] && /^[0-9]{1,10}$/.test(kv[1])
        ? parseInt(kv[1])
        : null;
    if (n === null)
      throw new PasswordError(
        "the hash's parameters aren't " + names.join(", "),
      );
    out.push(n);
  }
  return out;
}

function __phcBytes(text: string): u8[] throws PasswordError {
  if (!/^[A-Za-z0-9+/]+$/.test(text))
    throw new PasswordError("the hash's salt or digest isn't base64");
  try {
    return u8.fromBase64(text);
  } catch (e) {
    throw new PasswordError("the hash's salt or digest isn't base64");
  }
}

function __verifyPassword(
  password: string,
  hash: string,
): boolean throws PasswordError {
  const f = hash.split("$");
  let kind: i64 = 0;
  let a: i64 = 0;
  let b: i64 = 0;
  let c: i64 = 0;
  let salt: u8[] = [];
  let want: u8[] = [];
  if (f.length === 6 && f[0] === "" && f[1] === "argon2id" && f[2] === "v=19") {
    const p = __phcParams(f[3], ["m", "t", "p"]);
    if (
      p[0] < 8 ||
      p[0] > 4194304 ||
      p[1] < 1 ||
      p[1] > 1000 ||
      p[2] < 1 ||
      p[2] > 255
    )
      throw new PasswordError(
        "the argon2id hash's parameters are out of range",
      );
    a = p[0];
    b = p[1];
    c = p[2];
    salt = __phcBytes(f[4]);
    want = __phcBytes(f[5]);
  } else if (f.length === 5 && f[0] === "" && f[1] === "scrypt") {
    kind = 1;
    const p = __phcParams(f[2], ["ln", "r", "p"]);
    if (p[0] < 1 || p[0] > 24 || p[1] < 1 || p[1] > 64 || p[2] < 1 || p[2] > 64)
      throw new PasswordError("the scrypt hash's parameters are out of range");
    a = 1 << p[0];
    b = p[1];
    c = p[2];
    salt = __phcBytes(f[3]);
    want = __phcBytes(f[4]);
  } else
    throw new PasswordError("the hash isn't an argon2id or scrypt PHC string");
  if (salt.length < 8 || want.length < 16 || want.length > 128)
    throw new PasswordError("the hash's salt or digest is too short");
  const got = __kdf(kind, password, salt, a, b, c, want.length as i64);
  let diff: u8 = 0;
  for (let i: usize = 0; i < want.length; i++) diff = diff | (got[i] ^ want[i]);
  return diff === 0;
}

// What a Router middleware is, for the auth middleware below.
type __AuthMiddleware = (
  req: Request,
  next: (req: Request) => Promise<Response>,
) => Promise<Response>;

// What gives the user for a credential, or null to refuse it: an object with the method, as in
// `bearerAuth<User>({ async verifyToken(token: string): Promise<User | null> { ... } })`, or a
// class's instance holding what it checks against, such as a pool.
export interface TokenVerifier<U> {
  verifyToken(token: string): Promise<U | null>;
}
export interface LoginVerifier<U> {
  verifyLogin(username: string, password: string): Promise<U | null>;
}
export interface KeyVerifier<U> {
  verifyKey(key: string): Promise<U | null>;
}

// realm names the protected space in the WWW-Authenticate challenge a refused request gets.
export type AuthOptions = { realm?: string };
// header is the request header holding the key, X-API-Key by default; query a query parameter
// read when the header is missing, none by default, since a key in a URL ends up in logs.
export type ApiKeyOptions = { header?: string; query?: string };

// A Router middleware taking an RFC 6750 bearer token from the Authorization header: verifyToken
// gives the token's user, which goes on the request as req.user<U>(), or null to refuse it. A
// request with no token, or one refused, is answered 401 with a Bearer challenge.
export function bearerAuth<U>(
  verifier: TokenVerifier<U>,
  options: AuthOptions = {},
): __AuthMiddleware {
  const realm = options.realm ?? "api";
  return async (req, next) => {
    const challenge = 'Bearer realm="' + realm.clone() + '"';
    const header = req.headers.get("authorization");
    if (header === null || !header.toLowerCase().startsWith("bearer "))
      return __authRefused(challenge);
    const token = header.slice(7).trim();
    if (token.length === 0)
      return __authRefused(challenge + ', error="invalid_request"');
    const user = await verifier.verifyToken(token);
    if (user === null)
      return __authRefused(challenge + ', error="invalid_token"');
    let authed = req;
    authed.setUser(user);
    const res = await next(authed);
    return res;
  };
}

// A Router middleware taking RFC 7617 Basic credentials from the Authorization header:
// verifyLogin gives the user for a username and password, which goes on the request as
// req.user<U>(), or null to refuse them. A request without credentials, or with ones refused, is
// answered 401 with a Basic challenge, so a browser asks for them.
export function basicAuth<U>(
  verifier: LoginVerifier<U>,
  options: AuthOptions = {},
): __AuthMiddleware {
  const realm = options.realm ?? "api";
  return async (req, next) => {
    const challenge = 'Basic realm="' + realm.clone() + '", charset="UTF-8"';
    const header = req.headers.get("authorization");
    if (header === null || !header.toLowerCase().startsWith("basic "))
      return __authRefused(challenge);
    const pair = __basicPair(header.slice(6).trim());
    if (pair === null) return __authRefused(challenge);
    const colon = pair.indexOf(":");
    const user = await verifier.verifyLogin(
      pair.slice(0, colon),
      pair.slice(colon + 1),
    );
    if (user === null) return __authRefused(challenge);
    let authed = req;
    authed.setUser(user);
    const res = await next(authed);
    return res;
  };
}

// A Router middleware taking an API key from a header, or a query parameter when options name one:
// verifyKey gives the key's user, which goes on the request as req.user<U>(), or null to refuse
// it. A request without a key, or with one refused, is answered 401.
export function apiKeyAuth<U>(
  verifier: KeyVerifier<U>,
  options: ApiKeyOptions = {},
): __AuthMiddleware {
  const header = (options.header ?? "x-api-key").toLowerCase();
  const query = options.query ?? "";
  return async (req, next) => {
    let key = req.headers.get(header.clone()) ?? "";
    if (key.length === 0 && query.length > 0) {
      const at = req.url.indexOf("?");
      if (at >= 0)
        key =
          new URLSearchParams(req.url.slice(at + 1).split("#")[0]).get(
            query.clone(),
          ) ?? "";
    }
    if (key.length === 0) return __authRefused("");
    const user = await verifier.verifyKey(key);
    if (user === null) return __authRefused("");
    let authed = req;
    authed.setUser(user);
    const res = await next(authed);
    return res;
  };
}

// The 401 a refused request gets, with the challenge as WWW-Authenticate when there is one.
function __authRefused(challenge: string): Response {
  let res = new Response("Unauthorized\n", { status: 401 });
  if (challenge.length > 0) res.headers.set("www-authenticate", challenge);
  return res;
}

// Basic credentials' "username:password", or null when they aren't base64 or hold no colon.
function __basicPair(encoded: string): string | null {
  if (!/^[A-Za-z0-9+/]+=*$/.test(encoded)) return null;
  try {
    const pair = new TextDecoder().decode(u8.fromBase64(encoded));
    return pair.includes(":") ? pair : null;
  } catch (e) {
    return null;
  }
}

// The role names on the user an auth middleware put on the request, read from its roles field
// as plain strings, so a role a type doesn't list is refused rather than failing the read; null
// when there is no user.
function __rolesOf(req: Ref<Request>): string[] | null {
  const user = req.user<{ roles?: string[] }>();
  if (user === null) return null;
  return user.roles ?? [];
}

function __roleNames<R extends string>(values: Ref<R[]>): string[] {
  let out: string[] = [];
  for (const v of values) {
    const name: string = v;
    out.push(name);
  }
  return out;
}

function __forbidden(): Response {
  return new Response("Forbidden\n", { status: 403 });
}

// A Router middleware letting through only a request whose user, as an auth middleware such as
// bearerAuth put it on the request, holds one of the roles: R is the program's union of role
// literals, so a misspelt role is a compile error. No user is a 401, and a user without the role a
// 403. The user's type carries its roles as `roles: R[]`.
export function requireRole<R extends string>(allowed: R[]): __AuthMiddleware {
  const want = __roleNames(allowed);
  return async (req, next) => {
    const held = __rolesOf(req);
    if (held === null) return __authRefused("");
    let ok = false;
    for (const r of held) if (want.includes(r)) ok = true;
    if (!ok) return __forbidden();
    const res = await next(req);
    return res;
  };
}

// Which actions each role may take, both unions of literals: a role missing from the grants, or a
// misspelt action, is a compile error.
export class Permissions<R extends string, A extends string> {
  private roles: string[] = [];
  private actions: string[][] = [];

  constructor(grants: Record<R, A[]>) {
    for (const [role, granted] of Object.entries(grants)) {
      this.roles.push(role);
      this.actions.push(__roleNames(granted));
    }
  }

  // Whether any of the user's roles may take the action.
  can(user: { roles: R[] }, action: A): boolean {
    const wanted: string = action;
    return Permissions.grants(
      this.roles,
      this.actions,
      __roleNames(user.roles),
      wanted,
    );
  }

  // A Router middleware letting through only a request whose user may take the action: no user is
  // a 401, and one whose roles don't grant it a 403.
  require(action: A): __AuthMiddleware {
    const roles = this.roles.clone();
    const actions = this.actions.clone();
    const wanted: string = action;
    return async (req, next) => {
      const held = __rolesOf(req);
      if (held === null) return __authRefused("");
      if (!Permissions.grants(roles, actions, held, wanted.clone()))
        return __forbidden();
      const res = await next(req);
      return res;
    };
  }

  private static grants(
    roles: Ref<string[]>,
    actions: Ref<string[][]>,
    held: Ref<string[]>,
    action: string,
  ): boolean {
    for (const r of held) {
      const at = roles.indexOf(r.clone());
      if (at >= 0 && actions[at as usize].includes(action)) return true;
    }
    return false;
  }
}

// A TOTP secret that isn't base32, or a code length, period or window out of range.
export class TotpError {
  name: string = "TotpError";
  message: string;
  constructor(message: string) {
    this.message = message;
  }
}

export type TotpAlgorithm = "sha1" | "sha256" | "sha512";
// digits is 6 by default, period 30 seconds and algorithm sha1, what authenticator apps assume; at
// is the time in milliseconds, now by default.
export type TotpOptions = {
  digits?: i64;
  period?: i64;
  algorithm?: TotpAlgorithm;
  at?: i64;
};
// window is how many periods either side of now a code may come from, 1 by default for clock
// drift; after is the step a code was last accepted at, so no code from it or before is accepted
// again.
export type VerifyTotpOptions = {
  digits?: i64;
  period?: i64;
  algorithm?: TotpAlgorithm;
  at?: i64;
  window?: i64;
  after?: i64;
};
export type TotpUriOptions = {
  issuer: string;
  account: string;
  digits?: i64;
  period?: i64;
  algorithm?: TotpAlgorithm;
};

const __BASE32 = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";

function __base32(bytes: Ref<u8[]>): string {
  let out = "";
  let buffer: i64 = 0;
  let bits: i64 = 0;
  for (const b of bytes) {
    buffer = ((buffer << 8) | (b as i64)) & 0xffff;
    bits += 8;
    while (bits >= 5) {
      bits -= 5;
      out += __BASE32[((buffer >> bits) & 31) as usize];
    }
  }
  if (bits > 0) out += __BASE32[((buffer << (5 - bits)) & 31) as usize];
  return out;
}

// Spaces, dashes and padding are skipped, as apps show secrets grouped.
function __unbase32(text: string): u8[] throws TotpError {
  let out: u8[] = [];
  let buffer: i64 = 0;
  let bits: i64 = 0;
  for (const c of text.toUpperCase()) {
    if (c === "=" || c === " " || c === "-") continue;
    const v = __BASE32.indexOf(c);
    if (v < 0)
      throw new TotpError(
        "the TOTP secret isn't base32: '" + c + "' isn't one of A-Z and 2-7",
      );
    buffer = ((buffer << 5) | v) & 0xffff;
    bits += 5;
    if (bits >= 8) {
      bits -= 8;
      out.push(((buffer >> bits) & 255) as u8);
    }
  }
  if (out.length < 10)
    throw new TotpError(
      "the TOTP secret is shorter than the 80 bits RFC 4226 requires",
    );
  return out;
}

function __totpShape(digits: i64, period: i64): void throws TotpError {
  if (digits < 6 || digits > 10)
    throw new TotpError(
      "a TOTP code has 6 to 10 digits, not " + String(digits),
    );
  if (period < 1)
    throw new TotpError(
      "a TOTP period is a positive number of seconds, not " + String(period),
    );
}

// RFC 4226's HOTP: the HMAC of the counter as 8 big-endian bytes, dynamically truncated.
function __hotp(
  key: Ref<u8[]>,
  counter: i64,
  digits: i64,
  algorithm: TotpAlgorithm,
): string {
  let msg: u8[] = new Array(8).fill(0 as u8);
  let c = counter;
  for (let i: i64 = 7; i >= 0; i--) {
    msg[i as usize] = (c & 255) as u8;
    c = c >> 8;
  }
  const mac = hmac(algorithm, key.clone(), msg);
  const off = (mac[mac.length - 1] & 15) as usize;
  const bin =
    (((mac[off] & 127) as i64) << 24) |
    ((mac[off + 1] as i64) << 16) |
    ((mac[off + 2] as i64) << 8) |
    (mac[off + 3] as i64);
  let mod: i64 = 1;
  for (let i: i64 = 0; i < digits; i++) mod *= 10;
  return String(bin % mod).padStart(digits as usize, "0");
}

// A new random TOTP secret of 20 bytes, the size RFC 4226 recommends, as base32.
export function totpSecret(): string {
  return __base32(randomBytes(20));
}

// The RFC 6238 code for the secret at the time options give, now by default.
export function totp(
  secret: string,
  options: TotpOptions = {},
): string throws TotpError {
  const digits = options.digits ?? 6;
  const period = options.period ?? 30;
  __totpShape(digits, period);
  const key = __unbase32(secret);
  return __hotp(
    key,
    (options.at ?? Date.now()) / 1000 / period,
    digits,
    options.algorithm ?? "sha1",
  );
}

// The time step the code belongs to when it is the secret's code within the window and after the
// step last accepted, or null. Store the step and pass it back as after, so a code can't be used
// twice.
export function verifyTotp(
  secret: string,
  code: string,
  options: VerifyTotpOptions = {},
): i64 | null throws TotpError {
  const digits = options.digits ?? 6;
  const period = options.period ?? 30;
  __totpShape(digits, period);
  const window = options.window ?? 1;
  if (window < 0 || window > 10)
    throw new TotpError(
      "a TOTP window is 0 to 10 periods, not " + String(window),
    );
  const key = __unbase32(secret);
  const given = code.trim().replaceAll(" ", "");
  if ((given.length as i64) !== digits || !/^[0-9]+$/.test(given)) return null;
  const now = (options.at ?? Date.now()) / 1000 / period;
  const after = options.after ?? -1;
  const enc = new TextEncoder();
  const a = enc.encode(given);
  let found: i64 | null = null;
  // Every step in the window is computed and compared, so the time taken says nothing of which matched.
  for (let step = now - window; step <= now + window; step++) {
    if (step <= after || step < 0) continue;
    const b = enc.encode(
      __hotp(key, step, digits, options.algorithm ?? "sha1"),
    );
    if (timingSafeEqual(a, b) && found === null) found = step;
  }
  return found;
}

// Percent-encoding of everything but RFC 3986's unreserved characters, so a space is %20, as
// authenticator apps read it, not +.
function __uriEncode(text: string): string {
  let out = "";
  for (const b of new TextEncoder().encode(text)) {
    const c = String.fromCharCode(b as u16);
    if (/^[A-Za-z0-9._~-]$/.test(c)) out += c;
    else out += "%" + (b as i64).toString(16).toUpperCase().padStart(2, "0");
  }
  return out;
}

// The otpauth:// URI an authenticator app enrolls from, usually shown as a QR code.
export function totpUri(
  secret: string,
  options: TotpUriOptions,
): string throws TotpError {
  const digits = options.digits ?? 6;
  const period = options.period ?? 30;
  __totpShape(digits, period);
  if (options.issuer.includes(":") || options.account.includes(":"))
    throw new TotpError(
      "a TOTP issuer or account can't hold ':', which separates them in the URI's label",
    );
  const key = __unbase32(secret);
  const issuer = __uriEncode(options.issuer);
  return (
    "otpauth://totp/" +
    issuer +
    ":" +
    __uriEncode(options.account) +
    "?secret=" +
    __base32(key) +
    "&issuer=" +
    issuer +
    "&algorithm=" +
    (options.algorithm ?? "sha1").toUpperCase() +
    "&digits=" +
    String(digits) +
    "&period=" +
    String(period)
  );
}

// RSA, P-256 and Ed25519 JWKs as PEM public keys, SPKI in DER as RFC 5280 lays it out.
export type Jwk = {
  kty: string;
  crv?: string;
  x?: string;
  y?: string;
  n?: string;
  e?: string;
  kid?: string;
  alg?: string;
  use?: string;
};

export class JwkError {
  name: string = "JwkError";
  message: string;
  constructor(message: string) {
    this.message = message;
  }
}

function __jwkBytes(name: string, part: string | null): u8[] throws JwkError {
  if (part === null || !/^[A-Za-z0-9_-]+$/.test(part))
    throw new JwkError("the JWK's '" + name + "' isn't base64url");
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
  for (let i: i64 = 0; i < (text.length as i64); i += 2)
    out.push(parseInt(text.slice(i, i + 2), 16)! as u8);
  return out;
}

// The JWK's public key as PEM: RSA from n and e, EC on P-256 from x and y, OKP on Ed25519 from x.
export function jwkToPem(jwk: Jwk): string throws JwkError {
  let spki: u8[] = [];
  if (jwk.kty === "RSA") {
    const n = __jwkBytes("n", jwk.n);
    const e = __jwkBytes("e", jwk.e);
    if (n.length < 256)
      throw new JwkError("the JWK's RSA key has under 2048 bits");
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
    if (x.length !== 32 || y.length !== 32)
      throw new JwkError("the JWK's P-256 x and y are 32 bytes each");
    spki = __hex("3059301306072a8648ce3d020106082a8648ce3d03010703420004");
    for (const b of x) spki.push(b);
    for (const b of y) spki.push(b);
  } else if (jwk.kty === "OKP" && jwk.crv === "Ed25519") {
    const x = __jwkBytes("x", jwk.x);
    if (x.length !== 32) throw new JwkError("the JWK's Ed25519 x is 32 bytes");
    spki = __hex("302a300506032b6570032100");
    for (const b of x) spki.push(b);
  } else
    throw new JwkError(
      "the JWK is kty RSA, EC on P-256 or OKP on Ed25519, not " +
        jwk.kty +
        (jwk.crv !== null ? " on " + jwk.crv! : ""),
    );
  const text = spki.toBase64();
  let pem = "-----BEGIN PUBLIC KEY-----\n";
  for (let i: i64 = 0; i < (text.length as i64); i += 64)
    pem = pem + text.slice(i, i + 64) + "\n";
  return pem + "-----END PUBLIC KEY-----\n";
}

// Why a signed token was refused, with a code to branch on: "malformed", "signature", "expired" or
// "payload"; or "key" and "ttl" when signing or verifying was asked wrongly.
export class TokenError {
  name: string = "TokenError";
  message: string;
  code: string;
  constructor(code: string, message: string) {
    this.code = code;
    this.message = message;
  }
}

// ttl is how many seconds the token lasts. purpose names what it is for, such as "reset" or
// "confirm-email": a token made for one purpose doesn't verify for another under the same secret.
export type SignTokenOptions = {
  secret: string | u8[];
  ttl: i64;
  purpose?: string;
};
export type VerifyTokenOptions = { secret: string | u8[]; purpose?: string };

// The purpose is in the MAC rather than the body, so the body alone can't be read to learn it, and
// the NUL bytes keep one purpose from running into the body.
function __tokenMac(
  secret: Ref<string | u8[]>,
  purpose: string,
  body: string,
): u8[] throws TokenError {
  const enc = new TextEncoder();
  const k: u8[] =
    typeof secret === "string" ? enc.encode(secret) : secret.clone();
  if (k.length < 16)
    throw new TokenError(
      "key",
      "a token secret needs at least 16 bytes, this has " + String(k.length),
    );
  return hmac(
    "sha256",
    k,
    enc.encode("fish-token\u{0}" + purpose + "\u{0}" + body),
  );
}

// A URL-safe token holding the payload, which serializes as JSON, and when it expires, signed with
// HMAC-SHA256 under the secret: for magic links, password resets and email confirmations. The
// payload is readable by whoever holds the token; it is signed, not encrypted.
export function signToken<T>(
  payload: Ref<T>,
  options: SignTokenOptions,
): string throws TokenError {
  if (options.ttl <= 0)
    throw new TokenError(
      "ttl",
      "a token's ttl is a positive number of seconds, not " +
        String(options.ttl),
    );
  const body = __b64url(
    new TextEncoder().encode(
      '{"exp":' +
        String(Date.now() + options.ttl * 1000) +
        ',"payload":' +
        JSON.stringify(payload) +
        "}",
    ),
  );
  return (
    body +
    "." +
    __b64url(__tokenMac(options.secret, options.purpose ?? "", body))
  );
}

// The payload as T, once the token's signature checks under the secret and purpose and it hasn't
// expired. A token stays valid until then however often it is used; one that must work once, such
// as a reset link, also needs its use recorded, or something in the payload the use changes.
export function verifyToken<T>(
  token: string,
  options: VerifyTokenOptions,
): T throws TokenError {
  const dot = token.indexOf(".");
  const body = dot < 0 ? token : token.slice(0, dot);
  const sig = dot < 0 ? "" : token.slice(dot + 1);
  if (
    dot < 0 ||
    !/^[A-Za-z0-9_-]+$/.test(body) ||
    !/^[A-Za-z0-9_-]{43}$/.test(sig)
  )
    throw new TokenError(
      "malformed",
      "a signed token is two base64url parts separated by '.'",
    );
  const want = __tokenMac(options.secret, options.purpose ?? "", body);
  let given: u8[] = [];
  try {
    given = u8.fromBase64(sig, { alphabet: "base64url" });
  } catch (e) {
    throw new TokenError("malformed", "the token's signature isn't base64url");
  }
  if (!timingSafeEqual(given, want))
    throw new TokenError(
      "signature",
      "the token's signature doesn't match: it was changed, or made with another secret or for another purpose",
    );
  let text = "";
  try {
    text = new TextDecoder().decode(
      u8.fromBase64(body, { alphabet: "base64url" }),
    );
  } catch (e) {
    throw new TokenError("malformed", "the token's body isn't base64url");
  }
  let parsed: { exp: i64; payload: T } | null = null;
  try {
    parsed = JSON.parse<{ exp: i64; payload: T }>(text);
  } catch (e) {
    throw new TokenError(
      "payload",
      "the token's payload doesn't fit the type asked for: " + e.message,
    );
  }
  const p = parsed!;
  if (Date.now() >= p.exp)
    throw new TokenError(
      "expired",
      "the token expired at " + new Date(p.exp).toISOString(),
    );
  return p.payload;
}
