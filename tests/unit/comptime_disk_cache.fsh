// On-disk content-addressed comptime cache: hit/miss behavior, value round-trip fidelity,
// `[comptime] reads` file invalidation, function/callee/build-flag invalidation,
// corrupt cache recovery, and `--no-check-cache` opt-out.
import {
  mkdirSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { join } from "std:path";
import { analyze } from "../../src/analysis.fsh";
import type { InstanceId } from "../../src/arenas.fsh";
import {
  newSession,
  type BuildFlag,
  type BuildInfo,
  type Session,
  type Tables,
  type Value,
} from "../../src/compilation.fsh";
import {
  ComptimeHost,
  comptimeBody,
  comptimeCall,
  display,
} from "../../src/comptime.fsh";
import { encodeValue } from "../../src/comptime_cache.fsh";
import { MEMORY } from "../../src/modules.fsh";
import { same, scratch } from "./support.fsh";

function write(path: string, contents: string): void {
  try {
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function folder(path: string): void {
  try {
    mkdirSync(path, { recursive: true });
  } catch (e) {
    assert(false, `can't make ${path}: ${e.message}`);
  }
}

function findFn(
  tables: Ref<Tables>,
  instances: Ref<InstanceId[]>,
  name: string,
): InstanceId {
  for (const id of instances) {
    const sym = tables.arenas.instanceOf(id).symbol;
    if (sym === name) return id;
  }
  assert(false, `function '${name}' not found`);
  return 0 as InstanceId;
}

function findConst(
  tables: Ref<Tables>,
  instances: Ref<InstanceId[]>,
  constName: string,
): InstanceId {
  const target = `const ${constName}`;
  for (const id of instances) {
    const sym = tables.arenas.instanceOf(id).symbol;
    if (sym === target) return id;
  }
  assert(false, `const '${constName}' not found`);
  return 0 as InstanceId;
}

function makeSession(cacheDir: string, build?: BuildInfo): Session {
  let s = newSession();
  s.comptimeCache = true;
  s.comptimeCacheDir = cacheDir;
  if (build !== undefined) s.build = build;
  return s;
}

function evalCall(
  src: string,
  fnName: string,
  args: Value[],
  cacheDir: string,
  build?: BuildInfo,
  disableCache = false,
): { text: string; encoded: string; hits: usize; misses: usize } {
  let sess = makeSession(cacheDir, build);
  if (disableCache) {
    sess.comptimeCache = false;
    sess.checkCache = false;
  }
  let made: ReturnType<typeof analyze>;
  try {
    made = analyze(sess, src, `${MEMORY}disk_cache.fsh`);
  } catch (e) {
    assert(false, `analyze failed: ${e.message}`);
    return { text: "", encoded: "", hits: 0, misses: 0 };
  }
  const fn = findFn(made.checked.tables, made.checked.instances, fnName);
  let host = new ComptimeHost(made.checked.tables);
  let text = "";
  let encoded = "";
  try {
    const v: Value = comptimeCall(host, fn, args, { start: 0, end: 0 });
    text = display(v, undefined);
    encoded = encodeValue(host.tables.typing, v) ?? "";
  } catch (e) {
    assert(false, `comptimeCall('${fnName}') failed: ${e.message}`);
  }
  return {
    text,
    encoded,
    hits: host.tables.session.comptimeCacheHits ?? 0,
    misses: host.tables.session.comptimeCacheMisses ?? 0,
  };
}

function evalFileConst(
  entryPath: string,
  constName: string,
  cacheDir: string,
  build?: BuildInfo,
): { text: string; hits: usize; misses: usize } {
  let sess = makeSession(cacheDir, build);
  let src = "";
  try {
    src = readFileSync(entryPath, "utf8");
  } catch (e) {
    assert(false, `readFileSync failed: ${e.message}`);
    return { text: "", hits: 0, misses: 0 };
  }
  let made: ReturnType<typeof analyze>;
  try {
    made = analyze(sess, src, entryPath);
  } catch (e) {
    assert(false, `analyze failed: ${e.message}`);
    return { text: "", hits: 0, misses: 0 };
  }
  const cid = findConst(made.checked.tables, made.checked.instances, constName);
  let host = new ComptimeHost(made.checked.tables);
  let text = "";
  try {
    const v: Value = comptimeBody(host, cid);
    text = display(v, undefined);
  } catch (e) {
    assert(false, `comptimeBody('${constName}') failed: ${e.message}`);
  }
  return {
    text,
    hits: host.tables.session.comptimeCacheHits ?? 0,
    misses: host.tables.session.comptimeCacheMisses ?? 0,
  };
}

test("first evaluation misses and populates cache; second fresh compilation hits with identical values", () => {
  const cacheDir = scratch("fish-ctcache-types-");
  try {
    const src = `
type Payload = {
  s: string;
  n: i64;
  f: f64;
  ok: boolean;
  empty: string | null;
  big: bigint;
  arr: i64[];
  bytes: u8[];
};

function compute(seed: i64): Payload {
  let arr: i64[] = [];
  for (let i: i64 = 0; i < 4; i++) arr.push(seed + i * 10);
  let bytes: u8[] = [0 as u8, 127 as u8, 255 as u8, (seed & 255) as u8];
  return {
    s: "hello-comptime-" + String(seed),
    n: seed * 1000 + 42,
    f: 3.141592653589793,
    ok: true,
    empty: null,
    big: seed === 7 ? 90071992547409931234567897n : 90071992547409931234567899n,
    arr,
    bytes,
  };
}
`;
    // First evaluation: miss, populates disk cache.
    const r1 = evalCall(src, "compute", [7n], cacheDir);
    assert(r1.misses > 0, "first call should record a cache miss");
    assert(r1.hits === 0, "first call should have 0 cache hits");
    let entries: string[] = [];
    try {
      entries = readdirSync(cacheDir);
    } catch (e) {
      assert(false, `readdirSync failed: ${e.message}`);
    }
    assert(entries.length > 0, "cache directory should contain a .fshct file");

    // Second evaluation in a brand-new compilation: cache hit, byte-identical output.
    const r2 = evalCall(src, "compute", [7n], cacheDir);
    assert(r2.hits > 0, "second call should hit the on-disk comptime cache");
    assert(r2.misses === 0, "second call should have 0 misses");
    same(
      r2.encoded,
      r1.encoded,
      "cached value must be byte-identical to computed value",
    );
    assert(
      r2.encoded.includes("hello-comptime-7") &&
        r2.encoded.includes("90071992547409931234567897") &&
        r2.encoded.includes("3.141592653589793") &&
        r2.encoded.includes("007fff07"),
      "cached payload must preserve string, bigint, float, and bytes",
    );

    // Different argument: misses and computes distinct value.
    const r3 = evalCall(src, "compute", [9n], cacheDir);
    assert(r3.misses > 0, "different argument should miss the cache");
    assert(r3.hits === 0, "different argument should have 0 hits");
    assert(
      r3.encoded !== r1.encoded,
      "different argument should produce different value",
    );

    // Disabled cache (--no-check-cache / comptimeCache = false): never hits.
    const r4 = evalCall(src, "compute", [7n], cacheDir, undefined, true);
    assert(r4.hits === 0, "disabled cache must have 0 hits");
    same(
      r4.encoded,
      r1.encoded,
      "disabled cache still computes the exact same value",
    );
  } finally {
    try {
      rmSync(cacheDir, { recursive: true, force: true });
    } catch (_e) {}
  }
});

test("modifying a [comptime] reads input file invalidates the disk cache", () => {
  const cacheDir = scratch("fish-ctcache-reads-cache-");
  const pkgDir = scratch("fish-ctcache-reads-pkg-");
  try {
    folder(join(pkgDir, "data"));
    write(
      join(pkgDir, "fish.toml"),
      `[package]\nname = "ctreads"\nversion = "0.1.0"\nentry = "main.fsh"\n\n[comptime]\nreads = ["data/*.txt", "data/*.bin"]\n`,
    );
    const txtPath = join(pkgDir, "data", "greeting.txt");
    const binPath = join(pkgDir, "data", "blob.bin");
    const entryPath = join(pkgDir, "main.fsh");
    write(txtPath, "version-one");
    write(binPath, "AB");
    write(
      entryPath,
      `import { readText, readBytes } from "std:comptime";
const TXT: string = readText("data/greeting.txt");
const RAW: u8[] = readBytes("data/blob.bin");
const SUMMARY: string = TXT + ":" + String(RAW.length) + ":" + String(RAW[0]!);
function main(): void { console.log(SUMMARY); }
`,
    );

    // 1. Cold evaluation -> miss.
    const first = evalFileConst(entryPath, "SUMMARY", cacheDir);
    same(first.text, "version-one:2:65", "initial readText + readBytes value");
    assert(first.misses > 0, "first build should miss");
    assert(first.hits === 0, "first build should have 0 hits");

    // 2. Warm evaluation -> hit.
    const second = evalFileConst(entryPath, "SUMMARY", cacheDir);
    same(second.text, "version-one:2:65", "cached value matches");
    assert(second.hits > 0, "second build should hit cache");
    assert(second.misses === 0, "second build should have 0 misses");

    // 3. Edit the `[comptime] reads` text file -> invalidates and recomputes.
    write(txtPath, "version-two");
    const third = evalFileConst(entryPath, "SUMMARY", cacheDir);
    same(third.text, "version-two:2:65", "modified text file invalidates cache");
    assert(third.misses > 0, "modified input file must miss cache");

    // 4. Edit the `[comptime] reads` binary file -> invalidates and recomputes.
    write(binPath, "XYZ");
    const fourth = evalFileConst(entryPath, "SUMMARY", cacheDir);
    same(fourth.text, "version-two:3:88", "modified binary file invalidates cache");
    assert(fourth.misses > 0, "modified binary file must miss cache");

    // 5. Re-run with unchanged edited files -> hits new cached value.
    const fifth = evalFileConst(entryPath, "SUMMARY", cacheDir);
    same(fifth.text, "version-two:3:88", "new cached value hits cleanly");
    assert(fifth.hits > 0, "unchanged edited files should hit cache");
  } finally {
    try {
      rmSync(cacheDir, { recursive: true, force: true });
    } catch (_e) {}
    try {
      rmSync(pkgDir, { recursive: true, force: true });
    } catch (_e) {}
  }
});

test("modifying comptime function body, transitive callee, or std:build flags invalidates cache", () => {
  const cacheDir = scratch("fish-ctcache-inval-");
  try {
    const srcV1 = `
function helper(x: i64): i64 {
  return x * 2;
}
function compute(n: i64): i64 {
  return helper(n) + 1;
}
`;
    const r1 = evalCall(srcV1, "compute", [10n], cacheDir);
    same(r1.text, "21", "v1 result");
    assert(r1.misses > 0, "v1 misses");

    const r2 = evalCall(srcV1, "compute", [10n], cacheDir);
    same(r2.text, "21", "v1 cached hit");
    assert(r2.hits > 0, "v1 hits");

    // Modify transitive callee `helper` without changing `compute`: must invalidate!
    const srcCalleeEdited = `
function helper(x: i64): i64 {
  return x * 3;
}
function compute(n: i64): i64 {
  return helper(n) + 1;
}
`;
    const r3 = evalCall(srcCalleeEdited, "compute", [10n], cacheDir);
    same(r3.text, "31", "edited callee recomputes");
    assert(r3.misses > 0, "edited callee must miss");

    // Modify root function `compute`: must invalidate!
    const srcRootEdited = `
function helper(x: i64): i64 {
  return x * 3;
}
function compute(n: i64): i64 {
  return helper(n) + 100;
}
`;
    const r4 = evalCall(srcRootEdited, "compute", [10n], cacheDir);
    same(r4.text, "130", "edited root recomputes");
    assert(r4.misses > 0, "edited root must miss");

    // Different `std:build` flags / release mode: must key separately and miss!
    const flagsA: BuildFlag[] = [{ name: "mode", value: "alpha" }];
    const flagsB: BuildFlag[] = [{ name: "mode", value: "beta" }];
    const buildA: BuildInfo = { triple: "", release: false, flags: flagsA };
    const buildB: BuildInfo = { triple: "", release: true, flags: flagsB };

    const rb1 = evalCall(srcRootEdited, "compute", [10n], cacheDir, buildA.clone());
    assert(rb1.misses > 0, "buildA misses first time");
    const rb2 = evalCall(srcRootEdited, "compute", [10n], cacheDir, buildA);
    assert(rb2.hits > 0, "buildA hits second time");
    const rb3 = evalCall(srcRootEdited, "compute", [10n], cacheDir, buildB);
    assert(rb3.misses > 0, "buildB with different flags/release must miss");
    assert(rb3.hits === 0, "buildB should not hit buildA entry");
  } finally {
    try {
      rmSync(cacheDir, { recursive: true, force: true });
    } catch (_e) {}
  }
});

test("corrupt or truncated cache files are ignored safely and recomputed", () => {
  const cacheDir = scratch("fish-ctcache-corrupt-");
  try {
    const src = `
function fib(n: i64): i64 {
  if (n <= 1) return n;
  return fib(n - 1) + fib(n - 2);
}
`;
    const r1 = evalCall(src, "fib", [12n], cacheDir);
    same(r1.text, "144", "initial fib(12)");
    assert(r1.misses > 0, "initial miss");

    // Corrupt every .fshct file in cacheDir with truncated/garbage data.
    let files: string[] = [];
    try {
      files = readdirSync(cacheDir);
    } catch (e) {
      assert(false, `readdirSync failed: ${e.message}`);
    }
    assert(files.length > 0, "expected at least one cache file");
    for (const f of files) {
      write(join(cacheDir, f), "fshct 1 truncated-corrupt-entry\n999999\n");
    }

    // Fresh compilation must ignore the corrupt entry, recompute without crashing, and rewrite it.
    const r2 = evalCall(src, "fib", [12n], cacheDir);
    same(r2.text, "144", "recomputed fib(12) after corruption");
    assert(r2.misses > 0, "corrupt entry must trigger a miss");
    assert(r2.hits === 0, "corrupt entry must not hit");

    // Subsequent fresh compilation should now hit the repaired cache entry.
    const r3 = evalCall(src, "fib", [12n], cacheDir);
    same(r3.text, "144", "repaired cache entry hits");
    assert(r3.hits > 0, "repaired cache entry should hit");
  } finally {
    try {
      rmSync(cacheDir, { recursive: true, force: true });
    } catch (_e) {}
  }
});

test("transitive const dependencies survive across separate ComptimeHost instances", () => {
  const cacheDir = scratch("fish-ctcache-constdeps-cache-");
  const pkgDir = scratch("fish-ctcache-constdeps-pkg-");
  try {
    folder(join(pkgDir, "data"));
    write(
      join(pkgDir, "fish.toml"),
      `[package]\nname = "constdeps"\nversion = "0.1.0"\nentry = "main.fsh"\n\n[comptime]\nreads = ["data/*.txt"]\n`,
    );
    const txtPath = join(pkgDir, "data", "val.txt");
    const entryPath = join(pkgDir, "main.fsh");
    write(txtPath, "alpha");
    write(
      entryPath,
      `import { readText } from "std:comptime";
const A: string = readText("data/val.txt");
const B: string = A + "!";
function main(): void { console.log(B); }
`,
    );

    // First compilation: evaluate A in one ComptimeHost and B in a second ComptimeHost.
    let s1 = makeSession(cacheDir);
    let m1: ReturnType<typeof analyze>;
    try {
      m1 = analyze(s1, readFileSync(entryPath, "utf8"), entryPath);
    } catch (e) {
      assert(false, `analyze 1 failed: ${e.message}`);
      return;
    }
    const idA1 = findConst(m1.checked.tables, m1.checked.instances, "A");
    const idB1 = findConst(m1.checked.tables, m1.checked.instances, "B");
    let hostA1 = new ComptimeHost(m1.checked.tables);
    try {
      same(display(comptimeBody(hostA1, idA1), undefined), "alpha", "A v1");
    } catch (e) {
      assert(false, `comptimeBody(A) failed: ${e.message}`);
    }
    let hostB1 = new ComptimeHost(m1.checked.tables);
    try {
      same(display(comptimeBody(hostB1, idB1), undefined), "alpha!", "B v1");
    } catch (e) {
      assert(false, `comptimeBody(B) failed: ${e.message}`);
    }

    // Second compilation (unchanged file): evaluating B directly should hit cache.
    const warm = evalFileConst(entryPath, "B", cacheDir);
    same(warm.text, "alpha!", "B warm hit");
    assert(warm.hits > 0, "B should hit cache when file is unchanged");

    // Third compilation (file edited): B must invalidate because it inherited A's file dep.
    write(txtPath, "beta");
    const afterEdit = evalFileConst(entryPath, "B", cacheDir);
    same(afterEdit.text, "beta!", "B recomputes after A's file changes");
    assert(afterEdit.misses > 0, "B must miss cache after A's file changes");
    assert(afterEdit.hits === 0, "B must not hit stale cache entry");
  } finally {
    try {
      rmSync(cacheDir, { recursive: true, force: true });
    } catch (_e) {}
    try {
      rmSync(pkgDir, { recursive: true, force: true });
    } catch (_e) {}
  }
});

test("editing an enum value referenced by a comptime function invalidates the cache", () => {
  const cacheDir = scratch("fish-ctcache-enum-");
  try {
    const srcV1 = `
enum Color {
  Red = 1,
  Green = 2,
}
function pick(): i64 {
  return Color.Red as i64;
}
`;
    const r1 = evalCall(srcV1, "pick", [], cacheDir);
    same(r1.text, "1", "enum v1");
    assert(r1.misses > 0, "enum v1 misses");

    const r2 = evalCall(srcV1, "pick", [], cacheDir);
    same(r2.text, "1", "enum v1 hits");
    assert(r2.hits > 0, "enum v1 hits cache");

    const srcV2 = `
enum Color {
  Red = 42,
  Green = 2,
}
function pick(): i64 {
  return Color.Red as i64;
}
`;
    const r3 = evalCall(srcV2, "pick", [], cacheDir);
    same(r3.text, "42", "enum v2 recomputes");
    assert(r3.misses > 0, "edited enum value must miss cache");
    assert(r3.hits === 0, "edited enum value must not hit stale cache");
  } finally {
    try {
      rmSync(cacheDir, { recursive: true, force: true });
    } catch (_e) {}
  }
});

test("cached top-level comptime const replays comptimeNotes on warm disk hit", () => {
  const cacheDir = scratch("fish-ctcache-notes-");
  try {
    const src = `
function emitNote(): i64 {
  console.log("cached-comptime-note-42");
  return 42;
}
const LOGGED: i64 = comptime emitNote();
`;
    // Cold miss: evaluates emitNote() inside LOGGED and records the note.
    let s1 = makeSession(cacheDir);
    let m1: ReturnType<typeof analyze>;
    try {
      m1 = analyze(s1, src, `${MEMORY}notes_cache.fsh`);
    } catch (e) {
      assert(false, `analyze 1 failed: ${e.message}`);
      return;
    }
    const cid1 = findConst(m1.checked.tables, m1.checked.instances, "LOGGED");
    let h1 = new ComptimeHost(m1.checked.tables);
    try {
      same(display(comptimeBody(h1, cid1), undefined), "42", "cold const value");
    } catch (e) {
      assert(false, `comptimeBody 1 failed: ${e.message}`);
    }
    assert((h1.tables.session.comptimeCacheMisses ?? 0) > 0, "cold const should miss");
    assert(
      h1.tables.comptimeNotes.some((n) => n.message === "cached-comptime-note-42"),
      "cold evaluation should record comptimeNotes",
    );

    // Warm hit in a fresh compilation: replays the cached comptimeNote without re-running.
    let s2 = makeSession(cacheDir);
    let m2: ReturnType<typeof analyze>;
    try {
      m2 = analyze(s2, src, `${MEMORY}notes_cache.fsh`);
    } catch (e) {
      assert(false, `analyze 2 failed: ${e.message}`);
      return;
    }
    const cid2 = findConst(m2.checked.tables, m2.checked.instances, "LOGGED");
    let h2 = new ComptimeHost(m2.checked.tables);
    try {
      same(display(comptimeBody(h2, cid2), undefined), "42", "warm const value");
    } catch (e) {
      assert(false, `comptimeBody 2 failed: ${e.message}`);
    }
    assert((h2.tables.session.comptimeCacheHits ?? 0) > 0, "warm const should hit cache");
    assert((h2.tables.session.comptimeCacheMisses ?? 0) === 0, "warm const should not miss");
    assert(
      h2.tables.comptimeNotes.some((n) => n.message === "cached-comptime-note-42"),
      "warm disk cache hit must replay comptimeNotes",
    );
  } finally {
    try {
      rmSync(cacheDir, { recursive: true, force: true });
    } catch (_e) {}
  }
});
