import {
  __decodeText,
  getRandomValues,
  hmac,
  randomBytes,
  randomUUID,
  sha1,
  sha256,
  sha384,
  sha512,
  timingSafeEqual,
} from "./crypto.fsh";
import {
  createCipheriv,
  createDecipheriv,
  createPrivateKey,
  createPublicKey,
  DecryptError,
  generateKeyPair,
  hkdf,
  KeyError,
  KeyObject,
  pbkdf2,
  sign,
  verify,
  type JsonWebKey,
  type KdfDigest,
  type KeyType,
} from "./crypto-openssl.fsh";

export type KeyUsage =
  | "encrypt"
  | "decrypt"
  | "sign"
  | "verify"
  | "deriveKey"
  | "deriveBits"
  | "wrapKey"
  | "unwrapKey";

export type KeyFormat = "raw" | "pkcs8" | "spki" | "jwk";

export type SubtleKeyType = "secret" | "private" | "public";

export type SubtleHashAlgorithm = string | { name: string };

export type SubtleKeyAlgorithm = {
  name: string;
  length?: i64;
  hash?: { name: string };
  namedCurve?: string;
};

export type SubtleJsonWebKey = {
  kty: string;
  crv?: string;
  x?: string;
  y?: string;
  d?: string;
  k?: string;
  alg?: string;
  ext?: boolean;
  key_ops?: string[];
  use?: string;
};

export type AesGcmParams = {
  name: string;
  iv: u8[];
  additionalData?: u8[];
  tagLength?: i64;
};

export type SubtleAlgorithmParam =
  | string
  | {
      name: string;
      hash?: SubtleHashAlgorithm;
      length?: i64;
      namedCurve?: string;
    };

export type SubtleDeriveParams = {
  name: string;
  salt: u8[];
  hash: SubtleHashAlgorithm;
  iterations?: i64;
  info?: u8[];
};

// Error subclass with standard Web Crypto DOMException names
// (InvalidAccessError, DataError, NotSupportedError, OperationError, SyntaxError).
export class SubtleError extends Error {
  constructor(name: string, message: string) {
    super(message);
    this.name = name;
  }
}

// Constructs an Error carrying a standard Web Crypto DOMException name. Returns Error rather
// than SubtleError because Fish class inheritance embeds the superclass (E0704), so async
// callers and test() blocks expecting Error can propagate SubtleCrypto throws directly.
function subtleErr(name: string, message: string): Error {
  let err = new Error(message);
  err.name = name;
  return err;
}

// Opaque Web Crypto key. Key material stays private inside `#secret` and `#pem` and is never
// exposed except through `subtle.exportKey` when `extractable` is true.
export class CryptoKey {
  readonly type: SubtleKeyType;
  readonly extractable: boolean;
  readonly algorithm: SubtleKeyAlgorithm;
  readonly usages: KeyUsage[];
  #secret: u8[] | null;
  #pem: string | null;

  constructor(
    type: SubtleKeyType,
    extractable: boolean,
    algorithm: SubtleKeyAlgorithm,
    usages: KeyUsage[],
    secret: u8[] | null,
    pem: string | null,
  ) {
    this.type = type;
    this.extractable = extractable;
    this.algorithm = algorithm;
    this.usages = usages;
    this.#secret = secret;
    this.#pem = pem;
  }

  __secretBytes(): u8[] | null {
    const s: Ref<u8[] | null> = this.#secret;
    return s === null ? null : s.clone();
  }

  __pemString(): string | null {
    return this.#pem;
  }
}

export type CryptoKeyPair = {
  publicKey: CryptoKey;
  privateKey: CryptoKey;
};

type NormalizedHash = {
  web: "SHA-1" | "SHA-256" | "SHA-384" | "SHA-512";
  node: KdfDigest;
  bits: i64;
  blockBytes: i64;
  jwkHmacAlg: string;
};

function subtleNormalizeHashName(raw: string): NormalizedHash throws Error {
  const upper = raw.toUpperCase();
  if (upper === "SHA-1") {
    return {
      web: "SHA-1",
      node: "sha1",
      bits: 160,
      blockBytes: 64,
      jwkHmacAlg: "HS1",
    };
  }
  if (upper === "SHA-256") {
    return {
      web: "SHA-256",
      node: "sha256",
      bits: 256,
      blockBytes: 64,
      jwkHmacAlg: "HS256",
    };
  }
  if (upper === "SHA-384") {
    return {
      web: "SHA-384",
      node: "sha384",
      bits: 384,
      blockBytes: 128,
      jwkHmacAlg: "HS384",
    };
  }
  if (upper === "SHA-512") {
    return {
      web: "SHA-512",
      node: "sha512",
      bits: 512,
      blockBytes: 128,
      jwkHmacAlg: "HS512",
    };
  }
  throw subtleErr(
    "NotSupportedError",
    "Unsupported digest algorithm '" + raw + "'",
  );
}

function subtleNormalizeHash(alg: SubtleHashAlgorithm): NormalizedHash throws Error {
  return subtleNormalizeHashName(typeof alg === "string" ? alg : alg.name);
}

function subtleAlgName(alg: Ref<SubtleAlgorithmParam>): string {
  return typeof alg === "string" ? alg : alg.name;
}

function subtleToKeyUsage(u: string): KeyUsage | null {
  if (u === "encrypt") return "encrypt";
  if (u === "decrypt") return "decrypt";
  if (u === "sign") return "sign";
  if (u === "verify") return "verify";
  if (u === "deriveKey") return "deriveKey";
  if (u === "deriveBits") return "deriveBits";
  if (u === "wrapKey") return "wrapKey";
  if (u === "unwrapKey") return "unwrapKey";
  return null;
}

function subtleValidateUsages(
  allowed: Ref<KeyUsage[]>,
  requested: Ref<string[]>,
  allowEmpty: boolean,
): KeyUsage[] throws Error {
  let out: KeyUsage[] = [];
  for (const raw of requested) {
    const u = subtleToKeyUsage(raw);
    if (u === null || !allowed.includes(u)) {
      throw subtleErr(
        "InvalidAccessError",
        "Unsupported key usage '" + raw + "' for this key",
      );
    }
    if (!out.includes(u)) out.push(u);
  }
  if (!allowEmpty && out.length === 0) {
    throw subtleErr(
      "SyntaxError",
      "Key usages cannot be empty for this key",
    );
  }
  return out;
}

