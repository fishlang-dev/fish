// Trains and verifies published PGO release profiles for fishc.
//
// `train <version>` builds an instrumented fishc from the release tree, runs the
// self-check and cold dev-build workloads against `src`, merges the resulting
// `.profraw` files into `<out-dir>/fishc-pgo-<version>.profdata`, computes its
// SHA-256 digest, and writes `<out-dir>/fishc-pgo-<version>.profdata.sha256`.
//
// `verify <profile> (--sha256 <hex> | --manifest <path>)` verifies a profile
// against a pinned SHA-256 digest or checksum manifest.
//
//   fishc run scripts/pgo_release.fsh -- train <version> [--source <tree>] [--out-dir <dir>] [--fishc <path>] [--llvm-profdata <path>]
//   fishc run scripts/pgo_release.fsh -- verify <profile> (--sha256 <hex> | --manifest <path>)
import { spawn, spawnSync } from "std:child_process";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { basename, join, resolve } from "std:path";
import {
  formatChecksumManifest,
  parseTrainArgs,
  pgoChecksumName,
  pgoProfileName,
  sha256File,
  verifyProfileAgainstManifest,
  verifyProfileSha256,
} from "./pgo_release_lib.fsh";
import { unpacked } from "./stage0.fsh";

const ROOT = resolve(import.meta.dir, "..");

function fail(message: string): never {
  console.error(`pgo-release: ${message}`);
  return process.exit(1);
}

function output(command: string, args: string[], cwd: string): string {
  const line = `${command} ${args.join(" ")}`;
  const result = spawnSync(command, args, { cwd, encoding: "utf8" });
  if (result.status !== 0) {
    fail(`'${line}' failed: ${result.stderr.trim()}`);
  }
  return result.stdout.trim();
}

async function shown(
  cmd: string[],
  cwd: string,
): Promise<boolean> throws IoError {
  const child = spawn(cmd[0]!, cmd.slice(1), {
    cwd,
    stdio: ["ignore", "inherit", "inherit"],
  });
  const code = await child.exited;
  return code === 0;
}

// Finds `llvm-profdata` beside clang, on PATH, or via xcrun on macOS.
function findLlvmProfdata(explicit: string | undefined): string {
  if (explicit !== undefined) {
    if (!existsSync(explicit!)) {
      fail(`llvm-profdata not found at '${explicit!}'`);
    }
    return explicit!;
  }
  const beside = spawnSync("clang", ["-print-prog-name=llvm-profdata"], {
    encoding: "utf8",
  });
  const besidePath = beside.stdout.trim();
  if (beside.status === 0 && besidePath.startsWith("/") && existsSync(besidePath)) {
    return besidePath;
  }
  const onPath = spawnSync("which", ["llvm-profdata"], { encoding: "utf8" });
  if (onPath.status === 0 && onPath.stdout.trim() !== "") {
    return onPath.stdout.trim();
  }
  if (process.platform === "darwin") {
    const xcrun = spawnSync("xcrun", ["-f", "llvm-profdata"], {
      encoding: "utf8",
    });
    const xcPath = xcrun.stdout.trim();
    if (xcrun.status === 0 && xcPath !== "" && existsSync(xcPath)) {
      return xcPath;
    }
  }
  fail(
    "llvm-profdata was not found beside clang or on PATH; install LLVM (apt install llvm on Linux, or Xcode Command Line Tools on macOS)",
  );
}

