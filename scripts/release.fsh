// Cuts a release: fish.toml's version bumped, a CHANGELOG.md section from the conventional commits
// since the last tag, a release commit and an annotated `v<version>` tag. Nothing is pushed. The
// release workflow runs this on a runner, on main, once a release branch's pull request into it is
// merged, then pushes, packs, publishes and promotes, so every release tarball is built on CI.
// `--nightly` builds and packs a tarball of HEAD named for today's date, with no commit or tag,
// and `--pack <version>` packs the tarball of a release already tagged, under dist/ with its sha256.
// The tarball's fishc is built from the commit's own tree at /tmp/fish-stage0/<commit>, the fixed
// path stage 0 is built at, since a fishc holds the path it was built at: any machine building the
// commit there gets the same binary, which is what lets a release be pinned as stage 0.
// The fishc that runs scripts/build.fsh is FISHC when set, as the workflow sets it to stage 0, and
// build/fishc otherwise.
// `<version> --dry-run` prints the version bump and the changelog section, writing nothing.
//   fishc run scripts/release.fsh -- <version> [--dry-run] | --nightly [--pgo <profile>] [--pgo-sha256 <hex>] | --pack <version> [--pgo <profile>] [--pgo-sha256 <hex>] | --check-libs <binary>
import { spawn, spawnSync } from "std:child_process";
import {
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { basename, join, resolve } from "std:path";
import { createHash } from "std:crypto";
import {
  BUNDLED_RUNTIME_REL,
  writeBundledObject,
} from "../src/runtimeseed.fsh";
import { checkLinkedLibs } from "./linkcheck.fsh";
import {
  verifyProfileAgainstManifest,
  verifyProfileSha256,
} from "./pgo_release_lib.fsh";
import { hostKey, unpacked } from "./stage0.fsh";

const ROOT = resolve(import.meta.dir, "..");
const BUNDLED_STD_IMAGE_REL = join("share", "fishc", "std.fshimg");

function fail(message: string): never {
  console.error(`release: ${message}`);
  return process.exit(1);
}

// What `command` printed, or a failure naming it.
function run(command: string, args: string[]): string {
  const line = `${command} ${args.join(" ")}`;
  const result = spawnSync(command, args, { cwd: ROOT, encoding: "utf8" });
  if (result.status !== 0) fail(`'${line}' failed: ${result.stderr.trim()}`);
  return result.stdout.trim();
}

// Runs `cmd` with its output shown as it goes, as a build's is.
async function shown(cmd: string[]): Promise<void> throws IoError {
  const line = cmd.join(" ");
  const child = spawn(cmd[0]!, cmd.slice(1), {
    cwd: ROOT,
    stdio: ["ignore", "inherit", "inherit"],
  });
  const code = await child.exited;
  if (code !== 0) fail(`'${line}' failed`);
}

// The newest tag reachable from HEAD, or undefined before the first release.
function lastTag(): string | undefined {
  const result = spawnSync(
    "git",
    ["describe", "--tags", "--abbrev=0", "--match", "v*"],
    { cwd: ROOT, encoding: "utf8" },
  );
  return result.status === 0 ? result.stdout.trim() : undefined;
}

// A commit subject without its `feat:` or `fix(x):` prefix, starting with a capital. A decorator
// such as @blocking is put in backticks, or GitHub's release page takes it for a user and credits
// them as a contributor.
function described(subject: string): string {
  const text = subject
    .replace(/^[a-z]+(\([^)]*\))?!?:\s*/, "")
    .replace(/(^|[^`\w])(@[A-Za-z_]\w*)/g, "$1`$2`");
  return text.charAt(0).toUpperCase() + text.slice(1);
}

// The changelog section for `version`: what the commits since `since` broke, marked `feat!:`,
// `fix!:` or any other type with '!', then what they added, fixed and sped up, and under Changed,
// those whose subject has no conventional prefix, as squashed pull requests' don't. Refactors,
// tests, chores and docs are left out, as they change nothing a user sees, unless marked breaking.
function section(
  version: string,
  since: string | undefined,
  date: string,
): string {
  let out = `## ${version} - ${date}\n\n`;
  if (since === undefined) return out + "The first release.\n";
  const log = run("git", [
    "log",
    "--no-merges",
    "--format=%s",
    `${since}..HEAD`,
  ]);
  const groups: [string, string][] = [
    ["!", "Breaking"],
    ["feat", "Added"],
    ["fix", "Fixed"],
    ["perf", "Faster"],
    ["", "Changed"],
  ];
  let any = false;
  for (const [kind, title] of groups) {
    let lines: string[] = [];
    for (const subject of log.split("\n")) {
      const taken =
        kind === ""
          ? subject.trim() !== "" && !/^[a-z]+(\([^)]*\))?!?:/.test(subject)
          : kind === "!"
            ? /^[a-z]+(\([^)]*\))?!:/.test(subject)
            : ofKind(subject, kind);
      if (taken) lines.push(`- ${described(subject)}`);
    }
    if (lines.length === 0) continue;
    any = true;
    out += `### ${title}\n\n${lines.join("\n")}\n\n`;
  }
  return any
    ? out.trimEnd() + "\n"
    : out + "Nothing a user would notice changed.\n";
}

// Whether a commit subject is of `kind`, as `feat: x` and `feat(lsp): x` are of `feat`; `feat!: x`
// is breaking, which has a section of its own.
function ofKind(subject: string, kind: string): boolean {
  return (
    subject.startsWith(kind) &&
    /^(\([^)]*\))?:/.test(subject.slice(kind.length as i64))
  );
}

