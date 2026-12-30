// Signed single-binary self-updater, imported as std:updater: fetches and parses a release
// manifest, compares semantic versions, verifies downloaded binaries with Ed25519 (and optional
// SHA-256) using std:crypto, and atomically replaces the running executable in place.
import {
  createPublicKey,
  hash,
  randomBytes,
  timingSafeEqual,
  verify,
  type JsonWebKey,
  KeyError,
  KeyObject,
} from "std:crypto";
import {
  closeSync,
  constants,
  fchmodSync,
  fsyncSync,
  openSync,
  realpathSync,
  renameSync,
  statSync,
  unlinkSync,
  writeSync,
} from "std:fs";
import { arch, platform } from "std:os";
import { basename, dirname, join } from "std:path";
import { execPath } from "std:process";

export type UpdateErrorCode =
  | "MANIFEST_FETCH"
  | "MANIFEST_INVALID"
  | "PLATFORM_UNSUPPORTED"
  | "DOWNLOAD_FAILED"
  | "SIGNATURE_INVALID"
  | "HASH_MISMATCH"
  | "KEY_INVALID"
  | "REPLACE_FAILED";

export class UpdateError extends Error {
  readonly code: UpdateErrorCode;

  constructor(code: UpdateErrorCode, message: string) {
    super(message);
    this.name = "UpdateError";
    this.code = code;
  }
}

export type PlatformArtifact = {
  url: string;
  signature: string;
  sha256?: string;
  size?: i64;
};

export type ReleaseManifest = {
  version: string;
  url?: string;
  signature?: string;
  sha256?: string;
  notes?: string;
  pubDate?: string;
  platforms?: Record<string, PlatformArtifact>;
};

export type ResolvedRelease = {
  version: string;
  url: string;
  signature: string;
  sha256?: string;
  notes?: string;
  pubDate?: string;
  platform?: string;
};

export type CheckUpdateOptions = {
  manifestUrl: string;
  currentVersion: string;
  platform?: string;
  headers?: Record<string, string>;
  allowInsecureHttp?: boolean;
};

export type UpdateCheckResult = {
  updateAvailable: boolean;
  currentVersion: string;
  latestVersion: string;
  release?: ResolvedRelease;
};

export type VerifyOptions = {
  sha256?: string;
};

export type ApplyUpdateOptions = {
  manifestUrl?: string;
  release?: ResolvedRelease;
  currentVersion?: string;
  publicKey: string | KeyObject;
  targetPath?: string;
  platform?: string;
  mode?: i64;
  headers?: Record<string, string>;
  allowInsecureHttp?: boolean;
};

export type ApplyUpdateResult = {
  updated: boolean;
  previousVersion?: string;
  version: string;
  targetPath: string;
  sha256: string;
};

type ParsedSemver = {
  major: i64;
  minor: i64;
  patch: i64;
  prerelease: string[];
};

// The host platform key used in `manifest.platforms`, e.g. "darwin-arm64" or "linux-x64".
export function currentPlatform(): string {
  return platform() + "-" + arch();
}

function parseNonNegInt(text: string): i64 {
  if (text === "" || !/^[0-9]+$/.test(text)) return -1;
  if (text.length > 1 && text.startsWith("0")) return -1;
  return parseInt(text) ?? -1;
}

