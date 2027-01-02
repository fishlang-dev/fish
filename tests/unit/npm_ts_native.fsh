// Native TypeScript npm package compilation: packages whose TypeScript source passes
// Fish's checker compile natively, the per-package mode is recorded in `fish.lock`, and
// packages that fail checking or lock `mode = "js"` fall back to the JS engine.
import { spawnSync } from "std:child_process";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { dirname, join } from "std:path";
import { newCompilation } from "../../src/compilation.fsh";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession, scriptedSession } from "../../src/mathlib.fsh";
import { load } from "../../src/modules.fsh";
import {
  discoverNpmTsEntry,
  discoverNpmTsForSpecifier,
  insideTsFile,
  lookupNpmNativeLock,
  npmSourceDigest,
  probeNpmTsNative,
  readNpmNativeLocks,
  resolveAndRecordNpmNative,
  splitNpmSpecifier,
  writeNpmNativeLock,
} from "../../src/npm_native.fsh";
import { readLockedDeps } from "../../src/vendor.fsh";
import { read, same } from "./support.fsh";

function write(path: string, contents: string): void {
  try {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function decode(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

function cleanup(dir: string): void {
  if (dir === "") return;
  try {
    rmSync(dir, { recursive: true, force: true });
  } catch (_e) {
    // Ignore cleanup errors on temp directories.
  }
}

test("discovers TS source entry points across package.json fields and src/index.ts fallback", () => {
  let root = "";
  try {
    root = mkdtempSync(join(tmpdir(), "fish-npm-ts-discover-"));

    // 1. `fish` field takes precedence over `source` and `src/index.ts`
    const pFish = join(root, "node_modules/pkg-fish");
    write(
      join(pFish, "package.json"),
      JSON.stringify({
        name: "pkg-fish",
        version: "1.0.0",
        fish: "./src/fish_entry.ts",
        source: "./src/other.ts",
        main: "./dist/index.js",
      }),
    );
    write(join(pFish, "src/fish_entry.ts"), "export function ok(): i64 { return 1; }\n");
    write(join(pFish, "src/other.ts"), "export function ok(): i64 { return 2; }\n");
    const eFish = discoverNpmTsEntry(pFish);
    assert(eFish !== undefined, "discovers fish field entry");
    same(eFish!.sourceEntry, "src/fish_entry.ts", "fish field entry path");

    // 2. `source` field
    const pSource = join(root, "node_modules/pkg-source");
    write(
      join(pSource, "package.json"),
      JSON.stringify({
        name: "pkg-source",
        version: "2.1.0",
        source: "./lib/entry.ts",
        main: "./dist/index.js",
        types: "./dist/index.d.ts",
      }),
    );
    write(join(pSource, "lib/entry.ts"), "export function ok(): i64 { return 2; }\n");
    write(join(pSource, "dist/index.d.ts"), "export declare function ok(): number;\n");
    const eSource = discoverNpmTsEntry(pSource);
    assert(eSource !== undefined, "discovers source field entry");
    same(eSource!.sourceEntry, "lib/entry.ts", "source field entry path");

    // 3. `exports` with subpath and condition priority
    const pExports = join(root, "node_modules/@acme/pkg-exports");
    write(
      join(pExports, "package.json"),
      JSON.stringify({
        name: "@acme/pkg-exports",
        version: "0.3.0",
        exports: {
          ".": { source: "./src/main.ts", default: "./dist/main.js" },
          "./extra": { import: "./src/extra.ts" },
        },
      }),
    );
    write(join(pExports, "src/main.ts"), "export function rootFn(): i64 { return 1; }\n");
    write(join(pExports, "src/extra.ts"), "export function extraFn(): i64 { return 2; }\n");
    const eRoot = discoverNpmTsForSpecifier(
      join(root, "app.fsh"),
      "@acme/pkg-exports",
    );
    assert(eRoot !== undefined, "discovers scoped package root export");
    same(eRoot!.packageName, "@acme/pkg-exports", "scoped package name");
    same(eRoot!.sourceEntry, "src/main.ts", "exports root entry");

    const eSub = discoverNpmTsForSpecifier(
      join(root, "app.fsh"),
      "@acme/pkg-exports/extra",
    );
    assert(eSub !== undefined, "discovers scoped package subpath export");
    same(eSub!.sourceEntry, "src/extra.ts", "exports subpath entry");

    // 4. Conventional `src/index.ts` alongside `dist/`
    const pDist = join(root, "node_modules/pkg-dist-src");
    write(
      join(pDist, "package.json"),
      JSON.stringify({
        name: "pkg-dist-src",
        version: "1.2.3",
        main: "./dist/index.js",
        types: "./dist/index.d.ts",
      }),
    );
    write(join(pDist, "dist/index.js"), "exports.add = (a, b) => a + b;\n");
    write(
      join(pDist, "dist/index.d.ts"),
      "export declare function add(a: number, b: number): number;\n",
    );
    write(
      join(pDist, "src/index.ts"),
      "export function add(a: f64, b: f64): f64 { return a + b; }\n",
    );
    const eDist = discoverNpmTsEntry(pDist);
    assert(eDist !== undefined, "discovers src/index.ts alongside dist/");
    same(eDist!.sourceEntry, "src/index.ts", "src/index.ts fallback path");

    // 5. `.d.ts`-only package must NOT be mistaken for TS implementation source
    const pDtsOnly = join(root, "node_modules/pkg-dts-only");
    write(
      join(pDtsOnly, "package.json"),
      JSON.stringify({
        name: "pkg-dts-only",
        version: "1.0.0",
        main: "./index.js",
        types: "./index.d.ts",
      }),
    );
    write(join(pDtsOnly, "index.js"), "exports.x = 1;\n");
    write(join(pDtsOnly, "index.d.ts"), "export declare const x: number;\n");
    const eDtsOnly = discoverNpmTsEntry(pDtsOnly);
    assert(eDtsOnly === undefined, "ignores .d.ts-only package");
  } catch (e) {
    assert(false, e.message);
  } finally {
    cleanup(root);
  }
});

test("probes clean TS npm package, round-trips fish.lock native/js modes, preserves legacy lock entries, and invalidates on source change", () => {
  let root = "";
  try {
    root = mkdtempSync(join(tmpdir(), "fish-npm-ts-lock-"));

    // Seed an existing fish.lock with legacy [[package]], [[npm]] (no mode), and [[rust]] entries.
    const initialLock = `# Written by fishc build; it records exactly which packages a build used.
version = 1

[[package]]
name = "fishlib"
version = "0.1.0"
source = "path+../fishlib"

[[npm]]
name = "legacy-js-pkg"
version = "4.17.21"
source = "npm+https://registry.npmjs.org/legacy-js-pkg/-/legacy-js-pkg-4.17.21.tgz"
checksum = "sha256:0000000000000000000000000000000000000000000000000000000000000000"

[[rust]]
name = "serde"
version = "1.0.0"
source = "crates+https://crates.io"
`;
    write(join(root, "fish.lock"), initialLock);

    // Backward compatibility: existing fish.lock with no mode fields parses cleanly with zero native records.
    assert(
      readNpmNativeLocks(root).length === 0,
      "legacy fish.lock has zero native records",
    );

    // Create a clean pure-TS npm package.
    const pkgDir = join(root, "node_modules/pure-math");
    write(
      join(pkgDir, "package.json"),
      JSON.stringify({
        name: "pure-math",
        version: "1.4.0",
        main: "./dist/index.js",
        types: "./dist/index.d.ts",
      }),
    );
    write(
      join(pkgDir, "src/index.ts"),
      `export function square(n: number): number {
  return n * n;
}
`,
    );

    const entry = discoverNpmTsEntry(pkgDir);
    assert(entry !== undefined, "found pure-math TS entry");
    const probe = probeNpmTsNative(
      entry!.entryFile,
      entry!.packageDir,
      entry!.sourceEntry,
    );
    assert(probe.ok, `expected pure-math to probe cleanly, got: ${probe.error ?? ""}`);
    same(probe.mode, "native", "probe mode is native");
    assert(
      probe.sourceDigest.startsWith("sha256:"),
      "source digest has sha256 prefix",
    );

    // Write both a `mode = "native"` record and a `mode = "js"` record to fish.lock.
    writeNpmNativeLock(root, {
      name: "pure-math",
      version: "1.4.0",
      mode: "native",
      sourceEntry: probe.sourceEntry,
      sourceDigest: probe.sourceDigest,
    });
    writeNpmNativeLock(root, {
      name: "dynamic-pkg",
      version: "2.0.0",
      mode: "js",
      sourceEntry: "src/index.ts",
      sourceDigest: "sha256:1111111111111111111111111111111111111111111111111111111111111111",
    });

    // Verify fish.lock still parses cleanly through vendor's readLockedDeps (backward compatibility).
    const allLocked = readLockedDeps(root);
    assert(
      allLocked.some((d) => d.kind === "fish" && d.name === "fishlib"),
      "preserved [[package]] fishlib",
    );
    assert(
      allLocked.some((d) => d.kind === "npm" && d.name === "legacy-js-pkg"),
      "preserved legacy [[npm]] entry",
    );
    assert(
      allLocked.some((d) => d.kind === "rust" && d.name === "serde"),
      "preserved [[rust]] entry",
    );

    // Round-trip read of native & js records.
    const records = readNpmNativeLocks(root);
    assert(records.length === 2, "round-trips both recorded npm modes");
    const nativeLook = lookupNpmNativeLock(root, "pure-math", probe.sourceDigest);
    assert(nativeLook.status === "valid", "pure-math lock lookup is valid");
    if (nativeLook.status === "valid") {
      same(nativeLook.record.mode, "native", "pure-math mode is native");
      same(nativeLook.record.sourceEntry, "src/index.ts", "pure-math source_entry");
      same(nativeLook.record.sourceDigest, probe.sourceDigest, "pure-math digest");
    }

    const jsLook = lookupNpmNativeLock(
      root,
      "dynamic-pkg",
      "sha256:1111111111111111111111111111111111111111111111111111111111111111",
    );
    assert(jsLook.status === "valid", "dynamic-pkg lock lookup is valid");
    if (jsLook.status === "valid")
      same(jsLook.record.mode, "js", "dynamic-pkg mode is js");

    // Mutate the TS source file and verify digest changes and lock lookup reports stale.
    write(
      join(pkgDir, "src/index.ts"),
      `export function square(n: number): number {
  return n * n + 1;
}
`,
    );
    const updatedDigest = npmSourceDigest(pkgDir);
    assert(
      updatedDigest !== probe.sourceDigest,
      "changing TS source updates source digest",
    );
    const staleLook = lookupNpmNativeLock(root, "pure-math", updatedDigest);
    assert(
      staleLook.status === "stale",
      "changing TS source invalidates recorded fish.lock decision",
    );
  } catch (e) {
    assert(false, e.message);
  } finally {
    cleanup(root);
  }
});

test("compiles and executes a Fish program importing a pure-TS npm package natively with zero JS engine bundling", () => {
  let root = "";
  try {
    root = mkdtempSync(join(tmpdir(), "fish-npm-ts-exec-"));
    const pkgDir = join(root, "node_modules/vec-math");
    write(
      join(pkgDir, "package.json"),
      JSON.stringify({
        name: "vec-math",
        version: "1.0.0",
        main: "./dist/index.js",
        types: "./dist/index.d.ts",
      }),
    );
    // Intentionally provide a dist/index.js with a different return value so we prove
    // execution came from native TS compilation rather than the JS bundle.
    write(join(pkgDir, "dist/index.js"), "exports.dot = () => -999;\n");
    write(
      join(pkgDir, "dist/index.d.ts"),
      "export declare function dot(ax: number, ay: number, bx: number, by: number): number;\n",
    );
    write(
      join(pkgDir, "src/helper.ts"),
      `export function mul(a: number, b: number): number {
  return a * b;
}
`,
    );
    write(
      join(pkgDir, "src/index.ts"),
      `import { mul } from "./helper";

export function dot(ax: number, ay: number, bx: number, by: number): number {
  return mul(ax, bx) + mul(ay, by);
}
`,
    );

    const program = join(root, "main.fsh");
    const src = `import { dot } from "vec-math";

function main(): void {
  const result = dot(3.0, 4.0, 5.0, 6.0);
  console.log(\`dot=\${result}\`);
}
`;
    write(program, src);

    // 1. Load with scriptedSession: probes vec-math, records mode = "native" in fish.lock,
    //    and loads it as a native Fish module with zero JS-engine packages.
    let cx = newCompilation(scriptedSession());
    const loaded = load(cx, program, src);
    assert(
      loaded.packages.length === 0,
      `expected zero JS-engine packages for native TS npm package, got ${loaded.packages.length}`,
    );
    assert(existsSync(join(root, "fish.lock")), "fish.lock was written");
    const lockText = read(join(root, "fish.lock"));
    assert(lockText.includes('name = "vec-math"'), "fish.lock records vec-math");
    assert(lockText.includes('mode = "native"'), "fish.lock records mode = native");
    assert(
      lockText.includes('source_entry = "src/index.ts"'),
      "fish.lock records source_entry",
    );

    // 2. Compile to a native binary and execute it under FISH_LEAKS=1.
    const outBin = join(root, "app");
    let warnings: string[] = [];
    try {
      for (const w of build(cachedSession(), program, outBin))
        warnings.push(formatError(w, program, src, "warning"));
    } catch (e) {
      if (e instanceof CompileError)
        assert(false, formatError(e, program, src));
      else assert(false, e.message);
    }
    same(warnings.join("\n"), "", "native TS npm build has zero warnings");

    const ran = spawnSync("env", ["FISH_LEAKS=1", outBin]);
    same(decode(ran.stderr), "", "native binary stderr is empty");
    assert(
      ran.status === 0,
      `native binary exited with status ${ran.status ?? -1}`,
    );
    same(decode(ran.stdout), "dot=39\n", "native TS npm package executed natively");

    // 3. A locked build reuses the recorded fish.lock entry without needing the probe hook.
    let lockedSession = scriptedSession();
    lockedSession.locking = { locked: true, offline: true };
    lockedSession.npmNativeProbe = undefined;
    let lockedCx = newCompilation(lockedSession);
    const loadedLocked = load(lockedCx, program, src);
    assert(
      loadedLocked.packages.length === 0,
      "locked build uses fish.lock mode = native without re-probing",
    );
  } catch (e) {
    assert(false, e.message);
  } finally {
    cleanup(root);
  }
});

test("falls back automatically to mode = js when an npm package uses unsupported dynamic TS/JS constructs", () => {
  let root = "";
  try {
    root = mkdtempSync(join(tmpdir(), "fish-npm-ts-fallback-"));
    const pkgDir = join(root, "node_modules/dynamic-box");
    write(
      join(pkgDir, "package.json"),
      JSON.stringify({
        name: "dynamic-box",
        version: "0.9.0",
        main: "./dist/index.js",
        types: "./dist/index.d.ts",
      }),
    );
    write(
      join(pkgDir, "dist/index.js"),
      "exports.wrap = function(x) { return String(x); };\n",
    );
    write(
      join(pkgDir, "dist/index.d.ts"),
      "export declare function wrap(x: string): string;\n",
    );
    // Unsupported `any` type in native Fish fails `fishc check`.
    write(
      join(pkgDir, "src/index.ts"),
      `export function wrap(x: any): string {
  return String(x);
}
`,
    );

    const program = join(root, "main.fsh");
    const src = `import { wrap } from "dynamic-box";

function main(): void {
  console.log(wrap("hello"));
}
`;
    write(program, src);

    // 1. Direct probe reports mode = "js" with diagnostic error.
    const resolved = resolveAndRecordNpmNative(root, program, "dynamic-box");
    assert(resolved !== undefined, "discovered dynamic-box TS source");
    assert(resolved!.probed, "probed uncached dynamic-box");
    same(resolved!.record.mode, "js", "unsupported TS package falls back to mode = js");

    // 2. Second lookup hits fish.lock cache without re-probing.
    const cached = resolveAndRecordNpmNative(root, program, "dynamic-box");
    assert(cached !== undefined, "cached lookup succeeded");
    assert(!cached!.probed, "cached mode = js does not re-probe");
    same(cached!.record.mode, "js", "cached mode stays js");

    // 3. Loading the Fish program cleanly falls back to the JS engine package bundle.
    let cx = newCompilation(scriptedSession());
    const loaded = load(cx, program, src);
    assert(
      loaded.packages.length === 1,
      `expected 1 JS-engine fallback package, got ${loaded.packages.length}`,
    );
    same(
      loaded.packages[0]!.specifier,
      "dynamic-box",
      "JS-engine fallback recorded dynamic-box specifier",
    );
  } catch (e) {
    assert(false, e.message);
  } finally {
    cleanup(root);
  }
});

test("rejects crafted fish.lock source_entry path traversal outside package directory", () => {
  let root = "";
  try {
    root = mkdtempSync(join(tmpdir(), "fish-npm-ts-traversal-"));
    const appDir = join(root, "app");
    const pkgDir = join(appDir, "node_modules/safe-pkg");
    write(
      join(root, "outside.mts"),
      "export function secret(): i64 { return 999; }\n",
    );
    write(
      join(pkgDir, "package.json"),
      JSON.stringify({
        name: "safe-pkg",
        version: "1.0.0",
        main: "./dist/index.js",
        types: "./dist/index.d.ts",
      }),
    );
    write(join(pkgDir, "dist/index.js"), "exports.secret = () => 1;\n");
    write(
      join(pkgDir, "dist/index.d.ts"),
      "export declare function secret(): number;\n",
    );
    write(
      join(pkgDir, "src/index.ts"),
      "export function secret(): number { return 1; }\n",
    );

    // Direct insideTsFile check rejects traversal and absolute paths.
    assert(
      insideTsFile(pkgDir, "../../../outside.mts") === undefined,
      "insideTsFile rejects relative traversal",
    );
    assert(
      insideTsFile(pkgDir, join(root, "outside.mts")) === undefined,
      "insideTsFile rejects absolute path",
    );

    // Crafted fish.lock with valid digest but escaping source_entry must NOT load outside.mts.
    const digest = npmSourceDigest(pkgDir);
    writeNpmNativeLock(appDir, {
      name: "safe-pkg",
      version: "1.0.0",
      mode: "native",
      sourceEntry: "../../../outside.mts",
      sourceDigest: digest,
    });

    const program = join(appDir, "main.fsh");
    const src = `import { secret } from "safe-pkg";
function main(): void {
  console.log(secret());
}
`;
    write(program, src);

    let cx = newCompilation(scriptedSession());
    const loaded = load(cx, program, src);
    assert(
      loaded.packages.length === 1,
      "crafted fish.lock source_entry is rejected and falls back to JS engine",
    );
    for (const m of loaded.modules) {
      assert(
        !m.path.endsWith("outside.mts"),
        "outside.mts was never loaded as a module",
      );
    }
  } catch (e) {
    assert(false, e.message);
  } finally {
    cleanup(root);
  }
});

test("rejects relative imports escaping a native npm package root", () => {
  let root = "";
  try {
    root = mkdtempSync(join(tmpdir(), "fish-npm-ts-escape-"));
    const appDir = join(root, "app");
    const pkgDir = join(appDir, "node_modules/escape-pkg");
    write(
      join(root, "outside.fsh"),
      "export function leak(): i64 { return 42; }\n",
    );
    write(
      join(pkgDir, "package.json"),
      JSON.stringify({
        name: "escape-pkg",
        version: "1.0.0",
        main: "./dist/index.js",
        types: "./dist/index.d.ts",
      }),
    );
    write(join(pkgDir, "dist/index.js"), "exports.run = () => 0;\n");
    write(
      join(pkgDir, "dist/index.d.ts"),
      "export declare function run(): number;\n",
    );
    write(
      join(pkgDir, "src/index.ts"),
      `import { leak } from "../../../../outside.fsh";
export function run(): i64 { return leak(); }
`,
    );

    // Probing must fail because the relative import escapes pkgDir.
    const probe = probeNpmTsNative(join(pkgDir, "src/index.ts"), pkgDir);
    assert(!probe.ok, "probe rejects package importing outside its root");

    // Even if fish.lock forces mode = "native", load() must throw CompileError on escape.
    const digest = npmSourceDigest(pkgDir);
    writeNpmNativeLock(appDir, {
      name: "escape-pkg",
      version: "1.0.0",
      mode: "native",
      sourceEntry: "src/index.ts",
      sourceDigest: digest,
    });
    const program = join(appDir, "main.fsh");
    const src = `import { run } from "escape-pkg";
function main(): void {
  console.log(run());
}
`;
    write(program, src);

    let escapedRejected = false;
    try {
      let cx = newCompilation(scriptedSession());
      load(cx, program, src);
    } catch (e) {
      if (e instanceof CompileError) escapedRejected = true;
      else assert(false, `expected CompileError, got: ${e.message}`);
    }
    assert(
      escapedRejected,
      "native npm package relative import escaping package root is rejected with CompileError",
    );
  } catch (e) {
    assert(false, e.message);
  } finally {
    cleanup(root);
  }
});

test("locked mode never calls npmNativeProbe on missing or stale fish.lock entries", () => {
  let root = "";
  try {
    root = mkdtempSync(join(tmpdir(), "fish-npm-ts-locked-"));
    const pkgDir = join(root, "node_modules/locked-pkg");
    write(
      join(pkgDir, "package.json"),
      JSON.stringify({
        name: "locked-pkg",
        version: "1.0.0",
        main: "./dist/index.js",
        types: "./dist/index.d.ts",
      }),
    );
    write(join(pkgDir, "dist/index.js"), "exports.inc = (n) => n + 1;\n");
    write(
      join(pkgDir, "dist/index.d.ts"),
      "export declare function inc(n: number): number;\n",
    );
    write(
      join(pkgDir, "src/index.ts"),
      "export function inc(n: number): number { return n + 1; }\n",
    );

    const program = join(root, "main.fsh");
    const src = `import { inc } from "locked-pkg";
function main(): void {
  console.log(inc(1));
}
`;
    write(program, src);

    // 1. Missing fish.lock entry under --locked: probe hook must NOT be called.
    let s1 = scriptedSession();
    s1.locking = { locked: true, offline: true };
    s1.npmNativeProbe = (_entry: string, _dir: string) => {
      assert(false, "locked mode with missing entry must not call npmNativeProbe");
      return { ok: true };
    };
    let cx1 = newCompilation(s1);
    const loaded1 = load(cx1, program, src);
    assert(
      loaded1.packages.length === 1,
      "locked mode with missing entry fell back to JS engine",
    );
    assert(
      !existsSync(join(root, "fish.lock")),
      "locked mode did not create fish.lock",
    );

    // resolveAndRecordNpmNative with locked = true also returns undefined without writing.
    assert(
      resolveAndRecordNpmNative(root, program, "locked-pkg", true) === undefined,
      "resolveAndRecordNpmNative(locked=true) returns undefined on missing entry",
    );

    // 2. Stale fish.lock entry under --locked: probe hook must NOT be called.
    writeNpmNativeLock(root, {
      name: "locked-pkg",
      version: "1.0.0",
      mode: "native",
      sourceEntry: "src/index.ts",
      sourceDigest: "sha256:deadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef",
    });
    let s2 = scriptedSession();
    s2.locking = { locked: true, offline: true };
    s2.npmNativeProbe = (_entry: string, _dir: string) => {
      assert(false, "locked mode with stale entry must not call npmNativeProbe");
      return { ok: true };
    };
    let cx2 = newCompilation(s2);
    const loaded2 = load(cx2, program, src);
    assert(
      loaded2.packages.length === 1,
      "locked mode with stale entry fell back to JS engine",
    );
  } catch (e) {
    assert(false, e.message);
  } finally {
    cleanup(root);
  }
});

test("splitNpmSpecifier rejects invalid scoped names and traversal segments", () => {
  assert(
    splitNpmSpecifier("@scope/..") === undefined,
    "rejects @scope/..",
  );
  assert(
    splitNpmSpecifier("@scope/.") === undefined,
    "rejects @scope/.",
  );
  assert(
    splitNpmSpecifier("@../pkg") === undefined,
    "rejects @../pkg",
  );
  assert(
    splitNpmSpecifier("pkg/../escape") === undefined,
    "rejects subpath traversal",
  );
  assert(
    splitNpmSpecifier("@acme/pkg/./sub") === undefined,
    "rejects dot subpath segment",
  );
  const ok = splitNpmSpecifier("@acme/pkg/sub/mod");
  assert(ok !== undefined, "accepts valid scoped package with subpath");
  same(ok!.name, "@acme/pkg", "valid scoped package name");
  same(ok!.sub, "sub/mod", "valid subpath");
});

test("writeNpmNativeLock refuses to overwrite a corrupted fish.lock", () => {
  let root = "";
  try {
    root = mkdtempSync(join(tmpdir(), "fish-npm-ts-corrupt-"));
    const corrupt = "version = 1\n[[npm]\nname = \"broken\n";
    write(join(root, "fish.lock"), corrupt);

    let threw = false;
    try {
      writeNpmNativeLock(root, {
        name: "pure-math",
        version: "1.0.0",
        mode: "native",
        sourceEntry: "src/index.ts",
        sourceDigest: "sha256:0000000000000000000000000000000000000000000000000000000000000000",
      });
    } catch (_e) {
      threw = true;
    }
    assert(threw, "writeNpmNativeLock throws on corrupted fish.lock");
    same(
      read(join(root, "fish.lock")),
      corrupt,
      "corrupted fish.lock is preserved unmodified on disk",
    );
  } catch (e) {
    assert(false, e.message);
  } finally {
    cleanup(root);
  }
});
