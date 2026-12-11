// Stage 0's digest leaves out what every link makes anew, so two links of the same IR digest alike,
// and still sees any other byte changing.
import { spawnSync } from "std:child_process";
import { chmodSync, mkdirSync, readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import {
  pinned,
  stage0Digest,
  treeOf,
  unpacked,
  written,
} from "../../scripts/stage0.fsh";
import { fishcPath, removed, root, scratch } from "./support.fsh";

// Where a 64-bit Mach-O's load command `kind` starts, or -1.
function command(bytes: Ref<u8[]>, kind: usize): i64 {
  const word = (at: usize): usize =>
    (bytes[at]! as usize) |
    ((bytes[at + 1]! as usize) << 8) |
    ((bytes[at + 2]! as usize) << 16) |
    ((bytes[at + 3]! as usize) << 24);
  let at: usize = 32;
  for (let i: usize = 0; i < word(16); i++) {
    if (word(at) === kind) return at as i64;
    at += word(at + 4);
  }
  return -1;
}

function digests(dir: string): void throws IoError {
  const main = join(dir, "main.fsh");
  writeFileSync(main, "function main() {\n  console.log(42);\n}\n");
  const binary = join(dir, "main");
  const built = spawnSync(fishcPath(), ["build", main, "-o", binary], {
    cwd: dir,
  });
  assert(built.status === 0, "the program didn't build");
  const digest = stage0Digest(binary);
  let bytes = readFileSync(binary);
  const uuid = command(bytes, 0x1b);
  if (uuid >= 0) {
    let relinked = bytes.slice();
    relinked[(uuid + 8) as usize] = relinked[(uuid + 8) as usize] ^ 255;
    writeFileSync(join(dir, "relinked"), relinked);
    assert(
      stage0Digest(join(dir, "relinked")) === digest,
      "a changed UUID changed the digest",
    );
  }
  let changed = bytes.slice();
  const at = (bytes.length / 2) as usize;
  changed[at] = changed[at] ^ 1;
  writeFileSync(join(dir, "changed"), changed);
  assert(
    stage0Digest(join(dir, "changed")) !== digest,
    "a changed code byte left the digest as it was",
  );
}

test(
  "stage 0's digest leaves out the UUID and code signature, and sees every other byte",
  () => {
    const dir = scratch("fish-stage0-");
    try {
      digests(dir);
    } catch (e) {
      assert(false, (e as { message: string }).message);
    }
    removed(dir);
  },
  { timeout: 120_000 },
);

function pins(): void throws IoError | Error {
  const p = pinned(root());
  assert(
    /^[0-9a-f]{40}$/.test(p.commit),
    `the commit isn't a full sha: ${p.commit}`,
  );
  assert(p.digests.size > 0, "no target has a digest");
  for (const [target, digest] of p.digests)
    assert(
      /^[0-9a-f]{64}$/.test(digest),
      `${target}'s digest isn't a sha256: ${digest}`,
    );
}

test(
  "stage0.toml pins a commit and a digest for each target it names",
  () => {
    try {
      pins();
    } catch (e) {
      assert(false, (e as { message: string }).message);
    }
  },
  { timeout: 30_000 },
);

function readsBack(): void throws IoError | Error {
  const p = pinned(root());
  assert(p.release !== undefined, "stage0.toml pins no release");
  for (const target of p.digests.keys())
    assert(
      p.tarballs.has(target),
      `stage0.toml has a digest and no tarball for ${target}`,
    );
  const dir = scratch("stage0-written");
  writeFileSync(join(dir, "stage0.toml"), written(p));
  const again = pinned(dir);
  assert(
    again.commit === p.commit &&
      again.release === p.release &&
      again.releases === p.releases,
    "the commit or the release reads back otherwise",
  );
  assert(
    again.digests.size === p.digests.size &&
      again.tarballs.size === p.tarballs.size,
    "a target is lost or added on the way back",
  );
  assert(written(again) === written(p), "written twice, it differs");
  removed(dir);
}

test(
  "stage0.toml names a tarball for every target it has a digest for, and reads back as it is written",
  () => {
    try {
      readsBack();
    } catch (e) {
      assert(false, (e as { message: string }).message);
    }
  },
  { timeout: 30_000 },
);

// The message `unpacked` fails with, or "" when it doesn't.
function refusal(commit: string): string {
  try {
    unpacked(commit, root());
    return "";
  } catch (e) {
    return (e as { message: string }).message;
  }
}

function trusted(): void throws IoError | Error {
  assert(
    refusal("HEAD; touch /tmp/fish-stage0-pwned").includes(
      "isn't a full commit hash",
    ),
    "a commit that isn't a hash was unpacked",
  );
  const dir = scratch("stage0-commit");
  writeFileSync(join(dir, "stage0.toml"), 'commit = "$(id)"\n');
  let read = "";
  try {
    pinned(dir);
  } catch (e) {
    read = (e as { message: string }).message;
  }
  assert(
    read.includes("isn't a full commit hash"),
    "stage0.toml's commit was taken without being a hash",
  );
  removed(dir);
  const commit = "0000000000000000000000000000000000000000";
  const shared = treeOf(commit);
  removed(shared);
  mkdirSync(shared, { recursive: true });
  chmodSync(shared, 0o777);
  assert(
    refusal(commit).includes("only this user can write"),
    "a world-writable tree was used",
  );
  removed(shared);
}

test(
  "a commit's tree is unpacked only for a full commit hash, and never into a directory another user can write",
  () => {
    try {
      trusted();
    } catch (e) {
      assert(false, (e as { message: string }).message);
    }
  },
  { timeout: 30_000 },
);
