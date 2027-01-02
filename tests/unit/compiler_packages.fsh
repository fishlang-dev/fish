// Tests for compiler 5-package split, interface-fingerprint incremental rebuild planning,
// and end-to-end 3-package workspace incremental builds over the stable ABI boundary.
import { spawnSync } from "std:child_process";
import {
  existsSync,
  mkdirSync,
  readFileSync,
  statSync,
  writeFileSync,
} from "std:fs";
import { dirname, join, resolve } from "std:path";
import { helpOf } from "../../src/commands.fsh";
import {
  buildWorkspacePackages,
  type WorkspaceBuildMember,
} from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import {
  checkCompilerPackageGraph,
  COMPILER_PACKAGE_ORDER,
  computeFileInterfaceSignature,
  computePackageInterfaceHash,
  extractRelativeImports,
  formatCompilerPackageGraphJson,
  formatCompilerPackageGraphText,
  formatRebuildPlanJson,
  formatRebuildPlanText,
  generateWorkspacePlan,
  parsePackageCache,
  planPackageRebuild,
  serializePackageCache,
  topologicalSortPackages,
  verifyCompilerSplit,
  type PackageCacheEntry,
  type PackageFingerprint,
  type WorkspacePackageGraph,
} from "../../src/pkg_split.fsh";
import { hostTarget } from "../../src/target.fsh";
import { removed, same, scratch, text } from "./support.fsh";

function writeText(path: string, contents: string): void {
  try {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${(e as { message: string }).message}`);
  }
}

test("compiler src/ partitions cleanly into 5 acyclic workspace packages with 100% file coverage", () => {
  try {
  const srcDir = resolve(process.cwd(), "../../src");
  const report = checkCompilerPackageGraph(srcDir);
  assert(
    report.totalFiles >= 350,
    `expected at least 350 src/*.fsh files, got ${report.totalFiles}`,
  );
  assert(
    report.assignedFiles === report.totalFiles,
    `expected 100% file coverage, got ${report.assignedFiles}/${report.totalFiles}`,
  );
  assert(
    report.unassignedFiles.length === 0,
    `unassigned files: ${report.unassignedFiles.join(", ")}`,
  );
  assert(
    report.violations.length === 0,
    `expected 0 upward violations, got ${report.violations.length}`,
  );
  assert(report.acyclic === true, "compiler package graph must be acyclic");
  assert(report.packages.length === 5, "expected exactly 5 compiler packages");

  let names: string[] = [];
  for (const pkg of report.packages) {
    names.push(pkg.name);
    assert(
      pkg.files.length > 0,
      `package '${pkg.name}' should contain at least one file`,
    );
  }
  same(
    names.join(","),
    COMPILER_PACKAGE_ORDER.join(","),
    "package order matches frontend,std,checker,codegen,tools",
  );

  // Verify specific canonical module placements.
  let pkgOf = new Map<string, string>();
  for (const pkg of report.packages) {
    for (const f of pkg.files) pkgOf.set(f, pkg.name);
  }
  same(pkgOf.get("parser.fsh") ?? "", "frontend", "parser.fsh is in frontend");
  same(pkgOf.get("lexer.fsh") ?? "", "frontend", "lexer.fsh is in frontend");
  same(pkgOf.get("std.fsh") ?? "", "std", "std.fsh is in std");
  same(pkgOf.get("check.fsh") ?? "", "checker", "check.fsh is in checker");
  same(pkgOf.get("codegen.fsh") ?? "", "codegen", "codegen.fsh is in codegen");
  same(pkgOf.get("main.fsh") ?? "", "tools", "main.fsh is in tools");
  same(pkgOf.get("pkg_split.fsh") ?? "", "tools", "pkg_split.fsh is in tools");

  const verified = verifyCompilerSplit(srcDir);
  assert(
    verified.ok === true,
    `verifyCompilerSplit failed: ${verified.errors.join("; ")}`,
  );

  // Generated workspace manifests must validate cleanly.
  const wsPlan = generateWorkspacePlan(srcDir);
  assert(
    wsPlan.ok === true,
    `generateWorkspacePlan failed: ${wsPlan.errors.join("; ")}`,
  );
  assert(wsPlan.members.length === 5, "workspace plan has 5 members");
  assert(
    wsPlan.rootManifestToml.includes("[workspace]"),
    "root manifest declares [workspace]",
  );

  // Text and JSON formatters work without errors.
  const lines = formatCompilerPackageGraphText(report);
  assert(lines.length >= 6, "text report has summary + 5 packages + status");
  const json = formatCompilerPackageGraphJson(report);
  assert(json.includes('"acyclic":true'), "JSON report includes acyclic:true");

  // CLI help includes package-graph command.
  const help = helpOf("package-graph");
  assert(help !== undefined, "package-graph command registered in help");
  } catch (e) {
    assert(false, `unexpected error: ${(e as { message: string }).message}`);
  }
});

test("extractRelativeImports ignores comments and finds multiline imports", () => {
  const sample = [
    '// import { fake } from "./commented.fsh";',
    '/* import { block } from "./block.fsh"; */',
    'import { a } from "./alpha.fsh";',
    "import {",
    "  b,",
    "  c,",
    '} from "./beta.fsh";',
    'export { d } from "./gamma.fsh";',
    'import { readFileSync } from "std:fs";',
    'const s = "import { x } from \'./in_string.fsh\';";',
  ].join("\n");
  const deps = extractRelativeImports(sample);
  same(
    deps.join(","),
    "alpha.fsh,beta.fsh,gamma.fsh",
    "only real relative .fsh imports extracted",
  );
});

