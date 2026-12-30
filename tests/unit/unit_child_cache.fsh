// Shared unit-test child-build cache (`tests/unit/child_cache.fsh`):
// first build invokes FISHC and caches the binary, second identical build hits without invoking
// FISHC, source/flag/directory changes invalidate, opt-out bypasses the cache, non-cacheable
// builds are never kept, and concurrent builds leave no staging debris.
import { spawnSync } from "std:child_process";
import {
  chmodSync,
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from "std:fs";
import { join } from "std:path";
import { generation } from "../goldencache.fsh";
import { cachedBuild, unitCacheDisabled } from "./child_cache.fsh";
import { fishcPath, removed, same, scratch, text, write } from "./support.fsh";

// Creates a shell wrapper around the real `fishc` that increments `counter` on every invocation.
function makeCountingWrapper(dir: string): { wrapper: string; counter: string } {
  const real = fishcPath();
  const counter = join(dir, "count.txt");
  const wrapper = join(dir, "fishc-wrapper.sh");
  write(counter, "0\n");
  write(
    wrapper,
    `#!/bin/sh
c=$(cat ${JSON.stringify(counter)} 2>/dev/null || echo 0)
echo $((c + 1)) > ${JSON.stringify(counter)}
exec ${JSON.stringify(real)} "$@"
`,
  );
  try {
    chmodSync(wrapper, 0o755);
  } catch (e) {
    assert(false, `can't chmod wrapper: ${e.message}`);
  }
  return { wrapper, counter };
}

function readCount(counter: string): i64 {
  try {
    return parseInt(readFileSync(counter, "utf8").trim()) ?? -1;
  } catch (e) {
    assert(false, `can't read counter: ${e.message}`);
    return -1;
  }
}

function clangVer(): string {
  const res = spawnSync("clang", ["--version"]);
  if (res.error !== null || (res.status ?? -1) !== 0) return "";
  return text(res.stdout);
}

function mkdir(path: string): void {
  try {
    mkdirSync(path, { recursive: true });
  } catch (e) {
    assert(false, `can't make ${path}: ${e.message}`);
  }
}

// Removes the generation directory created for a test wrapper so `~/.cache/fish/goldens` stays clean.
function cleanupWrapperGen(wrapper: string): void {
  const clang = clangVer();
  if (clang === "") return;
  try {
    const gen = generation(wrapper, clang);
    rmSync(gen, { recursive: true, force: true });
  } catch (_e) {}
}

test(
  "first build invokes FISHC and caches; identical rebuild hits without invoking FISHC; source or flag change invalidates",
  () => {
    const work = scratch("fish-unit-cache-basic-");
    const { wrapper, counter } = makeCountingWrapper(work);
    try {
      const dir1 = join(work, "d1");
      const dir2 = join(work, "d2");
      const dir3 = join(work, "d3");
      mkdir(dir1);
      mkdir(dir2);
      mkdir(dir3);

      const src1 = `function main() {\n  console.log("hello 1");\n}\n`;
      const src2 = `function main() {\n  console.log("hello 2");\n}\n`;
      const f1 = join(dir1, "main.fsh");
      const f2 = join(dir2, "main.fsh");
      const f3 = join(dir3, "main.fsh");
      write(f1, src1);
      write(f2, src1);
      write(f3, src2);

      // First build: miss, invokes wrapper once.
      const r1 = cachedBuild(f1, { fishc: wrapper });
      assert(r1.code === 0, `first build failed: ${r1.err}`);
      assert(!r1.hit, "first build should be a cache miss");
      assert(r1.cacheable, "plain program should be cacheable");
      assert(existsSync(r1.binary), "cached binary should exist");
      assert(readCount(counter) === 1, `expected 1 build, got ${readCount(counter)}`);
      same(text(spawnSync(r1.binary, []).stdout), "hello 1\n", "r1 output");

      // Second build in a fresh temp directory with identical source: cache hit, wrapper NOT called.
      const r2 = cachedBuild(f2, { fishc: wrapper });
      assert(r2.code === 0, `second build failed: ${r2.err}`);
      assert(r2.hit, "second build should be a cache hit");
      assert(r2.cacheable, "second build should be cacheable");
      same(r2.binary, r1.binary, "cache hit returns kept binary path");
      assert(readCount(counter) === 1, `expected still 1 build, got ${readCount(counter)}`);
      same(text(spawnSync(r2.binary, []).stdout), "hello 1\n", "r2 output");

      // Changed source: cache miss, wrapper called again.
      const r3 = cachedBuild(f3, { fishc: wrapper });
      assert(r3.code === 0, `third build failed: ${r3.err}`);
      assert(!r3.hit, "changed source should be a cache miss");
      assert(readCount(counter) === 2, `expected 2 builds, got ${readCount(counter)}`);
      same(text(spawnSync(r3.binary, []).stdout), "hello 2\n", "r3 output");

      // Same original source with --release flag: cache miss, wrapper called again.
      const r4 = cachedBuild(f1, { fishc: wrapper, flags: ["--release"] });
      assert(r4.code === 0, `release build failed: ${r4.err}`);
      assert(!r4.hit, "new flag should be a cache miss");
      assert(readCount(counter) === 3, `expected 3 builds, got ${readCount(counter)}`);
      same(text(spawnSync(r4.binary, []).stdout), "hello 1\n", "r4 output");

      // Repeating --release build: cache hit.
      const r5 = cachedBuild(f2, { fishc: wrapper, flags: ["--release"] });
      assert(r5.code === 0, `second release build failed: ${r5.err}`);
      assert(r5.hit, "identical release build should be a cache hit");
      assert(readCount(counter) === 3, `expected still 3 builds, got ${readCount(counter)}`);
    } finally {
      cleanupWrapperGen(wrapper);
      removed(work);
    }
  },
  { timeout: 120_000 },
);

test(
  "noCache opt-out and FISH_NO_UNIT_CACHE=1 bypass the cache and invoke FISHC every time",
  () => {
    const work = scratch("fish-unit-cache-optout-");
    const { wrapper, counter } = makeCountingWrapper(work);
    try {
      const dir = join(work, "prog");
      mkdir(dir);
      const file = join(dir, "main.fsh");
      write(file, `function main() {\n  console.log("optout");\n}\n`);

      const r1 = cachedBuild(file, {
        fishc: wrapper,
        noCache: true,
        out: join(work, "bin1"),
      });
      assert(r1.code === 0 && !r1.hit && !r1.cacheable, "first noCache build");
      assert(readCount(counter) === 1, `expected 1, got ${readCount(counter)}`);

      const r2 = cachedBuild(file, {
        fishc: wrapper,
        noCache: true,
        out: join(work, "bin2"),
      });
      assert(r2.code === 0 && !r2.hit && !r2.cacheable, "second noCache build");
      assert(readCount(counter) === 2, `expected 2, got ${readCount(counter)}`);
      same(text(spawnSync(r2.binary, []).stdout), "optout\n", "optout output");

      // Verify environment opt-out via process.env.FISH_NO_UNIT_CACHE.
      const prev = process.env.FISH_NO_UNIT_CACHE ?? "";
      process.env["FISH_NO_UNIT_CACHE"] = "1";
      assert(unitCacheDisabled(false), "FISH_NO_UNIT_CACHE=1 disables cache");
      const r3 = cachedBuild(file, { fishc: wrapper, out: join(work, "bin3") });
      process.env["FISH_NO_UNIT_CACHE"] = prev;
      assert(r3.code === 0 && !r3.hit && !r3.cacheable, "env opt-out build");
      assert(readCount(counter) === 3, `expected 3, got ${readCount(counter)}`);
    } finally {
      cleanupWrapperGen(wrapper);
      removed(work);
    }
  },
  { timeout: 120_000 },
);

test(
  "directory programs with helper modules and fish.toml cache and invalidate on any file change",
  () => {
    const work = scratch("fish-unit-cache-dir-");
    const { wrapper, counter } = makeCountingWrapper(work);
    try {
      const manifest1 = `[package]\nname = "demo"\nversion = "0.1.0"\nentry = "main.fsh"\n`;
      const manifest2 = `[package]\nname = "demo"\nversion = "0.2.0"\nentry = "main.fsh"\n`;
      const mainSrc = `import { VAL } from "./helper.fsh";\nfunction main() {\n  console.log(VAL);\n}\n`;
      const helper1 = `export const VAL = 10;\n`;
      const helper2 = `export const VAL = 20;\n`;

      const dirA = join(work, "a");
      const dirB = join(work, "b");
      mkdir(dirA);
      mkdir(dirB);

      write(join(dirA, "fish.toml"), manifest1);
      write(join(dirA, "main.fsh"), mainSrc);
      write(join(dirA, "helper.fsh"), helper1);

      write(join(dirB, "fish.toml"), manifest1);
      write(join(dirB, "main.fsh"), mainSrc);
      write(join(dirB, "helper.fsh"), helper1);

      // Build dirA: miss.
      const r1 = cachedBuild(dirA, { fishc: wrapper, name: "demo" });
      assert(r1.code === 0 && !r1.hit && r1.cacheable, `dirA failed: ${r1.err}`);
      assert(readCount(counter) === 1, `expected 1, got ${readCount(counter)}`);
      same(text(spawnSync(r1.binary, []).stdout), "10\n", "dirA output");

      // Build identical dirB: cache hit!
      const r2 = cachedBuild(dirB, { fishc: wrapper, name: "demo" });
      assert(r2.code === 0 && r2.hit, "identical dirB should hit cache");
      assert(readCount(counter) === 1, `expected still 1, got ${readCount(counter)}`);
      same(text(spawnSync(r2.binary, []).stdout), "10\n", "dirB output");

      // Edit helper.fsh in dirB: invalidates cache.
      write(join(dirB, "helper.fsh"), helper2);
      const r3 = cachedBuild(dirB, { fishc: wrapper, name: "demo" });
      assert(r3.code === 0 && !r3.hit, "edited helper.fsh should miss cache");
      assert(readCount(counter) === 2, `expected 2, got ${readCount(counter)}`);
      same(text(spawnSync(r3.binary, []).stdout), "20\n", "dirB edited output");

      // Edit fish.toml in dirB: invalidates cache.
      write(join(dirB, "fish.toml"), manifest2);
      const r4 = cachedBuild(dirB, { fishc: wrapper, name: "demo" });
      assert(r4.code === 0 && !r4.hit, "edited fish.toml should miss cache");
      assert(readCount(counter) === 3, `expected 3, got ${readCount(counter)}`);
    } finally {
      cleanupWrapperGen(wrapper);
      removed(work);
    }
  },
  { timeout: 120_000 },
);

test(
  "non-cacheable programs (import.meta, failing builds) are never cached",
  () => {
    const work = scratch("fish-unit-cache-noncache-");
    const { wrapper, counter } = makeCountingWrapper(work);
    try {
      const metaDir = join(work, "meta");
      mkdir(metaDir);
      const metaFile = join(metaDir, "main.fsh");
      write(metaFile, `function main() {\n  console.log(import.meta.dir);\n}\n`);

      const m1 = cachedBuild(metaFile, { fishc: wrapper, out: join(work, "m1") });
      const m2 = cachedBuild(metaFile, { fishc: wrapper, out: join(work, "m2") });
      assert(m1.code === 0 && !m1.cacheable && !m1.hit, "import.meta is not cacheable");
      assert(m2.code === 0 && !m2.cacheable && !m2.hit, "import.meta never hits");
      assert(readCount(counter) === 2, `expected 2, got ${readCount(counter)}`);

      const badDir = join(work, "bad");
      mkdir(badDir);
      const badFile = join(badDir, "main.fsh");
      write(badFile, `function main() {\n  const x: i64 = "not an int";\n}\n`);

      const b1 = cachedBuild(badFile, { fishc: wrapper });
      const b2 = cachedBuild(badFile, { fishc: wrapper });
      assert(b1.code !== 0 && !b1.hit, "failing build 1");
      assert(b2.code !== 0 && !b2.hit, "failing build 2 is not cached");
      assert(readCount(counter) === 4, `expected 4, got ${readCount(counter)}`);

      // Directory containing a POSIX FIFO: must not hang and must be marked non-cacheable.
      const fifoDir = join(work, "with-fifo");
      mkdir(fifoDir);
      const fifoFile = join(fifoDir, "main.fsh");
      write(fifoFile, `function main() {\n  console.log("fifo ok");\n}\n`);
      const mk = spawnSync("mkfifo", [join(fifoDir, "pipe")]);
      assert(mk.status === 0, "mkfifo failed");
      const fRes = cachedBuild(fifoFile, {
        fishc: wrapper,
        out: join(work, "fifo-bin"),
      });
      assert(fRes.code === 0, `fifo dir build failed: ${fRes.err}`);
      assert(!fRes.cacheable && !fRes.hit, "directory with FIFO is not cacheable");
      same(text(spawnSync(fRes.binary, []).stdout), "fifo ok\n", "fifo output");

      // Directory containing a symlink: must be marked non-cacheable without following it.
      const linkDir = join(work, "with-link");
      mkdir(linkDir);
      const linkFile = join(linkDir, "main.fsh");
      write(linkFile, `function main() {\n  console.log("link ok");\n}\n`);
      try {
        symlinkSync(metaFile, join(linkDir, "ext.fsh"));
      } catch (e) {
        assert(false, `can't create symlink: ${e.message}`);
      }
      const lRes = cachedBuild(linkFile, {
        fishc: wrapper,
        out: join(work, "link-bin"),
      });
      assert(lRes.code === 0, `symlink dir build failed: ${lRes.err}`);
      assert(!lRes.cacheable && !lRes.hit, "directory with symlink is not cacheable");
      same(text(spawnSync(lRes.binary, []).stdout), "link ok\n", "link output");
    } finally {
      cleanupWrapperGen(wrapper);
      removed(work);
    }
  },
  { timeout: 120_000 },
);

test(
  "concurrent builds of the same program are atomic and leave no staging temp files",
  async () => {
    const work = scratch("fish-unit-cache-conc-");
    const { wrapper } = makeCountingWrapper(work);
    try {
      const src = `function main() {\n  console.log("concurrent ok");\n}\n`;
      const f1 = join(work, "p1", "main.fsh");
      const f2 = join(work, "p2", "main.fsh");
      const f3 = join(work, "p3", "main.fsh");
      mkdir(join(work, "p1"));
      mkdir(join(work, "p2"));
      mkdir(join(work, "p3"));
      write(f1, src);
      write(f2, src);
      write(f3, src);

      const h1 = spawn(async () => cachedBuild(f1, { fishc: wrapper }));
      const h2 = spawn(async () => cachedBuild(f2, { fishc: wrapper }));
      const h3 = spawn(async () => cachedBuild(f3, { fishc: wrapper }));

      const r1 = await h1;
      const r2 = await h2;
      const r3 = await h3;

      for (const r of [r1, r2, r3]) {
        assert(r.code === 0, `concurrent build failed: ${r.err}`);
        assert(existsSync(r.binary), `binary missing: ${r.binary}`);
        same(text(spawnSync(r.binary, []).stdout), "concurrent ok\n", "concurrent output");
      }

      // Inspect the generation directory: only `used` and 32-hex-char entry dirs, no staging dirs.
      const clang = clangVer();
      assert(clang !== "", "clang should be available");
      let entries: string[] = [];
      try {
        const gen = generation(wrapper, clang);
        entries = readdirSync(gen);
      } catch (e) {
        assert(false, `can't inspect generation dir: ${e.message}`);
      }
      for (const name of entries) {
        if (name === "used") continue;
        assert(
          /^[0-9a-f]{32}$/.test(name),
          `unexpected leftover entry in generation dir: ${name}`,
        );
      }
    } finally {
      cleanupWrapperGen(wrapper);
      removed(work);
    }
  },
  { timeout: 120_000 },
);
