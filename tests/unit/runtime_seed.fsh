// Bundled runtime object lookup and atomic cache seeding on a cache miss, without importing
// src/main.fsh.
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import {
  BUNDLED_RUNTIME_REL,
  bundledRuntimeDir,
  seedFromBundled,
  writeBundledObject,
} from "../../src/runtimeseed.fsh";

function scratch(prefix: string): string {
  try {
    return mkdtempSync(join(tmpdir(), prefix));
  } catch (e) {
    assert(false, `can't make temp dir: ${e.message}`);
    return "";
  }
}

function cleanup(dir: string): void {
  try {
    rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
}

function ensureDir(dir: string): void {
  try {
    mkdirSync(dir, { recursive: true });
  } catch (e) {
    assert(false, `can't create ${dir}: ${e.message}`);
  }
}

function writeText(path: string, text: string): void {
  try {
    writeFileSync(path, text);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function readText(path: string): string {
  try {
    return readFileSync(path, "utf8");
  } catch (e) {
    assert(false, `can't read ${path}: ${e.message}`);
    return "";
  }
}

function listDir(dir: string): string[] {
  try {
    return readdirSync(dir);
  } catch (e) {
    assert(false, `can't list ${dir}: ${e.message}`);
    return [];
  }
}

function writeBundled(srcPath: string, destDir: string): string {
  try {
    return writeBundledObject(srcPath, destDir);
  } catch (e) {
    assert(false, `can't write bundled object: ${e.message}`);
    return "";
  }
}

test("bundledRuntimeDir resolves lib/fish/runtime beside bin/fishc", () => {
  const exec = join("/opt", "fishc", "bin", "fishc");
  const expected = join("/opt", "fishc", BUNDLED_RUNTIME_REL);
  assert(
    bundledRuntimeDir(exec) === expected,
    `expected ${expected}, got ${bundledRuntimeDir(exec)}`,
  );
});

test("writeBundledObject and seedFromBundled atomically seed a missing cache object", () => {
  const root = scratch("fish-rt-seed-");
  try {
    const builtDir = join(root, "built");
    const bundledDir = join(root, "prefix", BUNDLED_RUNTIME_REL);
    const cacheDir = join(root, "cache", "objects");
    ensureDir(builtDir);

    const srcObj = join(builtDir, "runtime-0123456789abcdef.o");
    const payload = "ELF-fake-runtime-object-bytes-for-testing";
    writeText(srcObj, payload);

    const written = writeBundled(srcObj, bundledDir);
    assert(existsSync(written), "bundled object should exist");
    assert(
      existsSync(`${written}.sha256`),
      "bundled sha256 sidecar should exist",
    );

    const cacheOut = join(cacheDir, "runtime-0123456789abcdef.o");
    assert(
      !existsSync(cacheOut),
      "cache object should be absent before seeding",
    );

    const seeded = seedFromBundled(cacheOut, bundledDir);
    assert(seeded, "seedFromBundled should return true on exact bundled hit");
    assert(existsSync(cacheOut), "cache object should exist after seeding");
    assert(
      readText(cacheOut) === payload,
      "seeded cache object bytes should match bundled object",
    );

    const entries = listDir(cacheDir);
    assert(
      entries.length === 1 && entries[0]! === "runtime-0123456789abcdef.o",
      `expected only the target object in cache dir, got ${entries.join(", ")}`,
    );
  } finally {
    cleanup(root);
  }
});

test("seedFromBundled accepts a bare bundled object when no sha256 sidecar is present", () => {
  const root = scratch("fish-rt-bare-");
  try {
    const bundledDir = join(root, "lib", "fish", "runtime");
    const cacheOut = join(
      root,
      "cache",
      "objects",
      "runtime-fedcba9876543210.o",
    );
    ensureDir(bundledDir);

    const payload = "bare-runtime-object-content";
    writeText(join(bundledDir, "runtime-fedcba9876543210.o"), payload);

    assert(
      seedFromBundled(cacheOut, bundledDir),
      "bare bundled .o without sidecar should seed cleanly",
    );
    assert(
      readText(cacheOut) === payload,
      "seeded bytes should match bare bundled object",
    );
  } finally {
    cleanup(root);
  }
});

test("seedFromBundled falls back when bundled object is absent, empty, or digest mismatches", () => {
  const root = scratch("fish-rt-miss-");
  try {
    const bundledDir = join(root, "lib", "fish", "runtime");
    const cacheDir = join(root, "cache", "objects");

    // Missing bundled directory entirely.
    const missingDirOut = join(cacheDir, "runtime-1111111111111111.o");
    assert(
      !seedFromBundled(missingDirOut, bundledDir),
      "missing bundled dir should return false",
    );
    assert(!existsSync(missingDirOut), "cache target must stay absent on miss");

    ensureDir(bundledDir);

    // Key mismatch (bundled has a different hash than requested).
    const otherObj = join(root, "runtime-aaaaaaaaaaaaaaaa.o");
    writeText(otherObj, "other-clang-runtime-bytes");
    writeBundled(otherObj, bundledDir);

    const mismatchedKeyOut = join(cacheDir, "runtime-bbbbbbbbbbbbbbbb.o");
    assert(
      !seedFromBundled(mismatchedKeyOut, bundledDir),
      "mismatched object key should return false",
    );
    assert(
      !existsSync(mismatchedKeyOut),
      "cache target must stay absent on key mismatch",
    );

    // Corrupted object whose bytes do not match its .sha256 sidecar.
    const badName = "runtime-cccccccccccccccc.o";
    writeText(join(bundledDir, badName), "corrupted-bytes");
    writeText(
      join(bundledDir, `${badName}.sha256`),
      "0000000000000000000000000000000000000000000000000000000000000000  " +
        badName +
        "\n",
    );
    const corruptedOut = join(cacheDir, badName);
    assert(
      !seedFromBundled(corruptedOut, bundledDir),
      "digest mismatch should decline seeding and return false",
    );
    assert(
      !existsSync(corruptedOut),
      "cache target must stay absent on digest mismatch",
    );
    if (existsSync(cacheDir)) {
      assert(
        listDir(cacheDir).length === 0,
        "declined seed must not leave temporary files behind",
      );
    }

    // Empty (0-byte) bundled object is rejected.
    const emptyName = "runtime-dddddddddddddddd.o";
    writeText(join(bundledDir, emptyName), "");
    const emptyOut = join(cacheDir, emptyName);
    assert(
      !seedFromBundled(emptyOut, bundledDir),
      "empty bundled object should return false",
    );
    assert(!existsSync(emptyOut), "empty bundled object must not be seeded");

    // Non-.o filename is ignored.
    const nonObj = join(cacheDir, "runtime-eeeeeeeeeeeeeeee.txt");
    writeText(join(bundledDir, "runtime-eeeeeeeeeeeeeeee.txt"), "text");
    assert(
      !seedFromBundled(nonObj, bundledDir),
      "non-.o target should return false",
    );
  } finally {
    cleanup(root);
  }
});