function parseSemver(raw: string): ParsedSemver throws UpdateError {
  const trimmed = raw.trim();
  const clean =
    trimmed.startsWith("v") || trimmed.startsWith("V")
      ? trimmed.slice(1)
      : trimmed;
  const plusAt = clean.indexOf("+");
  const withoutBuild = plusAt >= 0 ? clean.slice(0, plusAt) : clean;
  const dashAt = withoutBuild.indexOf("-");
  const core = dashAt >= 0 ? withoutBuild.slice(0, dashAt) : withoutBuild;
  const preText = dashAt >= 0 ? withoutBuild.slice(dashAt + 1) : "";
  const parts = core.split(".");
  if (parts.length !== 3)
    throw new UpdateError(
      "MANIFEST_INVALID",
      "invalid semantic version '" + raw + "'",
    );
  const major = parseNonNegInt(parts[0]!);
  const minor = parseNonNegInt(parts[1]!);
  const patch = parseNonNegInt(parts[2]!);
  if (major < 0 || minor < 0 || patch < 0)
    throw new UpdateError(
      "MANIFEST_INVALID",
      "invalid semantic version '" + raw + "'",
    );
  let prerelease: string[] = [];
  if (dashAt >= 0) {
    if (preText === "")
      throw new UpdateError(
        "MANIFEST_INVALID",
        "invalid semantic version '" + raw + "'",
      );
    for (const id of preText.split(".")) {
      if (id === "" || !/^[0-9A-Za-z-]+$/.test(id))
        throw new UpdateError(
          "MANIFEST_INVALID",
          "invalid semantic version '" + raw + "'",
        );
      prerelease.push(id);
    }
  }
  return { major, minor, patch, prerelease };
}

// SemVer 2.0.0 comparison: returns -1 when a < b, 0 when equal, 1 when a > b.
export function compareVersions(a: string, b: string): i64 throws UpdateError {
  const va = parseSemver(a);
  const vb = parseSemver(b);
  if (va.major !== vb.major) return va.major < vb.major ? -1 : 1;
  if (va.minor !== vb.minor) return va.minor < vb.minor ? -1 : 1;
  if (va.patch !== vb.patch) return va.patch < vb.patch ? -1 : 1;
  const aPre = va.prerelease.length;
  const bPre = vb.prerelease.length;
  if (aPre === 0 && bPre === 0) return 0;
  if (aPre === 0) return 1;
  if (bPre === 0) return -1;
  const n = aPre < bPre ? aPre : bPre;
  for (let i: usize = 0; i < n; i++) {
    const x = va.prerelease[i]!;
    const y = vb.prerelease[i]!;
    if (x === y) continue;
    const xNum = /^[0-9]+$/.test(x);
    const yNum = /^[0-9]+$/.test(y);
    if (xNum && yNum) {
      const xi = parseInt(x) ?? 0;
      const yi = parseInt(y) ?? 0;
      if (xi !== yi) return xi < yi ? -1 : 1;
    } else if (xNum !== yNum) {
      return xNum ? -1 : 1;
    } else {
      return x < y ? -1 : 1;
    }
  }
  if (aPre === bPre) return 0;
  return aPre < bPre ? -1 : 1;
}

// Parses a JSON release manifest and resolves the artifact for `platformKey` (defaulting to the
// current host platform).
export function parseManifest(
  json: string,
  platformKey?: string,
): { manifest: ReleaseManifest; release: ResolvedRelease } throws UpdateError {
  let manifest: ReleaseManifest;
  try {
    manifest = JSON.parse<ReleaseManifest>(json);
  } catch (e) {
    throw new UpdateError(
      "MANIFEST_INVALID",
      "release manifest is not valid JSON: " +
        (e as { message: string }).message,
    );
  }
  if (manifest.version === "")
    throw new UpdateError(
      "MANIFEST_INVALID",
      "release manifest is missing 'version'",
    );
  // Validate semver syntax up front.
  parseSemver(manifest.version);

  const wantedPlatform = platformKey ?? currentPlatform();
  let url = "";
  let signature = "";
  let sha256: string | undefined = undefined;
  let chosenPlatform: string | undefined = undefined;

  if (manifest.platforms !== undefined) {
    const entry = manifest.platforms[wantedPlatform];
    if (entry !== undefined) {
      url = entry.url.clone();
      signature = entry.signature.clone();
      sha256 = entry.sha256.clone();
      chosenPlatform = wantedPlatform;
    } else if (
      manifest.url !== undefined &&
      manifest.url !== "" &&
      manifest.signature !== undefined &&
      manifest.signature !== ""
    ) {
      url = manifest.url.clone();
      signature = manifest.signature.clone();
      sha256 = manifest.sha256.clone();
    } else {
      throw new UpdateError(
        "PLATFORM_UNSUPPORTED",
        "release manifest has no artifact for platform '" +
          wantedPlatform +
          "'",
      );
    }
  } else {
    url = (manifest.url ?? "").clone();
    signature = (manifest.signature ?? "").clone();
    sha256 = manifest.sha256.clone();
  }

  if (url === "")
    throw new UpdateError(
      "MANIFEST_INVALID",
      "release manifest is missing artifact 'url'",
    );
  parseHttpUrl(url, "artifact URL");
  if (signature === "")
    throw new UpdateError(
      "MANIFEST_INVALID",
      "release manifest is missing artifact 'signature'",
    );

  const release: ResolvedRelease = {
    version: manifest.version,
    url,
    signature,
    sha256,
    notes: manifest.notes,
    pubDate: manifest.pubDate,
    platform: chosenPlatform,
  };
  return { manifest, release };
}