function subtleRequireUsage(
  key: Ref<CryptoKey>,
  usage: KeyUsage,
): void throws Error {
  if (!key.usages.includes(usage)) {
    throw subtleErr(
      "InvalidAccessError",
      "CryptoKey does not allow '" + usage + "'",
    );
  }
}

function subtleRequireAlg(
  key: Ref<CryptoKey>,
  expected: string,
): void throws Error {
  if (key.algorithm.name !== expected) {
    throw subtleErr(
      "InvalidAccessError",
      "CryptoKey algorithm '" +
        key.algorithm.name +
        "' does not match '" +
        expected +
        "'",
    );
  }
}

function subtleDerToPem(label: string, der: Ref<u8[]>): string {
  const b64 = der.toBase64();
  let lines: string[] = ["-----BEGIN " + label + "-----"];
  let i: i64 = 0;
  const n = b64.length as i64;
  while (i < n) {
    const end = i + 64 < n ? i + 64 : n;
    lines.push(b64.slice(i, end));
    i = end;
  }
  lines.push("-----END " + label + "-----");
  return lines.join("\n") + "\n";
}

function subtlePemToDer(pem: string): u8[] throws Error {
  let body = "";
  for (const line of pem.split("\n")) {
    const trimmed = line.trim();
    if (trimmed === "" || trimmed.startsWith("-----")) continue;
    body += trimmed;
  }
  if (body.length === 0) {
    throw subtleErr("DataError", "Empty PEM key payload");
  }
  return __decodeText(body, "base64");
}

function subtleDecodeBase64Url(s: string, field: string): u8[] throws Error {
  if (s.length === 0 || s.length % 4 === 1 || !/^[A-Za-z0-9_-]+$/.test(s)) {
    throw subtleErr(
      "DataError",
      "JWK field '" + field + "' is not valid base64url",
    );
  }
  try {
    return u8.fromBase64(s, { alphabet: "base64url" });
  } catch (_e) {
    throw subtleErr(
      "DataError",
      "JWK field '" + field + "' is not valid base64url",
    );
  }
}

function subtleToBase64Url(bytes: Ref<u8[]>): string {
  return bytes.toBase64({ alphabet: "base64url", omitPadding: true });
}

function subtleCheckJwkMeta(
  jwk: Ref<SubtleJsonWebKey>,
  extractable: boolean,
  requestedUsages: Ref<KeyUsage[]>,
  expectedUse: string,
): void throws Error {
  if (jwk.ext === false && extractable) {
    throw subtleErr(
      "DataError",
      "JWK has ext: false and cannot be imported as extractable",
    );
  }
  if (jwk.use !== undefined && jwk.use !== expectedUse) {
    throw subtleErr(
      "DataError",
      "JWK use '" + jwk.use + "' is not compatible with '" + expectedUse + "'",
    );
  }
  const ops: Ref<string[] | undefined> = jwk.key_ops;
  if (ops !== undefined) {
    for (const u of requestedUsages) {
      if (!ops.includes(u)) {
        throw subtleErr(
          "DataError",
          "Requested usage '" + u + "' is not permitted by JWK key_ops",
        );
      }
    }
  }
}

// Convert OpenSSL ASN.1 DER ECDSA P-256 signature to Web Crypto's 64-byte IEEE P1363 (r || s).
function subtleDerToP1363(der: Ref<u8[]>): u8[] throws Error {
  if (der.length < 8 || der[0] !== 0x30) {
    throw subtleErr("OperationError", "Invalid DER ECDSA signature");
  }
  const seqLen = der[1] as usize;
  if (2 + seqLen !== der.length) {
    throw subtleErr("OperationError", "Invalid DER ECDSA sequence length");
  }
  let pos: usize = 2;
  if (pos + 2 > der.length || der[pos] !== 0x02) {
    throw subtleErr("OperationError", "Invalid DER ECDSA r integer tag");
  }
  const rLen = der[pos + 1] as usize;
  const rStart = pos + 2;
  const rEnd = rStart + rLen;
  if (rLen === 0 || rEnd + 2 > der.length || der[rEnd] !== 0x02) {
    throw subtleErr("OperationError", "Invalid DER ECDSA s integer tag");
  }
  const sLen = der[rEnd + 1] as usize;
  const sStart = rEnd + 2;
  const sEnd = sStart + sLen;
  if (sLen === 0 || sEnd !== der.length) {
    throw subtleErr("OperationError", "Invalid DER ECDSA s integer length");
  }

  let out: u8[] = new Array(64).fill(0 as u8);
  let rOff = rStart;
  let rRem = rLen;
  while (rRem > 32 && der[rOff] === 0) {
    rOff++;
    rRem--;
  }
  if (rRem > 32) {
    throw subtleErr("OperationError", "DER ECDSA r exceeds 32 bytes");
  }
  const rPad = 32 - rRem;
  for (let i: usize = 0; i < rRem; i++) {
    out[rPad + i] = der[rOff + i];
  }

  let sOff = sStart;
  let sRem = sLen;
  while (sRem > 32 && der[sOff] === 0) {
    sOff++;
    sRem--;
  }
  if (sRem > 32) {
    throw subtleErr("OperationError", "DER ECDSA s exceeds 32 bytes");
  }
  const sPad = 32 - sRem;
  for (let i: usize = 0; i < sRem; i++) {
    out[32 + sPad + i] = der[sOff + i];
  }
  return out;
}

function subtleEncodeAsn1Int(bytes: Ref<u8[]>): u8[] {
  let start: usize = 0;
  while (start + 1 < bytes.length && bytes[start] === 0) {
    start++;
  }
  let out: u8[] = [];
  if ((bytes[start] & 0x80) !== 0) {
    out.push(0 as u8);
  }
  for (let i = start; i < bytes.length; i++) {
    out.push(bytes[i]);
  }
  return out;
}