test("interface hash ignores body edits, comments, and private helpers but catches exported signature and generic edits", () => {
  const v1 = [
    "function privateHelper(x: i64): i64 { return x * 2; }",
    "export type Box<T> = { value: T };",
    "export function compute<T>(box: Box<T>, n: i64): i64 {",
    "  return privateHelper(n) + 1;",
    "}",
  ].join("\n");

  // Body-only edit + comment + renamed private helper.
  const v2 = [
    "// Updated implementation comment",
    "function internalHelper(x: i64): i64 { return x * 3 + 7; }",
    "export type Box<T> = { value: T };",
    "export function compute<T>(box: Box<T>, n: i64): i64 {",
    "  const tmp = internalHelper(n);",
    "  return tmp + 99;",
    "}",
  ].join("\n");

  // Exported signature edit (added parameter).
  const v3 = [
    "function internalHelper(x: i64): i64 { return x * 3 + 7; }",
    "export type Box<T> = { value: T };",
    "export function compute<T>(box: Box<T>, n: i64, scale: i64): i64 {",
    "  return internalHelper(n) * scale;",
    "}",
  ].join("\n");

  // Exported generic constraint edit.
  const v4 = [
    "function internalHelper(x: i64): i64 { return x * 3 + 7; }",
    "export type Box<T> = { value: T };",
    "export function compute<T extends string>(box: Box<T>, n: i64): i64 {",
    "  return internalHelper(n);",
    "}",
  ].join("\n");

  const sig1 = computeFileInterfaceSignature(v1);
  const sig2 = computeFileInterfaceSignature(v2);
  const sig3 = computeFileInterfaceSignature(v3);
  const sig4 = computeFileInterfaceSignature(v4);

  same(sig1, sig2, "body-only edit keeps identical interface signature");
  assert(sig1 !== sig3, "added parameter changes interface signature");
  assert(sig1 !== sig4, "generic constraint change alters interface signature");

  const fp1 = computePackageInterfaceHash("pkg-a", [{ path: "lib.fsh", src: v1 }]);
  const fp2 = computePackageInterfaceHash("pkg-a", [{ path: "lib.fsh", src: v2 }]);
  const fp3 = computePackageInterfaceHash("pkg-a", [{ path: "lib.fsh", src: v3 }]);

  assert(fp1.sourceHash !== fp2.sourceHash, "body edit changes sourceHash");
  same(fp1.interfaceHash, fp2.interfaceHash, "body edit preserves interfaceHash");
  assert(
    fp1.interfaceHash !== fp3.interfaceHash,
    "exported signature edit changes interfaceHash",
  );
});

