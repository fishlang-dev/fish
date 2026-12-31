// `fishc vendor`: copying Fish, npm and Rust dependencies from local caches into a vendor
// directory, verifying SHA-256 checksums against `fish.lock`, checking sync with `--check`,
// reading from `vendor/` offline when caches are empty, and rejecting path traversal and symlinks.
import { createHash } from "std:crypto";
import {
  existsSync,
  lstatSync,
  mkdirSync,
  readFileSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from "std:fs";
import { dirname, join } from "std:path";
import { commandNamed, flagsOf, usageOf } from "../../src/commands.fsh";
import { resolvePackages } from "../../src/dependencies.fsh";
import { resolveJs } from "../../src/noderesolve.fsh";
import type { Locking } from "../../src/program.fsh";
import { manifestWithVendored } from "../../src/rustshim.fsh";
import { findTypings } from "../../src/typings.fsh";
import {
  checkVendored,
  checksumOf,
  readLockedDeps,
  vendorDependencies,
  vendoredFishDir,
  vendoredRustMap,
} from "../../src/vendor.fsh";
import { removed, same, scratch } from "./support.fsh";

function write(path: string, contents: string): void {
  try {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function sumOf(dir: string): string {
  try {
    return checksumOf(dir);
  } catch (e) {
    assert(false, `can't hash ${dir}: ${e.message}`);
    return "";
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

function sha256Hex(s: string): string {
  return createHash("sha256").update(s).digest("hex");
}

type EnvVar = { key: string; value: string | undefined };

function withEnv(vars: Ref<EnvVar[]>, fn: () => void): void {
  let saved: EnvVar[] = [];
  for (const e of vars) saved.push({ key: e.key, value: process.env[e.key] });
  for (const e of vars) {
    if (e.value === undefined) delete process.env[e.key];
    else process.env[e.key] = e.value!;
  }
  try {
    fn();
  } finally {
    for (const e of saved) {
      if (e.value === undefined) delete process.env[e.key];
      else process.env[e.key] = e.value!;
    }
  }
}

test("vendor command is registered with --dir and --check flags", () => {
  const cmd = commandNamed("vendor");
  assert(cmd !== undefined, "vendor command exists in COMMANDS");
  assert(
    usageOf("vendor").includes("fishc vendor [--dir <path>] [--check]"),
    "usage mentions --dir and --check",
  );
  const flags = flagsOf("vendor");
  assert(flags.includes("--dir"), "flagsOf includes --dir");
  assert(flags.includes("--check"), "flagsOf includes --check");
});

test("fishc vendor copies Fish, npm and Rust dependencies from caches and verifies checksums", () => {
  const root = scratch("fish-vendor-all-");
  const cache = join(root, "cache");
  const cargoHome = join(root, "cargo");
  const app = join(root, "app");
  const regUrl = "https://registry.example.test/index";
  const gitUrl = "https://git.example.test/acme/gitlib.git";
  const gitCommit = "0123456789abcdef0123456789abcdef01234567";

  // 1. Cached Fish registry package `mathlib` 1.2.0
  const regSlug = sha256Hex(regUrl).slice(0, 12);
  const archiveSha = "a".repeat(64);
  const cachedRegDir = join(
    cache,
    "registry",
    regSlug,
    "mathlib",
    "1.2.0",
    archiveSha,
  );
  write(
    join(cachedRegDir, "fish.toml"),
    `[package]\nname = "mathlib"\nversion = "1.2.0"\n`,
  );
  write(
    join(cachedRegDir, "src/lib.fsh"),
    `export function add(a: i64, b: i64): i64 { return a + b; }\n`,
  );
  const regSum = sumOf(cachedRegDir);
  write(`${cachedRegDir}.files`, `${regSum}\n`);

  // 2. Cached Fish git package `gitlib`
  const gitSlug = `${gitUrl
    .replace(/^[a-z+]+:\/\//, "")
    .replace(/[^A-Za-z0-9._-]+/g, "-")
    .slice(-60)}-${sha256Hex(gitUrl).slice(0, 12)}`;
  const cachedGitDir = join(cache, "git", gitSlug, gitCommit.slice(0, 12));
  write(
    join(cachedGitDir, "fish.toml"),
    `[package]\nname = "gitlib"\nversion = "0.1.0"\n`,
  );
  write(
    join(cachedGitDir, "src/lib.fsh"),
    `export function tag(): string { return "from-git"; }\n`,
  );
  write(`${cachedGitDir}.commit`, `${gitCommit}\n`);
  const gitSum = sumOf(cachedGitDir);

  // 3. Installed npm packages: unscoped `tiny` and scoped `@acme/util`
  const npmTiny = join(app, "node_modules", "tiny");
  write(
    join(npmTiny, "package.json"),
    `{"name":"tiny","version":"1.0.0","main":"index.js","types":"index.d.ts"}\n`,
  );
  write(join(npmTiny, "index.js"), `exports.hi = () => "hi";\n`);
  write(join(npmTiny, "index.d.ts"), `export declare function hi(): string;\n`);
  const tinySum = sumOf(npmTiny);

  const npmScoped = join(app, "node_modules", "@acme", "util");
  write(
    join(npmScoped, "package.json"),
    `{"name":"@acme/util","version":"2.1.0","main":"index.js","types":"index.d.ts"}\n`,
  );
  write(join(npmScoped, "index.js"), `exports.ok = true;\n`);
  write(join(npmScoped, "index.d.ts"), `export declare const ok: boolean;\n`);
  const scopedSum = sumOf(npmScoped);

  // 4. Cached Rust crate `fastcalc` 0.3.0 in CARGO_HOME
  const cachedCrate = join(
    cargoHome,
    "registry",
    "src",
    "index.crates.io-test",
    "fastcalc-0.3.0",
  );
  write(
    join(cachedCrate, "Cargo.toml"),
    `[package]\nname = "fastcalc"\nversion = "0.3.0"\nedition = "2021"\n`,
  );
  write(
    join(cachedCrate, "src/lib.rs"),
    `pub fn double(x: i64) -> i64 { x * 2 }\n`,
  );
  const crateSum = sumOf(cachedCrate);

  // App manifest + lockfile
  write(
    join(app, "fish.toml"),
    `[package]\nname = "app"\nversion = "0.1.0"\n\n[registry]\nurl = "${regUrl}"\n\n[dependencies]\nmathlib = "^1.0.0"\ngitlib = { git = "${gitUrl}", rev = "${gitCommit.slice(0, 12)}" }\n\n[rust-dependencies]\nfastcalc = "0.3.0"\n`,
  );
  write(
    join(app, "src/main.fsh"),
    `import { add } from "mathlib";\nimport { tag } from "gitlib";\nfunction main() { console.log(add(1, 2), tag()); }\n`,
  );
  write(
    join(app, "fish.lock"),
    `# Written by fishc build; it records exactly which packages a build used.
version = 1

[[package]]
name = "gitlib"
source = "git+${gitUrl}#${gitCommit}"
checksum = "sha256:${gitSum}"

[[package]]
name = "mathlib"
version = "1.2.0"
source = "registry+${regUrl}"
checksum = "sha256:${regSum}"

[[npm]]
name = "tiny"
version = "1.0.0"
source = "npm+https://registry.npmjs.org/tiny/-/tiny-1.0.0.tgz"
checksum = "sha256:${tinySum}"

[[npm]]
name = "@acme/util"
version = "2.1.0"
source = "npm+https://registry.npmjs.org/@acme/util/-/util-2.1.0.tgz"
checksum = "sha256:${scopedSum}"

[[rust]]
name = "fastcalc"
version = "0.3.0"
source = "registry+https://github.com/rust-lang/crates.io-index"
checksum = "sha256:${crateSum}"
`,
  );

  withEnv(
    [
      { key: "FISH_CACHE_DIR", value: cache },
      { key: "CARGO_HOME", value: cargoHome },
      { key: "FISH_VENDOR_DIR", value: undefined },
    ],
    () => {
      try {
        const result = vendorDependencies(app);
        assert(
          result.entries.length === 5,
          `vendored all 5 dependencies, got ${result.entries.length}`,
        );
        assert(
          existsSync(join(app, "vendor", "vendor.toml")),
          "vendor.toml written",
        );
        assert(
          existsSync(
            join(app, "vendor", "fish", "mathlib-1.2.0", "src", "lib.fsh"),
          ),
          "Fish registry package vendored",
        );
        assert(
          existsSync(join(app, "vendor", "fish", "gitlib", "src", "lib.fsh")),
          "Fish git package vendored",
        );
        assert(
          existsSync(join(app, "vendor", "npm", "tiny", "index.js")),
          "unscoped npm package vendored",
        );
        assert(
          existsSync(join(app, "vendor", "npm", "@acme", "util", "index.js")),
          "scoped npm package vendored",
        );
        assert(
          existsSync(
            join(app, "vendor", "rust", "fastcalc-0.3.0", "src", "lib.rs"),
          ),
          "Rust crate vendored",
        );

        // `--check` passes when everything matches.
        const okCheck = checkVendored(app);
        assert(
          okCheck.ok,
          `expected checkVendored to pass: ${okCheck.problems.join("; ")}`,
        );
        assert(
          okCheck.checked === 5,
          `checked all 5 dependencies, got ${okCheck.checked}`,
        );
        assert(okCheck.problems.length === 0, "no problems");

        // Offline resolution: delete ALL caches and node_modules, then resolve purely from vendor/.
        rmSync(cache, { recursive: true, force: true });
        rmSync(cargoHome, { recursive: true, force: true });
        rmSync(join(app, "node_modules"), { recursive: true, force: true });

        const emptyCache = join(root, "empty-cache");
        const emptyCargo = join(root, "empty-cargo");
        withEnv(
          [
            { key: "FISH_CACHE_DIR", value: emptyCache },
            { key: "CARGO_HOME", value: emptyCargo },
          ],
          () => {
            try {
              // 1. Fish registry + git packages resolve offline from vendor/
              const offlineLock: Locking = { locked: true, offline: true };
              const pkgs = resolvePackages(
                join(app, "src/main.fsh"),
                offlineLock,
              );
              assert(
                pkgs !== undefined,
                "resolvePackages succeeded offline from vendor/",
              );
              const names = pkgs!.map((p) => p.manifest.name);
              assert(
                names.includes("mathlib"),
                "resolved vendored registry package",
              );
              assert(names.includes("gitlib"), "resolved vendored git package");
              const mathPkg = pkgs!.find((p) => p.manifest.name === "mathlib")!;
              assert(
                mathPkg.dir.includes(join("vendor", "fish", "mathlib-1.2.0")),
                `mathlib dir comes from vendor/: ${mathPkg.dir}`,
              );
              const gitPkg = pkgs!.find((p) => p.manifest.name === "gitlib")!;
              assert(
                gitPkg.dir.includes(join("vendor", "fish", "gitlib")),
                `gitlib dir comes from vendor/: ${gitPkg.dir}`,
              );

              // 2. npm packages resolve via resolveJs & findTypings from vendor/npm/
              const jsTiny = resolveJs(
                join(app, "src/main.fsh"),
                "tiny",
                false,
              );
              assert(jsTiny.kind === "file", "resolveJs found vendored tiny");
              if (jsTiny.kind === "file") {
                assert(
                  jsTiny.file.includes(join("vendor", "npm", "tiny")),
                  `tiny resolved from vendor/npm: ${jsTiny.file}`,
                );
              }
              const jsScoped = resolveJs(
                join(app, "src/main.fsh"),
                "@acme/util",
                false,
              );
              assert(
                jsScoped.kind === "file",
                "resolveJs found vendored @acme/util",
              );
              const typingsTiny = findTypings(
                join(app, "src/main.fsh"),
                "tiny",
              );
              assert(
                "file" in typingsTiny,
                "findTypings found vendored tiny",
              );

              // 3. Rust crates resolve from vendor/rust/ and rewrite Cargo.toml to local paths
              const rustMap = vendoredRustMap(app);
              assert(rustMap !== undefined, "vendoredRustMap found fastcalc");
              assert(
                rustMap!
                  .get("fastcalc")!
                  .includes(join("vendor", "rust", "fastcalc-0.3.0")),
                "fastcalc points to vendor/rust/fastcalc-0.3.0",
              );
              const cargoToml = manifestWithVendored(
                [
                  {
                    dir: app,
                    dependency: {
                      name: "fastcalc",
                      version: "0.3.0",
                      start: 0,
                      end: 1,
                    },
                  },
                ],
                rustMap,
              );
              assert(
                cargoToml.includes(
                  `path = ${JSON.stringify(rustMap!.get("fastcalc")!)}`,
                ),
                "rust shim Cargo.toml uses vendored crate path",
              );
              assert(
                !cargoToml.includes(`version = "0.3.0"`),
                "rust shim Cargo.toml drops crates.io version when vendored",
              );
            } catch (e) {
              assert(
                false,
                `offline vendor resolution failed: ${(e as { message: string }).message}`,
              );
            }
          },
        );
      } catch (e) {
        assert(
          false,
          `vendorDependencies failed: ${(e as { message: string }).message}`,
        );
      }
    },
  );

  removed(root);
});

test("checksum tampering is caught by vendorDependencies, checkVendored, and offline resolution", () => {
  const root = scratch("fish-vendor-tamper-");
  const cache = join(root, "cache");
  const cargoHome = join(root, "cargo");
  const app = join(root, "app");
  const regUrl = "https://registry.example.test/index";
  const regSlug = sha256Hex(regUrl).slice(0, 12);
  const archiveSha = "b".repeat(64);
  const cachedRegDir = join(
    cache,
    "registry",
    regSlug,
    "mylib",
    "0.1.0",
    archiveSha,
  );
  write(
    join(cachedRegDir, "fish.toml"),
    `[package]\nname = "mylib"\nversion = "0.1.0"\n`,
  );
  write(join(cachedRegDir, "src/lib.fsh"), `export const X: i64 = 1;\n`);
  const regSum = sumOf(cachedRegDir);

  const npmPkg = join(app, "node_modules", "leftpad");
  write(
    join(npmPkg, "package.json"),
    `{"name":"leftpad","version":"1.0.0","main":"index.js","types":"index.d.ts"}\n`,
  );
  write(join(npmPkg, "index.js"), `exports.pad = (s) => s;\n`);
  write(
    join(npmPkg, "index.d.ts"),
    `export declare function pad(s: string): string;\n`,
  );
  const npmSum = sumOf(npmPkg);

  const cachedCrate = join(
    cargoHome,
    "registry",
    "src",
    "idx",
    "mycrate-0.2.0",
  );
  write(
    join(cachedCrate, "Cargo.toml"),
    `[package]\nname = "mycrate"\nversion = "0.2.0"\n`,
  );
  write(join(cachedCrate, "src/lib.rs"), `pub fn v() -> i64 { 1 }\n`);
  const crateSum = sumOf(cachedCrate);

  write(
    join(app, "fish.toml"),
    `[package]\nname = "app"\nversion = "0.1.0"\n\n[registry]\nurl = "${regUrl}"\n\n[dependencies]\nmylib = "0.1.0"\n`,
  );
  write(
    join(app, "src/main.fsh"),
    `import { X } from "mylib";\nfunction main() { console.log(X); }\n`,
  );
  write(
    join(app, "fish.lock"),
    `version = 1

[[package]]
name = "mylib"
version = "0.1.0"
source = "registry+${regUrl}"
checksum = "sha256:${regSum}"

[[npm]]
name = "leftpad"
version = "1.0.0"
checksum = "sha256:${npmSum}"

[[rust]]
name = "mycrate"
version = "0.2.0"
checksum = "sha256:${crateSum}"
`,
  );

  withEnv(
    [
      { key: "FISH_CACHE_DIR", value: cache },
      { key: "CARGO_HOME", value: cargoHome },
      { key: "FISH_VENDOR_DIR", value: undefined },
    ],
    () => {
      try {
        vendorDependencies(app);

        // Tamper with vendored Fish file
        const fishFile = join(
          app,
          "vendor",
          "fish",
          "mylib-0.1.0",
          "src",
          "lib.fsh",
        );
        const origFish = readText(fishFile);
        write(fishFile, `export const X: i64 = 999;\n`);

        const checkFish = checkVendored(app);
        assert(!checkFish.ok, "checkVendored fails on tampered Fish file");
        assert(
          checkFish.problems.some(
            (p) => p.includes("checksum mismatch") && p.includes("mylib"),
          ),
          `expected checksum mismatch for mylib, got: ${checkFish.problems.join("; ")}`,
        );
        // Confirm --check did NOT modify the tampered file
        same(
          readText(fishFile),
          `export const X: i64 = 999;\n`,
          "checkVendored is read-only",
        );

        // Offline build refuses tampered vendored Fish package
        let fishErr = "";
        const offlineLock: Locking = { locked: true, offline: true };
        try {
          resolvePackages(join(app, "src/main.fsh"), offlineLock);
        } catch (e) {
          fishErr = (e as { message: string }).message;
        }
        assert(
          fishErr.includes("checksum mismatch"),
          `resolvePackages should refuse tampered vendored Fish package, got: ${fishErr}`,
        );
        write(fishFile, origFish);

        // Tamper with vendored npm file
        const npmFile = join(app, "vendor", "npm", "leftpad", "index.js");
        const origNpm = readText(npmFile);
        write(npmFile, `exports.pad = () => "evil";\n`);

        const checkNpm = checkVendored(app);
        assert(!checkNpm.ok, "checkVendored fails on tampered npm file");
        const jsRes = resolveJs(join(app, "src/main.fsh"), "leftpad", false);
        assert(
          jsRes.kind === "missing",
          "resolveJs refuses tampered vendored npm package",
        );
        if (jsRes.kind === "missing") {
          assert(
            jsRes.why.includes("checksum mismatch"),
            `expected checksum mismatch from resolveJs, got: ${jsRes.why}`,
          );
        }
        const typRes = findTypings(join(app, "src/main.fsh"), "leftpad");
        assert(
          "missing" in typRes,
          "findTypings refuses tampered vendored npm package",
        );
        write(npmFile, origNpm);

        // Tamper with vendored Rust file
        const rustFile = join(
          app,
          "vendor",
          "rust",
          "mycrate-0.2.0",
          "src",
          "lib.rs",
        );
        const origRust = readText(rustFile);
        write(rustFile, `pub fn v() -> i64 { 666 }\n`);

        const checkRust = checkVendored(app);
        assert(!checkRust.ok, "checkVendored fails on tampered Rust file");
        let rustErr = "";
        try {
          vendoredRustMap(app);
        } catch (e) {
          rustErr = (e as { message: string }).message;
        }
        assert(
          rustErr.includes("checksum mismatch"),
          `vendoredRustMap should refuse tampered Rust crate, got: ${rustErr}`,
        );
        write(rustFile, origRust);

        // Tamper with cache source and verify vendorDependencies refuses to copy it
        write(join(cachedRegDir, "src/lib.fsh"), `export const X: i64 = 42;\n`);
        let cacheErr = "";
        try {
          vendorDependencies(app, join(root, "vendor2"));
        } catch (e) {
          cacheErr = (e as { message: string }).message;
        }
        assert(
          cacheErr.includes("checksum mismatch"),
          `vendorDependencies should refuse tampered cache source, got: ${cacheErr}`,
        );
      } catch (e) {
        assert(
          false,
          `unexpected error in tamper test: ${(e as { message: string }).message}`,
        );
      }
    },
  );

  removed(root);
});

test("checkVendored detects missing packages, extra stale packages, and custom --dir", () => {
  const root = scratch("fish-vendor-check-");
  const app = join(root, "app");
  const customDir = join(root, "third_party");

  const npmPkg = join(app, "node_modules", "pkg-a");
  write(join(npmPkg, "package.json"), `{"name":"pkg-a","version":"1.0.0"}\n`);
  const sumA = sumOf(npmPkg);

  write(
    join(app, "fish.lock"),
    `version = 1

[[npm]]
name = "pkg-a"
version = "1.0.0"
checksum = "sha256:${sumA}"
`,
  );

  try {
    // Missing vendor directory fails --check
    const missingDir = checkVendored(app, customDir);
    assert(!missingDir.ok, "missing vendor dir fails check");
    assert(
      missingDir.problems[0]!.includes("does not exist"),
      "reports missing vendor dir",
    );

    // Vendor into custom dir
    vendorDependencies(app, customDir);
    assert(checkVendored(app, customDir).ok, "custom vendor dir passes check");

    // Add an extra stale package in vendor/npm/stale-pkg
    write(join(customDir, "npm", "stale-pkg", "package.json"), `{}\n`);
    const extraCheck = checkVendored(app, customDir);
    assert(!extraCheck.ok, "extra package fails --check");
    assert(
      extraCheck.problems.some(
        (p) => p.includes("extra vendored npm") && p.includes("stale-pkg"),
      ),
      `expected extra package problem, got: ${extraCheck.problems.join("; ")}`,
    );

    // Re-running vendorDependencies prunes the stale package
    vendorDependencies(app, customDir);
    assert(
      !existsSync(join(customDir, "npm", "stale-pkg")),
      "vendorDependencies pruned stale package",
    );
    assert(checkVendored(app, customDir).ok, "passes after prune");

    // Delete vendored package -> missing package fails --check
    rmSync(join(customDir, "npm", "pkg-a"), { recursive: true, force: true });
    const missingPkg = checkVendored(app, customDir);
    assert(!missingPkg.ok, "missing vendored package fails --check");
    assert(
      missingPkg.problems.some(
        (p) => p.includes("missing vendored npm") && p.includes("pkg-a"),
      ),
      `expected missing package problem, got: ${missingPkg.problems.join("; ")}`,
    );
  } catch (e) {
    assert(
      false,
      `unexpected error in checkVendored test: ${(e as { message: string }).message}`,
    );
  }

  removed(root);
});

test("path traversal and symlinks are rejected", () => {
  const root = scratch("fish-vendor-sec-");
  const dummySum = "0".repeat(64);

  // 1. Path traversal in Fish package name
  const case1 = join(root, "c1");
  write(
    join(case1, "fish.lock"),
    `version = 1\n\n[[package]]\nname = "../escape"\nversion = "1.0.0"\nsource = "registry+https://example.test"\nchecksum = "sha256:${dummySum}"\n`,
  );
  let err1 = "";
  try {
    readLockedDeps(case1);
  } catch (e) {
    err1 = (e as { message: string }).message;
  }
  assert(
    err1.includes("unsafe Fish package name"),
    `rejects .. in Fish package name: ${err1}`,
  );

  // 2. Path traversal in version
  const case2 = join(root, "c2");
  write(
    join(case2, "fish.lock"),
    `version = 1\n\n[[package]]\nname = "good"\nversion = "../../etc"\nsource = "registry+https://example.test"\nchecksum = "sha256:${dummySum}"\n`,
  );
  let err2 = "";
  try {
    readLockedDeps(case2);
  } catch (e) {
    err2 = (e as { message: string }).message;
  }
  assert(err2.includes("unsafe version"), `rejects .. in version: ${err2}`);

  // 3. Path traversal in scoped npm package name
  const case3 = join(root, "c3");
  write(
    join(case3, "fish.lock"),
    `version = 1\n\n[[npm]]\nname = "@scope/../../escape"\nversion = "1.0.0"\nchecksum = "sha256:${dummySum}"\n`,
  );
  let err3 = "";
  try {
    readLockedDeps(case3);
  } catch (e) {
    err3 = (e as { message: string }).message;
  }
  assert(
    err3.includes("unsafe npm package name"),
    `rejects .. in scoped npm name: ${err3}`,
  );

  // 4. Absolute path in npm package name
  const case4 = join(root, "c4");
  write(
    join(case4, "fish.lock"),
    `version = 1\n\n[[npm]]\nname = "/etc/passwd"\nversion = "1.0.0"\nchecksum = "sha256:${dummySum}"\n`,
  );
  let err4 = "";
  try {
    readLockedDeps(case4);
  } catch (e) {
    err4 = (e as { message: string }).message;
  }
  assert(
    err4.includes("unsafe npm package name"),
    `rejects absolute path in npm name: ${err4}`,
  );

  // 5. Path traversal in Rust crate name
  const case5 = join(root, "c5");
  write(
    join(case5, "fish.lock"),
    `version = 1\n\n[[rust]]\nname = "../badcrate"\nversion = "0.1.0"\nchecksum = "sha256:${dummySum}"\n`,
  );
  let err5 = "";
  try {
    readLockedDeps(case5);
  } catch (e) {
    err5 = (e as { message: string }).message;
  }
  assert(
    err5.includes("unsafe Rust crate name"),
    `rejects .. in Rust crate name: ${err5}`,
  );

  // 6. Symlink inside source package is refused
  const case6 = join(root, "c6");
  const outside = join(root, "secret.txt");
  write(outside, "top-secret\n");
  const npmWithLink = join(case6, "node_modules", "linky");
  write(
    join(npmWithLink, "package.json"),
    `{"name":"linky","version":"1.0.0"}\n`,
  );
  try {
    symlinkSync(outside, join(npmWithLink, "leak.txt"));
  } catch (e) {
    assert(false, `can't create symlink: ${e.message}`);
  }
  const linkSum = sumOf(npmWithLink);
  write(
    join(case6, "fish.lock"),
    `version = 1\n\n[[npm]]\nname = "linky"\nversion = "1.0.0"\nchecksum = "sha256:${linkSum}"\n`,
  );
  let err6 = "";
  try {
    vendorDependencies(case6);
  } catch (e) {
    err6 = (e as { message: string }).message;
  }
  assert(
    err6.includes("symbolic link"),
    `rejects symlink in source dependency: ${err6}`,
  );

  // 7. Missing fish.lock fails clearly
  const case7 = join(root, "c7");
  try {
    mkdirSync(case7, { recursive: true });
  } catch (e) {
    assert(false, `can't mkdir: ${e.message}`);
  }
  let err7 = "";
  try {
    vendorDependencies(case7);
  } catch (e) {
    err7 = (e as { message: string }).message;
  }
  assert(
    err7.includes("there is no fish.lock"),
    `fails clearly when fish.lock is missing: ${err7}`,
  );

  // 8. Crafted git commit traversal (`git+<url>#../../..`) is rejected
  const case8 = join(root, "c8");
  write(
    join(case8, "fish.lock"),
    `version = 1\n\n[[package]]\nname = "gitlib"\nsource = "git+https://git.example.test/acme/gitlib.git#../../../etc"\nchecksum = "sha256:${dummySum}"\n`,
  );
  let err8 = "";
  try {
    readLockedDeps(case8);
  } catch (e) {
    err8 = (e as { message: string }).message;
  }
  assert(
    err8.includes("unsafe git commit"),
    `rejects traversal in git commit: ${err8}`,
  );

  // 9. Intermediate symlink escape (`vendor/fish -> /outside`) is rejected
  const case9 = join(root, "c9");
  const outsideDir = join(root, "outside-target");
  const sentinel = join(outsideDir, "keep.txt");
  write(sentinel, "do-not-touch\n");
  const cache9 = join(root, "cache9");
  const regUrl9 = "https://registry.example.test/index";
  const regSlug9 = sha256Hex(regUrl9).slice(0, 12);
  const cached9 = join(cache9, "registry", regSlug9, "mylib", "1.0.0", "c".repeat(64));
  write(join(cached9, "fish.toml"), `[package]\nname = "mylib"\nversion = "1.0.0"\n`);
  write(join(cached9, "src/lib.fsh"), `export const A: i64 = 1;\n`);
  const sum9 = sumOf(cached9);
  write(
    join(case9, "fish.lock"),
    `version = 1\n\n[[package]]\nname = "mylib"\nversion = "1.0.0"\nsource = "registry+${regUrl9}"\nchecksum = "sha256:${sum9}"\n`,
  );
  const vendor9 = join(case9, "vendor");
  try {
    mkdirSync(vendor9, { recursive: true });
    symlinkSync(outsideDir, join(vendor9, "fish"));
  } catch (e) {
    assert(false, `can't set up intermediate symlink: ${e.message}`);
  }
  withEnv([{ key: "FISH_CACHE_DIR", value: cache9 }], () => {
    let err9 = "";
    try {
      vendorDependencies(case9, vendor9);
    } catch (e) {
      err9 = (e as { message: string }).message;
    }
    assert(
      err9.includes("symbolic link"),
      `vendorDependencies rejects intermediate symlink vendor/fish: ${err9}`,
    );
    assert(
      existsSync(sentinel),
      "outside directory untouched when intermediate symlink rejected",
    );
    try {
      const check9 = checkVendored(case9, vendor9);
      assert(!check9.ok, "checkVendored fails on intermediate symlink vendor/fish");
      assert(
        check9.problems.some((p) => p.includes("symbolic link")),
        `checkVendored reports symbolic link: ${check9.problems.join("; ")}`,
      );
    } catch (e) {
      assert(false, `checkVendored threw unexpectedly: ${(e as { message: string }).message}`);
    }
    let dirErr9 = "";
    try {
      vendoredFishDir(vendor9, "mylib", "1.0.0", sum9);
    } catch (e) {
      dirErr9 = (e as { message: string }).message;
    }
    assert(
      dirErr9.includes("symbolic link"),
      `vendoredFishDir rejects intermediate symlink: ${dirErr9}`,
    );
  });

  // 10. A symlink at `dst` pointing to `src` is replaced with a real directory copy
  const case10 = join(root, "c10");
  const npm10 = join(case10, "node_modules", "realpkg");
  write(join(npm10, "package.json"), `{"name":"realpkg","version":"1.0.0"}\n`);
  write(join(npm10, "index.js"), `exports.x = 1;\n`);
  const sum10 = sumOf(npm10);
  write(
    join(case10, "fish.lock"),
    `version = 1\n\n[[npm]]\nname = "realpkg"\nversion = "1.0.0"\nchecksum = "sha256:${sum10}"\n`,
  );
  const vendor10 = join(case10, "vendor");
  const dst10 = join(vendor10, "npm", "realpkg");
  try {
    mkdirSync(join(vendor10, "npm"), { recursive: true });
    symlinkSync(npm10, dst10);
    assert(lstatSync(dst10).isSymbolicLink(), "precondition: dst is a symlink to src");
    vendorDependencies(case10, vendor10);
    assert(
      !lstatSync(dst10).isSymbolicLink(),
      "vendorDependencies replaced symlink at dst with a real copy",
    );
    assert(
      lstatSync(dst10).isDirectory(),
      "dst is now a real directory",
    );
    const check10 = checkVendored(case10, vendor10);
    assert(
      check10.ok,
      `checkVendored passes after replacing dst symlink: ${check10.problems.join("; ")}`,
    );
  } catch (e) {
    assert(
      false,
      `dst symlink replacement test failed: ${(e as { message: string }).message}`,
    );
  }

  removed(root);
});