async function runTrain(args: Ref<string[]>): Promise<void> throws IoError | Error {
  const parsed = parseTrainArgs(args);
  const runnerEnv = process.env.FISHC ?? "";
  const fishc =
    parsed.fishc !== undefined
      ? resolve(parsed.fishc!)
      : runnerEnv !== ""
        ? runnerEnv
        : join(ROOT, "build", "fishc");
  if (!existsSync(fishc)) {
    fail(
      `no fishc at ${fishc} to run scripts/build.fsh; run scripts/build.fsh first or pass --fishc`,
    );
  }
  const profdataTool = findLlvmProfdata(parsed.llvmProfdata);

  let tree =
    parsed.source !== undefined
      ? resolve(parsed.source!)
      : unpacked(
          output("git", ["rev-parse", `v${parsed.version}^{commit}`], ROOT),
          ROOT,
        );
  if (parsed.source !== undefined && !existsSync(join(tree, "src", "main.fsh"))) {
    fail(`source tree '${tree}' has no src/main.fsh`);
  }

  const outDir = resolve(parsed.outDir);
  mkdirSync(outDir, { recursive: true });
  const profileName = pgoProfileName(parsed.version);
  const checksumName = pgoChecksumName(parsed.version);
  const profilePath = join(outDir, profileName);
  const manifestPath = join(outDir, checksumName);

  const work = mkdtempSync(join(tmpdir(), "fish-pgo-train-"));
  const profilesDir = join(work, "profiles");
  const cacheDir = join(work, "cache");
  mkdirSync(profilesDir, { recursive: true });
  mkdirSync(cacheDir, { recursive: true });
  const instrumentedBin = join(work, "fishc-instrumented");
  const devOut = join(work, "trained-dev");

  try {
    console.log(
      `pgo-release: building instrumented fishc for v${parsed.version} from ${tree}`,
    );
    const built = await shown(
      [
        fishc,
        "run",
        "scripts/build.fsh",
        "--",
        "--source",
        tree,
        "--pgo-instrument",
        "-o",
        instrumentedBin,
      ],
      ROOT,
    );
    if (!built) {
      fail("failed to build instrumented fishc");
    }

    console.log("pgo-release: running training workload 1/2 (check src/main.fsh)");
    const checkProfile = join(profilesDir, "check-%p.profraw");
    const checkOk = await shown(
      [
        "env",
        `LLVM_PROFILE_FILE=${checkProfile}`,
        instrumentedBin,
        "check",
        join(tree, "src", "main.fsh"),
      ],
      tree,
    );
    if (!checkOk) {
      fail("instrumented fishc failed during check training workload");
    }

    console.log(
      "pgo-release: running training workload 2/2 (cold dev build src/main.fsh)",
    );
    const buildProfile = join(profilesDir, "build-%p.profraw");
    const buildOk = await shown(
      [
        "env",
        `LLVM_PROFILE_FILE=${buildProfile}`,
        `FISH_CACHE_DIR=${cacheDir}`,
        instrumentedBin,
        "build",
        join(tree, "src", "main.fsh"),
        "-o",
        devOut,
      ],
      tree,
    );
    if (!buildOk) {
      fail("instrumented fishc failed during dev build training workload");
    }

    let rawFiles: string[] = [];
    for (const entry of readdirSync(profilesDir)) {
      if (entry.endsWith(".profraw")) {
        rawFiles.push(join(profilesDir, entry));
      }
    }
    rawFiles.sort();
    if (rawFiles.length === 0) {
      fail(`training workloads produced no .profraw files in ${profilesDir}`);
    }

    console.log(
      `pgo-release: merging ${rawFiles.length} raw profile(s) into ${profilePath}`,
    );
    const mergeArgs: string[] = ["merge", "-o", profilePath, ...rawFiles];
    const merged = spawnSync(profdataTool, mergeArgs, {
      cwd: work,
      encoding: "utf8",
    });
    if (merged.status !== 0) {
      fail(`llvm-profdata merge failed: ${merged.stderr.trim()}`);
    }

    const digest = sha256File(profilePath);
    const manifest = formatChecksumManifest(digest, profileName);
    writeFileSync(manifestPath, manifest);
    // Re-read and verify the written profile against its manifest.
    verifyProfileAgainstManifest(profilePath, manifestPath, profileName);
    console.log(`pgo-release: wrote ${profilePath}`);
    console.log(`pgo-release: wrote ${manifestPath}`);
    console.log(`sha256 ${digest}`);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
}

function runVerify(args: Ref<string[]>): void throws IoError | Error {
  if (args.length !== 3) {
    fail(
      "usage: fishc run scripts/pgo_release.fsh -- verify <profile> (--sha256 <hex> | --manifest <path>)",
    );
  }
  const profilePath = resolve(args[0]!);
  const mode = args[1]!;
  const target = args[2]!;
  if (mode === "--sha256") {
    const verified = verifyProfileSha256(profilePath, target);
    console.log(`ok ${profilePath} (${verified})`);
    return;
  }
  if (mode === "--manifest") {
    const manifestPath = resolve(target);
    const verified = verifyProfileAgainstManifest(
      profilePath,
      manifestPath,
      basename(profilePath),
    );
    console.log(`ok ${profilePath} (${verified})`);
    return;
  }
  fail(
    "usage: fishc run scripts/pgo_release.fsh -- verify <profile> (--sha256 <hex> | --manifest <path>)",
  );
}

async function main(): Promise<void> throws IoError | Error {
  const args = process.argv.slice(2);
  if (args.length === 0) {
    fail(
      "usage: fishc run scripts/pgo_release.fsh -- train <version> [...] | verify <profile> (--sha256 <hex> | --manifest <path>)",
    );
  }
  const sub = args[0]!;
  const rest = args.slice(1);
  try {
    if (sub === "train") {
      await runTrain(rest);
    } else if (sub === "verify") {
      runVerify(rest);
    } else {
      fail(`unknown subcommand '${sub}'; expected 'train' or 'verify'`);
    }
  } catch (e) {
    fail((e as { message: string }).message);
  }
}
