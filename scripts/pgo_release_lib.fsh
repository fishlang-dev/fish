// Pure helpers for PGO release profile naming, SHA-256 manifest formatting and
// verification, training CLI argument parsing, and promote.fsh PGO option resolution.
import { createHash } from "std:crypto";
import { existsSync, readFileSync } from "std:fs";
import { basename } from "std:path";

export const DEFAULT_RELEASES_URL =
  "https://github.com/fishlang-dev/fish/releases/download";

export type TrainArgs = {
  version: string;
  source?: string;
  outDir: string;
  fishc?: string;
  llvmProfdata?: string;
};

export type PromotePgoSpec = {
  enabled: boolean;
  profilePath?: string;
  profileUrl?: string;
  checksumUrl?: string;
  expectedSha256?: string;
  profileName: string;
  checksumName: string;
};

export function stripLeadingV(versionOrTag: string): string {
  return versionOrTag.startsWith("v") ? versionOrTag.slice(1) : versionOrTag;
}

export function isValidReleaseVersion(version: string): boolean {
  return /^\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?$/.test(version);
}

// Canonical published PGO profile asset name for a release version or tag.
export function pgoProfileName(versionOrTag: string): string {
  return `fishc-pgo-${stripLeadingV(versionOrTag)}.profdata`;
}

// Canonical SHA-256 manifest filename for a published PGO profile.
export function pgoChecksumName(versionOrTag: string): string {
  return `${pgoProfileName(versionOrTag)}.sha256`;
}

export function pgoProfileUrl(releasesBase: string, tag: string): string {
  const base = releasesBase.endsWith("/")
    ? releasesBase.slice(0, -1)
    : releasesBase;
  return `${base}/${tag}/${pgoProfileName(tag)}`;
}

export function pgoChecksumUrl(releasesBase: string, tag: string): string {
  const base = releasesBase.endsWith("/")
    ? releasesBase.slice(0, -1)
    : releasesBase;
  return `${base}/${tag}/${pgoChecksumName(tag)}`;
}

export function isValidSha256(hex: string): boolean {
  return /^[0-9a-f]{64}$/.test(hex);
}

export function normalizeSha256(hex: string, label: string): string throws Error {
  const normalized = hex.trim().toLowerCase();
  if (!isValidSha256(normalized)) {
    throw new Error(
      `${label} must be a 64-character hex sha256, got '${hex}'`,
    );
  }
  return normalized;
}

export function sha256Bytes(bytes: Ref<u8[]>): string {
  return createHash("sha256").update(bytes.clone()).digest("hex");
}

export function sha256File(path: string): string throws IoError {
  return createHash("sha256").update(readFileSync(path)).digest("hex");
}

// Formats a standard sha256sum-compatible manifest line: "<hex>  <filename>\n".
export function formatChecksumManifest(
  sha256: string,
  filename: string,
): string throws Error {
  const normalized = normalizeSha256(sha256, "sha256");
  const cleanName = filename.trim();
  if (
    cleanName === "" ||
    cleanName.includes("\n") ||
    cleanName.includes("\r")
  ) {
    throw new Error(`invalid manifest filename '${filename}'`);
  }
  return `${normalized}  ${cleanName}\n`;
}

// Parses a sha256sum manifest (`<hex>  <filename>`, `<hex> *<filename>`, or bare `<hex>`).
// When `expectedFilename` is non-empty and the manifest names a file, the basename must match.
export function parseChecksumManifest(
  content: string,
  expectedFilename: string = "",
): string throws Error {
  let line = "";
  for (const raw of content.split("\n")) {
    const trimmed = raw.trim();
    if (trimmed === "" || trimmed.startsWith("#")) continue;
    line = trimmed;
    break;
  }
  if (line === "") {
    throw new Error("PGO checksum manifest is empty");
  }
  const m = /^([0-9a-fA-F]{64})(?:\s+\*?(.+))?$/.exec(line);
  if (m === null) {
    throw new Error(`PGO checksum manifest holds no valid sha256: '${line}'`);
  }
  const digest = m[1]!.toLowerCase();
  const named = m[2];
  if (expectedFilename !== "" && named !== undefined) {
    const manifestFile = basename(named.trim());
    if (manifestFile !== expectedFilename) {
      throw new Error(
        `PGO checksum manifest names '${manifestFile}', expected '${expectedFilename}'`,
      );
    }
  }
  return digest;
}

// Verifies that `profilePath` exists and its SHA-256 matches `expectedSha256`.
// Returns the verified lowercase hex digest, or throws on missing file / mismatch.
export function verifyProfileSha256(
  profilePath: string,
  expectedSha256: string,
): string throws IoError | Error {
  const want = normalizeSha256(expectedSha256, "expected PGO sha256");
  if (!existsSync(profilePath)) {
    throw new Error(`PGO profile not found at '${profilePath}'`);
  }
  const got = sha256File(profilePath);
  if (got !== want) {
    throw new Error(
      `PGO profile '${profilePath}' sha256 mismatch: expected ${want}, got ${got}`,
    );
  }
  return got;
}

// Verifies `profilePath` against a `.sha256` manifest file on disk.
export function verifyProfileAgainstManifest(
  profilePath: string,
  manifestPath: string,
  expectedFilename: string = "",
): string throws IoError | Error {
  if (!existsSync(manifestPath)) {
    throw new Error(`PGO checksum manifest not found at '${manifestPath}'`);
  }
  const content = readFileSync(manifestPath, "utf8");
  const want = parseChecksumManifest(content, expectedFilename);
  return verifyProfileSha256(profilePath, want);
}

