// Ed25519 release binary signing for `fishc build --sign`: loads an Ed25519 private key from PEM,
// JWK JSON or a raw 32-byte hex/base64 seed, signs the compiled binary bytes and writes `<out>.sig`
// (or a custom `--sign-out` path) as base64.
import {
  createPrivateKey,
  hash,
  sign,
  type JsonWebKey,
  KeyError,
  KeyObject,
} from "std:crypto";
import { readFileSync, writeFileSync } from "std:fs";

// ASN.1 PKCS #8 DER prefix for a 32-byte Ed25519 private seed (RFC 8410).
const ED25519_PKCS8_PREFIX: u8[] = [
  0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x04,
  0x22, 0x04, 0x20,
];

function wrapEd25519SeedPem(seed: Ref<u8[]>): string {
  let der: u8[] = [...ED25519_PKCS8_PREFIX];
  for (const b of seed) der.push(b);
  return `-----BEGIN PRIVATE KEY-----\n${der.toBase64()}\n-----END PRIVATE KEY-----\n`;
}

// Decodes a 32-byte raw Ed25519 private seed from 64 hex chars or base64/base64url, or null.
function decodeRawSeed(text: string): u8[] | null {
  if (/^[0-9a-fA-F]{64}$/.test(text)) {
    try {
      const b = u8.fromHex(text);
      return b.length === 32 ? b : null;
    } catch (_e) {
      return null;
    }
  }
  if (/^[A-Za-z0-9+/_-]{43,44}={0,2}$/.test(text)) {
    try {
      const url = text.includes("-") || text.includes("_");
      const b = url
        ? u8.fromBase64(text, { alphabet: "base64url" })
        : u8.fromBase64(text);
      return b.length === 32 ? b : null;
    } catch (_e) {
      return null;
    }
  }
  return null;
}

// Parses an Ed25519 private key from PEM, JWK JSON or a raw 32-byte hex/base64 seed.
export function parseSigningKey(raw: string): KeyObject throws Error {
  const text = raw.trim();
  if (text === "")
    throw new Error("fishc build: signing key is empty; expected an Ed25519 private key");
  let key: KeyObject;
  try {
    if (text.startsWith("-----BEGIN")) {
      key = createPrivateKey(text);
    } else if (text.startsWith("{")) {
      const jwk = JSON.parse<JsonWebKey>(text);
      key = createPrivateKey({ key: jwk, format: "jwk" });
    } else {
      const seed = decodeRawSeed(text);
      if (seed === null)
        throw new KeyError(
          "expected a PKCS #8 PEM private key, an Ed25519 JWK, or a 32-byte hex/base64 seed",
        );
      key = createPrivateKey(wrapEd25519SeedPem(seed));
    }
  } catch (e) {
    throw new Error(
      `fishc build: invalid signing key: ${(e as { message: string }).message}`,
    );
  }
  if (key.asymmetricKeyType !== "ed25519")
    throw new Error(
      `fishc build: '--sign' requires an Ed25519 private key, not '${key.asymmetricKeyType}'`,
    );
  return key;
}

// Loads an Ed25519 private key from `keyPath`.
export function loadSigningKey(keyPath: string): KeyObject throws Error {
  let raw: string;
  try {
    raw = readFileSync(keyPath, "utf8");
  } catch (e) {
    throw new Error(
      `fishc build: couldn't read signing key '${keyPath}': ${(e as { message: string }).message}`,
    );
  }
  return parseSigningKey(raw);
}

// Signs `bytes` with an Ed25519 private key, returning standard base64 of the 64-byte signature.
export function signBinaryBytes(
  bytes: Ref<u8[]>,
  privateKey: Ref<KeyObject>,
): string {
  assert(
    privateKey.asymmetricKeyType === "ed25519",
    "signBinaryBytes requires an Ed25519 private key",
  );
  return sign(null, bytes.clone(), privateKey).toBase64();
}

export type SignedBinary = {
  sigPath: string;
  signature: string;
  sha256: string;
};

// Signs the binary at `binaryPath` with `privateKey` and writes `<sigPath>` (default `<binaryPath>.sig`).
export function signBinaryFile(
  binaryPath: string,
  privateKey: Ref<KeyObject>,
  sigOutPath?: string,
): SignedBinary throws Error | IoError {
  const bytes = readFileSync(binaryPath);
  const signature = signBinaryBytes(bytes, privateKey);
  const sha256 = hash("sha256", bytes.clone(), "hex");
  const sigPath = sigOutPath ?? `${binaryPath}.sig`;
  writeFileSync(sigPath, `${signature}\n`);
  return { sigPath, signature, sha256 };
}

export type ManifestBuildOptions = {
  version: string;
  url: string;
  binaryPath: string;
  keyPath: string;
  platform?: string;
  notes?: string;
  pubDate?: string;
};

// Builds a JSON release manifest compatible with `std:updater` for a signed binary.
export function buildReleaseManifest(
  options: ManifestBuildOptions,
): string throws Error | IoError {
  const key = loadSigningKey(options.keyPath);
  const bytes = readFileSync(options.binaryPath);
  const signature = signBinaryBytes(bytes, key);
  const sha256 = hash("sha256", bytes.clone(), "hex");
  let fields: string[] = [
    `  "version": ${JSON.stringify(options.version)}`,
  ];
  if (options.notes !== undefined)
    fields.push(`  "notes": ${JSON.stringify(options.notes)}`);
  if (options.pubDate !== undefined)
    fields.push(`  "pubDate": ${JSON.stringify(options.pubDate)}`);
  if (options.platform !== undefined && options.platform !== "") {
    fields.push(
      `  "platforms": {\n    ${JSON.stringify(options.platform)}: {\n      "url": ${JSON.stringify(options.url)},\n      "signature": ${JSON.stringify(signature)},\n      "sha256": ${JSON.stringify(sha256)}\n    }\n  }`,
    );
  } else {
    fields.push(`  "url": ${JSON.stringify(options.url)}`);
    fields.push(`  "signature": ${JSON.stringify(signature)}`);
    fields.push(`  "sha256": ${JSON.stringify(sha256)}`);
  }
  return `{\n${fields.join(",\n")}\n}\n`;
}