test("planPackageRebuild skips downstream on body-only edit and rebuilds only transitive dependents on interface edit", () => {
  // DAG:
  //   core -> []
  //   mid -> [core]
  //   app -> [mid]
  //   sibling -> []   (unrelated package)
  const graph: WorkspacePackageGraph = {
    rootDir: "/ws",
    packages: [
      { name: "app", dir: "/ws/app", files: ["main.fsh"], dependsOn: ["mid"] },
      { name: "mid", dir: "/ws/mid", files: ["lib.fsh"], dependsOn: ["core"] },
      { name: "core", dir: "/ws/core", files: ["lib.fsh"], dependsOn: [] },
      { name: "sibling", dir: "/ws/sibling", files: ["lib.fsh"], dependsOn: [] },
    ],
  };

  const coreV1 = "export function calc(x: i64): i64 { return x + 1; }\n";
  const coreBodyEdit = "export function calc(x: i64): i64 { return x + 42; }\n";
  const coreSigEdit =
    "export function calc(x: i64, y: i64): i64 { return x + y; }\n";
  const midSrc = "export function wrap(x: i64): i64 { return x * 2; }\n";
  const appSrc = "export function run(): i64 { return 1; }\n";
  const sibSrc = "export function other(): i64 { return 7; }\n";

  let prev = new Map<string, PackageFingerprint>();
  prev.set("core", computePackageInterfaceHash("core", [{ path: "lib.fsh", src: coreV1 }]));
  prev.set("mid", computePackageInterfaceHash("mid", [{ path: "lib.fsh", src: midSrc }]));
  prev.set("app", computePackageInterfaceHash("app", [{ path: "main.fsh", src: appSrc }]));
  prev.set(
    "sibling",
    computePackageInterfaceHash("sibling", [{ path: "lib.fsh", src: sibSrc }]),
  );

  // Case 1: body-only edit in core -> ONLY core rebuilds; mid, app, sibling are cached.
  let currBody = new Map<string, PackageFingerprint>();
  currBody.set(
    "core",
    computePackageInterfaceHash("core", [{ path: "lib.fsh", src: coreBodyEdit }]),
  );
  currBody.set("mid", prev.get("mid")!.clone());
  currBody.set("app", prev.get("app")!.clone());
  currBody.set("sibling", prev.get("sibling")!.clone());

  const bodyPlan = planPackageRebuild(graph, prev, currBody);
  assert(bodyPlan.ok === true, "body-edit plan succeeds");
  same(
    bodyPlan.toRebuild.join(","),
    "core",
    "body-only edit rebuilds ONLY core",
  );
  same(
    bodyPlan.skipped.join(","),
    "mid,app,sibling",
    "downstream mid, app and sibling are all skipped",
  );
  const bodyLines = formatRebuildPlanText(bodyPlan);
  assert(bodyLines.length >= 2, "rebuild plan text formatted");
  assert(
    formatRebuildPlanJson(bodyPlan).includes('"reason":"body-changed"'),
    "JSON plan marks core as body-changed",
  );

  // Case 2: exported signature edit in core -> core, mid, app rebuild; sibling is STILL skipped!
  let currSig = new Map<string, PackageFingerprint>();
  currSig.set(
    "core",
    computePackageInterfaceHash("core", [{ path: "lib.fsh", src: coreSigEdit }]),
  );
  currSig.set("mid", prev.get("mid")!.clone());
  currSig.set("app", prev.get("app")!.clone());
  currSig.set("sibling", prev.get("sibling")!.clone());

  const sigPlan = planPackageRebuild(graph, prev, currSig);
  assert(sigPlan.ok === true, "sig-edit plan succeeds");
  same(
    sigPlan.toRebuild.join(","),
    "core,mid,app",
    "signature edit rebuilds core and its transitive dependents mid and app",
  );
  same(
    sigPlan.skipped.join(","),
    "sibling",
    "unrelated sibling package is skipped",
  );

  // Case 3: cycle detection.
  const cyclic: WorkspacePackageGraph = {
    rootDir: "/ws",
    packages: [
      { name: "a", dir: "/ws/a", files: [], dependsOn: ["b"] },
      { name: "b", dir: "/ws/b", files: [], dependsOn: ["a"] },
    ],
  };
  const topo = topologicalSortPackages(cyclic);
  assert(topo.ok === false, "cyclic graph rejected");
  same(topo.cycle.join(","), "a,b", "cycle nodes reported");

  // Case 4: cache serialization round-trip.
  const cacheEntries: PackageCacheEntry[] = [
    {
      name: "core",
      sourceHash: "aaa",
      interfaceHash: "bbb",
      fileCount: 1,
      abiFingerprint: "0123456789abcdef",
      libraryPath: "/out/libcore.dylib",
      manifestPath: "/out/core.fshabi.json",
    },
  ];
  const roundTripped = parsePackageCache(serializePackageCache(cacheEntries));
  assert(roundTripped.length === 1, "cache round-trip preserves 1 entry");
  same(roundTripped[0]!.name, "core", "cache entry name preserved");
  same(
    roundTripped[0]!.abiFingerprint,
    "0123456789abcdef",
    "cache entry abiFingerprint preserved",
  );
});

