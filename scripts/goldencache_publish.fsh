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
      const val =
        a === "--out" ? (i + 1 < args.length ? args[++i]! : "") : a.slice(6);
      if (val === "") {
        console.error("--out needs a directory path");
        process.exit(2);
      }
      outDir = val;
    } else if (a === "--fishc" || a.startsWith("--fishc=")) {
      const val =
        a === "--fishc" ? (i + 1 < args.length ? args[++i]! : "") : a.slice(8);
      if (val === "") {
        console.error("--fishc needs a path");
        process.exit(2);
      }
      fishc = val;
    } else if (a === "--cache-dir" || a.startsWith("--cache-dir=")) {
      const val =
        a === "--cache-dir"
          ? i + 1 < args.length
            ? args[++i]!
            : ""
          : a.slice(12);
      if (val === "") {
        console.error("--cache-dir needs a directory path");
        process.exit(2);
      }
      cacheDir = val;
    } else if (a === "--generation" || a.startsWith("--generation=")) {
      const val =
        a === "--generation"
          ? i + 1 < args.length
            ? args[++i]!
            : ""
          : a.slice(13);
      if (val === "") {
        console.error("--generation needs a value");
        process.exit(2);
      }
      genId = val;
    } else if (a === "--target" || a.startsWith("--target=")) {
      const val =
        a === "--target" ? (i + 1 < args.length ? args[++i]! : "") : a.slice(9);
      if (val === "") {
        console.error("--target needs a value");
        process.exit(2);
      }
      target = val;
    } else if (a === "--release") {
      release = true;
    } else if (a === "--signing-key" || a.startsWith("--signing-key=")) {
      const val =
        a === "--signing-key"
          ? i + 1 < args.length
            ? args[++i]!
            : ""
          : a.slice(14);
      if (val === "") {
        console.error("--signing-key needs a PEM string or path");
        process.exit(2);
      }
      signingKeyRaw = val;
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