// Convert Web Crypto's 64-byte IEEE P1363 (r || s) signature to ASN.1 DER for OpenSSL verification.
function subtleP1363ToDer(sig: Ref<u8[]>): u8[] | null {
  if (sig.length !== 64) return null;
  const rDer = subtleEncodeAsn1Int(sig.slice(0, 32));
  const sDer = subtleEncodeAsn1Int(sig.slice(32, 64));
  const seqLen = 2 + rDer.length + 2 + sDer.length;
  let out: u8[] = [0x30 as u8, seqLen as u8, 0x02 as u8, rDer.length as u8];
  for (const b of rDer) out.push(b);
  out.push(0x02 as u8);
  out.push(sDer.length as u8);
  for (const b of sDer) out.push(b);
  return out;
}

function subtleAsymmetricKeyObject(
  key: Ref<CryptoKey>,
): KeyObject throws Error {
  const pem = key.__pemString();
  if (pem === null) {
    throw subtleErr("InvalidAccessError", "Key has no asymmetric material");
  }
  const kind: KeyType = key.algorithm.name === "Ed25519" ? "ed25519" : "ec";
  return new KeyObject(key.type === "private" ? "private" : "public", kind, pem);
}

const AES_GCM_USAGES: KeyUsage[] = [
  "encrypt",
  "decrypt",
  "wrapKey",
  "unwrapKey",
];
const HMAC_USAGES: KeyUsage[] = ["sign", "verify"];
const SIGN_ONLY_USAGES: KeyUsage[] = ["sign"];
const VERIFY_ONLY_USAGES: KeyUsage[] = ["verify"];
const ASYM_PAIR_USAGES: KeyUsage[] = ["sign", "verify"];
const KDF_USAGES: KeyUsage[] = ["deriveBits", "deriveKey"];

export class SubtleCrypto {
  async digest(
    algorithm: SubtleHashAlgorithm,
    data: u8[],
  ): Promise<ArrayBuffer> throws Error {
    const hash = subtleNormalizeHash(algorithm);
    if (hash.node === "sha1") return sha1(data);
    if (hash.node === "sha256") return sha256(data);
    if (hash.node === "sha384") return sha384(data);
    return sha512(data);
  }

  async generateKey(
    algorithm:
      | { name: string; length: i64 }
      | { name: string; hash: SubtleHashAlgorithm; length?: i64 },
    extractable: boolean,
    keyUsages: string[],
  ): Promise<CryptoKey> throws Error;
  async generateKey(
    algorithm: string | { name: string; namedCurve?: string },
    extractable: boolean,
    keyUsages: string[],
  ): Promise<CryptoKeyPair> throws Error;
  async generateKey(
    algorithm: SubtleAlgorithmParam,
    extractable: boolean,
    keyUsages: string[],
  ): Promise<CryptoKey | CryptoKeyPair> throws Error {
    const rawName = subtleAlgName(algorithm);
    const upper = rawName.toUpperCase();

    if (upper === "AES-GCM") {
      const length = typeof algorithm === "string" ? undefined : algorithm.length;
      if (length === undefined) {
        throw subtleErr(
          "OperationError",
          "AES-GCM generateKey requires a key length",
        );
      }
      if (length === 128 || length === 192) {
        throw subtleErr(
          "NotSupportedError",
          "AES-GCM only supports 256-bit keys, not " + String(length) + "-bit",
        );
      }
      if (length !== 256) {
        throw subtleErr(
          "OperationError",
          "AES-GCM key length must be 256 bits, not " + String(length),
        );
      }
      const usages = subtleValidateUsages(AES_GCM_USAGES, keyUsages, false);
      const secret = randomBytes(32);
      return new CryptoKey(
        "secret",
        extractable,
        { name: "AES-GCM", length: 256 },
        usages,
        secret,
        null,
      );
    }

    if (upper === "HMAC") {
      if (typeof algorithm === "string" || algorithm.hash === undefined) {
        throw subtleErr(
          "OperationError",
          "HMAC generateKey requires a hash algorithm",
        );
      }
      const hash = subtleNormalizeHash(algorithm.hash);
      const bitLen =
        algorithm.length !== undefined ? algorithm.length : hash.blockBytes * 8;
      if (bitLen <= 0 || bitLen % 8 !== 0) {
        throw subtleErr(
          "OperationError",
          "HMAC key length must be a positive multiple of 8 bits, not " +
            String(bitLen),
        );
      }
      const usages = subtleValidateUsages(HMAC_USAGES, keyUsages, false);
      const secret = randomBytes(bitLen / 8);
      return new CryptoKey(
        "secret",
        extractable,
        { name: "HMAC", hash: { name: hash.web }, length: bitLen },
        usages,
        secret,
        null,
      );
    }

    if (upper === "ED25519") {
      const checked = subtleValidateUsages(ASYM_PAIR_USAGES, keyUsages, false);
      const privUsages = checked.filter((u) => u === "sign");
      const pubUsages: KeyUsage[] = checked.filter((u) => u === "verify");
      if (privUsages.length === 0) {
        throw subtleErr(
          "SyntaxError",
          "Ed25519 private key requires 'sign' usage",
        );
      }
      const pair = await generateKeyPair("ed25519");
      return {
        publicKey: new CryptoKey(
          "public",
          true,
          { name: "Ed25519" },
          pubUsages,
          null,
          pair.publicKey.__pem(),
        ),
        privateKey: new CryptoKey(
          "private",
          extractable,
          { name: "Ed25519" },
          privUsages,
          null,
          pair.privateKey.__pem(),
        ),
      };
    }

    if (upper === "ECDSA") {
      const curve =
        typeof algorithm === "string" ? "" : (algorithm.namedCurve ?? "");
      if (curve !== "P-256") {
        throw subtleErr(
          "NotSupportedError",
          "ECDSA only supports namedCurve 'P-256', not '" + curve + "'",
        );
      }
      const checked = subtleValidateUsages(ASYM_PAIR_USAGES, keyUsages, false);
      const privUsages = checked.filter((u) => u === "sign");
      const pubUsages: KeyUsage[] = checked.filter((u) => u === "verify");
      if (privUsages.length === 0) {
        throw subtleErr(
          "SyntaxError",
          "ECDSA private key requires 'sign' usage",
        );
      }
      const pair = await generateKeyPair("ec", { namedCurve: "P-256" });
      return {
        publicKey: new CryptoKey(
          "public",
          true,
          { name: "ECDSA", namedCurve: "P-256" },
          pubUsages,
          null,
          pair.publicKey.__pem(),
        ),
        privateKey: new CryptoKey(
          "private",
          extractable,
          { name: "ECDSA", namedCurve: "P-256" },
          privUsages,
          null,
          pair.privateKey.__pem(),
        ),
      };
    }

    throw subtleErr(
      "NotSupportedError",
      "Unsupported generateKey algorithm '" + rawName + "'",
    );
  }

