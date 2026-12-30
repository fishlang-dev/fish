import { randomBytes, timingSafeEqual } from "std:crypto";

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

export type PasswordAlgorithm = "argon2id" | "argon2i" | "argon2d" | "bcrypt";
export type PasswordOptions = {
  algorithm?: string;
  memoryCost?: i64;
  timeCost?: i64;
  cost?: i64;
};
export type PasswordHashOptions = string | PasswordOptions;

type ParsedPasswordOptions = {
  algorithm: "argon2id" | "bcrypt";
  memoryCost: i64;
  timeCost: i64;
  cost: i64;
};

// Blowfish P-array (18 words) and S-boxes (1024 words) from the hex digits of pi - 3, big-endian.
const BCRYPT_PI_B64 =
  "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";

const BCRYPT_B64 =
  "./ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789";

function passwordBytes(password: string | u8[]): u8[] {
  return typeof password === "string"
    ? new TextEncoder().encode(password)
    : password.clone();
}

function passwordBytesOrOne(b: Ref<u8[]>): u8[] {
  return b.length === 0 ? [0 as u8] : b.clone();
}

function passwordCryptoMissing(): string {
  return unsafe { fromCString(fsh_rt_crypto_missing()) };
}

function argon2idDerive(
  password: Ref<u8[]>,
  salt: Ref<u8[]>,
  memoryCost: i64,
  timeCost: i64,
  parallelism: i64,
  length: i64,
): u8[] throws Error {
  const p = passwordBytesOrOne(password);
  let out: u8[] = new Array(length).fill(0 as u8);
  const ok = unsafe {
    fsh_rt_crypto_kdf(
      0,
      ptrOf(p[0]),
      password.length as i64,
      ptrOf(salt[0]),
      salt.length as i64,
      memoryCost,
      timeCost,
      parallelism,
      mutPtrOf(out[0]),
      length,
    )
  };
  if (ok === -2)
    throw new Error("password hashing needs OpenSSL: " + passwordCryptoMissing());
  if (ok === -1)
    throw new Error(
      "argon2id needs OpenSSL 3.2 or newer; upgrade it and build the program again",
    );
  if (ok !== 1) throw new Error("OpenSSL refused the argon2id parameters");
  return out;
}

function argon2idHash(
  password: Ref<u8[]>,
  memoryCost: i64,
  timeCost: i64,
): string throws Error {
  const salt = randomBytes(16);
  const hash = argon2idDerive(password, salt, memoryCost, timeCost, 1, 32);
  return (
    "$argon2id$v=19$m=" +
    memoryCost +
    ",t=" +
    timeCost +
    ",p=1$" +
    salt.toBase64({ omitPadding: true }) +
    "$" +
    hash.toBase64({ omitPadding: true })
  );
}

function phcDecodeBytes(text: string): u8[] | null {
  if (!/^[A-Za-z0-9+/]+$/.test(text)) return null;
  try {
    return u8.fromBase64(text);
  } catch (_e) {
    return null;
  }
}

function argon2idVerify(
  password: Ref<u8[]>,
  hash: string,
): boolean throws Error {
  const f = hash.split("$");
  if (
    f.length !== 6 ||
    f[0] !== "" ||
    f[1] !== "argon2id" ||
    f[2] !== "v=19"
  )
    return false;
  const parts = f[3].split(",");
  if (parts.length !== 3) return false;
  const names = ["m", "t", "p"];
  let params: i64[] = [];
  for (let i: usize = 0; i < 3; i++) {
    const kv = parts[i].split("=");
    if (kv.length !== 2 || kv[0] !== names[i] || !/^[0-9]{1,10}$/.test(kv[1]))
      return false;
    const n = parseInt(kv[1]);
    if (n === null) return false;
    params.push(n);
  }
  const m = params[0];
  const t = params[1];
  const p = params[2];
  if (m < 8 || m > 4194304 || t < 1 || t > 1000 || p < 1 || p > 255)
    return false;
  const salt = phcDecodeBytes(f[4]);
  const want = phcDecodeBytes(f[5]);
  if (salt === null || want === null) return false;
  if (salt.length < 8 || want.length < 16 || want.length > 128) return false;
  const got = argon2idDerive(password, salt, m, t, p, want.length as i64);
  return timingSafeEqual(got, want);
}

