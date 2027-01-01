// Release scripts: scripts/pins.fsh merges per-target stage0.toml files and scripts/formula.fsh
// points Formula/fishc.rb at a release's tarballs and sha256s.
import { mkdirSync } from "std:fs";
import { join } from "std:path";
import {
  fishc,
  read,
  removed,
  root,
  same,
  scratch,
  write,
} from "./support.fsh";

const COMMIT = "38f5b5e6d7b4f68d536b7f1a944a7980d2659798";
const OTHER_COMMIT = "1111111111111111111111111111111111111111";

const SHA_ARM_DARWIN =
  "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
const SHA_X64_DARWIN =
  "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
const SHA_ARM_LINUX =
  "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc";
const SHA_X64_LINUX =
  "dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd";

function pinFile(
  commit: string,
  target: string,
  digest: string,
  tarball: string,
): string {
  return (
    "# header comment\n" +
    `commit = "${commit}"\n` +
    'release = "v0.1.5"\n' +
    'releases = "https://github.com/fishlang-dev/fish/releases/download"\n' +
    "\n" +
    "[digests]\n" +
    `"${target}" = "${digest}"\n` +
    "\n" +
    "[tarballs]\n" +
    `"${target}" = "${tarball}"\n`
  );
}

test(
  "pins.fsh merges per-target stage0.toml files in argument order",
  () => {
    const dir = scratch("fish-pins-");
    const first = join(dir, "mac.toml");
    const second = join(dir, "linux.toml");
    write(
      first,
      pinFile(COMMIT, "arm64-darwin", SHA_ARM_DARWIN, SHA_X64_DARWIN),
    );
    write(second, pinFile(COMMIT, "x64-linux", SHA_ARM_LINUX, SHA_X64_LINUX));

    const run = fishc(root(), ["run", "scripts/pins.fsh", "--", first, second]);
    assert(
      run.code === 0,
      `expected exit 0, got ${run.code}, stderr:\n${run.err}`,
    );
    same(run.err, "", "stderr should be empty");
    const want =
      "# header comment\n" +
      `commit = "${COMMIT}"\n` +
      'release = "v0.1.5"\n' +
      'releases = "https://github.com/fishlang-dev/fish/releases/download"\n' +
      "\n" +
      "[digests]\n" +
      `"arm64-darwin" = "${SHA_ARM_DARWIN}"\n` +
      `"x64-linux" = "${SHA_ARM_LINUX}"\n` +
      "\n" +
      "[tarballs]\n" +
      `"arm64-darwin" = "${SHA_X64_DARWIN}"\n` +
      `"x64-linux" = "${SHA_X64_LINUX}"\n`;
    same(run.out, want, "merged stage0.toml");
    removed(dir);
  },
  { timeout: 60_000 },
);

test(
  "pins.fsh rejects mismatched commits and missing arguments",
  () => {
    const dir = scratch("fish-pins-err-");
    const first = join(dir, "a.toml");
    const second = join(dir, "b.toml");
    write(
      first,
      pinFile(COMMIT, "arm64-darwin", SHA_ARM_DARWIN, SHA_X64_DARWIN),
    );
    write(
      second,
      pinFile(OTHER_COMMIT, "x64-linux", SHA_ARM_LINUX, SHA_X64_LINUX),
    );

    const mismatch = fishc(root(), [
      "run",
      "scripts/pins.fsh",
      "--",
      first,
      second,
    ]);
    assert(mismatch.code === 1, `expected exit 1, got ${mismatch.code}`);
    assert(
      mismatch.err.includes(
        `pins: ${second} pins another commit than ${first}`,
      ),
      `unexpected stderr:\n${mismatch.err}`,
    );

    const empty = fishc(root(), ["run", "scripts/pins.fsh"]);
    assert(empty.code === 1, `expected exit 1, got ${empty.code}`);
    assert(
      empty.err.includes(
        "usage: fishc run scripts/pins.fsh -- <stage0.toml>...",
      ),
      `unexpected stderr:\n${empty.err}`,
    );
    removed(dir);
  },
  { timeout: 60_000 },
);