function decodeSignature(sig: string | u8[]): u8[] | null {
  if (typeof sig !== "string") return sig.length === 64 ? sig : null;
  const text = sig.trim();
  if (text === "") return null;
  if (/^[0-9a-fA-F]{128}$/.test(text)) {
    try {
      const b = u8.fromHex(text);
      return b.length === 64 ? b : null;
    } catch (_e) {
      return null;
    }
  }
  try {
    const url = text.includes("-") || text.includes("_");
    const b = url
      ? u8.fromBase64(text, { alphabet: "base64url" })
      : u8.fromBase64(text);
    return b.length === 64 ? b : null;
  } catch (_e) {
    return null;
  }
}

function decodeRawPublicKey(text: string): u8[] | null {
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

function parsePublicKey(publicKey: string | KeyObject): KeyObject throws UpdateError {
  let key: KeyObject;
  try {
    if (publicKey instanceof KeyObject) {
      key = createPublicKey(publicKey);
    } else {
      const text = publicKey.trim();
      if (text === "")
        throw new KeyError("public key is empty");
      if (text.startsWith("-----BEGIN")) {
        key = createPublicKey(text);
      } else if (text.startsWith("{")) {
        const jwk = JSON.parse<JsonWebKey>(text);
        key = createPublicKey({ key: jwk, format: "jwk" });
      } else {
        const raw = decodeRawPublicKey(text);
        if (raw === null)
          throw new KeyError(
            "expected a PEM public key, an Ed25519 JWK, or a 32-byte hex/base64 key",
          );
        const jwk: JsonWebKey = {
          kty: "OKP",
          crv: "Ed25519",
          x: raw.toBase64({ alphabet: "base64url", omitPadding: true }),
        };
        key = createPublicKey({ key: jwk, format: "jwk" });
      }
    }
  } catch (e) {
    throw new UpdateError(
      "KEY_INVALID",
      "invalid Ed25519 public key: " + (e as { message: string }).message,
    );
  }
  if (key.asymmetricKeyType !== "ed25519")
    throw new UpdateError(
      "KEY_INVALID",
      "expected an Ed25519 public key, not '" + key.asymmetricKeyType + "'",
    );
  return key;
}

function sha256Matches(bytes: Ref<u8[]>, expectedHex: string): boolean {
  const want = expectedHex.trim().toLowerCase();
  if (!/^[0-9a-f]{64}$/.test(want)) return false;
  const actual = hash("sha256", bytes.clone(), "hex");
  const a = new TextEncoder().encode(actual);
  const b = new TextEncoder().encode(want);
  return a.length === b.length && timingSafeEqual(a, b);
}

// Verifies `bytes` against an Ed25519 `signature` (base64, base64url, hex, or 64 raw bytes) under
// `publicKey` (PEM, JWK JSON, raw 32-byte hex/base64, or KeyObject), and optional SHA-256 hex.
export function verifyArtifact(
  bytes: Ref<u8[]>,
  signature: string | u8[],
  publicKey: string | KeyObject,
  options?: VerifyOptions,
): boolean throws UpdateError {
  const key = parsePublicKey(publicKey);
  const expectedHash = options?.sha256;
  if (expectedHash !== undefined && expectedHash !== "") {
    if (!sha256Matches(bytes, expectedHash)) return false;
  }
  const sigBytes = decodeSignature(signature);
  if (sigBytes === null) return false;
  return verify(null, bytes.clone(), key, sigBytes);
}

// Writes `newBinaryBytes` to a temporary file in the same directory as `targetPath` (defaulting to
// `process.execPath`), sets executable permissions (`0o755`), fsyncs, and atomically renames over
// the target. Cleans up the temporary file on any error.
export function replaceExecutable(
  newBinaryBytes: Ref<u8[]>,
  targetPath?: string,
  mode: i64 = 0o755,
): string throws UpdateError | IoError {
  const rawTarget = targetPath ?? execPath();
  if (rawTarget === "")
    throw new UpdateError("REPLACE_FAILED", "target executable path is empty");
  const existing = statSync(rawTarget, { throwIfNoEntry: false });
  const target = existing === undefined ? rawTarget : realpathSync(rawTarget);
  const dir = dirname(target);
  const tempPath = join(
    dir,
    "." + basename(target) + ".update-" + randomBytes(8).toHex() + ".tmp",
  );
  const fd = openSync(
    tempPath,
    constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL,
    mode,
  );
  let open = true;
  try {
    const total = newBinaryBytes.length as i64;
    let written: i64 = 0;
    while (written < total) {
      written += writeSync(fd, newBinaryBytes, written, total - written, null);
    }
    fchmodSync(fd, mode);
    fsyncSync(fd);
    open = false;
    closeSync(fd);
    renameSync(tempPath, target);
    return target;
  } catch (e) {
    try {
      if (open) closeSync(fd);
    } catch (_e) {}
    try {
      unlinkSync(tempPath);
    } catch (_e) {}
    throw e;
  }
}

function parseHttpUrl(raw: string, label: string): URL throws UpdateError {
  let parsed: URL;
  try {
    parsed = new URL(raw);
  } catch (_e) {
    throw new UpdateError(
      "MANIFEST_INVALID",
      label + " is not a valid URL: '" + raw + "'",
    );
  }
  if (parsed.protocol !== "https:" && parsed.protocol !== "http:")
    throw new UpdateError(
      "MANIFEST_INVALID",
      label +
        " must use https:// or http://, not '" +
        parsed.protocol +
        "'",
    );
  return parsed;
}

function isLoopbackHost(hostname: string): boolean {
  const lower = hostname.toLowerCase();
  return lower === "localhost" || lower === "127.0.0.1" || lower === "[::1]" || lower === "::1";
}

function validateUpdateUrl(
  url: string,
  allowInsecureHttp: boolean,
): URL throws UpdateError {
  const parsed = parseHttpUrl(url, "update URL");
  if (
    parsed.protocol === "http:" &&
    !allowInsecureHttp &&
    !isLoopbackHost(parsed.hostname)
  )
    throw new UpdateError(
      "MANIFEST_INVALID",
      "refusing insecure http:// update URL '" +
        url +
        "'; use https:// or pass allowInsecureHttp: true",
    );
  return parsed;
}

function requestHeaders(
  extra?: Record<string, string>,
  stripSensitive: boolean = false,
): Headers {
  let headers = new Headers();
  if (extra !== undefined) {
    for (const [k, v] of Object.entries(extra)) {
      if (stripSensitive) {
        const lower = k.toLowerCase();
        if (lower === "authorization" || lower === "cookie") continue;
      }
      headers.set(k, v);
    }
  }
  return headers;
}

// Fetches and parses the release manifest at `options.manifestUrl` and compares its version
// against `options.currentVersion`.
export async function checkForUpdate(
  options: CheckUpdateOptions,
): Promise<UpdateCheckResult> throws UpdateError | IoError | AbortError {
  validateUpdateUrl(options.manifestUrl, options.allowInsecureHttp ?? false);
  const headers = requestHeaders(options.headers);
  const res = await fetch(options.manifestUrl, { headers });
  if (!res.ok)
    throw new UpdateError(
      "MANIFEST_FETCH",
      "failed to fetch release manifest from " +
        options.manifestUrl +
        ": HTTP " +
        String(res.status),
    );
  const body = await res.text();
  const parsed = parseManifest(body, options.platform);
  const cmp = compareVersions(parsed.release.version, options.currentVersion);
  if (cmp > 0) {
    return {
      updateAvailable: true,
      currentVersion: options.currentVersion,
      latestVersion: parsed.release.version,
      release: parsed.release,
    };
  }
  return {
    updateAvailable: false,
    currentVersion: options.currentVersion,
    latestVersion: parsed.release.version,
  };
}

// Downloads the release artifact, verifies its optional SHA-256 and required Ed25519 signature
// against `options.publicKey`, and atomically replaces `options.targetPath` (or `process.execPath`).
// Refuses to touch the target binary if verification fails.
export async function applyUpdate(
  options: ApplyUpdateOptions,
): Promise<ApplyUpdateResult> throws UpdateError | IoError | AbortError {
  // Validate the public key before doing network I/O.
  const key = parsePublicKey(options.publicKey);
  const target = options.targetPath ?? execPath();
  const allowInsecure = options.allowInsecureHttp ?? false;

  let release = options.release;
  let manifestOrigin: string | undefined = undefined;
  if (release === undefined) {
    if (options.manifestUrl === undefined || options.manifestUrl === "")
      throw new UpdateError(
        "MANIFEST_INVALID",
        "applyUpdate requires either 'release' or 'manifestUrl'",
      );
    if (options.currentVersion === undefined || options.currentVersion === "")
      throw new UpdateError(
        "MANIFEST_INVALID",
        "applyUpdate with 'manifestUrl' requires 'currentVersion'",
      );
    manifestOrigin = validateUpdateUrl(options.manifestUrl, allowInsecure).origin;
    const check = await checkForUpdate({
      manifestUrl: options.manifestUrl,
      currentVersion: options.currentVersion,
      platform: options.platform,
      headers: options.headers.clone(),
      allowInsecureHttp: allowInsecure,
    });
    if (!check.updateAvailable || check.release === undefined) {
      return {
        updated: false,
        previousVersion: options.currentVersion,
        version: check.latestVersion,
        targetPath: target,
        sha256: "",
      };
    }
    release = check.release;
  } else if (
    options.currentVersion !== undefined &&
    options.currentVersion !== "" &&
    compareVersions(release.version, options.currentVersion) <= 0
  ) {
    return {
      updated: false,
      previousVersion: options.currentVersion,
      version: release.version,
      targetPath: target,
      sha256: "",
    };
  }

  const downloadUrl = validateUpdateUrl(release.url, allowInsecure);
  const crossOrigin =
    manifestOrigin !== undefined && downloadUrl.origin !== manifestOrigin;
  const headers = requestHeaders(options.headers, crossOrigin);
  const res = await fetch(release.url, { headers });
  if (!res.ok)
    throw new UpdateError(
      "DOWNLOAD_FAILED",
      "failed to download release binary from " +
        release.url +
        ": HTTP " +
        String(res.status),
    );
  const bytes = await res.bytes();

  if (release.sha256 !== undefined && release.sha256 !== "") {
    if (!sha256Matches(bytes, release.sha256))
      throw new UpdateError(
        "HASH_MISMATCH",
        "downloaded binary SHA-256 does not match manifest",
      );
  }

  const sigBytes = decodeSignature(release.signature);
  if (sigBytes === null || !verify(null, bytes.clone(), key, sigBytes))
    throw new UpdateError(
      "SIGNATURE_INVALID",
      "downloaded binary Ed25519 signature verification failed",
    );

  const actualSha256 = hash("sha256", bytes.clone(), "hex");
  const replaced = replaceExecutable(bytes, target, options.mode ?? 0o755);
  return {
    updated: true,
    previousVersion: options.currentVersion,
    version: release.version,
    targetPath: replaced,
    sha256: actualSha256,
  };
}
