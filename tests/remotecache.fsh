// Remote shared build cache for the golden runner: CI packs and signs the builds it produced
// under a generation, target, and build mode, and developer runs hydrate any missing local entries
// after verifying the CI Ed25519 signature and per-blob SHA-256 digests.
import {
  createHash,
  createPrivateKey,
  createPublicKey,
  KeyError,
  randomUUID,
  sign,
  verify,
} from "node:crypto";
import {
  chmodSync,
  existsSync,
  lstatSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  renameSync,
  rmSync,
  statSync,
  writeFileSync,
} from "node:fs";
import { join } from "node:path";

const MANIFEST_VERSION: i64 = 1;
const REMOTE_FORMAT = "1";
const SIGNING_DOMAIN = "fish-golden-cache-v1\n";
const DEFAULT_TIMEOUT_MS: i64 = 15000;
export const MAX_SIGNATURE_BYTES: i64 = 4096;
export const MAX_MANIFEST_BYTES: i64 = 16 * 1024 * 1024;
export const MAX_BLOB_BYTES: i64 = 128 * 1024 * 1024;

export const MANIFEST_FILE = "manifest.json";
export const SIGNATURE_FILE = "manifest.sig";
export const BLOBS_DIR = "blobs";

export const REMOTE_URL_ENV = "FISH_GOLDEN_CACHE_URL";
export const PUBLIC_KEY_ENV = "FISH_GOLDEN_CACHE_PUBLIC_KEY";
export const SIGNING_KEY_ENV = "FISH_GOLDEN_CACHE_SIGNING_KEY";

// Keying metadata for a published remote golden cache bundle.
export type CacheMeta = {
  generation: string;
  target: string;
  release: boolean;
};

// One file stored inside a cached golden build entry.
export type ManifestFile = {
  name: string;
  sha256: string;
  size: i64;
  executable: boolean;
};

// One golden build cache entry (a single program build or a file batch build).
export type ManifestEntry = {
  key: string;
  files: ManifestFile[];
};

// Signed manifest describing every entry published for a generation, target, and mode.
export type CacheManifest = {
  version: i64;
  generation: string;
  target: string;
  release: boolean;
  entries: ManifestEntry[];
};

// Summary returned by `publishCacheBundle`.
export type PublishResult = {
  scopeDir: string;
  manifestPath: string;
  signaturePath: string;
  entryCount: i64;
  blobCount: i64;
  manifest: CacheManifest;
};

// Result of verifying a manifest and its detached signature against expected metadata.
export type VerifyResult = {
  ok: boolean;
  manifest: CacheManifest | undefined;
  error: string;
};

// Options controlling remote cache hydration.
export type FetchOptions = {
  offline?: boolean;
  timeoutMs?: i64;
  allowFileUrl?: boolean;
};

// Summary returned by `fetchMissingEntries`.
export type FetchResult = {
  fetched: i64;
  skipped: i64;
  rejected: i64;
  offline: boolean;
  error: string;
};

function sha256Hex(data: Ref<u8[]>): string {
  let h = createHash("sha256");
  h.update(data.clone());
  return h.digest("hex");
}

function sha256Text(text: string): string {
  let h = createHash("sha256");
  h.update(text);
  return h.digest("hex");
}

function locatedBinary(fishc: string): string {
  if (fishc.includes("/")) return fishc;
  for (const dir of (process.env.PATH ?? "").split(":"))
    if (dir !== "" && existsSync(join(dir, fishc))) return join(dir, fishc);
  return fishc;
}

// Default target identifier for the current host machine.
export function defaultTarget(): string {
  return `${process.platform}-${process.arch}`;
}

// Content-based generation key derived from the compiler binary bytes and clang version banner so
// CI and developers running the same compiler build share a generation identifier regardless of
// local file paths or timestamps.
export function remoteGeneration(
  fishc: string,
  clangVersion: string,
): string throws IoError {
  const path = locatedBinary(fishc);
  const binHash = sha256Hex(readFileSync(path));
  const banner = clangVersion.split("\n")[0]!.trim();
  return sha256Text(`${REMOTE_FORMAT}\0${binHash}\0${banner}`).slice(0, 32);
}

// Resolves a PEM key passed either inline or as a path to a readable file.
export function resolveKeyMaterial(raw: string): string {
  const trimmed = raw.trim();
  if (trimmed === "") return "";
  if (trimmed.startsWith("-----BEGIN ")) return trimmed;
  if (existsSync(trimmed)) {
    try {
      return readFileSync(trimmed, "utf8").trim();
    } catch (_e) {
      return "";
    }
  }
  return trimmed;
}