export function isHttpUrl(value: string): boolean {
  return value.startsWith("http://") || value.startsWith("https://");
}

// Parses arguments to `scripts/pgo_release.fsh -- train <version> [options]`.
export function parseTrainArgs(args: Ref<string[]>): TrainArgs throws Error {
  if (args.length === 0) {
    throw new Error(
      "usage: fishc run scripts/pgo_release.fsh -- train <version> [--source <tree>] [--out-dir <dir>] [--fishc <path>] [--llvm-profdata <path>]",
    );
  }
  const version = stripLeadingV(args[0]!);
  if (!isValidReleaseVersion(version)) {
    throw new Error(`invalid release version '${args[0]!}'`);
  }
  let source: string | undefined = undefined;
  let outDir = "dist";
  let fishc: string | undefined = undefined;
  let llvmProfdata: string | undefined = undefined;

  for (let i: usize = 1; i < args.length; i++) {
    const arg = args[i]!;
    if (arg === "--source") {
      if (i + 1 >= args.length || args[i + 1]!.startsWith("--")) {
        throw new Error("--source requires a directory path");
      }
      source = args[i + 1]!.clone();
      i += 1;
    } else if (arg === "--out-dir") {
      if (i + 1 >= args.length || args[i + 1]!.startsWith("--")) {
        throw new Error("--out-dir requires a directory path");
      }
      outDir = args[i + 1]!.clone();
      i += 1;
    } else if (arg === "--fishc") {
      if (i + 1 >= args.length || args[i + 1]!.startsWith("--")) {
        throw new Error("--fishc requires a binary path");
      }
      fishc = args[i + 1]!.clone();
      i += 1;
    } else if (arg === "--llvm-profdata") {
      if (i + 1 >= args.length || args[i + 1]!.startsWith("--")) {
        throw new Error("--llvm-profdata requires a tool path");
      }
      llvmProfdata = args[i + 1]!.clone();
      i += 1;
    } else {
      throw new Error(`unknown argument '${arg}'`);
    }
  }

  return {
    version,
    source,
    outDir,
    fishc,
    llvmProfdata,
  };
}

// Resolves PGO profile and SHA-256 pinning options for `scripts/promote.fsh`.
// Precedence for expected SHA-256: --pgo-sha256 flag > pinned stage0.toml pgo_sha256 >
// manifest file (local `<profile>.sha256` or remote `<checksumUrl>`).
export function resolvePromotePgoOptions(
  args: Ref<string[]>,
  version: string,
  releasesBase: string = DEFAULT_RELEASES_URL,
  pinnedPgoSha256: string | undefined = undefined,
): PromotePgoSpec throws Error {
  const cleanVersion = stripLeadingV(version);
  const tag = `v${cleanVersion}`;
  const profileName = pgoProfileName(tag);
  const checksumName = pgoChecksumName(tag);

  let noPgo = false;
  let profileArg: string | undefined = undefined;
  let shaArg: string | undefined = undefined;

  for (let i: usize = 0; i < args.length; i++) {
    const arg = args[i]!;
    if (arg === "--no-pgo") {
      noPgo = true;
    } else if (arg === "--pgo-profile") {
      if (i + 1 >= args.length || args[i + 1]!.startsWith("--")) {
        throw new Error("--pgo-profile requires a path or URL");
      }
      profileArg = args[i + 1]!.clone();
      i += 1;
    } else if (arg.startsWith("--pgo-profile=")) {
      const value = arg.slice("--pgo-profile=".length as i64);
      if (value === "") {
        throw new Error("--pgo-profile requires a path or URL");
      }
      profileArg = value;
    } else if (arg === "--pgo-sha256") {
      if (i + 1 >= args.length || args[i + 1]!.startsWith("--")) {
        throw new Error("--pgo-sha256 requires a 64-character hex digest");
      }
      shaArg = normalizeSha256(args[i + 1]!, "--pgo-sha256");
      i += 1;
    } else if (arg.startsWith("--pgo-sha256=")) {
      const value = arg.slice("--pgo-sha256=".length as i64);
      shaArg = normalizeSha256(value, "--pgo-sha256");
    }
  }

  if (noPgo && (profileArg !== undefined || shaArg !== undefined)) {
    throw new Error("--no-pgo cannot be combined with --pgo-profile or --pgo-sha256");
  }

  if (noPgo) {
    return {
      enabled: false,
      profileName,
      checksumName,
    };
  }

  let expectedSha256: string | undefined = shaArg;
  if (expectedSha256 === undefined && pinnedPgoSha256 !== undefined) {
    expectedSha256 = normalizeSha256(pinnedPgoSha256!, "stage0.toml pgo_sha256");
  }

  if (profileArg !== undefined) {
    if (isHttpUrl(profileArg!)) {
      return {
        enabled: true,
        profileUrl: profileArg!,
        checksumUrl: `${profileArg!}.sha256`,
        expectedSha256,
        profileName,
        checksumName,
      };
    }
    return {
      enabled: true,
      profilePath: profileArg!,
      expectedSha256,
      profileName,
      checksumName,
    };
  }

  return {
    enabled: true,
    profileUrl: pgoProfileUrl(releasesBase, tag),
    checksumUrl: pgoChecksumUrl(releasesBase, tag),
    expectedSha256,
    profileName,
    checksumName,
  };
}
