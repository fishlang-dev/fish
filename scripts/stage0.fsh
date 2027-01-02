// What stage 0 is: the commit stage0.toml pins and the digest its binary is checked against.
import { spawnSync } from "std:child_process";
import { createHash } from "std:crypto";
import { existsSync, lstatSync, mkdirSync, readFileSync, rmSync } from "std:fs";
import { homedir, tmpdir } from "std:os";
import { join } from "std:path";

// stage0.toml: the release stage 0 is, the commit it was cut from, where releases are downloaded
// from, and each target's digest of its fishc and sha256 of its tarball.
export type Pinned = {
  commit: string;
  digests: Map<string, string>;
  release?: string;
  releases?: string;
  pgoSha256?: string;
  tarballs: Map<string, string>;
};

// The repository's stage0.toml, read as the few lines it holds: `key = "..."` lines, then
// `"<arch>-<platform>" = "<sha256>"` lines under `[digests]` and `[tarballs]`.
export function pinned(root: string): Pinned throws IoError | Error {
  const text = readFileSync(join(root, "stage0.toml"), "utf8");
  let p: Pinned = {
    commit: "",
    digests: new Map<string, string>(),
    tarballs: new Map<string, string>(),
  };
  let section = "";
  for (const raw of text.split("\n")) {
    const line = raw.trim();
    if (line === "" || line.startsWith("#")) continue;
    if (line.startsWith("[") && line.endsWith("]") && !line.includes("=")) {
      section = line;
      continue;
    }
    const m = /^"?([\w.-]+)"?\s*=\s*"([^"]*)"$/.exec(line);
    if (m === null) throw new Error(`stage0.toml: can't read '${line}'`);
    if (section === "[digests]") p.digests.set(m[1]!, m[2]!);
    else if (section === "[tarballs]") p.tarballs.set(m[1]!, m[2]!);
    else if (m[1]! === "commit") p.commit = m[2]!;
    else if (m[1]! === "release") p.release = m[2]!;
    else if (m[1]! === "releases") p.releases = m[2]!;
    else if (m[1]! === "pgo_sha256") {
      if (!/^[0-9a-f]{64}$/.test(m[2]!))
        throw new Error(
          `stage0.toml names '${m[2]!}' as its pgo_sha256, which isn't a 64-character hex sha256`,
        );
      p.pgoSha256 = m[2]!;
    }
  }
  if (!/^[0-9a-f]{40}$/.test(p.commit))
    throw new Error(
      `stage0.toml names '${p.commit}' as its commit, which isn't a full commit hash`,
    );
  return p;
}

const TREES = "/tmp/fish-stage0";

// Where a commit's tree is unpacked: one path on every machine, so the path a fishc is built at,
// which its binary holds, is the same wherever it is rebuilt, and its digest with it.
export function treeOf(commit: string): string {
  return `${TREES}/${commit}`;
}

function uid(): i64 throws Error {
  const r = spawnSync("id", ["-u"], { encoding: "utf8" });
  const id = r.status === 0 ? parseInt(r.stdout.trim()) : null;
  if (id === null)
    throw new Error("can't tell which user this is: 'id -u' failed");
  return id!;
}

// /tmp is shared, so a tree there is used only when no other user could have put it or written to it.
function owned(path: string, user: i64): void throws IoError | Error {
  const st = lstatSync(path);
  if (
    st.isSymbolicLink() ||
    !st.isDirectory() ||
    st.uid !== user ||
    (st.mode & 0o022) !== 0
  )
    throw new Error(
      `${path} isn't a directory only this user can write, so what it holds can't be trusted; remove it and run again`,
    );
}

// A commit's tree at its fixed path, unpacked from the repository at `root` when it isn't there,
// as after a reboot clears /tmp: what a fishc built there reads as it builds is there again.
export function unpacked(
  commit: string,
  root: string,
): string throws IoError | Error {
  if (!/^[0-9a-f]{40}$/.test(commit))
    throw new Error(`'${commit}' isn't a full commit hash`);
  const user = uid();
  if (lstatSync(TREES, { throwIfNoEntry: false }) === undefined)
    mkdirSync(TREES, { mode: 0o700 });
  owned(TREES, user);
  const tree = treeOf(commit);
  if (lstatSync(tree, { throwIfNoEntry: false }) !== undefined)
    owned(tree, user);
  if (!existsSync(join(tree, "src", "runtime"))) {
    mkdirSync(tree, { recursive: true });
    const archive = `${tree}.tar`;
    const made = spawnSync(
      "git",
      ["-C", root, "archive", "--output", archive, commit],
      { encoding: "utf8" },
    );
    if (made.status !== 0)
      throw new Error(`can't archive ${commit}: ${made.stderr.trim()}`);
    const untar = spawnSync("tar", ["-xf", archive, "-C", tree], {
      encoding: "utf8",
    });
    rmSync(archive, { force: true });
    if (untar.status !== 0)
      throw new Error(`can't unpack ${commit}: ${untar.stderr.trim()}`);
  }
  return tree;
}