// Whether a single path component is safe (no separators, traversal, NULs, or control characters).
export function isSafeSegment(name: string): boolean {
  if (name === "" || name === "." || name === "..") return false;
  if (name.length > 128) return false;
  if (name.includes("..")) return false;
  return /^[A-Za-z0-9._-]+$/.test(name);
}

// Whether a cache entry key is a valid lowercase hex digest key.
export function isSafeEntryKey(key: string): boolean {
  return /^[0-9a-f]{16,64}$/.test(key);
}

// Whether a digest string is a valid lowercase SHA-256 hex digest.
export function isSafeSha256(digest: string): boolean {
  return /^[0-9a-f]{64}$/.test(digest);
}

// Validates a remote cache base URL. Allows `https://` and loopback `http://` (`127.0.0.1`,
// `localhost`, `[::1]`) for local testing. Rejects `file://` unless `allowFileUrl` is true, and
// rejects credentials, whitespace, control characters, query strings, and fragments.
export function validateRemoteUrl(
  rawUrl: string,
  allowFileUrl = false,
): string {
  if (rawUrl === "") return "remote cache URL is empty";
  for (let i: usize = 0; i < rawUrl.length; i++) {
    const c = rawUrl.charCodeAt(i) as i64;
    if (c <= 32 || c === 127)
      return "remote cache URL contains whitespace or control characters";
  }
  if (rawUrl.includes("?") || rawUrl.includes("#"))
    return "remote cache URL must not contain query or fragment components";
  if (rawUrl.startsWith("file://")) {
    if (!allowFileUrl) return "file:// remote cache URLs are not allowed";
    return "";
  }
  let rest: string;
  let isHttp = false;
  if (rawUrl.startsWith("https://")) {
    rest = rawUrl.slice(8);
  } else if (rawUrl.startsWith("http://")) {
    rest = rawUrl.slice(7);
    isHttp = true;
  } else {
    return "remote cache URL must use https:// (or loopback http:// for local testing)";
  }
  const slash = rest.indexOf("/");
  const authority = slash >= 0 ? rest.slice(0, slash) : rest;
  if (authority === "") return "remote cache URL is missing a host";
  if (authority.includes("@"))
    return "remote cache URL must not contain embedded credentials";
  if (isHttp) {
    let host = authority;
    if (authority.startsWith("[")) {
      const end = authority.indexOf("]");
      if (end < 0) return "remote cache URL has malformed IPv6 host";
      host = authority.slice(0, end + 1);
    } else {
      const colon = authority.indexOf(":");
      if (colon >= 0) host = authority.slice(0, colon);
    }
    if (host !== "127.0.0.1" && host !== "localhost" && host !== "[::1]")
      return "plain http:// remote cache URLs are only allowed for loopback hosts";
  }
  return "";
}

// Relative path segment under a remote cache root for a given generation, target, and build mode.
export function remoteScopePath(meta: Ref<CacheMeta>): string throws Error {
  if (!isSafeSegment(meta.generation))
    throw new Error(`unsafe cache generation '${meta.generation}'`);
  if (!isSafeSegment(meta.target))
    throw new Error(`unsafe cache target '${meta.target}'`);
  const mode = meta.release ? "release" : "debug";
  return `${meta.generation}/${meta.target}/${mode}`;
}

// Signs canonical manifest JSON bytes with an Ed25519 private key PEM, returning base64.
export function signManifest(
  manifestJson: string,
  privateKeyPem: string,
): string throws KeyError {
  const key = createPrivateKey(privateKeyPem);
  if (key.asymmetricKeyType !== "ed25519")
    throw new KeyError("golden cache signing requires an Ed25519 private key");
  const sig = sign(null, `${SIGNING_DOMAIN}${manifestJson}`, key);
  return sig.toBase64();
}

// Verifies a base64 Ed25519 detached signature over canonical manifest JSON bytes.
export function verifyManifestSignature(
  manifestJson: string,
  signatureB64: string,
  publicKeyPem: string,
): boolean {
  const pubPem = publicKeyPem.trim();
  const sigText = signatureB64.trim();
  if (pubPem === "" || sigText === "") return false;
  try {
    const key = createPublicKey(pubPem);
    if (key.asymmetricKeyType !== "ed25519") return false;
    const sigBytes = u8.fromBase64(sigText);
    if (sigBytes.length !== 64) return false;
    return verify(null, `${SIGNING_DOMAIN}${manifestJson}`, key, sigBytes);
  } catch (_e) {
    return false;
  }
}

