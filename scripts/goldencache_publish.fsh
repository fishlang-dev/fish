// Packages and signs the local golden build cache for CI publication.
//   fishc run scripts/goldencache_publish.fsh -- --out <dir>
//       [--fishc <path>] [--cache-dir <dir>] [--generation <id>]
//       [--target <target>] [--release] [--signing-key <pem-or-path>]
import { spawnSync } from "node:child_process";
import { KeyError } from "node:crypto";
import { generation } from "../tests/goldencache.fsh";
import { environment } from "../tests/harness.fsh";
import {
  defaultTarget,
  publishCacheBundle,
  remoteGeneration,
  resolveKeyMaterial,
  SIGNING_KEY_ENV,
} from "../tests/remotecache.fsh";

function clangBanner(): string throws Error {
  const res = spawnSync("clang", ["--version"], {
    env: environment("NO_COLOR"),
  });
  if (res.error !== null || (res.status ?? -1) !== 0)
    throw new Error("failed to query clang --version");
  return new TextDecoder().decode(res.stdout);
}

async function main(): Promise<void> throws Error | IoError | KeyError {
  let fishc = process.env.FISHC ?? "fishc";
  let outDir = "";
  let cacheDir = "";
  let genId = "";
  let target = defaultTarget();
  let release = false;
  let signingKeyRaw = process.env[SIGNING_KEY_ENV] ?? "";

  const args = process.argv.slice(2);
  for (let i = 0; i < args.length; i++) {
    const a = args[i]!;
    if (a === "--out" || a.startsWith("--out=")) {
      outDir =
        a === "--out" ? (i + 1 < args.length ? args[++i]! : "") : a.slice(6);
    } else if (a === "--fishc" || a.startsWith("--fishc=")) {
      fishc =
        a === "--fishc" ? (i + 1 < args.length ? args[++i]! : "") : a.slice(8);
    } else if (a === "--cache-dir" || a.startsWith("--cache-dir=")) {
      cacheDir =
        a === "--cache-dir"
          ? i + 1 < args.length
            ? args[++i]!
            : ""
          : a.slice(12);
    } else if (a === "--generation" || a.startsWith("--generation=")) {
      genId =
        a === "--generation"
          ? i + 1 < args.length
            ? args[++i]!
            : ""
          : a.slice(13);
    } else if (a === "--target" || a.startsWith("--target=")) {
      target =
        a === "--target" ? (i + 1 < args.length ? args[++i]! : "") : a.slice(9);
    } else if (a === "--release") {
      release = true;
    } else if (a === "--signing-key" || a.startsWith("--signing-key=")) {
      signingKeyRaw =
        a === "--signing-key"
          ? i + 1 < args.length
            ? args[++i]!
            : ""
          : a.slice(14);
    } else {
      console.error(`unknown option '${a}'`);
      process.exit(2);
    }
  }

  if (outDir === "") {
    console.error("--out <dir> is required");
    process.exit(2);
  }
  const signingKey = resolveKeyMaterial(signingKeyRaw);
  if (signingKey === "") {
    console.error(
      `--signing-key or ${SIGNING_KEY_ENV} must provide an Ed25519 private key PEM or path`,
    );
    process.exit(2);
  }

  if (cacheDir === "" || genId === "") {
    const clang = clangBanner();
    if (cacheDir === "") cacheDir = generation(fishc, clang);
    if (genId === "") genId = remoteGeneration(fishc, clang);
  }

  const published = publishCacheBundle(
    cacheDir,
    outDir,
    { generation: genId, target, release },
    signingKey,
  );
  console.log(
    `published ${published.entryCount} entries (${published.blobCount} blobs) to ${published.scopeDir}`,
  );
  console.log(`manifest: ${published.manifestPath}`);
  console.log(`signature: ${published.signaturePath}`);
}