  async importKey(
    format: "jwk",
    keyData: SubtleJsonWebKey,
    algorithm: SubtleAlgorithmParam,
    extractable: boolean,
    keyUsages: string[],
  ): Promise<CryptoKey> throws Error;
  async importKey(
    format: "raw" | "pkcs8" | "spki",
    keyData: u8[],
    algorithm: SubtleAlgorithmParam,
    extractable: boolean,
    keyUsages: string[],
  ): Promise<CryptoKey> throws Error;
  async importKey(
    format: KeyFormat,
    keyData: u8[] | SubtleJsonWebKey,
    algorithm: SubtleAlgorithmParam,
    extractable: boolean,
    keyUsages: string[],
  ): Promise<CryptoKey> throws Error {
    const rawName = subtleAlgName(algorithm);
    const upper = rawName.toUpperCase();

    if (upper === "AES-GCM") {
      const usages = subtleValidateUsages(AES_GCM_USAGES, keyUsages, false);
      let raw: u8[] = [];
      if (format === "raw") {
        if (!Array.isArray(keyData)) {
          throw subtleErr("DataError", "Expected raw byte array");
        }
        raw = keyData.clone();
      } else if (format === "jwk") {
        if (Array.isArray(keyData)) {
          throw subtleErr("DataError", "Expected JWK object");
        }
        if (keyData.kty !== "oct") {
          throw subtleErr(
            "DataError",
            "AES-GCM JWK requires kty 'oct', got '" + keyData.kty + "'",
          );
        }
        if (keyData.alg !== undefined && keyData.alg !== "A256GCM") {
          throw subtleErr(
            "DataError",
            "AES-GCM JWK alg must be 'A256GCM', got '" + keyData.alg + "'",
          );
        }
        subtleCheckJwkMeta(keyData, extractable, usages, "enc");
        if (keyData.k === undefined) {
          throw subtleErr("DataError", "AES-GCM JWK requires field 'k'");
        }
        raw = subtleDecodeBase64Url(keyData.k, "k");
      } else {
        throw subtleErr(
          "NotSupportedError",
          "AES-GCM does not support key format '" + format + "'",
        );
      }
      if (raw.length === 16 || raw.length === 24) {
        throw subtleErr(
          "NotSupportedError",
          "AES-GCM only supports 256-bit (32-byte) keys, not " +
            String(raw.length * 8) +
            "-bit",
        );
      }
      if (raw.length !== 32) {
        throw subtleErr(
          "DataError",
          "AES-GCM requires a 32-byte key, got " + String(raw.length) + " bytes",
        );
      }
      return new CryptoKey(
        "secret",
        extractable,
        { name: "AES-GCM", length: 256 },
        usages,
        raw,
        null,
      );
    }

    if (upper === "HMAC") {
      if (typeof algorithm === "string" || algorithm.hash === undefined) {
        throw subtleErr(
          "DataError",
          "HMAC importKey requires a hash algorithm",
        );
      }
      const hash = subtleNormalizeHash(algorithm.hash);
      const usages = subtleValidateUsages(HMAC_USAGES, keyUsages, false);
      let raw: u8[] = [];
      if (format === "raw") {
        if (!Array.isArray(keyData)) {
          throw subtleErr("DataError", "Expected raw byte array");
        }
        raw = keyData.clone();
      } else if (format === "jwk") {
        if (Array.isArray(keyData)) {
          throw subtleErr("DataError", "Expected JWK object");
        }
        if (keyData.kty !== "oct") {
          throw subtleErr(
            "DataError",
            "HMAC JWK requires kty 'oct', got '" + keyData.kty + "'",
          );
        }
        if (keyData.alg !== undefined && keyData.alg !== hash.jwkHmacAlg) {
          throw subtleErr(
            "DataError",
            "HMAC JWK alg '" +
              keyData.alg +
              "' does not match '" +
              hash.jwkHmacAlg +
              "'",
          );
        }
        subtleCheckJwkMeta(keyData, extractable, usages, "sig");
        if (keyData.k === undefined) {
          throw subtleErr("DataError", "HMAC JWK requires field 'k'");
        }
        raw = subtleDecodeBase64Url(keyData.k, "k");
      } else {
        throw subtleErr(
          "NotSupportedError",
          "HMAC does not support key format '" + format + "'",
        );
      }
      if (raw.length === 0) {
        throw subtleErr("DataError", "HMAC key cannot be empty");
      }
      const bitLen = (raw.length as i64) * 8;
      if (algorithm.length !== undefined && algorithm.length !== bitLen) {
        throw subtleErr(
          "DataError",
          "HMAC specified length " +
            String(algorithm.length) +
            " does not match key length " +
            String(bitLen),
        );
      }
      return new CryptoKey(
        "secret",
        extractable,
        { name: "HMAC", hash: { name: hash.web }, length: bitLen },
        usages,
        raw,
        null,
      );
    }

    if (upper === "PBKDF2" || upper === "HKDF") {
      if (format !== "raw") {
        throw subtleErr(
          "NotSupportedError",
          upper + " only supports 'raw' key format, not '" + format + "'",
        );
      }
      if (extractable) {
        throw subtleErr(
          "SyntaxError",
          upper + " keys cannot be extractable",
        );
      }
      const usages = subtleValidateUsages(KDF_USAGES, keyUsages, false);
      if (!Array.isArray(keyData)) {
        throw subtleErr("DataError", "Expected raw byte array");
      }
      return new CryptoKey(
        "secret",
        false,
        { name: upper },
        usages,
        keyData.clone(),
        null,
      );
    }

    if (upper === "ED25519") {
      if (format === "raw") {
        const usages = subtleValidateUsages(VERIFY_ONLY_USAGES, keyUsages, true);
        if (!Array.isArray(keyData)) {
          throw subtleErr("DataError", "Expected raw byte array");
        }
        if (keyData.length !== 32) {
          throw subtleErr(
            "DataError",
            "Ed25519 raw public key must be 32 bytes, got " +
              String(keyData.length),
          );
        }
        const jwk: JsonWebKey = {
          kty: "OKP",
          crv: "Ed25519",
          x: subtleToBase64Url(keyData),
        };
        try {
          const ko = createPublicKey({ key: jwk, format: "jwk" });
          return new CryptoKey(
            "public",
            extractable,
            { name: "Ed25519" },
            usages,
            null,
            ko.__pem(),
          );
        } catch (e) {
          throw subtleErr(
            "DataError",
            e instanceof KeyError ? e.message : "Invalid Ed25519 public key",
          );
        }
      }
      if (format === "pkcs8") {
        const usages = subtleValidateUsages(SIGN_ONLY_USAGES, keyUsages, false);
        if (!Array.isArray(keyData)) {
          throw subtleErr("DataError", "Expected PKCS#8 byte array");
        }
        const pem = subtleDerToPem("PRIVATE KEY", keyData);
        let ko: KeyObject;
        try {
          ko = createPrivateKey(pem);
        } catch (e) {
          throw subtleErr(
            "DataError",
            e instanceof KeyError ? e.message : "Invalid Ed25519 PKCS#8 key",
          );
        }
        if (ko.asymmetricKeyType !== "ed25519") {
          throw subtleErr(
            "DataError",
            "PKCS#8 key is not an Ed25519 private key",
          );
        }
        return new CryptoKey(
          "private",
          extractable,
          { name: "Ed25519" },
          usages,
          null,
          ko.__pem(),
        );
      }
      if (format === "spki") {
        const usages = subtleValidateUsages(VERIFY_ONLY_USAGES, keyUsages, true);
        if (!Array.isArray(keyData)) {
          throw subtleErr("DataError", "Expected SPKI byte array");
        }
        const pem = subtleDerToPem("PUBLIC KEY", keyData);
        let ko: KeyObject;
        try {
          ko = createPublicKey(pem);
        } catch (e) {
          throw subtleErr(
            "DataError",
            e instanceof KeyError ? e.message : "Invalid Ed25519 SPKI key",
          );
        }
        if (ko.asymmetricKeyType !== "ed25519") {
          throw subtleErr(
            "DataError",
            "SPKI key is not an Ed25519 public key",
          );
        }
        return new CryptoKey(
          "public",
          extractable,
          { name: "Ed25519" },
          usages,
          null,
          ko.__pem(),
        );
      }
      if (format === "jwk") {
        if (Array.isArray(keyData)) {
          throw subtleErr("DataError", "Expected JWK object");
        }
        if (keyData.kty !== "OKP" || keyData.crv !== "Ed25519") {
          throw subtleErr(
            "DataError",
            "Ed25519 JWK requires kty 'OKP' and crv 'Ed25519'",
          );
        }
        if (
          keyData.alg !== undefined &&
          keyData.alg !== "EdDSA" &&
          keyData.alg !== "Ed25519"
        ) {
          throw subtleErr(
            "DataError",
            "Ed25519 JWK alg '" + keyData.alg + "' is invalid",
          );
        }
        const isPrivate = keyData.d !== undefined;
        const usages = subtleValidateUsages(
          isPrivate ? SIGN_ONLY_USAGES : VERIFY_ONLY_USAGES,
          keyUsages,
          !isPrivate,
        );
        subtleCheckJwkMeta(keyData, extractable, usages, "sig");
        if (keyData.x === undefined) {
          throw subtleErr("DataError", "Ed25519 JWK requires field 'x'");
        }
        let jwk: JsonWebKey = {
          kty: "OKP",
          crv: "Ed25519",
          x: keyData.x,
        };
        if (isPrivate) jwk.d = keyData.d;
        try {
          const ko = isPrivate
            ? createPrivateKey({ key: jwk, format: "jwk" })
            : createPublicKey({ key: jwk, format: "jwk" });
          return new CryptoKey(
            isPrivate ? "private" : "public",
            extractable,
            { name: "Ed25519" },
            usages,
            null,
            ko.__pem(),
          );
        } catch (e) {
          throw subtleErr(
            "DataError",
            e instanceof KeyError ? e.message : "Invalid Ed25519 JWK",
          );
        }
      }
    }

    if (upper === "ECDSA") {
      const curve =
        typeof algorithm === "string" ? "" : (algorithm.namedCurve ?? "");
      if (curve !== "P-256") {
        throw subtleErr(
          "NotSupportedError",
          "ECDSA only supports namedCurve 'P-256', not '" + curve + "'",
        );
      }
      if (format === "raw") {
        const usages = subtleValidateUsages(VERIFY_ONLY_USAGES, keyUsages, true);
        if (!Array.isArray(keyData)) {
          throw subtleErr("DataError", "Expected raw byte array");
        }
        if (keyData.length !== 65 || keyData[0] !== 0x04) {
          throw subtleErr(
            "DataError",
            "ECDSA P-256 raw public key must be 65 bytes starting with 0x04",
          );
        }
        const jwk: JsonWebKey = {
          kty: "EC",
          crv: "P-256",
          x: subtleToBase64Url(keyData.slice(1, 33)),
          y: subtleToBase64Url(keyData.slice(33, 65)),
        };
        try {
          const ko = createPublicKey({ key: jwk, format: "jwk" });
          return new CryptoKey(
            "public",
            extractable,
            { name: "ECDSA", namedCurve: "P-256" },
            usages,
            null,
            ko.__pem(),
          );
        } catch (e) {
          throw subtleErr(
            "DataError",
            e instanceof KeyError ? e.message : "Invalid ECDSA P-256 public key",
          );
        }
      }
      if (format === "pkcs8") {
        const usages = subtleValidateUsages(SIGN_ONLY_USAGES, keyUsages, false);
        if (!Array.isArray(keyData)) {
          throw subtleErr("DataError", "Expected PKCS#8 byte array");
        }
        const pem = subtleDerToPem("PRIVATE KEY", keyData);
        let ko: KeyObject;
        try {
          ko = createPrivateKey(pem);
        } catch (e) {
          throw subtleErr(
            "DataError",
            e instanceof KeyError ? e.message : "Invalid ECDSA PKCS#8 key",
          );
        }
        if (ko.asymmetricKeyType !== "ec") {
          throw subtleErr(
            "DataError",
            "PKCS#8 key is not an ECDSA P-256 private key",
          );
        }
        return new CryptoKey(
          "private",
          extractable,
          { name: "ECDSA", namedCurve: "P-256" },
          usages,
          null,
          ko.__pem(),
        );
      }
      if (format === "spki") {
        const usages = subtleValidateUsages(VERIFY_ONLY_USAGES, keyUsages, true);
        if (!Array.isArray(keyData)) {
          throw subtleErr("DataError", "Expected SPKI byte array");
        }
        const pem = subtleDerToPem("PUBLIC KEY", keyData);
        let ko: KeyObject;
        try {
          ko = createPublicKey(pem);
        } catch (e) {
          throw subtleErr(
            "DataError",
            e instanceof KeyError ? e.message : "Invalid ECDSA SPKI key",
          );
        }
        if (ko.asymmetricKeyType !== "ec") {
          throw subtleErr(
            "DataError",
            "SPKI key is not an ECDSA P-256 public key",
          );
        }
        return new CryptoKey(
          "public",
          extractable,
          { name: "ECDSA", namedCurve: "P-256" },
          usages,
          null,
          ko.__pem(),
        );
      }
      if (format === "jwk") {
        if (Array.isArray(keyData)) {
          throw subtleErr("DataError", "Expected JWK object");
        }
        if (keyData.kty !== "EC" || keyData.crv !== "P-256") {
          throw subtleErr(
            "DataError",
            "ECDSA P-256 JWK requires kty 'EC' and crv 'P-256'",
          );
        }
        if (keyData.alg !== undefined && keyData.alg !== "ES256") {
          throw subtleErr(
            "DataError",
            "ECDSA P-256 JWK alg '" + keyData.alg + "' is invalid",
          );
        }
        const isPrivate = keyData.d !== undefined;
        const usages = subtleValidateUsages(
          isPrivate ? SIGN_ONLY_USAGES : VERIFY_ONLY_USAGES,
          keyUsages,
          !isPrivate,
        );
        subtleCheckJwkMeta(keyData, extractable, usages, "sig");
        if (keyData.x === undefined || keyData.y === undefined) {
          throw subtleErr(
            "DataError",
            "ECDSA P-256 JWK requires fields 'x' and 'y'",
          );
        }
        let jwk: JsonWebKey = {
          kty: "EC",
          crv: "P-256",
          x: keyData.x,
          y: keyData.y,
        };
        if (isPrivate) jwk.d = keyData.d;
        try {
          const ko = isPrivate
            ? createPrivateKey({ key: jwk, format: "jwk" })
            : createPublicKey({ key: jwk, format: "jwk" });
          return new CryptoKey(
            isPrivate ? "private" : "public",
            extractable,
            { name: "ECDSA", namedCurve: "P-256" },
            usages,
            null,
            ko.__pem(),
          );
        } catch (e) {
          throw subtleErr(
            "DataError",
            e instanceof KeyError ? e.message : "Invalid ECDSA P-256 JWK",
          );
        }
      }
    }

    throw subtleErr(
      "NotSupportedError",
      "Unsupported importKey algorithm '" + rawName + "'",
    );
  }