function bcryptBase64Encode(data: Ref<u8[]>, length: usize): string {
  let out = "";
  let i: usize = 0;
  while (i < length) {
    let c1: u32 = data[i] as u32;
    i++;
    out += BCRYPT_B64[((c1 >> 2) & 0x3f) as usize];
    c1 = (c1 & 0x03) << 4;
    if (i >= length) {
      out += BCRYPT_B64[(c1 & 0x3f) as usize];
      break;
    }
    const c2: u32 = data[i] as u32;
    i++;
    c1 = c1 | ((c2 >> 4) & 0x0f);
    out += BCRYPT_B64[(c1 & 0x3f) as usize];
    c1 = (c2 & 0x0f) << 2;
    if (i >= length) {
      out += BCRYPT_B64[(c1 & 0x3f) as usize];
      break;
    }
    const c3: u32 = data[i] as u32;
    i++;
    c1 = c1 | ((c3 >> 6) & 0x03);
    out += BCRYPT_B64[(c1 & 0x3f) as usize];
    out += BCRYPT_B64[(c3 & 0x3f) as usize];
  }
  return out;
}

function bcryptBase64Decode(text: string, maxLen: usize): u8[] | null {
  let out: u8[] = [];
  let i: usize = 0;
  const n = text.length;
  while (i < n && out.length < maxLen) {
    const c1 = BCRYPT_B64.indexOf(text[i]);
    i++;
    if (c1 < 0 || i >= n) return null;
    const c2 = BCRYPT_B64.indexOf(text[i]);
    i++;
    if (c2 < 0) return null;
    out.push((((c1 << 2) | (c2 >> 4)) & 0xff) as u8);
    if (out.length >= maxLen || i >= n) break;
    const c3 = BCRYPT_B64.indexOf(text[i]);
    i++;
    if (c3 < 0) return null;
    out.push(((((c2 & 0x0f) << 4) | (c3 >> 2)) & 0xff) as u8);
    if (out.length >= maxLen || i >= n) break;
    const c4 = BCRYPT_B64.indexOf(text[i]);
    i++;
    if (c4 < 0) return null;
    out.push(((((c3 & 0x03) << 6) | c4) & 0xff) as u8);
  }
  // Verify any remaining characters belong to the bcrypt base64 alphabet.
  while (i < n) {
    if (BCRYPT_B64.indexOf(text[i]) < 0) return null;
    i++;
  }
  return out.length === maxLen ? out : null;
}

function bcryptEncipher(
  p: Ref<u32[]>,
  s: Ref<u32[]>,
  lr: Mut<u32[]>,
  off: usize,
): void {
  let l: u32 = lr[off] ^ p[0];
  let r: u32 = lr[off + 1];
  for (let i: usize = 1; i <= 15; i += 2) {
    let f: u32 = s[((l >> 24) & 0xff) as usize].wrappingAdd(
      s[256 + (((l >> 16) & 0xff) as usize)],
    );
    f = (f ^ s[512 + (((l >> 8) & 0xff) as usize)]).wrappingAdd(
      s[768 + ((l & 0xff) as usize)],
    );
    r = r ^ f ^ p[i];
    f = s[((r >> 24) & 0xff) as usize].wrappingAdd(
      s[256 + (((r >> 16) & 0xff) as usize)],
    );
    f = (f ^ s[512 + (((r >> 8) & 0xff) as usize)]).wrappingAdd(
      s[768 + ((r & 0xff) as usize)],
    );
    l = l ^ f ^ p[i + 1];
  }
  lr[off] = r ^ p[17];
  lr[off + 1] = l;
}

function bcryptKeyXorP(p: Mut<u32[]>, key: Ref<u8[]>): void {
  let ki: usize = 0;
  const klen = key.length;
  for (let i: usize = 0; i < 18; i++) {
    let w: u32 = 0;
    for (let j: usize = 0; j < 4; j++) {
      w = (w << 8) | (key[ki] as u32);
      ki++;
      if (ki >= klen) ki = 0;
    }
    p[i] = p[i] ^ w;
  }
}

function bcryptExpandState(
  p: Mut<u32[]>,
  s: Mut<u32[]>,
  salt: Ref<u8[]>,
  key: Ref<u8[]>,
): void {
  bcryptKeyXorP(p, key);
  let sw: u32[] = [0, 0, 0, 0];
  for (let i: usize = 0; i < 4; i++) {
    const o = i * 4;
    sw[i] =
      ((salt[o] as u32) << 24) |
      ((salt[o + 1] as u32) << 16) |
      ((salt[o + 2] as u32) << 8) |
      (salt[o + 3] as u32);
  }
  let lr: u32[] = [0, 0];
  let si: usize = 0;
  for (let i: usize = 0; i < 18; i += 2) {
    lr[0] = lr[0] ^ sw[si];
    lr[1] = lr[1] ^ sw[si + 1];
    si = (si + 2) & 3;
    bcryptEncipher(p, s, lr, 0);
    p[i] = lr[0];
    p[i + 1] = lr[1];
  }
  for (let i: usize = 0; i < 1024; i += 2) {
    lr[0] = lr[0] ^ sw[si];
    lr[1] = lr[1] ^ sw[si + 1];
    si = (si + 2) & 3;
    bcryptEncipher(p, s, lr, 0);
    s[i] = lr[0];
    s[i + 1] = lr[1];
  }
}

