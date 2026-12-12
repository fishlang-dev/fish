// `fishc upgrade`: a release installed for this machine as install.sh installs one. The archive is
// fetched with its sha256 and checked against it, unpacked under FISHC_HOME (~/.fishc), and the
// `fishc` link in FISHC_BIN_DIR, or beside the fishc on PATH, moved to it. FISHC_RELEASES names
// where releases come from, a URL or a directory laid out as GitHub's releases are, so the command
// can be tried against local files.
import { spawnSync } from "std:child_process";
import { createHash } from "std:crypto";
import {
  copyFileSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  readlinkSync,
  renameSync,
  rmSync,
  symlinkSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { dirname, join } from "std:path";
import { compare, parseVersion } from "./semver.fsh";

export const RELEASES = "https://github.com/fishlang-dev/fish/releases";

const isHttp = (base: string): boolean =>
  base.startsWith("http://") || base.startsWith("https://");

// The release name install.sh gives this machine's build, as in `arm64-darwin`, or undefined for a
// machine there is none for.
export function releaseTarget(
  arch: string,
  platform: string,
): string | undefined {
  const a =
    arch === "x64" || arch === "amd64"
      ? "x64"
      : arch === "arm64" || arch === "aarch64"
        ? "arm64"
        : "";
  if (a === "" || (platform !== "darwin" && platform !== "linux"))
    return undefined;
  return `${a}-${platform}`;
}

// The newest `v<version>` of `tags`, or undefined when none is a version.
export function newestTag(tags: Ref<string[]>): string | undefined {
  let best: string | undefined = undefined;
  for (const t of tags) {
    const v = t.startsWith("v") ? parseVersion(t.slice(1)) : undefined;
    if (v === undefined) continue;
    if (best === undefined || compare(v!, parseVersion(best!.slice(1))!) > 0)
      best = t;
  }
  return best;
}

/** @throws {Error} */
function curl(args: string[]): void {
  if (Bun.which("curl") === null)
    throw new Error(
      "fetching a release needs curl, which isn't on PATH; install curl",
    );
  const done = spawnSync("curl", [
    "-q",
    "-fsSL",
    "--proto",
    "=https,http",
    ...args,
  ]);
  if (done.status !== 0)
    throw new Error(new TextDecoder().decode(done.stderr).trim());
}

// Whether `execPath` is a fishc Homebrew installed, kept under its Cellar, which `brew upgrade`
// moves on rather than `fishc upgrade`.
export function homebrewed(execPath: string): boolean {
  return execPath.includes("/Cellar/fishc/");
}

// The latest release's tag: GitHub's `latest` page redirects to it, and in a directory it is the
// newest under `download`.
/** @throws {Error | IoError} */
function latestTag(base: string): string {
  if (!isHttp(base)) {
    const at = join(base, "download");
    const tag = existsSync(at) ? newestTag(readdirSync(at)) : undefined;
    if (tag === undefined) throw new Error(`${base} has no release yet`);
    return tag!;
  }
  if (Bun.which("curl") === null)
    throw new Error(
      "finding the latest release needs curl, which isn't on PATH; install curl",
    );
  const done = spawnSync("curl", [
    "-q",
    "-fsSLI",
    "--proto",
    "=https,http",
    "-o",
    "/dev/null",
    "-w",
    "%{url_effective}",
    `${base}/latest`,
  ]);
  if (done.status !== 0) throw new Error(`couldn't reach ${base}`);
  const url = new TextDecoder().decode(done.stdout).trim();
  const tag = url.slice(url.lastIndexOf("/") + 1);
  if (!tag.startsWith("v")) throw new Error(`${base} has no release yet`);
  return tag;
}

// `<base>/download/<tag>/<file>` copied to `to`, saying `missing` when it isn't there.
/** @throws {Error | IoError} */
function fetched(
  base: string,
  tag: string,
  file: string,
  to: string,
  missing: string,
): void {
  if (isHttp(base)) {
    try {
      curl(["-o", to, `${base}/download/${tag}/${file}`]);
    } catch (_e) {
      throw new Error(missing);
    }
    return;
  }
  const from = join(base, "download", tag, file);
  if (!existsSync(from)) throw new Error(missing);
  copyFileSync(from, to);
}

// The link to move: FISHC_BIN_DIR's, else the `fishc` on PATH when it is a link, as install.sh made
// it, else ~/.local/bin's.
function linkPath(home: string): string {
  const bin = process.env.FISHC_BIN_DIR;
  if (bin !== undefined && bin !== "") return join(bin, "fishc");
  const found = Bun.which("fishc");
  if (found !== null && linkedTo(found!) !== undefined) return found!;
  return join(home, ".local", "bin", "fishc");
}

// Where a link points, or undefined when `link` isn't one.
function linkedTo(link: string): string | undefined {
  try {
    return readlinkSync(link);
  } catch (_e) {
    return undefined;
  }
}

// `link` pointed at `target`, replaced in one rename so no moment is left without a fishc.
/** @throws {IoError} */
function relink(link: string, target: string): void {
  mkdirSync(dirname(link), { recursive: true });
  const temp = `${link}.${process.pid}`;
  rmSync(temp, { force: true });
  symlinkSync(target, temp);
  renameSync(temp, link);
}

// FISHC_HOME, where releases are unpacked, else ~/.fishc.
function fishcHome(): string {
  const set = process.env.FISHC_HOME;
  return set !== undefined && set !== ""
    ? set!
    : join(process.env.HOME ?? "", ".fishc");
}

// FISHC_RELEASES, else the project's GitHub releases.
function releasesBase(): string {
  const set = process.env.FISHC_RELEASES;
  return (set !== undefined && set !== "" ? set! : RELEASES).replace(
    /\/+$/,
    "",
  );
}

// Release `tag`'s archive `name` for `target` fetched from `base`, checked against its sha256 and
// unpacked as `<home>/<name>`.
/** @throws {Error | IoError} */
function unpack(
  base: string,
  tag: string,
  name: string,
  target: string,
  home: string,
): void {
  const dest = join(home, name);
  const work = mkdtempSync(join(tmpdir(), "fishc-upgrade-"));
  try {
    const archive = join(work, `${name}.tar.gz`);
    fetched(
      base,
      tag,
      `${name}.tar.gz`,
      archive,
      `there is no ${tag} build for ${target}; the releases are at ${base}`,
    );
    fetched(
      base,
      tag,
      `${name}.tar.gz.sha256`,
      `${archive}.sha256`,
      `${tag} has no sha256 for ${name}.tar.gz`,
    );
    const want = readFileSync(`${archive}.sha256`, "utf8")
      .trim()
      .split(" ")[0]!;
    const got = createHash("sha256")
      .update(readFileSync(archive))
      .digest("hex");
    if (got !== want)
      throw new Error(
        `${name}.tar.gz has sha256 ${got}, and the release says ${want}`,
      );
    if (Bun.which("tar") === null)
      throw new Error("unpacking a release needs tar, which isn't on PATH");
    // Unpacked beside the others and renamed into place, so a failed unpack leaves nothing half done.
    mkdirSync(home, { recursive: true });
    const unpacked = join(home, `.${name}.${process.pid}`);
    rmSync(unpacked, { recursive: true, force: true });
    mkdirSync(unpacked);
    const done = spawnSync("tar", ["-xzf", archive, "-C", unpacked]);
    if (done.status !== 0)
      throw new Error(
        `can't unpack ${name}.tar.gz: ${new TextDecoder().decode(done.stderr).trim()}`,
      );
    if (!existsSync(join(unpacked, name, "bin", "fishc"))) {
      rmSync(unpacked, { recursive: true, force: true });
      throw new Error(`${name}.tar.gz holds no ${name}/bin/fishc`);
    }
    rmSync(dest, { recursive: true, force: true });
    renameSync(join(unpacked, name), dest);
    rmSync(unpacked, { recursive: true, force: true });
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
}

// Installs `version`, or the latest release, giving the lines to print.
/** @throws {Error | IoError} */
export function upgrade(version: string | undefined): string[] {
  const user = process.env.HOME ?? "";
  const home = fishcHome();
  const base = releasesBase();
  if (homebrewed(process.execPath))
    throw new Error(
      "this fishc was installed by Homebrew; upgrade it with: brew upgrade fishc",
    );
  const target = releaseTarget(process.arch, process.platform);
  if (target === undefined)
    throw new Error(
      `fishc has no release for ${process.arch}-${process.platform}`,
    );
  if (
    version !== undefined &&
    parseVersion(version!.replace(/^v/, "")) === undefined
  )
    throw new Error(
      `'${version!}' isn't a version; name one as in fishc upgrade 0.1.5`,
    );
  const tag =
    version !== undefined ? `v${version!.replace(/^v/, "")}` : latestTag(base);
  const name = `fishc-${tag.slice(1)}-${target!}`;
  const dest = join(home, name);
  const binary = join(dest, "bin", "fishc");
  const link = linkPath(user);
  if (existsSync(binary)) {
    if (linkedTo(link) === binary)
      return [`fishc ${tag.slice(1)} is already installed, linked as ${link}`];
    relink(link, binary);
    return [
      `fishc ${tag.slice(1)} was already unpacked in ${dest}; linked it as ${link}`,
    ];
  }
  let lines = [`downloading fishc ${tag.slice(1)} for ${target!}`];
  unpack(base, tag, name, target!, home);
  relink(link, binary);
  lines.push(`installed ${dest}, linked as ${link}`);
  return lines;
}

// The fishc of release `version` for this machine, which a package's `toolchain` pins: unpacked
// under FISHC_HOME as `fishc upgrade` unpacks one, fetched and checked the first time, with the
// `fishc` link left where it is.
/** @throws {Error | IoError} */
export function toolchainBinary(version: string): string {
  const target = releaseTarget(process.arch, process.platform);
  if (target === undefined)
    throw new Error(
      `fishc has no release for ${process.arch}-${process.platform}`,
    );
  const tag = `v${version.replace(/^v/, "")}`;
  const name = `fishc-${tag.slice(1)}-${target!}`;
  const binary = join(fishcHome(), name, "bin", "fishc");
  if (existsSync(binary)) return binary;
  console.error(
    `fish.toml pins fishc ${tag.slice(1)}; downloading it for ${target!}`,
  );
  unpack(releasesBase(), tag, name, target!, fishcHome());
  return binary;
}