// CHANGELOG.md with `added` as its newest section.
function changelog(added: string): string throws IoError {
  const path = join(ROOT, "CHANGELOG.md");
  const header =
    "# Changelog\n\nEach release's changes, newest first, from its conventional commits.\n";
  const old = existsSync(path) ? readFileSync(path, "utf8") : header;
  const body = old.startsWith(header)
    ? old.slice(header.length as i64)
    : `\n${old}`;
  return `${header}\n${added}${body}`;
}

// fish.toml with its package version set to `version`.
function bumped(version: string): string throws IoError {
  const text = readFileSync(join(ROOT, "fish.toml"), "utf8");
  if (!/^version = "[^"]*"$/m.test(text))
    fail("fish.toml has no version line to bump");
  return text.replace(/^version = "[^"]*"$/m, `version = "${version}"`);
}

// src/commands.fsh with the VERSION `fishc --version` prints set to `version`.
function versioned(version: string): string throws IoError {
  const text = readFileSync(join(ROOT, "src", "commands.fsh"), "utf8");
  if (!/^export const VERSION = "[^"]*";$/m.test(text))
    fail("src/commands.fsh has no VERSION line to bump");
  return text.replace(
    /^export const VERSION = "[^"]*";$/m,
    `export const VERSION = "${version}";`,
  );
}

function fishc(): string {
  const given = process.env.FISHC ?? "";
  const path = given !== "" ? given : join(ROOT, "build", "fishc");
  if (!existsSync(path))
    fail(
      `no fishc at ${path} to build the release with; run scripts/build.fsh first, or set FISHC`,
    );
  return path;
}

