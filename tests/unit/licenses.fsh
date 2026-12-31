// `fishc licenses`: SPDX expression evaluation, dependency license discovery across Fish packages,
// npm packages and Rust crates, policy enforcement via `[licenses]` in fish.toml, and SBOM license
// fields.
import { mkdirSync, symlinkSync, writeFileSync } from "std:fs";
import { dirname, join } from "std:path";
import {
  evaluateLicenses,
  evaluateSpdx,
  formatLicensesJson,
  formatLicensesText,
  licensesReport,
  type LicenseReport,
  type SpdxEval,
} from "../../src/licenses.fsh";
import { readManifest } from "../../src/manifest.fsh";
import {
  cycloneDx,
  gatherDependencies,
  readCargoMeta,
  sbomOf,
  withNpm,
  type Part,
} from "../../src/sbom.fsh";
import { commandNamed, usageOf } from "../../src/commands.fsh";
import { removed, same, scratch } from "./support.fsh";

function write(path: string, contents: string): void {
  try {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function isAllowed(r: Ref<SpdxEval>): boolean {
  return r.ok ? r.allowed : false;
}

function isDenied(r: Ref<SpdxEval>): boolean {
  return r.ok ? !r.allowed : false;
}

test("SPDX expression evaluation handles OR, AND, WITH, parentheses, UNKNOWN and malformed inputs", () => {
  const allow = ["MIT", "Apache-2.0"];

  assert(isAllowed(evaluateSpdx("MIT", allow)), "MIT allowed");
  assert(isDenied(evaluateSpdx("GPL-3.0", allow)), "GPL-3.0 denied");
  assert(isAllowed(evaluateSpdx("MIT OR GPL-3.0", allow)), "MIT OR GPL-3.0 allowed");
  assert(
    isDenied(evaluateSpdx("GPL-3.0 OR BSD-3-Clause", allow)),
    "GPL-3.0 OR BSD-3-Clause denied",
  );
  assert(
    isAllowed(evaluateSpdx("MIT AND Apache-2.0", allow)),
    "MIT AND Apache-2.0 allowed",
  );
  assert(isDenied(evaluateSpdx("MIT AND GPL-3.0", allow)), "MIT AND GPL-3.0 denied");
  assert(
    isAllowed(evaluateSpdx("(MIT OR BSD-3-Clause) AND Apache-2.0", allow)),
    "(MIT OR BSD-3-Clause) AND Apache-2.0 allowed",
  );
  assert(
    isDenied(evaluateSpdx("(BSD-2-Clause OR BSD-3-Clause) AND Apache-2.0", allow)),
    "(BSD-2-Clause OR BSD-3-Clause) AND Apache-2.0 denied",
  );

  // Precedence: AND binds tighter than OR.
  assert(
    isAllowed(evaluateSpdx("MIT OR GPL-3.0 AND BSD-3-Clause", allow)),
    "MIT OR (GPL-3.0 AND BSD-3-Clause) allowed",
  );

  // WITH exception requires explicit match in allow.
  assert(
    isDenied(evaluateSpdx("Apache-2.0 WITH LLVM-exception", allow)),
    "Apache-2.0 WITH LLVM-exception denied when only Apache-2.0 is allowed",
  );
  assert(
    isAllowed(
      evaluateSpdx("Apache-2.0 WITH LLVM-exception", [
        "MIT",
        "Apache-2.0 WITH LLVM-exception",
      ]),
    ),
    "Apache-2.0 WITH LLVM-exception allowed when explicitly listed",
  );

  // UNKNOWN and malformed expressions fail parsing.
  assert(!evaluateSpdx("UNKNOWN", allow).ok, "UNKNOWN rejected");
  assert(!evaluateSpdx("", allow).ok, "empty rejected");
  assert(!evaluateSpdx("MIT OR", allow).ok, "trailing OR rejected");
  assert(!evaluateSpdx("AND MIT", allow).ok, "leading AND rejected");
  assert(!evaluateSpdx("(MIT", allow).ok, "unclosed paren rejected");
  assert(!evaluateSpdx("MIT)", allow).ok, "extra closing paren rejected");
  assert(!evaluateSpdx("MIT WITH", allow).ok, "dangling WITH rejected");
  assert(
    !evaluateSpdx("(MIT OR Apache-2.0) WITH LLVM-exception", allow).ok,
    "WITH after parenthesized expression rejected",
  );
  assert(!evaluateSpdx("MIT Apache-2.0", allow).ok, "missing operator rejected");
});

test("manifest parses [licenses] allow and allow-packages / allowPackages", () => {
  try {
    const m1 = readManifest(
      `[package]\nname = "app"\nversion = "0.1.0"\n\n[licenses]\nallow = ["MIT", "Apache-2.0 WITH LLVM-exception"]\nallow-packages = ["internal-tool"]\n`,
      "/tmp/app",
    );
    assert(m1.licenses !== undefined, "licenses table parsed");
    same(m1.licenses!.allow!.join(","), "MIT,Apache-2.0 WITH LLVM-exception", "allow list");
    same(m1.licenses!.allowPackages!.join(","), "internal-tool", "allow-packages");

    const m2 = readManifest(
      `[package]\nname = "app"\nversion = "0.1.0"\n\n[licenses]\nallow = ["MIT"]\nallowPackages = ["@scope/custom"]\n`,
      "/tmp/app",
    );
    same(m2.licenses!.allowPackages!.join(","), "@scope/custom", "allowPackages camelCase");
  } catch (e) {
    assert(false, `valid [licenses] manifest failed: ${e.message}`);
  }

  let bothRefused = false;
  try {
    readManifest(
      `[package]\nname = "app"\nversion = "0.1.0"\n\n[licenses]\nallow-packages = ["a"]\nallowPackages = ["b"]\n`,
      "/tmp/app",
    );
  } catch (_e) {
    bothRefused = true;
  }
  assert(bothRefused, "refuses both allow-packages and allowPackages together");

  let badSpdx = false;
  try {
    readManifest(
      `[package]\nname = "app"\nversion = "0.1.0"\n\n[licenses]\nallow = ["MIT OR"]\n`,
      "/tmp/app",
    );
  } catch (_e) {
    badSpdx = true;
  }
  assert(badSpdx, "refuses invalid SPDX expression in [licenses] allow");
});

test("discovers licenses across Fish packages, npm packages and Rust crates and enforces policy", () => {
  const root = scratch("fish-licenses-");

  // Fish dependency with MIT license.
  write(
    join(root, "fish-dep", "fish.toml"),
    `[package]\nname = "fish-dep"\nversion = "1.0.0"\nlicense = "MIT"\n`,
  );
  write(join(root, "fish-dep", "src", "lib.fsh"), "export const X = 1;\n");

  // Fish dependency with missing license.
  write(
    join(root, "fish-nolicense", "fish.toml"),
    `[package]\nname = "fish-nolicense"\nversion = "0.2.0"\n`,
  );
  write(join(root, "fish-nolicense", "src", "lib.fsh"), "export const Y = 2;\n");

  // Rust path crate with dual license.
  write(
    join(root, "rust-dep", "Cargo.toml"),
    `[package]\nname = "rust-dep"\nversion = "0.3.0"\nlicense = "MIT OR Apache-2.0"\n`,
  );
  write(join(root, "rust-dep", "src", "lib.rs"), "pub fn hi() {}\n");

  // Rust path crate using license-file with SPDX header.
  write(
    join(root, "rust-file", "Cargo.toml"),
    `[package]\nname = "rust-file"\nversion = "0.4.0"\nlicense-file = "LICENSE"\n`,
  );
  write(
    join(root, "rust-file", "LICENSE"),
    "SPDX-License-Identifier: BSD-3-Clause\nCopyright 2026\n",
  );
  write(join(root, "rust-file", "src", "lib.rs"), "pub fn ok() {}\n");

  // App project depending on all of the above plus npm packages.
  const app = join(root, "app");
  write(
    join(app, "fish.toml"),
    `[package]\nname = "app"\nversion = "0.1.0"\nlicense = "MIT"\n\n[dependencies]\nfish-dep = { path = "../fish-dep" }\nfish-nolicense = { path = "../fish-nolicense" }\n\n[rust-dependencies]\nrust-dep = { path = "../rust-dep" }\nrust-file = { path = "../rust-file" }\n\n[licenses]\nallow = ["MIT", "Apache-2.0"]\n`,
  );
  write(join(app, "src", "main.fsh"), "function main() {}\n");

  // npm packages: string license, legacy object license, and missing license.
  write(
    join(app, "node_modules", "npm-mit", "package.json"),
    `{"name":"npm-mit","version":"1.2.3","license":"MIT"}`,
  );
  write(
    join(app, "node_modules", "@scope", "npm-obj", "package.json"),
    `{"name":"@scope/npm-obj","version":"2.0.0","license":{"type":"Apache-2.0"}}`,
  );
  write(
    join(app, "node_modules", "npm-gpl", "package.json"),
    `{"name":"npm-gpl","version":"3.0.0","license":"GPL-3.0-only"}`,
  );
  write(
    join(app, "node_modules", "npm-unknown", "package.json"),
    `{"name":"npm-unknown","version":"0.1.0"}`,
  );

  try {
    const gathered = gatherDependencies(app);
    assert(gathered.length === 8, `expected 8 dependencies, got ${gathered.length}`);

    const report = licensesReport(app, false);
    assert(!report.ok, "policy fails with denied and unknown dependencies");

    const byName = (n: string) =>
      report.dependencies.find((d) => d.name === n);
    same(byName("fish-dep")!.kind, "fish", "fish-dep kind");
    same(byName("fish-dep")!.license, "MIT", "fish-dep license");
    same(byName("fish-dep")!.status, "ok", "fish-dep status");

    same(byName("fish-nolicense")!.license, "UNKNOWN", "fish-nolicense license");
    same(byName("fish-nolicense")!.status, "unknown", "fish-nolicense status");

    same(byName("rust-dep")!.kind, "crate", "rust-dep kind");
    same(byName("rust-dep")!.license, "MIT OR Apache-2.0", "rust-dep license");
    same(byName("rust-dep")!.status, "ok", "rust-dep status");

    same(byName("rust-file")!.kind, "crate", "rust-file kind");
    same(byName("rust-file")!.license, "BSD-3-Clause", "rust-file license");
    same(byName("rust-file")!.status, "denied", "rust-file status");

    same(byName("npm-mit")!.kind, "npm", "npm-mit kind");
    same(byName("npm-mit")!.status, "ok", "npm-mit status");

    same(byName("@scope/npm-obj")!.license, "Apache-2.0", "@scope/npm-obj object license");
    same(byName("@scope/npm-obj")!.status, "ok", "@scope/npm-obj status");

    same(byName("npm-gpl")!.status, "denied", "npm-gpl denied");
    same(byName("npm-unknown")!.license, "UNKNOWN", "npm-unknown license");
    same(byName("npm-unknown")!.status, "unknown", "npm-unknown unknown");

    const lines = formatLicensesText(report);
    assert(
      lines.some((l) => l.includes("4 license policy violations")),
      `expected 4 violations summary: ${lines.join("\n")}`,
    );

    const parsed = JSON.parse<LicenseReport>(formatLicensesJson(report));
    assert(!parsed.ok, "JSON report ok is false");
    assert(parsed.dependencies.length === 8, "JSON report has 8 deps");

    // Now allow the denied and unknown packages by name in fish.toml.
    write(
      join(app, "fish.toml"),
      `[package]\nname = "app"\nversion = "0.1.0"\nlicense = "MIT"\n\n[dependencies]\nfish-dep = { path = "../fish-dep" }\nfish-nolicense = { path = "../fish-nolicense" }\n\n[rust-dependencies]\nrust-dep = { path = "../rust-dep" }\nrust-file = { path = "../rust-file" }\n\n[licenses]\nallow = ["MIT", "Apache-2.0"]\nallow-packages = ["fish-nolicense", "rust-file", "npm-gpl", "npm-unknown"]\n`,
    );
    const allowedReport = licensesReport(app, false);
    assert(allowedReport.ok, "policy passes when unknown/denied packages are allowed by name");
    assert(
      allowedReport.dependencies.every((d) => d.status === "ok"),
      "all dependencies marked ok",
    );

    // Without [licenses] allow: default passes, --check fails on unknown.
    const noPolicy = evaluateLicenses(gathered, undefined, false);
    assert(noPolicy.ok, "without policy or --check, report is ok");
    const strictCheck = evaluateLicenses(gathered, undefined, true);
    assert(!strictCheck.ok, "with --check and no allow list, unknown licenses fail");
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  }

  removed(root);
});

test("SBOM output includes discovered licenses for Fish packages, npm packages and Rust crates", () => {
  // Direct cycloneDx / withNpm license field check.
  let parts: Part[] = [
    {
      ref: "app@0.1.0",
      name: "app",
      version: "0.1.0",
      sha256: "aa",
      source: "path+.",
      dependsOn: [],
      license: "MIT",
    },
  ];
  withNpm(parts, [
    {
      name: "left-pad",
      version: "1.3.0",
      sha256: "bb",
      direct: true,
      dependsOn: [],
      license: "WTFPL",
    },
  ]);
  const bill = cycloneDx(parts, undefined);
  assert(
    bill.includes(`"name":"app","version":"0.1.0","licenses":[{"expression":"MIT"}]`),
    `app license in SBOM: ${bill}`,
  );
  assert(
    bill.includes(`"name":"left-pad","version":"1.3.0","purl":"pkg:npm/left-pad@1.3.0","licenses":[{"expression":"WTFPL"}]`),
    `npm license in SBOM: ${bill}`,
  );

  // Full sbomOf on a temp project with Fish dep + Rust crate + npm part.
  const root = scratch("fish-sbom-lic-");
  write(
    join(root, "lib", "fish.toml"),
    `[package]\nname = "lib"\nversion = "1.0.0"\nlicense = "Apache-2.0"\n`,
  );
  write(join(root, "lib", "src", "lib.fsh"), "export const N = 1;\n");
  write(
    join(root, "crate-a", "Cargo.toml"),
    `[package]\nname = "crate-a"\nversion = "0.5.0"\nlicense = "MIT OR Apache-2.0"\n`,
  );
  write(join(root, "crate-a", "src", "lib.rs"), "pub fn f() {}\n");
  const app = join(root, "app");
  write(
    join(app, "fish.toml"),
    `[package]\nname = "app"\nversion = "0.1.0"\nlicense = "MIT"\n\n[dependencies]\nlib = { path = "../lib" }\n\n[rust-dependencies]\ncrate-a = { path = "../crate-a" }\n`,
  );
  write(join(app, "src", "main.fsh"), "function main() {}\n");
  write(
    join(app, "fish.lock"),
    `# Written by fishc build; it records exactly which packages a build used.\nversion = 1\n\n[[package]]\nname = "lib"\nsource = "path+../lib"\n`,
  );

  try {
    const fullBill = sbomOf(join(app, "src", "main.fsh"), undefined, [
      {
        name: "tiny",
        version: "1.0.0",
        sha256: "cc",
        direct: true,
        dependsOn: [],
        license: "ISC",
      },
    ]);
    assert(
      fullBill.includes(`"name":"app","version":"0.1.0","licenses":[{"expression":"MIT"}]`),
      `app license missing: ${fullBill}`,
    );
    assert(
      fullBill.includes(`"name":"lib","version":"1.0.0","licenses":[{"expression":"Apache-2.0"}]`),
      `fish dep license missing: ${fullBill}`,
    );
    assert(
      fullBill.includes(`"name":"tiny","version":"1.0.0","purl":"pkg:npm/tiny@1.0.0","licenses":[{"expression":"ISC"}]`),
      `npm dep license missing: ${fullBill}`,
    );
    assert(
      fullBill.includes(`"name":"crate-a","version":"0.5.0","purl":"pkg:cargo/crate-a@0.5.0","licenses":[{"expression":"MIT OR Apache-2.0"}]`),
      `rust crate license missing: ${fullBill}`,
    );
  } catch (e) {
    assert(false, `sbomOf failed: ${e.message}`);
  }
  removed(root);
});

test("licenses command is registered in CLI commands table", () => {
  const cmd = commandNamed("licenses");
  assert(cmd !== undefined, "licenses command registered");
  assert(
    usageOf("licenses").includes("fishc licenses [<dir>] [--json] [--check]"),
    `usage: ${usageOf("licenses")}`,
  );
});

test("SPDX evaluator rejects deeply nested parentheses and oversized expressions", () => {
  const allow = ["MIT"];
  const deep = `${"(".repeat(200)}MIT${")".repeat(200)}`;
  const deepRes = evaluateSpdx(deep, allow);
  assert(!deepRes.ok && !deepRes.allowed, "200-deep nested parens rejected");

  const huge = `${"MIT OR ".repeat(700)}MIT`;
  assert(huge.length > 4096, "oversized expression exceeds 4096 bytes");
  const hugeRes = evaluateSpdx(huge, allow);
  assert(!hugeRes.ok && !hugeRes.allowed, "oversized SPDX expression rejected");
});

test("readCargoMeta blocks path traversal and symlink escapes in license-file", () => {
  const root = scratch("fish-lic-escape-");
  const outside = join(root, "outside.txt");
  write(outside, "SPDX-License-Identifier: MIT\n");

  const travDir = join(root, "crates", "trav");
  write(
    join(travDir, "Cargo.toml"),
    `[package]\nname = "trav"\nversion = "0.1.0"\nlicense-file = "../../outside.txt"\n`,
  );
  const travMeta = readCargoMeta(join(travDir, "Cargo.toml"));
  assert(
    travMeta.license === undefined,
    `path traversal license-file must be ignored, got: ${travMeta.license ?? ""}`,
  );

  const symDir = join(root, "crates", "sym");
  write(
    join(symDir, "Cargo.toml"),
    `[package]\nname = "sym"\nversion = "0.1.0"\nlicense-file = "LICENSE"\n`,
  );
  try {
    symlinkSync(outside, join(symDir, "LICENSE"));
  } catch (e) {
    assert(false, `can't create symlink: ${e.message}`);
  }
  const symMeta = readCargoMeta(join(symDir, "Cargo.toml"));
  assert(
    symMeta.license === undefined,
    `symlink escaping crate dir must be ignored, got: ${symMeta.license ?? ""}`,
  );

  removed(root);
});