// Where fishc keeps what it caches, as the compiler's own cacheDir finds it.
export function cacheDir(): string {
  const given = process.env.FISH_CACHE_DIR ?? "";
  if (given !== "") return given;
  const xdg = process.env.XDG_CACHE_HOME ?? "";
  const home = homedir();
  return join(
    xdg !== "" ? xdg : home !== "" ? join(home, ".cache") : tmpdir(),
    "fish",
  );
}

// This machine's target as stage0.toml names it.
export function hostKey(): string {
  return `${process.arch}-${process.platform}`;
}

function word(bytes: Ref<u8[]>, at: usize): usize {
  return (
    (bytes[at]! as usize) |
    ((bytes[at + 1]! as usize) << 8) |
    ((bytes[at + 2]! as usize) << 16) |
    ((bytes[at + 3]! as usize) << 24)
  );
}

// The sha256 of a binary without what every link makes anew: a 64-bit Mach-O's LC_UUID zeroed and
// its bytes from the code signature on left out, since two links of the same IR differ only there.
// A file of any other format is hashed whole.
export function stage0Digest(path: string): string throws IoError {
  let bytes = readFileSync(path);
  let end = bytes.length;
  if (bytes.length >= 32 && word(bytes, 0) === 0xfeedfacf) {
    const count = word(bytes, 16);
    let at: usize = 32;
    let sigCount: usize = 0;
    for (let i: usize = 0; i < count && at + 16 <= bytes.length; i++) {
      const command = word(bytes, at);
      const size = word(bytes, at + 4);
      if (command === 0x1b && at + 24 <= bytes.length)
        for (let k: usize = 8; k < 24; k++) bytes[at + k] = 0;
      if (command === 0x1d) {
        sigCount += 1;
        const dataoff = word(bytes, at + 8);
        const datasize = word(bytes, at + 12);
        if (
          sigCount === 1 &&
          dataoff <= bytes.length &&
          datasize === bytes.length - dataoff
        )
          end = dataoff;
        else end = bytes.length;
      }
      if (size === 0) break;
      at += size;
    }
  }
  if (end > bytes.length) end = bytes.length;
  return createHash("sha256")
    .update(bytes.slice(0, end as i64))
    .digest("hex");
}

// The release tarball of `release` for `target`, as release.fsh names it.
export function tarballName(release: string, target: string): string {
  return `fishc-${release.startsWith("v") ? release.slice(1) : release}-${target}.tar.gz`;
}

// stage0.toml written from `p`, the form pinned() reads.
export function written(p: Ref<Pinned>): string {
  let out =
    "# The fishc that builds the compiler: the release it is, the commit that release was cut from, and\n";
  out +=
    "# for each target the sha256 of the release's tarball and of its fishc, the binary's taken with the\n";
  out +=
    "# Mach-O UUID zeroed and the code signature left out, which every link makes anew. bootstrap.sh and\n";
  out +=
    "# scripts/build.fsh download the tarball and check both. Changed by scripts/promote.fsh.\n";
  out += `commit = "${p.commit}"\n`;
  if (p.release !== undefined) out += `release = "${p.release!}"\n`;
  if (p.releases !== undefined) out += `releases = "${p.releases!}"\n`;
  if (p.pgoSha256 !== undefined) out += `pgo_sha256 = "${p.pgoSha256!}"\n`;
  out += "\n[digests]\n";
  for (const [k, v] of p.digests) out += `"${k}" = "${v}"\n`;
  if (p.tarballs.size > 0) {
    out += "\n[tarballs]\n";
    for (const [k, v] of p.tarballs) out += `"${k}" = "${v}"\n`;
  }
  return out;
}
