// Tests for `fishc audit --fix` and `--dry-run`: nearest safe version selection, dry-run
// preservation, out-of-range Fish packages, vulnerable npm packages, and clean no-op audits.
import { spawnSync } from "std:child_process";
import { createHash } from "std:crypto";
import { existsSync, mkdirSync, writeFileSync } from "std:fs";
import { dirname, join } from "std:path";
import {
  auditLock,
  formatUnfixedNpm,
  runAuditFix,
  type Audit,
} from "../../src/advisories.fsh";
import { helpOf } from "../../src/commands.fsh";
import { resolvePackages } from "../../src/dependencies.fsh";
import type { Locking } from "../../src/program.fsh";
import {
  nearestSafe,
  type Advisory,
  type IndexEntry,
} from "../../src/registry_index.fsh";
import { parseRange, parseVersion } from "../../src/semver.fsh";
import { read, removed, same, scratch } from "./support.fsh";

function put(path: string, contents: string): void {
  try {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function putBytes(path: string, bytes: Ref<u8[]>): void {
  try {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, bytes.clone());
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function has(got: string, part: string, what: string): void {
  assert(
    got.includes(part),
    `${what}: expected it to contain\n${part}\n--- got\n${got}`,
  );
}

function gitIn(cwd: string, args: string[]): void {
  spawnSync(
    "git",
    [
      "-c",
      "user.name=t",
      "-c",
      "user.email=t@t",
      "-c",
      "maintenance.auto=false",
      ...args,
    ],
    { cwd },
  );
}

function commit(at: string, what: string): void {
  if (!existsSync(join(at, ".git"))) gitIn(at, ["init", "-q"]);
  gitIn(at, ["add", "."]);
  gitIn(at, ["commit", "-q", "-m", what]);
}

function publish(
  root: string,
  reg: string,
  name: string,
  version: string,
  lib: string,
): string {
  const dir = join(root, "src-packages", name, version);
  put(
    join(dir, "fish.toml"),
    `[package]\nname = "${name}"\nversion = "${version}"\n`,
  );
  put(join(dir, "src", "lib.fsh"), lib);
  const bytes = spawnSync("env", [
    "COPYFILE_DISABLE=1",
    "tar",
    "-cz",
    "-C",
    dir,
    "fish.toml",
    "src",
  ]).stdout;
  const archives = join(root, "archives");
  putBytes(join(archives, name, `${version}.tar.gz`), bytes);
  const sha256 = createHash("sha256").update(bytes.clone()).digest("hex");
  const at = join(root, reg);
  const file = join(at, name.slice(0, 2), name);
  const before = existsSync(file) ? read(file) : "";
  put(
    file,
    `${before}{"name":"${name}","version":"${version}","dependencies":{},"sha256":"${sha256}","yanked":false}\n`,
  );
  put(
    join(at, "config.json"),
    `{"dl":${JSON.stringify(`file://${archives}/{name}/{version}.tar.gz`)}}`,
  );
  commit(at, `${name} ${version}`);
  return `file://${at}`;
}

function entry(name: string, text: string, yanked = false): IndexEntry {
  return {
    schemaVersion: 1,
    name,
    version: parseVersion(text)!,
    text,
    sha256: "0".repeat(64),
    dependencies: new Map<string, string>(),
    yanked,
    unsafe: false,
    description: undefined,
    provenance: undefined,
  };
}

test("nearestSafe picks the lowest non-yanked safe version >= current within range", () => {
  const entries: IndexEntry[] = [
    entry("num", "1.2.0"),
    entry("num", "1.4.0"),
    entry("num", "1.5.0", true),
    entry("num", "1.5.1"),
    entry("num", "1.6.0"),
    entry("num", "1.9.0"),
    entry("num", "2.0.0-alpha.1"),
    entry("num", "2.0.0"),
  ];
  const advs: Advisory[] = [
    {
      id: "FISH-2026-0001",
      severity: "high",
      affected: ">=1.3.0 <1.5.0",
      title: "bug",
      url: undefined,
    },
  ];
  const range1 = [parseRange("^1.0.0")!];
  const picked = nearestSafe(entries, advs, parseVersion("1.4.0"), range1);
  same(
    picked !== undefined ? picked!.text : "none",
    "1.5.1",
    "skips yanked 1.5.0, does not downgrade to 1.2.0, does not jump to 1.9.0",
  );

  // When only 2.0.0 is safe, nothing fits ^1.0.0, and without ranges it picks stable 2.0.0.
  const advs2: Advisory[] = [
    {
      id: "FISH-2026-0002",
      severity: "critical",
      affected: "<2.0.0",
      title: "major bug",
      url: undefined,
    },
  ];
  const inRange = nearestSafe(entries, advs2, parseVersion("1.4.0"), range1);
  same(
    inRange !== undefined ? inRange!.text : "none",
    "none",
    "no safe version within ^1.0.0",
  );
  const outOfRange = nearestSafe(entries, advs2, parseVersion("1.4.0"), []);
  same(
    outOfRange !== undefined ? outOfRange!.text : "none",
    "2.0.0",
    "outside range picks stable 2.0.0 over 2.0.0-alpha.1",
  );
});

test("audit help documents --fix and --dry-run", () => {
  const help = helpOf("audit") ?? "";
  has(help, "--fix", "audit help has --fix");
  has(help, "--dry-run", "audit help has --dry-run");
});

test("audit --fix upgrades a vulnerable Fish package to the nearest safe version and respects --dry-run", () => {
  const root = scratch("fish-audit-fix-");
  const prevCache = process.env.FISH_CACHE_DIR;
  const prevReg = process.env.FISH_REGISTRY;
  const cache = join(root, "cache");
  process.env.FISH_CACHE_DIR = cache;
  try {
    const url = publish(
      root,
      "reg",
      "num",
      "1.4.0",
      `export function n(): i64 { return 14; }\n`,
    );
    process.env.FISH_REGISTRY = url;
    const dir = join(root, "app");
    const manifestPath = join(dir, "fish.toml");
    const entryPath = join(dir, "src", "main.fsh");
    put(
      manifestPath,
      `[package]\nname = "app"\nversion = "0.1.0"\n[dependencies]\nnum = { version = "^1.0.0" }\n`,
    );
    put(
      entryPath,
      `import { n } from "num";\nfunction main() { console.log(n()); }\n`,
    );
    // Initial resolve writes fish.lock pinning num 1.4.0.
    const initialLocking: Locking = { locked: false };
    resolvePackages(entryPath, initialLocking);
    const lockPath = join(dir, "fish.lock");
    const lockBefore = read(lockPath);
    has(lockBefore, 'version = "1.4.0"', "initial lock pins 1.4.0");

    // Publish 1.5.0, 1.6.0, 1.9.0 and an advisory affecting <1.5.0.
    publish(
      root,
      "reg",
      "num",
      "1.5.0",
      `export function n(): i64 { return 15; }\n`,
    );
    publish(
      root,
      "reg",
      "num",
      "1.6.0",
      `export function n(): i64 { return 16; }\n`,
    );
    publish(
      root,
      "reg",
      "num",
      "1.9.0",
      `export function n(): i64 { return 19; }\n`,
    );
    const reg = join(root, "reg");
    put(
      join(reg, "advisories", "nu", "num"),
      `{"id":"FISH-2026-0001","severity":"high","affected":"<1.5.0","title":"overflow in parse"}\n`,
    );
    commit(reg, "advisory");

    const audit = auditLock(dir, false);
    same(`${audit.affected.length}`, "1", "one affected package");

    // --dry-run plans 1.4.0 -> 1.5.0 (nearest safe, not 1.9.0) and leaves fish.lock untouched.
    const dry = runAuditFix(
      manifestPath,
      dir,
      "fish.lock",
      audit,
      undefined,
      "node_modules",
      dir,
      true,
    );
    same(`${dry.remaining}`, "0", "dry-run remaining");
    same(`${dry.changed}`, "false", "dry-run does not modify lockfile");
    same(
      dry.lines.join("\n"),
      "updated num 1.4.0 -> 1.5.0\n--dry-run: fish.lock left as it was",
      "dry-run output",
    );
    same(read(lockPath), lockBefore, "lockfile untouched by --dry-run");

    // Real --fix applies 1.4.0 -> 1.5.0 to fish.lock.
    const applied = runAuditFix(
      manifestPath,
      dir,
      "fish.lock",
      audit,
      undefined,
      "node_modules",
      dir,
      false,
    );
    same(`${applied.remaining}`, "0", "applied remaining");
    same(`${applied.changed}`, "true", "applied modifies lockfile");
    same(
      applied.lines.join("\n"),
      "updated num 1.4.0 -> 1.5.0\nupdated fish.lock",
      "applied output",
    );
    const lockAfter = read(lockPath);
    has(lockAfter, 'version = "1.5.0"', "lockfile moved to nearest safe 1.5.0");
    assert(
      !lockAfter.includes('version = "1.9.0"'),
      "lockfile did not jump past nearest safe version to 1.9.0",
    );

    // Clean audit after fix is a no-op with 0 remaining.
    const cleanAudit = auditLock(dir, false);
    same(`${cleanAudit.affected.length}`, "0", "clean audit after fix");
    const noop = runAuditFix(
      manifestPath,
      dir,
      "fish.lock",
      cleanAudit,
      undefined,
      "node_modules",
      dir,
      false,
    );
    same(`${noop.remaining}`, "0", "clean audit remaining is 0");
    same(`${noop.changed}`, "false", "clean audit does not modify lockfile");
    same(
      noop.lines.join("\n"),
      "no advisories affect the 1 package from the registry in fish.lock",
      "clean audit output",
    );
    same(read(lockPath), lockAfter, "lockfile untouched on clean audit");
  } catch (e) {
    assert(false, `unexpected error: ${(e as { message: string }).message}`);
  } finally {
    if (prevCache !== undefined) process.env.FISH_CACHE_DIR = prevCache!;
    else delete process.env.FISH_CACHE_DIR;
    if (prevReg !== undefined) process.env.FISH_REGISTRY = prevReg!;
    else delete process.env.FISH_REGISTRY;
    removed(root);
  }
});

test("audit --fix leaves out-of-range Fish packages and npm packages alone with clear guidance", () => {
  const root = scratch("fish-audit-fix-unfixable-");
  const prevCache = process.env.FISH_CACHE_DIR;
  const prevReg = process.env.FISH_REGISTRY;
  const cache = join(root, "cache");
  process.env.FISH_CACHE_DIR = cache;
  try {
    publish(
      root,
      "reg",
      "okpkg",
      "1.0.0",
      `export function a(): i64 { return 1; }\n`,
    );
    const url = publish(
      root,
      "reg",
      "majorpkg",
      "1.0.0",
      `export function b(): i64 { return 1; }\n`,
    );
    process.env.FISH_REGISTRY = url;
    const dir = join(root, "app");
    const manifestPath = join(dir, "fish.toml");
    const entryPath = join(dir, "src", "main.fsh");
    put(
      manifestPath,
      `[package]\nname = "app"\nversion = "0.1.0"\n[dependencies]\nokpkg = { version = "^1.0.0" }\nmajorpkg = { version = "^1.0.0" }\n`,
    );
    put(
      entryPath,
      `import { a } from "okpkg";\nimport { b } from "majorpkg";\nfunction main() { console.log(a() + b()); }\n`,
    );
    const initialLocking: Locking = { locked: false };
    resolvePackages(entryPath, initialLocking);
    const lockPath = join(dir, "fish.lock");

    // Publish safe 1.1.0 (in range) for okpkg, and safe 2.0.0 (out of ^1.0.0 range) for majorpkg.
    publish(
      root,
      "reg",
      "okpkg",
      "1.1.0",
      `export function a(): i64 { return 2; }\n`,
    );
    publish(
      root,
      "reg",
      "majorpkg",
      "1.2.0",
      `export function b(): i64 { return 2; }\n`,
    );
    publish(
      root,
      "reg",
      "majorpkg",
      "2.0.0",
      `export function b(): i64 { return 20; }\n`,
    );
    const reg = join(root, "reg");
    put(
      join(reg, "advisories", "ok", "okpkg"),
      `{"id":"FISH-2026-0010","severity":"moderate","affected":"<1.1.0","title":"issue in okpkg"}\n`,
    );
    put(
      join(reg, "advisories", "ma", "majorpkg"),
      `{"id":"FISH-2026-0011","severity":"critical","affected":"<2.0.0","title":"breaking fix in majorpkg"}\n`,
    );
    commit(reg, "advisories");

    const audit = auditLock(dir, false);
    same(`${audit.affected.length}`, "2", "two affected Fish packages");

    const npmAudit: Audit = {
      packages: 1,
      affected: [
        {
          name: "lodash",
          version: "4.17.20",
          advisories: [
            {
              id: "GHSA-35jh-r3h4-6jhm",
              severity: "high",
              affected: "<4.17.21",
              title: "Command Injection in lodash",
              url: "https://github.com/advisories/GHSA-35jh-r3h4-6jhm",
            },
          ],
        },
      ],
    };

    const res = runAuditFix(
      manifestPath,
      dir,
      "fish.lock",
      audit,
      npmAudit,
      "node_modules",
      dir,
      false,
    );
    // okpkg fixed (1.0.0 -> 1.1.0), majorpkg (out of range) + lodash (npm) remain = 2.
    same(`${res.remaining}`, "2", "two unfixable packages remain");
    same(`${res.changed}`, "true", "fixable package updated fish.lock");
    const out = res.lines.join("\n");
    has(out, "updated okpkg 1.0.0 -> 1.1.0", "okpkg upgraded");
    has(out, "updated fish.lock", "lockfile updated");
    has(out, "left majorpkg 1.0.0 alone", "majorpkg left alone");
    has(out, "nearest fix is 2.0.0", "names nearest safe version");
    has(out, "'^1.0.0' in fish.toml", "names current range and manifest");
    has(out, "change 'majorpkg' to '^2.0.0'", "suggests new range");
    has(out, "left lodash 4.17.20 (npm) alone", "npm package left alone");
    has(out, "npm audit fix", "suggests npm command");

    // Verify fish.lock upgraded okpkg to 1.1.0 and left majorpkg at 1.0.0 (not 1.2.0).
    const lockAfter = read(lockPath);
    has(lockAfter, 'name = "okpkg"\nversion = "1.1.0"', "okpkg at 1.1.0");
    has(
      lockAfter,
      'name = "majorpkg"\nversion = "1.0.0"',
      "majorpkg left at 1.0.0",
    );
  } catch (e) {
    assert(false, `unexpected error: ${(e as { message: string }).message}`);
  } finally {
    if (prevCache !== undefined) process.env.FISH_CACHE_DIR = prevCache!;
    else delete process.env.FISH_CACHE_DIR;
    if (prevReg !== undefined) process.env.FISH_REGISTRY = prevReg!;
    else delete process.env.FISH_REGISTRY;
    removed(root);
  }
});

test("formatUnfixedNpm names the package, version and remediation", () => {
  const line = formatUnfixedNpm({
    name: "minimist",
    version: "1.2.5",
    advisories: [],
  });
  has(line, "minimist 1.2.5 (npm)", "names npm package and version");
  has(line, "npm audit fix", "suggests npm audit fix");
  has(line, "package.json", "mentions package.json");
});