  async exportKey(
    format: "jwk",
    key: Ref<CryptoKey>,
  ): Promise<SubtleJsonWebKey> throws Error;
  async exportKey(
    format: "raw" | "pkcs8" | "spki",
    key: Ref<CryptoKey>,
  ): Promise<ArrayBuffer> throws Error;
  async exportKey(
    format: KeyFormat,
    key: Ref<CryptoKey>,
  ): Promise<ArrayBuffer | SubtleJsonWebKey> throws Error {
    if (!key.extractable) {
      throw subtleErr("InvalidAccessError", "CryptoKey is not extractable");
    }

    const algName = key.algorithm.name;

    if (algName === "AES-GCM" || algName === "HMAC") {
      const secret = key.__secretBytes();
      if (secret === null) {
        throw subtleErr("OperationError", "Secret key has no material");
      }
      if (format === "raw") {
        return secret;
      }
      if (format === "jwk") {
        let alg = "A256GCM";
        if (algName === "HMAC") {
          const h = key.algorithm.hash.clone();
          if (h === undefined) {
            throw subtleErr("OperationError", "HMAC key missing hash");
          }
          alg = subtleNormalizeHashName(h.name).jwkHmacAlg;
        }
        let ops: string[] = [];
        for (const u of key.usages) ops.push(u);
        return {
          kty: "oct",
          k: subtleToBase64Url(secret),
          alg,
          ext: true,
          key_ops: ops,
        };
      }
      throw subtleErr(
        "NotSupportedError",
        algName + " does not support export format '" + format + "'",
      );
    }

    if (algName === "Ed25519" || algName === "ECDSA") {
      const ko = subtleAsymmetricKeyObject(key);
      if (format === "pkcs8") {
        if (key.type !== "private") {
          throw subtleErr(
            "InvalidAccessError",
            "Cannot export a public key in 'pkcs8' format",
          );
        }
        return subtlePemToDer(ko.__pem());
      }
      if (format === "spki") {
        if (key.type !== "public") {
          throw subtleErr(
            "InvalidAccessError",
            "Cannot export a private key in 'spki' format",
          );
        }
        return subtlePemToDer(ko.__pem());
      }
      if (format === "raw") {
        if (key.type !== "public") {
          throw subtleErr(
            "InvalidAccessError",
            "Cannot export a private key in 'raw' format",
          );
        }
        const jwk = ko.export({ format: "jwk" });
        const x = subtleDecodeBase64Url(jwk.x, "x");
        if (algName === "Ed25519") {
          return x;
        }
        const y = subtleDecodeBase64Url(jwk.y ?? "", "y");
        let raw: u8[] = [0x04 as u8];
        for (const b of x) raw.push(b);
        for (const b of y) raw.push(b);
        return raw;
      }
      if (format === "jwk") {
        const base = ko.export({ format: "jwk" });
        let ops: string[] = [];
        for (const u of key.usages) ops.push(u);
        let out: SubtleJsonWebKey = {
          kty: base.kty,
          crv: base.crv,
          x: base.x,
          ext: true,
          key_ops: ops,
        };
        if (base.y !== undefined) out.y = base.y;
        if (base.d !== undefined) out.d = base.d;
        return out;
      }
    }

    throw subtleErr(
      "NotSupportedError",
      "Unsupported exportKey algorithm '" + algName + "'",
    );
  }