// Verifies a manifest's signature, schema, metadata match, and entry/file path safety.
export function verifyManifest(
  manifestJson: string,
  signatureB64: string,
  expected: Ref<CacheMeta>,
  publicKeyPem: string,
): VerifyResult {
  if (publicKeyPem.trim() === "")
    return {
      ok: false,
      manifest: undefined,
      error: "missing public key for remote cache verification",
    };
  if (!verifyManifestSignature(manifestJson, signatureB64, publicKeyPem))
    return {
      ok: false,
      manifest: undefined,
      error: "remote cache manifest signature verification failed",
    };
  let parsed: CacheManifest;
  try {
    parsed = JSON.parse<CacheManifest>(manifestJson);
  } catch (e) {
    return {
      ok: false,
      manifest: undefined,
      error: `invalid remote cache manifest JSON: ${e.message}`,
    };
  }
  if (parsed.version !== MANIFEST_VERSION)
    return {
      ok: false,
      manifest: undefined,
      error: `unsupported remote cache manifest version ${parsed.version}`,
    };
  if (parsed.generation !== expected.generation)
    return {
      ok: false,
      manifest: undefined,
      error: `remote cache generation mismatch: expected '${expected.generation}', got '${parsed.generation}'`,
    };
  if (parsed.target !== expected.target)
    return {
      ok: false,
      manifest: undefined,
      error: `remote cache target mismatch: expected '${expected.target}', got '${parsed.target}'`,
    };
  if (parsed.release !== expected.release)
    return {
      ok: false,
      manifest: undefined,
      error: `remote cache release mode mismatch: expected ${expected.release}, got ${parsed.release}`,
    };
  let seenKeys = new Set<string>();
  for (const entry of parsed.entries) {
    if (!isSafeEntryKey(entry.key))
      return {
        ok: false,
        manifest: undefined,
        error: `rejected unsafe cache entry key '${entry.key}'`,
      };
    if (seenKeys.has(entry.key))
      return {
        ok: false,
        manifest: undefined,
        error: `duplicate cache entry key '${entry.key}'`,
      };
    seenKeys.add(entry.key.clone());
    if (entry.files.length === 0)
      return {
        ok: false,
        manifest: undefined,
        error: `cache entry '${entry.key}' lists no files`,
      };
    let seenNames = new Set<string>();
    let hasResult = false;
    for (const f of entry.files) {
      if (!isSafeSegment(f.name))
        return {
          ok: false,
          manifest: undefined,
          error: `rejected unsafe filename '${f.name}' in entry '${entry.key}'`,
        };
      if (seenNames.has(f.name))
        return {
          ok: false,
          manifest: undefined,
          error: `duplicate filename '${f.name}' in entry '${entry.key}'`,
        };
      seenNames.add(f.name.clone());
      if (!isSafeSha256(f.sha256))
        return {
          ok: false,
          manifest: undefined,
          error: `invalid sha256 '${f.sha256}' for '${f.name}' in entry '${entry.key}'`,
        };
      if (f.size < 0 || f.size > MAX_BLOB_BYTES)
        return {
          ok: false,
          manifest: undefined,
          error: `invalid size ${f.size} for '${f.name}' in entry '${entry.key}'`,
        };
      if (f.name === "result.json") hasResult = true;
    }
    if (!hasResult)
      return {
        ok: false,
        manifest: undefined,
        error: `cache entry '${entry.key}' is missing result.json`,
      };
  }
  return { ok: true, manifest: parsed, error: "" };
}

function writeAtomic(
  path: string,
  data: string | u8[],
  mode: i64,
): void throws IoError {
  const temp = `${path}.tmp.${process.pid}.${randomUUID()}`;
  try {
    writeFileSync(temp, data);
    chmodSync(temp, mode);
    renameSync(temp, path);
  } catch (e) {
    try {
      rmSync(temp, { force: true });
    } catch (_e2) {}
    throw e;
  }
}