test("end-to-end 3-package workspace (pkg-core -> pkg-mid -> pkg-app) skips downstream on body-only edit with FISH_LEAKS=1", () => {
  const root = scratch("fish-pkg-split-ws-");
  try {
    const coreDir = join(root, "pkg-core");
    const midDir = join(root, "pkg-mid");
    const appDir = join(root, "pkg-app");
    const outDir = join(root, "dist");

    const coreFile = join(coreDir, "lib.fsh");
    const midFile = join(midDir, "lib.fsh");
    const appFile = join(appDir, "main.fsh");

    const coreAbiImport = "../dist/pkg-core_abi.fsh";
    const midAbiImport = "../dist/pkg-mid_abi.fsh";

    writeText(
      coreFile,
      [
        "export function computeCore(x: i64): i64 {",
        "  return x + 10;",
        "}",
        "",
      ].join("\n"),
    );

    writeText(
      midFile,
      [
        `import { computeCore, verifyAbiRuntime } from ${JSON.stringify(coreAbiImport)};`,
        "",
        "export function computeMid(x: i64): i64 throws Error {",
        "  verifyAbiRuntime();",
        "  return computeCore(x) * 2;",
        "}",
        "",
      ].join("\n"),
    );

    writeText(
      appFile,
      [
        `import { computeMid, verifyAbiRuntime } from ${JSON.stringify(midAbiImport)};`,
        "",
        "function main(): void throws Error {",
        "  verifyAbiRuntime();",
        "  const val = computeMid(11);",
        "  console.log(`result=${val}`);",
        "}",
        "",
        "main();",
        "",
      ].join("\n"),
    );

    const members: WorkspaceBuildMember[] = [
      {
        name: "pkg-core",
        kind: "lib",
        dir: coreDir,
        entryFile: "lib.fsh",
        sourceFiles: ["lib.fsh"],
        dependsOn: [],
      },
      {
        name: "pkg-mid",
        kind: "lib",
        dir: midDir,
        entryFile: "lib.fsh",
        sourceFiles: ["lib.fsh"],
        dependsOn: ["pkg-core"],
      },
      {
        name: "pkg-app",
        kind: "app",
        dir: appDir,
        entryFile: "main.fsh",
        sourceFiles: ["main.fsh"],
        dependsOn: ["pkg-mid"],
      },
    ];

    // 1. Cold build: compiles pkg-core, pkg-mid, pkg-app in topological order.
    const cold = buildWorkspacePackages(
      () => cachedSession(),
      root,
      members,
      outDir,
      "shared",
      hostTarget(),
    );
    same(
      cold.rebuilt.join(","),
      "pkg-core,pkg-mid,pkg-app",
      "cold build compiles all 3 packages in topological order",
    );
    same(cold.skipped.join(","), "", "cold build skips nothing");

    const appBin = cold.artifacts.get("pkg-app")!;
    const midLib = cold.artifacts.get("pkg-mid")!;
    assert(existsSync(appBin), "pkg-app binary exists");
    assert(existsSync(midLib), "pkg-mid shared library exists");
    assert(existsSync(cold.cachePath), "package cache file exists");

    const run1 = spawnSync(appBin, [], {
      env: {
        PATH: process.env.PATH ?? "",
        FISH_LEAKS: "1",
        DYLD_LIBRARY_PATH: outDir,
        LD_LIBRARY_PATH: outDir,
      },
    });
    assert(run1.error === null, "cold pkg-app launched");
    same(text(run1.stderr), "", "FISH_LEAKS=1 reported zero leaks on cold build");
    assert(run1.status === 0, `cold pkg-app exited with ${run1.status ?? -1}`);
    same(text(run1.stdout).trim(), "result=42", "cold build output is (11+10)*2=42");

    const midMtimeBefore = statSync(midLib).mtimeMs;
    const appMtimeBefore = statSync(appBin).mtimeMs;

    // 2. Body-only edit in pkg-core: change `x + 10` -> `x + 50` (signature unchanged).
    writeText(
      coreFile,
      [
        "export function computeCore(x: i64): i64 {",
        "  return x + 50;",
        "}",
        "",
      ].join("\n"),
    );

    const incr = buildWorkspacePackages(
      () => cachedSession(),
      root,
      members,
      outDir,
      "shared",
      hostTarget(),
    );
    same(
      incr.rebuilt.join(","),
      "pkg-core",
      "body-only edit in pkg-core rebuilds ONLY pkg-core",
    );
    same(
      incr.skipped.join(","),
      "pkg-mid,pkg-app",
      "body-only edit skips recompiling pkg-mid and pkg-app",
    );

    // Verify pkg-mid and pkg-app artifacts were untouched on disk.
    assert(
      statSync(midLib).mtimeMs === midMtimeBefore,
      "pkg-mid library mtime unchanged after pkg-core body edit",
    );
    assert(
      statSync(appBin).mtimeMs === appMtimeBefore,
      "pkg-app binary mtime unchanged after pkg-core body edit",
    );

    // Running the cached pkg-app binary picks up pkg-core's new body cleanly with zero leaks!
    const run2 = spawnSync(appBin, [], {
      env: {
        PATH: process.env.PATH ?? "",
        FISH_LEAKS: "1",
        DYLD_LIBRARY_PATH: outDir,
        LD_LIBRARY_PATH: outDir,
      },
    });
    assert(run2.error === null, "cached pkg-app launched after body edit");
    same(
      text(run2.stderr),
      "",
      "FISH_LEAKS=1 reported zero leaks after pkg-core body-only edit",
    );
    assert(
      run2.status === 0,
      `pkg-app exited with ${run2.status ?? -1} after body edit`,
    );
    same(
      text(run2.stdout).trim(),
      "result=122",
      "cached pkg-app picked up pkg-core's new body: (11+50)*2=122",
    );

    // 3. Exported signature edit in pkg-core invalidates pkg-core, pkg-mid, and pkg-app in the rebuild plan.
    writeText(
      coreFile,
      [
        "export function computeCore(x: i64): i64 {",
        "  return x + 50;",
        "}",
        "export function bonusCore(): i64 {",
        "  return 5;",
        "}",
        "",
      ].join("\n"),
    );

    const prevCacheEntries = parsePackageCache(readFileSync(incr.cachePath, "utf8"));
    let prevFpMap = new Map<string, PackageFingerprint>();
    for (const e of prevCacheEntries) {
      prevFpMap.set(e.name, {
        name: e.name.clone(),
        sourceHash: e.sourceHash.clone(),
        interfaceHash: e.interfaceHash.clone(),
        fileCount: e.fileCount,
      });
    }
    let nextFpMap = new Map<string, PackageFingerprint>();
    nextFpMap.set(
      "pkg-core",
      computePackageInterfaceHash("pkg-core", [
        { path: "lib.fsh", src: readFileSync(coreFile, "utf8") },
      ]),
    );
    nextFpMap.set("pkg-mid", prevFpMap.get("pkg-mid")!.clone());
    nextFpMap.set("pkg-app", prevFpMap.get("pkg-app")!.clone());
    const wsGraph: WorkspacePackageGraph = {
      rootDir: root,
      packages: [
        { name: "pkg-core", dir: coreDir, files: ["lib.fsh"], dependsOn: [] },
        { name: "pkg-mid", dir: midDir, files: ["lib.fsh"], dependsOn: ["pkg-core"] },
        { name: "pkg-app", dir: appDir, files: ["main.fsh"], dependsOn: ["pkg-mid"] },
      ],
    };
    const sigPlan = planPackageRebuild(wsGraph, prevFpMap, nextFpMap);
    assert(sigPlan.ok === true, "signature-edit rebuild plan succeeded");
    same(
      sigPlan.toRebuild.join(","),
      "pkg-core,pkg-mid,pkg-app",
      "exported signature edit in pkg-core invalidates pkg-core, pkg-mid, and pkg-app",
    );
    same(sigPlan.skipped.join(","), "", "no packages skipped on interface edit");
  } catch (e) {
    assert(false, `unexpected error: ${(e as { message: string }).message}`);
  } finally {
    removed(root);
  }
});