function bcryptExpandKey(
  p: Mut<u32[]>,
  s: Mut<u32[]>,
  key: Ref<u8[]>,
): void {
  bcryptKeyXorP(p, key);
  let lr: u32[] = [0, 0];
  for (let i: usize = 0; i < 18; i += 2) {
    bcryptEncipher(p, s, lr, 0);
    p[i] = lr[0];
    p[i + 1] = lr[1];
  }
  for (let i: usize = 0; i < 1024; i += 2) {
    bcryptEncipher(p, s, lr, 0);
    s[i] = lr[0];
    s[i + 1] = lr[1];
  }
}

function bcryptRaw(password: Ref<u8[]>, salt: Ref<u8[]>, cost: i64): u8[] {
  const truncated = password.length > 72 ? 72 : password.length;
  let key: u8[] = [];
  for (let i: usize = 0; i < truncated; i++) key.push(password[i]);
  if (key.length < 72) key.push(0 as u8);
  let pi: u8[] = [];
  try {
    pi = u8.fromBase64(BCRYPT_PI_B64);
  } catch (_e) {
    return [];
  }
  let p: u32[] = new Array(18).fill(0 as u32);
  let s: u32[] = new Array(1024).fill(0 as u32);
  for (let i: usize = 0; i < 18; i++) {
    const o = i * 4;
    p[i] =
      ((pi[o] as u32) << 24) |
      ((pi[o + 1] as u32) << 16) |
      ((pi[o + 2] as u32) << 8) |
      (pi[o + 3] as u32);
  }
  for (let i: usize = 0; i < 1024; i++) {
    const o = (18 + i) * 4;
    s[i] =
      ((pi[o] as u32) << 24) |
      ((pi[o + 1] as u32) << 16) |
      ((pi[o + 2] as u32) << 8) |
      (pi[o + 3] as u32);
  }
  bcryptExpandState(p, s, salt, key);
  const rounds: i64 = (1 as i64) << cost;
  for (let r: i64 = 0; r < rounds; r++) {
    bcryptExpandKey(p, s, key);
    bcryptExpandKey(p, s, salt);
  }
  // "OrpheanBeholderScryDoubt" as 6 big-endian 32-bit words.
  let c: u32[] = [
    0x4f727068,
    0x65616e42,
    0x65686f6c,
    0x64657253,
    0x63727944,
    0x6f756274,
  ];
  for (let i: usize = 0; i < 64; i++) {
    bcryptEncipher(p, s, c, 0);
    bcryptEncipher(p, s, c, 2);
    bcryptEncipher(p, s, c, 4);
  }
  let out: u8[] = new Array(23).fill(0 as u8);
  for (let i: usize = 0; i < 23; i++) {
    const w = c[i >> 2];
    const shift = (3 - (i & 3)) * 8;
    out[i] = ((w >> (shift as u32)) & 0xff) as u8;
  }
  return out;
}

function bcryptHash(password: Ref<u8[]>, cost: i64): string {
  const salt = randomBytes(16);
  const digest = bcryptRaw(password, salt, cost);
  const costStr = cost < 10 ? "0" + cost : "" + cost;
  return (
    "$2b$" +
    costStr +
    "$" +
    bcryptBase64Encode(salt, 16) +
    bcryptBase64Encode(digest, 23)
  );
}

function bcryptVerify(password: Ref<u8[]>, hash: string): boolean {
  if (hash.length !== 60) return false;
  const prefix = hash.slice(0, 4);
  if (prefix !== "$2a$" && prefix !== "$2b$" && prefix !== "$2y$")
    return false;
  if (hash[6] !== "$") return false;
  const costText = hash.slice(4, 6);
  if (!/^[0-9]{2}$/.test(costText)) return false;
  const cost = parseInt(costText);
  if (cost === null || cost < 4 || cost > 31) return false;
  const salt = bcryptBase64Decode(hash.slice(7, 29), 16);
  const want = bcryptBase64Decode(hash.slice(29, 60), 23);
  if (salt === null || want === null) return false;
  const got = bcryptRaw(password, salt, cost);
  return timingSafeEqual(got, want);
}