// Packages cached golden build entries from `cacheDir` into a content-addressed bundle under
// `outDir/<generation>/<target>/<mode>/` with a signed `manifest.json` and `manifest.sig`.
export function publishCacheBundle(
  cacheDir: string,
  outDir: string,
  meta: Ref<CacheMeta>,
  signingKeyPem: string,
): PublishResult throws Error | IoError | KeyError {
  const scope = remoteScopePath(meta);
  const scopeDir = join(outDir, scope);
  const blobsDir = join(scopeDir, BLOBS_DIR);
  mkdirSync(blobsDir, { recursive: true });

  let entries: ManifestEntry[] = [];
  let writtenBlobs = new Set<string>();

  if (existsSync(cacheDir)) {
    let dirNames = readdirSync(cacheDir);
    dirNames.sort();
    for (const key of dirNames) {
      if (!isSafeEntryKey(key)) continue;
      const entryDir = join(cacheDir, key);
      const st = lstatSync(entryDir, { throwIfNoEntry: false });
      if (st === undefined || st!.isSymbolicLink() || !st!.isDirectory())
        continue;
      if (!existsSync(join(entryDir, "result.json"))) continue;

      let fileNames = readdirSync(entryDir);
      fileNames.sort();
      let files: ManifestFile[] = [];
      for (const fname of fileNames) {
        if (!isSafeSegment(fname)) continue;
        const full = join(entryDir, fname);
        const fst = lstatSync(full, { throwIfNoEntry: false });
        if (fst === undefined || fst!.isSymbolicLink() || !fst!.isFile())
          continue;
        const bytes = readFileSync(full);
        const digest = sha256Hex(bytes);
        const executable = fname !== "result.json" || (fst!.mode & 0o111) !== 0;
        const blobPath = join(blobsDir, digest);
        if (!writtenBlobs.has(digest)) {
          if (!existsSync(blobPath))
            writeAtomic(blobPath, bytes.clone(), 0o644);
          writtenBlobs.add(digest.clone());
        }
        files.push({
          name: fname,
          sha256: digest,
          size: bytes.length as i64,
          executable,
        });
      }
      if (files.length > 0) entries.push({ key, files });
    }
  }

  const manifest: CacheManifest = {
    version: MANIFEST_VERSION,
    generation: meta.generation.clone(),
    target: meta.target.clone(),
    release: meta.release,
    entries,
  };
  const manifestJson = JSON.stringify(manifest);
  const sigB64 = signManifest(manifestJson, signingKeyPem);
  const manifestPath = join(scopeDir, MANIFEST_FILE);
  const signaturePath = join(scopeDir, SIGNATURE_FILE);
  writeAtomic(manifestPath, manifestJson, 0o644);
  writeAtomic(signaturePath, `${sigB64}\n`, 0o644);

  return {
    scopeDir,
    manifestPath,
    signaturePath,
    entryCount: manifest.entries.length as i64,
    blobCount: writtenBlobs.size as i64,
    manifest,
  };
}

function trimTrailingSlashes(url: string): string {
  let out = url;
  while (out.endsWith("/")) out = out.slice(0, (out.length as i64) - 1);
  return out;
}

async function downloadBytes(
  url: string,
  timeoutMs: i64,
  maxBytes: i64,
): Promise<{ ok: boolean; bytes: u8[]; error: string }> {
  if (url.startsWith("file://")) {
    const path = url.slice(7);
    try {
      const st = statSync(path);
      if ((st.size as i64) > maxBytes)
        return {
          ok: false,
          bytes: [],
          error: `file exceeds maximum size (${maxBytes} bytes): ${url}`,
        };
      const bytes = readFileSync(path);
      if ((bytes.length as i64) > maxBytes)
        return {
          ok: false,
          bytes: [],
          error: `file exceeds maximum size (${maxBytes} bytes): ${url}`,
        };
      return { ok: true, bytes, error: "" };
    } catch (e) {
      return { ok: false, bytes: [], error: e.message };
    }
  }
  try {
    const res = await fetch(url, {
      redirect: "error",
      maxResponseBytes: maxBytes > 0 ? maxBytes : 1,
      signal: AbortSignal.timeout(timeoutMs),
    });
    if (res.status !== 200)
      return { ok: false, bytes: [], error: `HTTP ${res.status} for ${url}` };
    const bytes = await res.bytes();
    if ((bytes.length as i64) > maxBytes)
      return {
        ok: false,
        bytes: [],
        error: `response exceeds maximum size (${maxBytes} bytes) for ${url}`,
      };
    return { ok: true, bytes, error: "" };
  } catch (e) {
    return { ok: false, bytes: [], error: e.message };
  }
}

