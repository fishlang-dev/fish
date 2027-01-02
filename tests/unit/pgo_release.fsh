// Unit tests for PGO release profile naming, SHA-256 pinning and verification,
// promote.fsh PGO option resolution, stage0.toml pgo_sha256 pinning, build.fsh
// non-PGO default, and the release workflow PGO pipeline.
import { mkdirSync, readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import {
  parsePgoFlag,
  resolveBuildPlan,
} from "../../scripts/build_allocator.fsh";
import {
  DEFAULT_RELEASES_URL,
  formatChecksumManifest,
  parseChecksumManifest,
  parseTrainArgs,
  pgoChecksumName,
  pgoChecksumUrl,
  pgoProfileName,
  pgoProfileUrl,
  resolvePromotePgoOptions,
  sha256File,
  verifyProfileAgainstManifest,
  verifyProfileSha256,
} from "../../scripts/pgo_release_lib.fsh";
import { pinned, written, type Pinned } from "../../scripts/stage0.fsh";
import { fishc, removed, root, same, scratch, write } from "./support.fsh";

const COMMIT = "38f5b5e6d7b4f68d536b7f1a944a7980d2659798";
const SHA_A =
  "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
const SHA_B =
  "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
const SHA_PGO =
  "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";

function expectThrows(fn: () => void throws Error | IoError, needle: string): void {
  let caught = "";
  try {
    fn();
  } catch (e) {
    caught = (e as { message: string }).message;
  }
  assert(
    caught !== "" && caught.includes(needle),
    `expected error containing '${needle}', got '${caught}'`,
  );
}

test("pgo profile asset naming and release URLs strip leading v", () => {
  same(pgoProfileName("0.2.0"), "fishc-pgo-0.2.0.profdata", "bare version");
  same(pgoProfileName("v0.2.0"), "fishc-pgo-0.2.0.profdata", "v-prefixed tag");
  same(
    pgoChecksumName("v0.2.0"),
    "fishc-pgo-0.2.0.profdata.sha256",
    "checksum name",
  );
  same(
    pgoProfileUrl(DEFAULT_RELEASES_URL, "v0.2.0"),
    `${DEFAULT_RELEASES_URL}/v0.2.0/fishc-pgo-0.2.0.profdata`,
    "profile URL",
  );
  same(
    pgoChecksumUrl(`${DEFAULT_RELEASES_URL}/`, "v0.2.0"),
    `${DEFAULT_RELEASES_URL}/v0.2.0/fishc-pgo-0.2.0.profdata.sha256`,
    "checksum URL with trailing slash stripped",
  );
});

test("checksum manifest formatting and parsing validates hex and filename", () => {
  try {
    const manifest = formatChecksumManifest(
      SHA_PGO.toUpperCase(),
      "fishc-pgo-0.2.0.profdata",
    );
    same(
      manifest,
      `${SHA_PGO}  fishc-pgo-0.2.0.profdata\n`,
      "formatted manifest",
    );
    same(
      parseChecksumManifest(manifest, "fishc-pgo-0.2.0.profdata"),
      SHA_PGO,
      "parsed manifest digest",
    );
    same(
      parseChecksumManifest(`${SHA_PGO} *dist/fishc-pgo-0.2.0.profdata\n`, "fishc-pgo-0.2.0.profdata"),
      SHA_PGO,
      "parsed binary-mode manifest digest",
    );
    same(
      parseChecksumManifest(`# comment\n${SHA_PGO}\n`),
      SHA_PGO,
      "parsed bare hex digest",
    );
  } catch (e) {
    assert(false, `unexpected error: ${(e as { message: string }).message}`);
  }

  expectThrows(() => {
    parseChecksumManifest("", "fishc-pgo-0.2.0.profdata");
  }, "empty");
  expectThrows(() => {
    parseChecksumManifest("not-a-sha  fishc-pgo-0.2.0.profdata\n");
  }, "no valid sha256");
  expectThrows(() => {
    parseChecksumManifest(
      `${SHA_PGO}  fishc-pgo-0.1.9.profdata\n`,
      "fishc-pgo-0.2.0.profdata",
    );
  }, "expected 'fishc-pgo-0.2.0.profdata'");
  expectThrows(() => {
    formatChecksumManifest("deadbeef", "fishc-pgo-0.2.0.profdata");
  }, "64-character hex sha256");
});

test("verifyProfileSha256 and verifyProfileAgainstManifest pass on match and fail on tamper", () => {
  const dir = scratch("fish-pgo-verify-");
  const profilePath = join(dir, "fishc-pgo-0.2.0.profdata");
  const manifestPath = join(dir, "fishc-pgo-0.2.0.profdata.sha256");
  write(profilePath, "indexed-llvm-profdata-payload-v1");

  try {
    const digest = sha256File(profilePath);
    const manifest = formatChecksumManifest(digest, "fishc-pgo-0.2.0.profdata");
    write(manifestPath, manifest);

    same(
      verifyProfileSha256(profilePath, digest),
      digest,
      "matching digest passes",
    );
    same(
      verifyProfileSha256(profilePath, digest.toUpperCase()),
      digest,
      "uppercase hex matching digest passes",
    );
    same(
      verifyProfileAgainstManifest(
        profilePath,
        manifestPath,
        "fishc-pgo-0.2.0.profdata",
      ),
      digest,
      "matching manifest passes",
    );

    // Tamper with a single byte in the profile and confirm strict rejection.
    write(profilePath, "indexed-llvm-profdata-payload-v2");
    expectThrows(() => {
      verifyProfileSha256(profilePath, digest);
    }, "sha256 mismatch");
    expectThrows(() => {
      verifyProfileAgainstManifest(
        profilePath,
        manifestPath,
        "fishc-pgo-0.2.0.profdata",
      );
    }, "sha256 mismatch");
    expectThrows(() => {
      verifyProfileSha256(join(dir, "missing.profdata"), digest);
    }, "not found");
  } catch (e) {
    assert(false, `unexpected error: ${(e as { message: string }).message}`);
  }
  removed(dir);
});

test(
  "scripts/pgo_release.fsh CLI verify subcommand accepts matching profile and rejects tampered profile",
  () => {
    const dir = scratch("fish-pgo-cli-verify-");
    const profilePath = join(dir, "fishc-pgo-0.2.0.profdata");
    const manifestPath = join(dir, "fishc-pgo-0.2.0.profdata.sha256");
    write(profilePath, "pgo-profile-bytes-for-cli");
    let digest = "";
    try {
      digest = sha256File(profilePath);
      write(
        manifestPath,
        formatChecksumManifest(digest, "fishc-pgo-0.2.0.profdata"),
      );
    } catch (e) {
      assert(false, `setup failed: ${(e as { message: string }).message}`);
    }

    const okSha = fishc(root(), [
      "run",
      "scripts/pgo_release.fsh",
      "--",
      "verify",
      profilePath,
      "--sha256",
      digest,
    ]);
    assert(
      okSha.code === 0 && okSha.out.includes(digest),
      `expected exit 0 with digest, got ${okSha.code}, stdout: ${okSha.out}, stderr: ${okSha.err}`,
    );

    const okManifest = fishc(root(), [
      "run",
      "scripts/pgo_release.fsh",
      "--",
      "verify",
      profilePath,
      "--manifest",
      manifestPath,
    ]);
    assert(
      okManifest.code === 0 && okManifest.out.includes(digest),
      `expected exit 0 with manifest, got ${okManifest.code}, stderr: ${okManifest.err}`,
    );

    write(profilePath, "pgo-profile-bytes-tampered");
    const bad = fishc(root(), [
      "run",
      "scripts/pgo_release.fsh",
      "--",
      "verify",
      profilePath,
      "--manifest",
      manifestPath,
    ]);
    assert(
      bad.code === 1 && bad.err.includes("sha256 mismatch"),
      `expected exit 1 with sha256 mismatch, got ${bad.code}, stderr: ${bad.err}`,
    );
    removed(dir);
  },
  { timeout: 60_000 },
);

test("parseTrainArgs validates version and optional flags", () => {
  try {
    const basic = parseTrainArgs(["0.2.0"]);
    same(basic.version, "0.2.0", "version");
    same(basic.outDir, "dist", "default outDir");
    assert(basic.source === undefined, "default source undefined");

    const full = parseTrainArgs([
      "v0.2.1",
      "--source",
      "/tmp/tree",
      "--out-dir",
      "out/pgo",
      "--fishc",
      "build/fishc",
      "--llvm-profdata",
      "/usr/bin/llvm-profdata",
    ]);
    same(full.version, "0.2.1", "stripped version");
    same(full.source ?? "", "/tmp/tree", "source");
    same(full.outDir, "out/pgo", "outDir");
    same(full.fishc ?? "", "build/fishc", "fishc");
    same(full.llvmProfdata ?? "", "/usr/bin/llvm-profdata", "llvmProfdata");
  } catch (e) {
    assert(false, `unexpected error: ${(e as { message: string }).message}`);
  }

  expectThrows(() => {
    parseTrainArgs([]);
  }, "usage:");
  expectThrows(() => {
    parseTrainArgs(["not-a-version"]);
  }, "invalid release version");
  expectThrows(() => {
    parseTrainArgs(["0.2.0", "--out-dir"]);
  }, "--out-dir requires a directory path");
  expectThrows(() => {
    parseTrainArgs(["0.2.0", "--bogus"]);
  }, "unknown argument");
});

test("resolvePromotePgoOptions handles release URLs, local paths, pinned sha256, and --no-pgo", () => {
  try {
    const def = resolvePromotePgoOptions([], "0.2.0", DEFAULT_RELEASES_URL, undefined);
    assert(def.enabled, "enabled by default");
    assert(def.profilePath === undefined, "no local path by default");
    same(
      def.profileUrl ?? "",
      `${DEFAULT_RELEASES_URL}/v0.2.0/fishc-pgo-0.2.0.profdata`,
      "default release profile URL",
    );
    same(
      def.checksumUrl ?? "",
      `${DEFAULT_RELEASES_URL}/v0.2.0/fishc-pgo-0.2.0.profdata.sha256`,
      "default release checksum URL",
    );
    assert(def.expectedSha256 === undefined, "no expected sha until manifest downloaded");

    const fromStage0 = resolvePromotePgoOptions(
      [],
      "0.2.0",
      DEFAULT_RELEASES_URL,
      SHA_PGO,
    );
    same(fromStage0.expectedSha256 ?? "", SHA_PGO, "pinned stage0 pgo_sha256 used");

    const local = resolvePromotePgoOptions(
      ["--pgo-profile", "dist/fishc-pgo-0.2.0.profdata", "--pgo-sha256", SHA_A],
      "0.2.0",
      DEFAULT_RELEASES_URL,
      SHA_PGO,
    );
    assert(local.enabled, "local enabled");
    same(local.profilePath ?? "", "dist/fishc-pgo-0.2.0.profdata", "local profile path");
    assert(local.profileUrl === undefined, "no URL for local path");
    same(local.expectedSha256 ?? "", SHA_A, "explicit --pgo-sha256 overrides stage0 pin");

    const remoteEq = resolvePromotePgoOptions(
      [
        "--pgo-profile=https://example.test/releases/v0.2.0/custom.profdata",
        `--pgo-sha256=${SHA_B}`,
      ],
      "0.2.0",
      DEFAULT_RELEASES_URL,
      undefined,
    );
    same(
      remoteEq.profileUrl ?? "",
      "https://example.test/releases/v0.2.0/custom.profdata",
      "explicit profile URL",
    );
    same(
      remoteEq.checksumUrl ?? "",
      "https://example.test/releases/v0.2.0/custom.profdata.sha256",
      "derived checksum URL",
    );
    same(remoteEq.expectedSha256 ?? "", SHA_B, "explicit equals sha256");

    const disabled = resolvePromotePgoOptions(
      ["--no-pgo"],
      "0.2.0",
      DEFAULT_RELEASES_URL,
      SHA_PGO,
    );
    assert(!disabled.enabled, "--no-pgo disables PGO");
  } catch (e) {
    assert(false, `unexpected error: ${(e as { message: string }).message}`);
  }

  expectThrows(() => {
    resolvePromotePgoOptions(
      ["--no-pgo", "--pgo-profile", "a.profdata"],
      "0.2.0",
      DEFAULT_RELEASES_URL,
      undefined,
    );
  }, "--no-pgo cannot be combined");
  expectThrows(() => {
    resolvePromotePgoOptions(
      ["--pgo-sha256", "short"],
      "0.2.0",
      DEFAULT_RELEASES_URL,
      undefined,
    );
  }, "64-character hex sha256");
  expectThrows(() => {
    resolvePromotePgoOptions(
      ["--pgo-profile"],
      "0.2.0",
      DEFAULT_RELEASES_URL,
      undefined,
    );
  }, "--pgo-profile requires a path or URL");
});

test("stage0.toml roundtrips optional pgo_sha256 and pins.fsh checks pgo_sha256 consistency", () => {
  const dir = scratch("fish-stage0-pgo-");
  const sample: Pinned = {
    commit: COMMIT,
    digests: new Map<string, string>([["arm64-darwin", SHA_A]]),
    release: "v0.2.0",
    releases: DEFAULT_RELEASES_URL,
    pgoSha256: SHA_PGO,
    tarballs: new Map<string, string>([["arm64-darwin", SHA_B]]),
  };
  try {
    const text = written(sample);
    assert(
      text.includes(`pgo_sha256 = "${SHA_PGO}"\n`),
      `written stage0.toml should include pgo_sha256:\n${text}`,
    );
    writeFileSync(join(dir, "stage0.toml"), text);
    const back = pinned(dir);
    same(back.pgoSha256 ?? "", SHA_PGO, "pgo_sha256 roundtrip");
    same(written(back), text, "written twice is identical");

    // Verify pins.fsh merges matching pgo_sha256 and rejects mismatched pgo_sha256.
    const macDir = join(dir, "mac");
    const linDir = join(dir, "lin");
    const badDir = join(dir, "bad");
    mkdirSync(macDir, { recursive: true });
    mkdirSync(linDir, { recursive: true });
    mkdirSync(badDir, { recursive: true });
    const macPath = join(macDir, "stage0.toml");
    const linPath = join(linDir, "stage0.toml");
    const badPath = join(badDir, "stage0.toml");
    writeFileSync(macPath, text);
    writeFileSync(
      linPath,
      written({
        commit: COMMIT,
        digests: new Map<string, string>([["x64-linux", SHA_B]]),
        release: "v0.2.0",
        releases: DEFAULT_RELEASES_URL,
        pgoSha256: SHA_PGO,
        tarballs: new Map<string, string>([["x64-linux", SHA_A]]),
      }),
    );
    writeFileSync(
      badPath,
      written({
        commit: COMMIT,
        digests: new Map<string, string>([["x64-linux", SHA_B]]),
        release: "v0.2.0",
        releases: DEFAULT_RELEASES_URL,
        pgoSha256: SHA_A,
        tarballs: new Map<string, string>([["x64-linux", SHA_A]]),
      }),
    );

    const merged = fishc(root(), [
      "run",
      "scripts/pins.fsh",
      "--",
      macPath,
      linPath,
    ]);
    assert(
      merged.code === 0 &&
        merged.out.includes(`pgo_sha256 = "${SHA_PGO}"`) &&
        merged.out.includes(`"arm64-darwin" = "${SHA_A}"`) &&
        merged.out.includes(`"x64-linux" = "${SHA_B}"`),
      `pins.fsh merge failed (${merged.code}):\n${merged.out}\n${merged.err}`,
    );

    const mismatch = fishc(root(), [
      "run",
      "scripts/pins.fsh",
      "--",
      macPath,
      badPath,
    ]);
    assert(
      mismatch.code === 1 && mismatch.err.includes("pins another pgo_sha256"),
      `expected pgo_sha256 mismatch failure, got ${mismatch.code}, stderr: ${mismatch.err}`,
    );
  } catch (e) {
    assert(false, `unexpected error: ${(e as { message: string }).message}`);
  }
  removed(dir);
});

test("scripts/build.fsh stays non-PGO by default and validates opt-in PGO flags", () => {
  try {
    const def = resolveBuildPlan([], undefined, true);
    assert(def.pgoProfile === undefined, "default build has no PGO profile");
    assert(!def.pgoInstrument, "default build is not PGO-instrumented");
    assert(
      !def.flags.includes("--pgo") && !def.flags.includes("--pgo-instrument"),
      `default build flags must not include PGO: ${def.flags.join(" ")}`,
    );

    same(
      parsePgoFlag(["--pgo", "dist/fishc-pgo-0.2.0.profdata"]) ?? "",
      "dist/fishc-pgo-0.2.0.profdata",
      "space form --pgo",
    );
    same(
      parsePgoFlag(["--pgo=dist/fishc-pgo-0.2.0.profdata"]) ?? "",
      "dist/fishc-pgo-0.2.0.profdata",
      "equals form --pgo",
    );

    const withPgo = resolveBuildPlan(
      ["--pgo", "dist/fishc-pgo-0.2.0.profdata"],
      undefined,
      true,
    );
    same(
      withPgo.pgoProfile ?? "",
      "dist/fishc-pgo-0.2.0.profdata",
      "opt-in PGO profile recorded",
    );
    assert(
      withPgo.flags.includes("--pgo") &&
        withPgo.flags.includes("dist/fishc-pgo-0.2.0.profdata"),
      "opt-in --pgo forwarded to stage 0",
    );

    const instrumented = resolveBuildPlan(["--pgo-instrument"], undefined, true);
    assert(instrumented.pgoInstrument, "pgoInstrument set");
    assert(
      instrumented.flags.includes("--pgo-instrument"),
      "--pgo-instrument forwarded to stage 0",
    );
  } catch (e) {
    assert(false, `unexpected error: ${(e as { message: string }).message}`);
  }

  expectThrows(() => {
    resolveBuildPlan(
      ["--pgo-instrument", "--pgo", "a.profdata"],
      undefined,
      true,
    );
  }, "cannot be combined");
  expectThrows(() => {
    resolveBuildPlan(["--debug", "--pgo", "a.profdata"], undefined, true);
  }, "requires a release build");
  expectThrows(() => {
    resolveBuildPlan(
      ["--sanitize", "address", "--pgo", "a.profdata"],
      undefined,
      true,
    );
  }, "cannot be combined with --sanitize");
});

test("release workflow trains, publishes, and consumes the pinned PGO profile", () => {
  let workflow = "";
  try {
    workflow = readFileSync(
      join(root(), ".github", "workflows", "release.yml"),
      "utf8",
    );
  } catch (e) {
    assert(false, `could not read release.yml: ${(e as { message: string }).message}`);
  }

  assert(workflow.includes("  pgo-profile:\n"), "pgo-profile job present");
  assert(
    workflow.includes("scripts/pgo_release.fsh -- train"),
    "pgo-profile trains with scripts/pgo_release.fsh",
  );
  assert(
    workflow.includes("scripts/pgo_release.fsh -- verify"),
    "pgo-profile verifies its sha256 manifest",
  );
  assert(
    workflow.includes("name: pgo-profile"),
    "pgo-profile artifact uploaded and downloaded",
  );
  assert(
    workflow.includes("needs: [cut, pgo-profile]"),
    "pack job depends on pgo-profile",
  );
  assert(
    workflow.includes('--pgo "pgo-dist/fishc-pgo-$VERSION.profdata" --pgo-sha256 "$PGO_SHA256"'),
    "pack job passes pinned --pgo profile and sha256 to release.fsh",
  );
  assert(
    workflow.includes("dist/fishc-pgo-*.profdata dist/fishc-pgo-*.profdata.sha256"),
    "publish job attaches PGO profile and sha256 manifest to the GitHub release",
  );
  assert(
    workflow.includes("scripts/promote.fsh -- \"$VERSION\""),
    "promote job runs scripts/promote.fsh to rebuild with the published profile",
  );
});