function parsePasswordOptions(
  options: PasswordHashOptions | null,
): ParsedPasswordOptions throws Error {
  let alg = "argon2id";
  let memoryCost: i64 = 65536;
  let timeCost: i64 = 2;
  let cost: i64 = 10;
  if (options !== null) {
    if (typeof options === "string") {
      alg = options;
    } else {
      if (options.algorithm !== undefined) alg = options.algorithm;
      if (options.memoryCost !== undefined) memoryCost = options.memoryCost;
      if (options.timeCost !== undefined) timeCost = options.timeCost;
      if (options.cost !== undefined) cost = options.cost;
    }
  }
  if (alg === "argon2id") {
    if (memoryCost < 8 || memoryCost > 4194304)
      throw new Error(
        "argon2id memoryCost must be between 8 and 4194304 (KiB)",
      );
    if (timeCost < 1 || timeCost > 1000)
      throw new Error("argon2id timeCost must be between 1 and 1000");
    return { algorithm: "argon2id", memoryCost, timeCost, cost };
  }
  if (alg === "bcrypt") {
    if (cost < 4 || cost > 31)
      throw new Error("bcrypt cost must be between 4 and 31");
    return { algorithm: "bcrypt", memoryCost, timeCost, cost };
  }
  if (alg === "argon2i" || alg === "argon2d")
    throw new Error(
      "Password algorithm '" +
        alg +
        "' is not supported; use 'argon2id' or 'bcrypt'",
    );
  throw new Error("Unknown password algorithm: " + alg);
}

function parseVerifyAlgorithm(
  algorithm: string | null,
): "argon2id" | "bcrypt" | null throws Error {
  if (algorithm === null) return null;
  if (algorithm === "argon2id") return "argon2id";
  if (algorithm === "bcrypt") return "bcrypt";
  if (algorithm === "argon2i" || algorithm === "argon2d")
    throw new Error(
      "Password algorithm '" +
        algorithm +
        "' is not supported; use 'argon2id' or 'bcrypt'",
    );
  throw new Error("Unknown password algorithm: " + algorithm);
}

function passwordHashParsed(
  pw: Ref<u8[]>,
  opts: Ref<ParsedPasswordOptions>,
): string throws Error {
  if (opts.algorithm === "bcrypt") return bcryptHash(pw, opts.cost);
  return argon2idHash(pw, opts.memoryCost, opts.timeCost);
}

function passwordVerifyParsed(
  pw: Ref<u8[]>,
  hash: string,
  alg: "argon2id" | "bcrypt" | null,
): boolean throws Error {
  if (hash.startsWith("$argon2id$")) {
    if (alg === "bcrypt") return false;
    return argon2idVerify(pw, hash);
  }
  if (
    hash.startsWith("$2a$") ||
    hash.startsWith("$2b$") ||
    hash.startsWith("$2y$")
  ) {
    if (alg === "argon2id") return false;
    return bcryptVerify(pw, hash);
  }
  return false;
}

// Bun.password: password hashing and verification with argon2id (default) and bcrypt ($2b$).
export class BunPassword {
  async hash(
    password: string | u8[],
    options?: PasswordHashOptions,
  ): Promise<string> throws Error {
    const pw = passwordBytes(password);
    const parsed = parsePasswordOptions(options);
    return await spawnBlocking(() => passwordHashParsed(pw, parsed));
  }

  hashSync(
    password: string | u8[],
    options?: PasswordHashOptions,
  ): string throws Error {
    const pw = passwordBytes(password);
    const parsed = parsePasswordOptions(options);
    return passwordHashParsed(pw, parsed);
  }

  async verify(
    password: string | u8[],
    hash: string,
    algorithm?: string,
  ): Promise<boolean> throws Error {
    const pw = passwordBytes(password);
    const alg = parseVerifyAlgorithm(algorithm);
    return await spawnBlocking(() => passwordVerifyParsed(pw, hash, alg));
  }

  verifySync(
    password: string | u8[],
    hash: string,
    algorithm?: string,
  ): boolean throws Error {
    const pw = passwordBytes(password);
    const alg = parseVerifyAlgorithm(algorithm);
    return passwordVerifyParsed(pw, hash, alg);
  }
}

const passwording = new BunPassword();
export { passwording as password };
