// `fishc upgrade`, run against releases in a local directory laid out as GitHub's, so no test
// reaches the network: the sha256 checked, the archive unpacked under FISHC_HOME and the link moved.
import { spawnSync } from "std:child_process";
import { createHash } from "std:crypto";
import {
  chmodSync,
  existsSync,
  mkdirSync,
  readFileSync,
  readlinkSync,
  writeFileSync,
} from "std:fs";
import { join } from "std:path";
import { homebrewed, newestTag, releaseTarget } from "../../src/upgrade.fsh";
import { fishcPath, removed, same, scratch } from "./support.fsh";

test("a machine's release name is install.sh's", () => {
  same(
    releaseTarget("arm64", "darwin") ?? "none",
    "arm64-darwin",
    "arm64 macOS",
  );
  same(releaseTarget("x64", "linux") ?? "none", "x64-linux", "x64 Linux");
  same(
    releaseTarget("aarch64", "linux") ?? "none",
    "arm64-linux",
    "aarch64 Linux",
  );
  same(releaseTarget("ia32", "linux") ?? "none", "none", "32-bit x86");
  same(releaseTarget("arm64", "win32") ?? "none", "none", "Windows");
});

test("the latest release is the newest version, not the last listed", () => {
  same(
    newestTag(["v0.1.9", "v0.1.10", "notes", "v0.1.2"]) ?? "none",
    "v0.1.10",
    "by version",
  );
  same(newestTag(["notes"]) ?? "none", "none", "no versions");
});

test("a fishc under Homebrew's Cellar is left to brew upgrade", () => {
  assert(
    homebrewed("/opt/homebrew/Cellar/fishc/0.1.4/bin/fishc"),
    "Apple silicon prefix",
  );
  assert(
    homebrewed("/home/linuxbrew/.linuxbrew/Cellar/fishc/0.1.4/bin/fishc"),
    "Linux prefix",
  );
  assert(
    !homebrewed("/Users/me/.fishc/fishc-0.1.4-arm64-darwin/bin/fishc"),
    "install.sh's",
  );
});

type Run = { code: i64; out: string; err: string };

// `fishc upgrade` with releases, home and the link's directory all under `dir`.
function upgraded(dir: string, args: string[], releases?: string): Run {
  const env = [
    `FISHC_RELEASES=${releases ?? join(dir, "releases")}`,
    `FISHC_HOME=${join(dir, "home")}`,
    `FISHC_BIN_DIR=${join(dir, "bin")}`,
  ];
  const run = spawnSync("env", [...env, fishcPath(), "upgrade", ...args], {
    cwd: dir,
  });
  const d = new TextDecoder();
  return {
    code: run.status ?? -1,
    out: d.decode(run.stdout),
    err: d.decode(run.stderr),
  };
}

// A release of `version` for this machine, packed as the release workflow packs one, with its
// sha256 beside it, or a wrong one when `corrupt`.
function released(dir: string, version: string, corrupt: boolean): void {
  const name = `fishc-${version}-${releaseTarget(process.arch, process.platform)!}`;
  const stage = join(dir, "stage", name, "bin");
  const at = join(dir, "releases", "download", `v${version}`);
  try {
    mkdirSync(stage, { recursive: true });
    mkdirSync(at, { recursive: true });
    writeFileSync(join(stage, "fishc"), `#!/bin/sh\necho fishc ${version}\n`);
    chmodSync(join(stage, "fishc"), 0o755);
  } catch (e) {
    assert(false, `can't stage ${name}: ${e.message}`);
  }
  const archive = join(at, `${name}.tar.gz`);
  const packed = spawnSync("tar", [
    "-czf",
    archive,
    "-C",
    join(dir, "stage"),
    name,
  ]);
  assert(packed.status === 0, `can't pack ${name}`);
  try {
    const sum = corrupt
      ? "0".repeat(64)
      : createHash("sha256").update(readFileSync(archive)).digest("hex");
    writeFileSync(`${archive}.sha256`, `${sum}  ${name}.tar.gz\n`);
  } catch (e) {
    assert(false, `can't write ${name}'s sha256: ${e.message}`);
  }
}

test("the latest release is installed and linked, then said to be installed", () => {
  const dir = scratch("fish-upgrade-");
  released(dir, "0.1.1", false);
  released(dir, "0.1.2", false);
  const name = `fishc-0.1.2-${releaseTarget(process.arch, process.platform)!}`;
  const first = upgraded(dir, []);
  assert(first.code === 0, first.err);
  const binary = join(dir, "home", name, "bin", "fishc");
  assert(existsSync(binary), `${binary} wasn't unpacked`);
  try {
    same(readlinkSync(join(dir, "bin", "fishc")), binary, "the link");
  } catch (e) {
    assert(false, `no link: ${e.message}`);
  }
  assert(first.out.includes(`installed ${join(dir, "home", name)}`), first.out);
  const again = upgraded(dir, []);
  assert(
    again.code === 0 && again.out.includes("fishc 0.1.2 is already installed"),
    again.out + again.err,
  );
  removed(dir);
});