// Fetches the signed manifest for `meta` from `remoteUrl`, verifies the CI signature and metadata,
// and hydrates any entries missing from `cacheDir`. Skips all network activity when `offline` is
// true, refuses unsigned or tampered data, and falls back cleanly on network errors.
export async function fetchMissingEntries(
  cacheDir: string,
  remoteUrl: string,
  meta: CacheMeta,
  publicKeyPem: string,
  options?: FetchOptions,
): Promise<FetchResult> {
  if (options?.offline === true) {
    return { fetched: 0, skipped: 0, rejected: 0, offline: true, error: "" };
  }
  const url = trimTrailingSlashes(remoteUrl.trim());
  if (url === "") {
    return { fetched: 0, skipped: 0, rejected: 0, offline: false, error: "" };
  }
  const allowFileUrl = options?.allowFileUrl ?? false;
  const urlProblem = validateRemoteUrl(url, allowFileUrl);
  if (urlProblem !== "") {
    return {
      fetched: 0,
      skipped: 0,
      rejected: 0,
      offline: false,
      error: urlProblem,
    };
  }
  const pubKey = resolveKeyMaterial(publicKeyPem);
  if (pubKey === "") {
    return {
      fetched: 0,
      skipped: 0,
      rejected: 0,
      offline: false,
      error: "missing public key for remote cache verification",
    };
  }
  let scope: string;
  try {
    scope = remoteScopePath(meta);
  } catch (e) {
    return {
      fetched: 0,
      skipped: 0,
      rejected: 0,
      offline: false,
      error: e.message,
    };
  }
  const timeoutMs = options?.timeoutMs ?? DEFAULT_TIMEOUT_MS;
  const base = `${url}/${scope}`;

  const manifestRes = await downloadBytes(
    `${base}/${MANIFEST_FILE}`,
    timeoutMs,
    MAX_MANIFEST_BYTES,
  );
  if (!manifestRes.ok) {
    return {
      fetched: 0,
      skipped: 0,
      rejected: 0,
      offline: false,
      error: manifestRes.error,
    };
  }
  const sigRes = await downloadBytes(
    `${base}/${SIGNATURE_FILE}`,
    timeoutMs,
    MAX_SIGNATURE_BYTES,
  );
  if (!sigRes.ok) {
    return {
      fetched: 0,
      skipped: 0,
      rejected: 0,
      offline: false,
      error: sigRes.error,
    };
  }

  const dec = new TextDecoder();
  const manifestJson = dec.decode(manifestRes.bytes);
  const sigText = dec.decode(sigRes.bytes);
  const verified = verifyManifest(manifestJson, sigText, meta, pubKey);
  if (!verified.ok || verified.manifest === undefined) {
    return {
      fetched: 0,
      skipped: 0,
      rejected: 1,
      offline: false,
      error: verified.error,
    };
  }

  try {
    mkdirSync(cacheDir, { recursive: true });
  } catch (e) {
    return {
      fetched: 0,
      skipped: 0,
      rejected: 0,
      offline: false,
      error: e.message,
    };
  }

  let fetched: i64 = 0;
  let skipped: i64 = 0;
  let rejected: i64 = 0;

  for (const entry of verified.manifest!.entries) {
    const entryDir = join(cacheDir, entry.key);
    if (existsSync(join(entryDir, "result.json"))) {
      skipped++;
      continue;
    }
    const staging = `${entryDir}.remote.${process.pid}.${randomUUID()}`;
    let entryOk = true;
    try {
      mkdirSync(staging, { recursive: true });
      for (const file of entry.files) {
        const blobRes = await downloadBytes(
          `${base}/${BLOBS_DIR}/${file.sha256}`,
          timeoutMs,
          file.size,
        );
        if (!blobRes.ok) {
          entryOk = false;
          break;
        }
        if ((blobRes.bytes.length as i64) !== file.size) {
          entryOk = false;
          break;
        }
        if (sha256Hex(blobRes.bytes) !== file.sha256) {
          entryOk = false;
          break;
        }
        const dest = join(staging, file.name);
        const mode: i64 = file.executable ? 0o755 : 0o644;
        writeAtomic(dest, blobRes.bytes, mode);
      }
      if (entryOk) {
        try {
          renameSync(staging, entryDir);
          fetched++;
        } catch (_e) {
          // Another runner populated this entry first.
          try {
            rmSync(staging, { recursive: true, force: true });
          } catch (_e2) {}
          skipped++;
        }
      } else {
        rejected++;
        try {
          rmSync(staging, { recursive: true, force: true });
        } catch (_e2) {}
      }
    } catch (_e) {
      rejected++;
      try {
        rmSync(staging, { recursive: true, force: true });
      } catch (_e2) {}
    }
  }

  return { fetched, skipped, rejected, offline: false, error: "" };
}