  async sign(
    algorithm: SubtleAlgorithmParam,
    key: Ref<CryptoKey>,
    data: u8[],
  ): Promise<ArrayBuffer> throws Error {
    const rawName = subtleAlgName(algorithm);
    const upper = rawName.toUpperCase();

    if (upper === "HMAC") {
      subtleRequireAlg(key, "HMAC");
      subtleRequireUsage(key, "sign");
      const secret = key.__secretBytes();
      const h = key.algorithm.hash.clone();
      if (secret === null || h === undefined) {
        throw subtleErr("OperationError", "Invalid HMAC key");
      }
      const norm = subtleNormalizeHashName(h.name);
      return hmac(norm.node, secret, data.clone());
    }

    if (upper === "ED25519") {
      subtleRequireAlg(key, "Ed25519");
      if (key.type !== "private") {
        throw subtleErr(
          "InvalidAccessError",
          "Ed25519 sign requires a private key",
        );
      }
      subtleRequireUsage(key, "sign");
      const ko = subtleAsymmetricKeyObject(key);
      return sign(null, data.clone(), ko);
    }

    if (upper === "ECDSA") {
      subtleRequireAlg(key, "ECDSA");
      if (key.type !== "private") {
        throw subtleErr(
          "InvalidAccessError",
          "ECDSA sign requires a private key",
        );
      }
      subtleRequireUsage(key, "sign");
      if (typeof algorithm === "string" || algorithm.hash === undefined) {
        throw subtleErr(
          "DataError",
          "ECDSA sign requires a hash algorithm",
        );
      }
      const norm = subtleNormalizeHash(algorithm.hash);
      if (norm.web !== "SHA-256") {
        throw subtleErr(
          "NotSupportedError",
          "ECDSA P-256 sign only supports SHA-256, not '" + norm.web + "'",
        );
      }
      const ko = subtleAsymmetricKeyObject(key);
      const der = sign("sha256", data.clone(), ko);
      return subtleDerToP1363(der);
    }

    throw subtleErr(
      "NotSupportedError",
      "Unsupported sign algorithm '" + rawName + "'",
    );
  }