test("a named version is installed, and an older one already unpacked is linked back", () => {
  const dir = scratch("fish-upgrade-");
  released(dir, "0.1.1", false);
  released(dir, "0.1.2", false);
  const older = upgraded(dir, ["0.1.1"]);
  assert(
    older.code === 0 && older.out.includes("fishc-0.1.1-"),
    older.out + older.err,
  );
  assert(upgraded(dir, []).code === 0, "the latest");
  const back = upgraded(dir, ["v0.1.1"]);
  assert(
    back.code === 0 && back.out.includes("was already unpacked"),
    back.out + back.err,
  );
  removed(dir);
});

test("a download whose sha256 doesn't match is refused and nothing is installed", () => {
  const dir = scratch("fish-upgrade-");
  released(dir, "0.1.3", true);
  const r = upgraded(dir, []);
  assert(
    r.code === 2 &&
      r.err.includes("has sha256") &&
      r.err.includes("the release says"),
    r.err,
  );
  assert(!existsSync(join(dir, "bin", "fishc")), "linked anyway");
  removed(dir);
});

test("a version with no release, or that isn't a version, is refused", () => {
  const dir = scratch("fish-upgrade-");
  released(dir, "0.1.1", false);
  const missing = upgraded(dir, ["9.9.9"]);
  assert(
    missing.code === 2 && missing.err.includes("there is no v9.9.9 build"),
    missing.err,
  );
  const wrong = upgraded(dir, ["latest-ish"]);
  assert(wrong.code === 2 && wrong.err.includes("isn't a version"), wrong.err);
  const none = upgraded(dir, [], join(dir, "nothing"));
  assert(none.code === 2 && none.err.includes("has no release yet"), none.err);
  removed(dir);
});

// `fishc <args>` run in a package under `dir` pinning `toolchain`, with releases and home there too.
function pinnedRun(dir: string, toolchain: string, args: string[]): Run {
  const pkg = join(dir, "pkg");
  try {
    mkdirSync(pkg, { recursive: true });
    writeFileSync(
      join(pkg, "fish.toml"),
      `[package]\nname = "pinned"\nversion = "1.0.0"\ntoolchain = "${toolchain}"\n`,
    );
  } catch (e) {
    assert(false, `can't write the package: ${e.message}`);
  }
  const env = [
    `FISHC_RELEASES=${join(dir, "releases")}`,
    `FISHC_HOME=${join(dir, "home")}`,
    `FISHC_BIN_DIR=${join(dir, "bin")}`,
  ];
  const run = spawnSync("env", [...env, fishcPath(), ...args], { cwd: pkg });
  const d = new TextDecoder();
  return {
    code: run.status ?? -1,
    out: d.decode(run.stdout),
    err: d.decode(run.stderr),
  };
}

test("a package's toolchain pin runs that release in place of this fishc, fetched once", () => {
  const dir = scratch("fish-toolchain-");
  released(dir, "9.8.7", false);
  const first = pinnedRun(dir, "9.8.7", ["--version"]);
  assert(
    first.code === 0 && first.out === "fishc 9.8.7\n",
    first.out + first.err,
  );
  assert(
    first.err.includes("fish.toml pins fishc 9.8.7; downloading it"),
    first.err,
  );
  assert(
    existsSync(
      join(
        dir,
        "home",
        `fishc-9.8.7-${releaseTarget(process.arch, process.platform)!}`,
        "bin",
        "fishc",
      ),
    ),
    "not unpacked",
  );
  assert(!existsSync(join(dir, "bin", "fishc")), "the global link was moved");
  const again = pinnedRun(dir, "9.8.7", ["build"]);
  assert(
    again.code === 0 &&
      again.out === "fishc 9.8.7\n" &&
      !again.err.includes("downloading"),
    again.out + again.err,
  );
  removed(dir);
});

test("a pin whose download fails its sha256 or has no release runs nothing", () => {
  const dir = scratch("fish-toolchain-");
  released(dir, "9.8.6", true);
  const corrupt = pinnedRun(dir, "9.8.6", ["--version"]);
  assert(
    corrupt.code === 2 &&
      corrupt.err.includes("pins fishc 9.8.6") &&
      corrupt.err.includes("has sha256"),
    corrupt.err,
  );
  const missing = pinnedRun(dir, "9.9.9", ["--version"]);
  assert(
    missing.code === 2 && missing.err.includes("there is no v9.9.9 build"),
    missing.err,
  );
  removed(dir);
});

test("a malformed pin is refused where it is written, and upgrade ignores the pin", () => {
  const dir = scratch("fish-toolchain-");
  const bad = pinnedRun(dir, "latest", ["--version"]);
  assert(
    bad.code === 1 &&
      bad.err.includes("fish.toml:4:13") &&
      bad.err.includes("'latest' isn't a fishc version"),
    bad.err,
  );
  released(dir, "9.8.7", false);
  const up = pinnedRun(dir, "9.9.9", ["upgrade", "9.8.7"]);
  assert(up.code === 0 && up.out.includes("installed"), up.out + up.err);
  removed(dir);
});
