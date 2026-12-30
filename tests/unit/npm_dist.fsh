// `fishc build --npm`: npm package distribution layout, CommonJS/ESM loaders, platform sub-packages,
// and end-to-end loading of a compiled Fish library from Bun with zero Fish toolchain at runtime.
import { spawnSync, which } from "std:child_process";
import {
  cpSync,
  existsSync,
  mkdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { join } from "std:path";
import { addonOf } from "../../src/addon.fsh";
import {
  binaryNameOf,
  cjsLoader,
  esmLoader,
  exportNamesFromDts,
  NPM_PLATFORMS,
  platformDirName,
  platformMatrixManifest,
  platformPackageJson,
  platformPkgName,
  prebuildRelPath,
  rootPackageJson,
  validNpmName,
  writeNpmPackage,
  type NpmPackageMeta,
} from "../../src/npm.fsh";
import { fishc, removed, same, scratch } from "./support.fsh";

const SAMPLE = `export type Point = { x: f64; y: f64 };
export function add(a: i64, b: i64): i64 {
  return a + b;
}
export function mid(p: Point, q: Point): Point {
  return { x: (p.x + q.x) / 2, y: (p.y + q.y) / 2 };
}
export function greet(who: string): string {
  return \`hello \${who}\`;
}
export function bytes(b: u8[]): u8[] {
  return b;
}
export function big(n: bigint): bigint {
  return n;
}
export async function later(n: i64): Promise<Point> {
  return { x: n as f64, y: 0 };
}
`;

test("npm package naming, paths, and validation", () => {
  assert(validNpmName("my-math"), "unscoped name");
  assert(validNpmName("@acme/my-math"), "scoped name");
  assert(validNpmName("@acme/math.v2_0"), "scoped name with dot and underscore");
  assert(!validNpmName(""), "empty name rejected");
  assert(!validNpmName("MyMath"), "uppercase rejected");
  assert(!validNpmName("../escape"), "path traversal rejected");
  assert(!validNpmName("@acme/a/b"), "double slash rejected");
  assert(!validNpmName("has space"), "spaces rejected");

  same(binaryNameOf("my-math"), "my-math", "unscoped binary name");
  same(binaryNameOf("@acme/my-math"), "my-math", "scoped binary name");
  same(
    platformPkgName("@acme/my-math", "darwin", "arm64"),
    "@acme/my-math-darwin-arm64",
    "scoped platform package name",
  );
  same(
    platformDirName("@acme/my-math", "darwin", "arm64"),
    "my-math-darwin-arm64",
    "scoped platform directory name",
  );
  same(
    prebuildRelPath("@acme/my-math", "linux", "x64"),
    "prebuilds/linux-x64/my-math.node",
    "prebuild relative path",
  );
});

test("exportNamesFromDts extracts declared function names in order", () => {
  let dts = "";
  try {
    dts = addonOf(SAMPLE, "./sample.fsh").dts;
  } catch (e) {
    assert(false, `addonOf failed: ${e.message}`);
  }
  const names = exportNamesFromDts(dts);
  same(
    names.join(","),
    "add,mid,greet,bytes,big,later",
    "exported function names",
  );
});

test("rootPackageJson and platformPackageJson emit valid manifests for scoped packages", () => {
  const meta: NpmPackageMeta = {
    name: "@acme/my-math",
    version: "1.2.3",
    description: "Fast math from Fish",
    license: "MIT",
    repository: "https://github.com/acme/my-math",
    platform: "darwin",
    arch: "arm64",
    platformPkg: true,
  };
  const rootJson = rootPackageJson(meta, NPM_PLATFORMS);
  assert(rootJson.includes(`"name": "@acme/my-math"`), "package name");
  assert(rootJson.includes(`"version": "1.2.3"`), "version");
  assert(rootJson.includes(`"description": "Fast math from Fish"`), "description");
  assert(rootJson.includes(`"license": "MIT"`), "license");
  assert(rootJson.includes(`"main": "./index.js"`), "main");
  assert(rootJson.includes(`"module": "./index.mjs"`), "module");
  assert(rootJson.includes(`"types": "./index.d.ts"`), "types");
  assert(rootJson.includes(`"import": "./index.mjs"`), "exports.import");
  assert(rootJson.includes(`"require": "./index.js"`), "exports.require");
  assert(rootJson.includes(`"@acme/my-math-darwin-arm64": "1.2.3"`), "darwin-arm64 optional dep");
  assert(rootJson.includes(`"@acme/my-math-linux-x64": "1.2.3"`), "linux-x64 optional dep");
  assert(rootJson.includes(`"@acme/my-math-win32-x64": "1.2.3"`), "win32-x64 optional dep");

  const platJson = platformPackageJson(meta, NPM_PLATFORMS[0]!);
  assert(platJson.includes(`"name": "@acme/my-math-darwin-arm64"`), "platform pkg name");
  assert(platJson.includes(`"os": ["darwin"]`), "platform os");
  assert(platJson.includes(`"cpu": ["arm64"]`), "platform cpu");
  assert(platJson.includes(`"main": "./my-math.node"`), "platform main");

  const matrix = platformMatrixManifest(meta, NPM_PLATFORMS);
  assert(matrix.includes(`"package": "@acme/my-math"`), "matrix package");
  assert(matrix.includes(`"triple": "aarch64-apple-darwin"`), "matrix triple");
  assert(matrix.includes(`"dir": "my-math-darwin-arm64"`), "matrix dir");
});

test("cjsLoader and esmLoader emit prebuild resolution, fallback, and named exports", () => {
  const cjs = cjsLoader("@acme/my-math", NPM_PLATFORMS);
  assert(cjs.includes(`const PKG_NAME = "@acme/my-math";`), "pkg name constant");
  assert(cjs.includes(`const BINARY_NAME = "my-math.node";`), "binary name constant");
  assert(cjs.includes(`join(__dirname, "prebuilds", key, BINARY_NAME)`), "local prebuild lookup");
  assert(cjs.includes(`return require(optionalPkg);`), "optional package fallback");
  assert(cjs.includes(`Unsupported platform`), "unsupported platform error");

  const esm = esmLoader(["add", "mid", "addon", "require", "createRequire"]);
  assert(
    esm.includes(`import { createRequire as __fishCreateRequire } from "node:module";`),
    "prefixed createRequire import",
  );
  assert(esm.includes(`export const add = __fishAddon.add;`), "named export add");
  assert(esm.includes(`export const mid = __fishAddon.mid;`), "named export mid");
  assert(esm.includes(`export const addon = __fishAddon.addon;`), "collision-free export addon");
  assert(esm.includes(`export const require = __fishAddon.require;`), "collision-free export require");
  assert(
    esm.includes(`export const createRequire = __fishAddon.createRequire;`),
    "collision-free export createRequire",
  );
  assert(esm.includes(`export default __fishAddon;`), "default export");
});

test("writeNpmPackage rejects invalid package names and empty versions", () => {
  const root = scratch("fish-npm-invalid-");
  let badNameErr = "";
  try {
    const badName: NpmPackageMeta = {
      name: "../escape",
      version: "0.1.0",
      platform: "darwin",
      arch: "arm64",
      platformPkg: false,
    };
    writeNpmPackage(root, badName, "", NPM_PLATFORMS);
  } catch (e) {
    badNameErr = e.message;
  }
  assert(badNameErr.includes("invalid npm package name"), `bad name error: ${badNameErr}`);

  let emptyVerErr = "";
  try {
    const emptyVer: NpmPackageMeta = {
      name: "valid-pkg",
      version: "   ",
      platform: "darwin",
      arch: "arm64",
      platformPkg: false,
    };
    writeNpmPackage(root, emptyVer, "", NPM_PLATFORMS);
  } catch (e) {
    emptyVerErr = e.message;
  }
  assert(emptyVerErr.includes("version must not be empty"), `empty version error: ${emptyVerErr}`);
  removed(root);
});

test(
  "generated npm package loads and runs in Bun with CJS, ESM, platform fallback, and .d.ts",
  () => {
    const root = scratch("fish-npm-dist-");
    try {
      verifyEndToEnd(root);
    } catch (e) {
      assert(false, `npm package end-to-end: ${e.message}`);
    }
    removed(root);
  },
  { timeout: 180_000 },
);

/** @throws {Error | IoError} */
function verifyEndToEnd(root: string): void {
  const srcPath = join(root, "math.fsh");
  writeFileSync(srcPath, SAMPLE);

  // Build the real native .node addon and .d.ts via Fish's addon pipeline.
  const built = fishc(root, ["build", "--addon", "math.fsh"]);
  same(`${built.code} ${built.err}`, "0 ", "fishc build --addon");
  const builtNode = join(root, "math.node");
  const builtDts = join(root, "math.d.ts");
  assert(existsSync(builtNode), "math.node built");
  assert(existsSync(builtDts), "math.d.ts built");
  const dts = readFileSync(builtDts, "utf8");

  // Emit the complete npm package layout with per-platform sub-packages.
  const pkgDir = join(root, "pkg");
  const meta: NpmPackageMeta = {
    name: "@fish-test/my-math",
    version: "0.2.0",
    description: "Fish math addon",
    license: "MIT",
    platform: process.platform,
    arch: process.arch,
    platformPkg: true,
  };
  const result = writeNpmPackage(pkgDir, meta, dts, NPM_PLATFORMS, builtNode);

  // Verify every file in the package layout.
  assert(existsSync(result.packageJsonPath), "package.json exists");
  assert(existsSync(result.cjsPath), "index.js exists");
  assert(existsSync(result.esmPath), "index.mjs exists");
  assert(existsSync(result.dtsPath), "index.d.ts exists");
  assert(existsSync(result.addonPath), "prebuild .node exists");
  same(readFileSync(result.dtsPath, "utf8"), dts, "index.d.ts matches addon declarations");

  const hostPlatDir = join(
    pkgDir,
    "platforms",
    platformDirName(meta.name, process.platform, process.arch),
  );
  assert(
    existsSync(join(pkgDir, "platforms", "manifest.json")),
    "platforms/manifest.json exists",
  );
  assert(
    existsSync(join(hostPlatDir, "package.json")),
    "host platform package.json exists",
  );
  assert(
    existsSync(join(hostPlatDir, "my-math.node")),
    "host platform .node binary exists",
  );
  assert(
    result.platformDirs.length === NPM_PLATFORMS.length,
    "all matrix platform sub-packages scaffolded",
  );

  // Find bun or node to verify runtime loading and execution with zero Fish toolchain.
  const runtime = which("bun") ?? which("node");
  assert(runtime !== null, "bun or node must be installed to run runtime verification");

  const script = `
const assert = require("node:assert");
const fs = require("node:fs");
const path = require("node:path");
const { pathToFileURL } = require("node:url");

(async () => {
  const pkgDir = ${JSON.stringify(pkgDir)};

  // 1. Validate package.json and platforms/manifest.json parse cleanly.
  const pkg = JSON.parse(fs.readFileSync(path.join(pkgDir, "package.json"), "utf8"));
  assert.strictEqual(pkg.name, "@fish-test/my-math");
  assert.strictEqual(pkg.version, "0.2.0");
  assert.strictEqual(pkg.main, "./index.js");
  assert.strictEqual(pkg.types, "./index.d.ts");
  assert.ok(pkg.optionalDependencies["@fish-test/my-math-" + process.platform + "-" + process.arch] === "0.2.0");

  const manifest = JSON.parse(fs.readFileSync(path.join(pkgDir, "platforms", "manifest.json"), "utf8"));
  assert.strictEqual(manifest.package, "@fish-test/my-math");
  assert.strictEqual(manifest.targets.length, ${NPM_PLATFORMS.length});

  // 2. Load via CommonJS require() from prebuilds/ and invoke every exported function.
  const cjs = require(pkgDir);
  assert.strictEqual(cjs.add(20, 22), 42);
  assert.deepStrictEqual(cjs.mid({ x: 0, y: 0 }, { x: 10, y: 20 }), { x: 5, y: 10 });
  assert.strictEqual(cjs.greet("world"), "hello world");
  assert.deepStrictEqual(Array.from(cjs.bytes(new Uint8Array([1, 2, 3]))), [1, 2, 3]);
  assert.strictEqual(cjs.big(9007199254740993n), 9007199254740993n);
  assert.deepStrictEqual(await cjs.later(7), { x: 7, y: 0 });

  // 3. Load via ESM import() and verify both named and default exports.
  const esm = await import(pathToFileURL(path.join(pkgDir, "index.mjs")).href);
  assert.strictEqual(esm.add(100, 23), 123);
  assert.strictEqual(esm.greet("esm"), "hello esm");
  assert.strictEqual(esm.default.add(5, 6), 11);

  console.log("OK");
})().catch((e) => {
  console.error(e);
  process.exit(1);
});
`;
  const run = spawnSync(runtime!, ["-e", script], { cwd: root });
  const dec = new TextDecoder();
  const out = dec.decode(run.stdout).trim();
  const err = dec.decode(run.stderr).trim();
  assert(
    run.status === 0 && out === "OK",
    `runtime load failed (${run.status ?? -1}): out=${out} err=${err}`,
  );

  // Verify optional platform package fallback when local prebuilds/ is absent.
  const fallbackDir = join(root, "fallback-pkg");
  cpSync(pkgDir, fallbackDir, { recursive: true });
  rmSync(join(fallbackDir, "prebuilds"), { recursive: true, force: true });
  const optPkgDir = join(
    fallbackDir,
    "node_modules",
    "@fish-test",
    `my-math-${process.platform}-${process.arch}`,
  );
  mkdirSync(optPkgDir, { recursive: true });
  cpSync(hostPlatDir, optPkgDir, { recursive: true });

  const fallbackScript = `
const assert = require("node:assert");
const mod = require(${JSON.stringify(fallbackDir)});
assert.strictEqual(mod.add(3, 4), 7);
console.log("FALLBACK_OK");
`;
  const runFallback = spawnSync(runtime!, ["-e", fallbackScript], { cwd: root });
  const fbOut = dec.decode(runFallback.stdout).trim();
  const fbErr = dec.decode(runFallback.stderr).trim();
  assert(
    runFallback.status === 0 && fbOut === "FALLBACK_OK",
    `optional package fallback failed (${runFallback.status ?? -1}): out=${fbOut} err=${fbErr}`,
  );

  // Verify unsupported platform produces a clear error message.
  const unsupportedScript = `
Object.defineProperty(process, "platform", { value: "freebsd" });
Object.defineProperty(process, "arch", { value: "x64" });
try {
  require(${JSON.stringify(pkgDir)});
  console.error("expected error");
  process.exit(1);
} catch (e) {
  if (!String(e.message).includes('Unsupported platform "freebsd-x64"')) {
    console.error("unexpected message:", e.message);
    process.exit(1);
  }
  console.log("UNSUPPORTED_OK");
}
`;
  const runUnsupported = spawnSync(runtime!, ["-e", unsupportedScript], {
    cwd: root,
  });
  const unOut = dec.decode(runUnsupported.stdout).trim();
  const unErr = dec.decode(runUnsupported.stderr).trim();
  assert(
    runUnsupported.status === 0 && unOut === "UNSUPPORTED_OK",
    `unsupported platform check failed (${runUnsupported.status ?? -1}): out=${unOut} err=${unErr}`,
  );
}