  async verify(
    algorithm: SubtleAlgorithmParam,
    key: Ref<CryptoKey>,
    signature: u8[],
    data: u8[],
  ): Promise<boolean> throws Error {
    const rawName = subtleAlgName(algorithm);
    const upper = rawName.toUpperCase();

    if (upper === "HMAC") {
      subtleRequireAlg(key, "HMAC");
      subtleRequireUsage(key, "verify");
      const secret = key.__secretBytes();
      const h = key.algorithm.hash.clone();
      if (secret === null || h === undefined) {
        throw subtleErr("OperationError", "Invalid HMAC key");
      }
      const norm = subtleNormalizeHashName(h.name);
      const expected = hmac(norm.node, secret, data.clone());
      if (signature.length !== expected.length) return false;
      return timingSafeEqual(expected, signature);
    }

    if (upper === "ED25519") {
      subtleRequireAlg(key, "Ed25519");
      if (key.type !== "public") {
        throw subtleErr(
          "InvalidAccessError",
          "Ed25519 verify requires a public key",
        );
      }
      subtleRequireUsage(key, "verify");
      const ko = subtleAsymmetricKeyObject(key);
      return verify(null, data.clone(), ko, signature);
    }

    if (upper === "ECDSA") {
      subtleRequireAlg(key, "ECDSA");
      if (key.type !== "public") {
        throw subtleErr(
          "InvalidAccessError",
          "ECDSA verify requires a public key",
        );
      }
      subtleRequireUsage(key, "verify");
      if (typeof algorithm === "string" || algorithm.hash === undefined) {
        throw subtleErr(
          "DataError",
          "ECDSA verify requires a hash algorithm",
        );
      }
      const norm = subtleNormalizeHash(algorithm.hash);
      if (norm.web !== "SHA-256") {
        throw subtleErr(
          "NotSupportedError",
          "ECDSA P-256 verify only supports SHA-256, not '" + norm.web + "'",
        );
      }
      const der = subtleP1363ToDer(signature);
      if (der === null) return false;
      const ko = subtleAsymmetricKeyObject(key);
      return verify("sha256", data.clone(), ko, der);
    }

    throw subtleErr(
      "NotSupportedError",
      "Unsupported verify algorithm '" + rawName + "'",
    );
  }

  async encrypt(
    algorithm: AesGcmParams,
    key: Ref<CryptoKey>,
    data: u8[],
  ): Promise<ArrayBuffer> throws Error {
    if (algorithm.name.toUpperCase() !== "AES-GCM") {
      throw subtleErr(
        "NotSupportedError",
        "Unsupported encrypt algorithm '" + algorithm.name + "'",
      );
    }
    subtleRequireAlg(key, "AES-GCM");
    subtleRequireUsage(key, "encrypt");
    if (algorithm.iv.length !== 12) {
      throw subtleErr(
        "NotSupportedError",
        "AES-GCM requires a 12-byte IV, got " +
          String(algorithm.iv.length) +
          " bytes",
      );
    }
    const tagLength = algorithm.tagLength ?? 128;
    if (tagLength !== 128) {
      throw subtleErr(
        "NotSupportedError",
        "AES-GCM only supports 128-bit tagLength, not " + String(tagLength),
      );
    }
    const secret = key.__secretBytes();
    if (secret === null) {
      throw subtleErr("OperationError", "AES-GCM key has no material");
    }
    try {
      let cipher = createCipheriv("aes-256-gcm", secret, algorithm.iv.clone());
      const aad: Ref<u8[] | undefined> = algorithm.additionalData;
      if (aad !== undefined && aad.length > 0) {
        cipher.setAAD(aad.clone());
      }
      const part = cipher.update(data.clone());
      const fin = cipher.final();
      const tag = cipher.getAuthTag();
      let out: u8[] = [];
      out.reserve((part.length + fin.length + tag.length) as i64);
      for (const b of part) out.push(b);
      for (const b of fin) out.push(b);
      for (const b of tag) out.push(b);
      return out;
    } catch (e) {
      throw subtleErr(
        "OperationError",
        e instanceof Error ? e.message : "AES-GCM encryption failed",
      );
    }
  }