// Compiles the packed fishc's C runtime objects (debug and --release) into an isolated cache and
// copies each `runtime-*.o` beside its `.sha256` into `<stage>/lib/fish/runtime/`. A user whose
// clang matches the release runner's then seeds their object cache from these on a cold build
// instead of compiling the C runtime from scratch.
function bundleRuntimeObjects(
  packedBin: string,
  stage: string,
): usize throws IoError {
  const work = join(tmpdir(), `fishc-pack-runtime-${process.pid}`);
  rmSync(work, { recursive: true, force: true });
  mkdirSync(work, { recursive: true });
  let count: usize = 0;
  let err: string | undefined = undefined;
  try {
    const cache = join(work, "cache");
    const src = join(work, "smoke.fsh");
    writeFileSync(src, 'function main() { console.log("ok"); }\n');
    const modes: [string, string[]][] = [
      ["dev", ["build", src, "-o", join(work, "smoke-dev")]],
      [
        "release",
        ["build", "--release", src, "-o", join(work, "smoke-release")],
      ],
    ];
    for (const [label, args] of modes) {
      const built = spawnSync(
        "env",
        [`FISH_CACHE_DIR=${cache}`, packedBin, ...args],
        { cwd: work, encoding: "utf8" },
      );
      if (built.status !== 0) {
        err = `packed fishc couldn't build runtime objects (${label}): ${built.stderr.trim()}`;
        break;
      }
    }
    if (err === undefined) {
      const objectsDir = join(cache, "objects");
      const runtimeDir = join(stage, BUNDLED_RUNTIME_REL);
      mkdirSync(runtimeDir, { recursive: true });
      if (existsSync(objectsDir)) {
        let names = readdirSync(objectsDir);
        names.sort();
        for (const file of names) {
          if (!file.startsWith("runtime-") || !file.endsWith(".o")) continue;
          writeBundledObject(join(objectsDir, file), runtimeDir);
          count++;
        }
      }
      if (count === 0) {
        err = `packed fishc produced no runtime-*.o objects in ${objectsDir}`;
      }
    }
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
  if (err !== undefined) fail(err);
  return count;
}

function parsePackPgoFlags(
  args: Ref<string[]>,
  startIndex: usize,
): { pgoProfile?: string; pgoSha256?: string } {
  let pgoProfile: string | undefined = undefined;
  let pgoSha256: string | undefined = undefined;
  for (let i: usize = startIndex; i < args.length; i++) {
    const arg = args[i]!;
    if (arg === "--pgo") {
      if (i + 1 >= args.length || args[i + 1]!.startsWith("--")) {
        fail("--pgo requires a profile path");
      }
      pgoProfile = args[i + 1]!.clone();
      i += 1;
    } else if (arg.startsWith("--pgo=")) {
      const value = arg.slice("--pgo=".length as i64);
      if (value === "") fail("--pgo requires a profile path");
      pgoProfile = value;
    } else if (arg === "--pgo-sha256") {
      if (i + 1 >= args.length || args[i + 1]!.startsWith("--")) {
        fail("--pgo-sha256 requires a 64-character hex sha256");
      }
      pgoSha256 = args[i + 1]!.clone();
      i += 1;
    } else if (arg.startsWith("--pgo-sha256=")) {
      const value = arg.slice("--pgo-sha256=".length as i64);
      if (value === "") fail("--pgo-sha256 requires a 64-character hex sha256");
      pgoSha256 = value;
    } else {
      fail(`unknown pack argument '${arg}'`);
    }
  }
  if (pgoSha256 !== undefined && pgoProfile === undefined) {
    fail("--pgo-sha256 requires --pgo <profile>");
  }
  return { pgoProfile, pgoSha256 };
}

// Builds fishc from this checkout and packs it with the sources it reads as it runs and its
// prebuilt C runtime objects, as `bin/fishc`, `share/fishc/` and `lib/fish/runtime/`, into
// dist/<name>.tar.gz beside its sha256.
async function pack(
  name: string,
  commit: string,
  pgoProfile: string | undefined = undefined,
  pgoSha256: string | undefined = undefined,
): Promise<string> throws IoError | Error {
  const tree = unpacked(commit, ROOT);
  const dist = join(ROOT, "dist");
  const stage = join(dist, name);
  rmSync(stage, { recursive: true, force: true });
  mkdirSync(join(stage, "bin"), { recursive: true });
  const packedBin = join(stage, "bin", "fishc");
  let buildCmd: string[] = [
    fishc(),
    "run",
    "scripts/build.fsh",
    "--",
    "-o",
    packedBin,
    "--source",
    tree,
  ];
  if (pgoProfile !== undefined) {
    const absProfile = resolve(pgoProfile!);
    if (pgoSha256 !== undefined) {
      const verified = verifyProfileSha256(absProfile, pgoSha256!);
      console.log(`verified PGO profile ${absProfile} (sha256 ${verified})`);
    } else if (existsSync(`${absProfile}.sha256`)) {
      const verified = verifyProfileAgainstManifest(
        absProfile,
        `${absProfile}.sha256`,
        basename(absProfile),
      );
      console.log(`verified PGO profile ${absProfile} (sha256 ${verified})`);
    } else if (!existsSync(absProfile)) {
      fail(`PGO profile not found at ${absProfile}`);
    }
    buildCmd.push("--pgo");
    buildCmd.push(absProfile);
  }
  await shown(buildCmd);
  const badLibs = checkLinkedLibs(packedBin, ROOT);
  if (badLibs.length > 0)
    fail(
      `${packedBin} links libraries neither the system nor Formula/fishc.rb provides: ${badLibs.join(", ")}`,
    );
  const share = join(stage, "share", "fishc");
  mkdirSync(join(share, "src"), { recursive: true });
  run("cp", ["-R", join(tree, "vendor"), join(share, "vendor")]);
  run("cp", [
    "-R",
    join(tree, "src", "runtime"),
    join(share, "src", "runtime"),
  ]);
  run("cp", [join(tree, "LICENSE-MIT"), join(tree, "LICENSE-APACHE"), stage]);
  const bundled = bundleRuntimeObjects(packedBin, stage);
  console.log(`bundled ${bundled} runtime object(s) in ${BUNDLED_RUNTIME_REL}`);
  const stdImageOut = join(stage, BUNDLED_STD_IMAGE_REL);
  const emittedStd = spawnSync(
    packedBin,
    ["emit-std-image", "-o", stdImageOut],
    { cwd: ROOT, encoding: "utf8" },
  );
  if (emittedStd.status !== 0 || !existsSync(stdImageOut)) {
    fail(
      `packed fishc couldn't emit std check image at ${stdImageOut}: ${emittedStd.stderr.trim()}`,
    );
  }
  console.log(emittedStd.stdout.trim());
  const tarball = join(dist, `${name}.tar.gz`);
  run("tar", ["-czf", tarball, "-C", dist, name]);
  rmSync(stage, { recursive: true, force: true });
  verifyTarball(tarball, name);
  const sum = createHash("sha256").update(readFileSync(tarball)).digest("hex");
  writeFileSync(`${tarball}.sha256`, `${sum}  ${name}.tar.gz\n`);
  console.log(`packed ${tarball}\nsha256 ${sum}`);
  return tarball;
}

// Unpacks `tarball` outside the checkout, verifies its bundled runtime objects are present, builds
// a small program with its fishc against an empty cache, and runs it so a missing file under
// share/fishc or lib/fish/runtime fails before the release is published.
function verifyTarball(tarball: string, name: string): void throws IoError {
  const dir = join(tmpdir(), `fishc-pack-check-${process.pid}`);
  rmSync(dir, { recursive: true, force: true });
  mkdirSync(dir, { recursive: true });
  let err: string | undefined = undefined;
  try {
    const untar = spawnSync("tar", ["-xzf", tarball, "-C", dir], {
      cwd: dir,
      encoding: "utf8",
    });
    if (untar.status !== 0) {
      err = `couldn't unpack ${tarball}: ${untar.stderr.trim()}`;
    } else {
      const runtimeDir = join(dir, name, BUNDLED_RUNTIME_REL);
      const hasRuntimeObj =
        existsSync(runtimeDir) &&
        readdirSync(runtimeDir).some(
          (f) => f.startsWith("runtime-") && f.endsWith(".o"),
        );
      const stdImagePath = join(dir, name, BUNDLED_STD_IMAGE_REL);
      if (!hasRuntimeObj) {
        err = `packed tarball has no runtime-*.o under ${BUNDLED_RUNTIME_REL}`;
      } else if (!existsSync(stdImagePath)) {
        err = `packed tarball is missing bundled std check image at ${BUNDLED_STD_IMAGE_REL}`;
      } else {
        const bin = join(dir, name, "bin", "fishc");
        const cache = join(dir, "cache");
        const src = join(dir, "smoke.fsh");
        const out = join(dir, "smoke");
        writeFileSync(src, 'function main() { console.log("ok"); }\n');
        const built = spawnSync(
          "env",
          [`FISH_CACHE_DIR=${cache}`, bin, "build", src, "-o", out],
          { cwd: dir, encoding: "utf8" },
        );
        if (built.status !== 0) {
          err = `packed fishc couldn't build smoke.fsh: ${built.stderr.trim()}`;
        } else {
          const ran = spawnSync(out, [], { cwd: dir, encoding: "utf8" });
          if (ran.status !== 0 || ran.stdout.trim() !== "ok") {
            err = `packed fishc's smoke binary failed (status ${ran.status ?? -1}): ${ran.stderr.trim()}`;
          }
        }
      }
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
  if (err !== undefined) fail(err);
}

async function main(): Promise<void> throws IoError | Error {
  const args = process.argv.slice(2);
  const date = new Date().toISOString().slice(0, 10);
  if (args.length >= 1 && args[0]! === "--nightly") {
    const pgoOpts = parsePackPgoFlags(args, 1);
    await pack(
      `fishc-nightly-${date}-${hostKey()}`,
      run("git", ["rev-parse", "HEAD"]),
      pgoOpts.pgoProfile,
      pgoOpts.pgoSha256,
    );
    return;
  }
  if (args.length >= 2 && args[0]! === "--pack") {
    const pgoOpts = parsePackPgoFlags(args, 2);
    const tagged = run("git", ["rev-parse", `v${args[1]!}^{commit}`]);
    await pack(
      `fishc-${args[1]!}-${hostKey()}`,
      tagged,
      pgoOpts.pgoProfile,
      pgoOpts.pgoSha256,
    );
    return;
  }
  if (args.length === 2 && args[0]! === "--check-libs") {
    const bin = resolve(args[1]!);
    if (!existsSync(bin)) fail(`no binary at ${bin}`);
    const badLibs = checkLinkedLibs(bin, ROOT);
    if (badLibs.length > 0)
      fail(
        `${bin} links libraries neither the system nor Formula/fishc.rb provides: ${badLibs.join(", ")}`,
      );
    console.log(`linked libraries ok: ${bin}`);
    return;
  }
  const dryRun = args.length === 2 && args[1]! === "--dry-run";
  if (
    (args.length !== 1 && !dryRun) ||
    !/^\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?$/.test(args[0]!)
  )
    fail(
      "usage: fishc run scripts/release.fsh -- <major.minor.patch> [--dry-run] | --nightly | --pack <version> | --check-libs <binary>",
    );
  const version = args[0]!;
  const tag = `v${version}`;
  if (!dryRun && run("git", ["status", "--porcelain"]) !== "")
    fail("the working tree has changes; commit or stash them first");
  if (
    spawnSync("git", ["rev-parse", "-q", "--verify", `refs/tags/${tag}`], {
      cwd: ROOT,
    }).status === 0
  )
    fail(`${tag} is already tagged`);
  if (dryRun) {
    const was = /^version = "([^"]*)"$/m.exec(
      readFileSync(join(ROOT, "fish.toml"), "utf8"),
    );
    console.log(
      `version ${was === null ? "(none)" : was[1]!} -> ${version}, tag ${tag}\n`,
    );
    console.log(section(version, lastTag(), date));
    console.log("--dry-run: nothing was written, committed or tagged");
    return;
  }
  writeFileSync(join(ROOT, "fish.toml"), bumped(version));
  writeFileSync(join(ROOT, "src", "commands.fsh"), versioned(version));
  writeFileSync(
    join(ROOT, "CHANGELOG.md"),
    changelog(section(version, lastTag(), date)),
  );
  run("git", ["add", "fish.toml", "src/commands.fsh", "CHANGELOG.md"]);
  run("git", ["commit", "-q", "-m", `chore: release ${version}`]);
  run("git", ["tag", "-a", tag, "-m", `fishc ${version}`]);
  console.log(`committed and tagged ${tag}; nothing was pushed`);
}