test(
  "formula.fsh rewrites urls and sha256s in a formula copy from .sha256 files",
  () => {
    const dir = scratch("fish-formula-");
    const dist = join(dir, "dist");
    try {
      mkdirSync(dist, { recursive: true });
    } catch (e) {
      assert(false, `can't make ${dist}: ${e.message}`);
    }
    const formula = join(dir, "fishc.rb");
    const original = read(join(root(), "Formula", "fishc.rb"));
    write(formula, original);

    write(
      join(dist, "fishc-0.2.0-arm64-darwin.tar.gz.sha256"),
      `${SHA_ARM_DARWIN}  fishc-0.2.0-arm64-darwin.tar.gz\n`,
    );
    write(
      join(dist, "fishc-0.2.0-x64-darwin.tar.gz.sha256"),
      `${SHA_X64_DARWIN}  fishc-0.2.0-x64-darwin.tar.gz\n`,
    );
    write(
      join(dist, "fishc-0.2.0-arm64-linux.tar.gz.sha256"),
      `${SHA_ARM_LINUX}  fishc-0.2.0-arm64-linux.tar.gz\n`,
    );
    write(
      join(dist, "fishc-0.2.0-x64-linux.tar.gz.sha256"),
      `${SHA_X64_LINUX}  fishc-0.2.0-x64-linux.tar.gz\n`,
    );

    const run = fishc(root(), [
      "run",
      "scripts/formula.fsh",
      "--",
      "0.2.0",
      dist,
      "--formula",
      formula,
    ]);
    assert(
      run.code === 0,
      `expected exit 0, got ${run.code}, stderr:\n${run.err}`,
    );
    same(run.out, "", "stdout should be empty");
    same(run.err, "", "stderr should be empty");

    const updated = read(formula);
    assert(
      updated.includes(
        'url "https://github.com/fishlang-dev/fish/releases/download/v0.2.0/fishc-0.2.0-arm64-darwin.tar.gz"',
      ),
      "arm64-darwin url updated",
    );
    assert(
      updated.includes(`sha256 "${SHA_ARM_DARWIN}"`),
      "arm64-darwin sha256 updated",
    );
    assert(
      updated.includes(
        'url "https://github.com/fishlang-dev/fish/releases/download/v0.2.0/fishc-0.2.0-x64-darwin.tar.gz"',
      ),
      "x64-darwin url updated",
    );
    assert(
      updated.includes(`sha256 "${SHA_X64_DARWIN}"`),
      "x64-darwin sha256 updated",
    );
    assert(
      updated.includes(
        'url "https://github.com/fishlang-dev/fish/releases/download/v0.2.0/fishc-0.2.0-arm64-linux.tar.gz"',
      ),
      "arm64-linux url updated",
    );
    assert(
      updated.includes(`sha256 "${SHA_ARM_LINUX}"`),
      "arm64-linux sha256 updated",
    );
    assert(
      updated.includes(
        'url "https://github.com/fishlang-dev/fish/releases/download/v0.2.0/fishc-0.2.0-x64-linux.tar.gz"',
      ),
      "x64-linux url updated",
    );
    assert(
      updated.includes(`sha256 "${SHA_X64_LINUX}"`),
      "x64-linux sha256 updated",
    );
    removed(dir);
  },
  { timeout: 60_000 },
);

test(
  "formula.fsh fails cleanly on missing or invalid sha256 and leaves the formula untouched",
  () => {
    const dir = scratch("fish-formula-err-");
    const dist = join(dir, "dist");
    try {
      mkdirSync(dist, { recursive: true });
    } catch (e) {
      assert(false, `can't make ${dist}: ${e.message}`);
    }
    const formula = join(dir, "fishc.rb");
    const original = read(join(root(), "Formula", "fishc.rb"));
    write(formula, original);

    const missing = fishc(root(), [
      "run",
      "scripts/formula.fsh",
      "--",
      "0.2.0",
      dist,
      "--formula",
      formula,
    ]);
    assert(missing.code === 1, `expected exit 1, got ${missing.code}`);
    assert(
      missing.err.includes("formula: no ") &&
        missing.err.includes("fishc-0.2.0-arm64-darwin.tar.gz.sha256"),
      `unexpected stderr:\n${missing.err}`,
    );
    same(read(formula), original, "formula unchanged after missing sha256");

    write(
      join(dist, "fishc-0.2.0-arm64-darwin.tar.gz.sha256"),
      "not-a-sha256  fishc-0.2.0-arm64-darwin.tar.gz\n",
    );
    const bad = fishc(root(), [
      "run",
      "scripts/formula.fsh",
      "--",
      "0.2.0",
      dist,
      "--formula",
      formula,
    ]);
    assert(bad.code === 1, `expected exit 1, got ${bad.code}`);
    assert(
      bad.err.includes("holds no sha256"),
      `unexpected stderr:\n${bad.err}`,
    );
    same(read(formula), original, "formula unchanged after invalid sha256");

    const badVersion = fishc(root(), [
      "run",
      "scripts/formula.fsh",
      "--",
      "0.2.0;rm -rf /",
      dist,
      "--formula",
      formula,
    ]);
    assert(badVersion.code === 1, `expected exit 1, got ${badVersion.code}`);
    assert(
      badVersion.err.includes("is not a release version"),
      `unexpected stderr:\n${badVersion.err}`,
    );
    same(read(formula), original, "formula unchanged after invalid version");
    removed(dir);
  },
  { timeout: 60_000 },
);