  async decrypt(
    algorithm: AesGcmParams,
    key: Ref<CryptoKey>,
    data: u8[],
  ): Promise<ArrayBuffer> throws Error {
    if (algorithm.name.toUpperCase() !== "AES-GCM") {
      throw subtleErr(
        "NotSupportedError",
        "Unsupported decrypt algorithm '" + algorithm.name + "'",
      );
    }
    subtleRequireAlg(key, "AES-GCM");
    subtleRequireUsage(key, "decrypt");
    if (algorithm.iv.length !== 12) {
      throw subtleErr(
        "NotSupportedError",
        "AES-GCM requires a 12-byte IV, got " +
          String(algorithm.iv.length) +
          " bytes",
      );
    }
    const tagLength = algorithm.tagLength ?? 128;
    if (tagLength !== 128) {
      throw subtleErr(
        "NotSupportedError",
        "AES-GCM only supports 128-bit tagLength, not " + String(tagLength),
      );
    }
    if (data.length < 16) {
      throw subtleErr(
        "OperationError",
        "AES-GCM ciphertext is shorter than the 16-byte authentication tag",
      );
    }
    const secret = key.__secretBytes();
    if (secret === null) {
      throw subtleErr("OperationError", "AES-GCM key has no material");
    }
    const ctLen = (data.length as i64) - 16;
    const ct = data.slice(0, ctLen);
    const tag = data.slice(ctLen);
    try {
      let decipher = createDecipheriv(
        "aes-256-gcm",
        secret,
        algorithm.iv.clone(),
      );
      const aad: Ref<u8[] | undefined> = algorithm.additionalData;
      if (aad !== undefined && aad.length > 0) {
        decipher.setAAD(aad.clone());
      }
      decipher.setAuthTag(tag);
      const part = decipher.update(ct);
      const fin = decipher.final();
      let out: u8[] = [];
      out.reserve((part.length + fin.length) as i64);
      for (const b of part) out.push(b);
      for (const b of fin) out.push(b);
      return out;
    } catch (e) {
      if (e instanceof DecryptError) {
        throw subtleErr(
          "OperationError",
          "AES-GCM decryption failed: unable to authenticate data",
        );
      }
      throw subtleErr(
        "OperationError",
        e instanceof Error ? e.message : "AES-GCM decryption failed",
      );
    }
  }

  async deriveBits(
    algorithm: SubtleDeriveParams,
    baseKey: Ref<CryptoKey>,
    length: i64,
  ): Promise<ArrayBuffer> throws Error {
    if (length < 0 || length % 8 !== 0) {
      throw subtleErr(
        "OperationError",
        "deriveBits length must be a non-negative multiple of 8, got " +
          String(length),
      );
    }
    subtleRequireUsage(baseKey, "deriveBits");
    const upper = algorithm.name.toUpperCase();
    const byteLen = length / 8;

    if (upper === "PBKDF2") {
      subtleRequireAlg(baseKey, "PBKDF2");
      const hash = subtleNormalizeHash(algorithm.hash.clone());
      if (byteLen > 2147483647) {
        throw subtleErr(
          "OperationError",
          "PBKDF2 derived length exceeds maximum supported bytes",
        );
      }
      const iterations = algorithm.iterations ?? 0;
      if (iterations < 1 || iterations > 2147483647) {
        throw subtleErr(
          "OperationError",
          "PBKDF2 iterations must be between 1 and 2147483647, got " +
            String(iterations),
        );
      }
      const secret = baseKey.__secretBytes();
      if (secret === null) {
        throw subtleErr("OperationError", "PBKDF2 key has no material");
      }
      if (byteLen === 0) return [];
      return await pbkdf2(
        secret,
        algorithm.salt.clone(),
        iterations,
        byteLen,
        hash.node,
      );
    }

    if (upper === "HKDF") {
      subtleRequireAlg(baseKey, "HKDF");
      const hash = subtleNormalizeHash(algorithm.hash.clone());
      const maxBytes = 255 * (hash.bits / 8);
      if (byteLen > maxBytes) {
        throw subtleErr(
          "OperationError",
          "HKDF with " +
            hash.web +
            " derives at most " +
            String(maxBytes * 8) +
            " bits, not " +
            String(length),
        );
      }
      const info: u8[] =
        algorithm.info !== undefined ? algorithm.info.clone() : [];
      if (info.length > 1024) {
        throw subtleErr(
          "OperationError",
          "HKDF info must be at most 1024 bytes, got " + String(info.length),
        );
      }
      const secret = baseKey.__secretBytes();
      if (secret === null) {
        throw subtleErr("OperationError", "HKDF key has no material");
      }
      if (byteLen === 0) return [];
      return await hkdf(
        hash.node,
        secret,
        algorithm.salt.clone(),
        info,
        byteLen,
      );
    }

    throw subtleErr(
      "NotSupportedError",
      "Unsupported deriveBits algorithm '" + algorithm.name + "'",
    );
  }
}

export const subtle = new SubtleCrypto();

export class WebCrypto {
  readonly subtle: SubtleCrypto;

  constructor() {
    this.subtle = new SubtleCrypto();
  }

  getRandomValues(array: Mut<u8[]>): u8[] {
    getRandomValues(array);
    return array.clone();
  }

  randomUUID(): string {
    return randomUUID();
  }
}

export const webcrypto = new WebCrypto();
