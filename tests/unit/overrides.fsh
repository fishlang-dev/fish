// Tests for `[overrides]` in `fish.toml`: parsing, schema parity, direct and transitive
// replacement (version, path, git), root/workspace-only enforcement, lockfile round-trip,
// `fishc tree` / `fishc why` marking, unused-override warnings, and `fishc publish` refusal.
import { spawnSync } from "std:child_process";
import { createHash } from "std:crypto";
import {
  existsSync,
  mkdirSync,
  realpathSync,
  writeFileSync,
} from "std:fs";
import { dirname, join } from "std:path";
import { gzipSync } from "std:zlib";
import {
  drawTree,
  graphOf,
  LOCKFILE,
  resolvePackagesWithWarnings,
  type Graph,
  type Package,
} from "../../src/dependencies.fsh";
import {
  manifestCompletions,
  manifestHover,
} from "../../src/lsp_manifest.fsh";
import { readManifest, type Manifest } from "../../src/manifest.fsh";
import {
  MANIFEST_SECTIONS,
  manifestSectionIndex,
} from "../../src/manifest_schema.fsh";
import type { Locking } from "../../src/program.fsh";
import { pack, type Packed } from "../../src/publish.fsh";
import { tar } from "../../src/tar.fsh";
import { readWorkspace, type Workspace } from "../../src/workspace.fsh";
import { read, same, scratch, text } from "./support.fsh";

function writeFile(path: string, contents: string): void {
  try {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function writeFiles(
  root: string,
  name: string,
  all: Ref<[string, string][]>,
): string {
  const at = join(root, name);
  for (const [path, contents] of all) writeFile(join(at, path), contents);
  return at;
}

function real(path: string): string {
  try {
    return realpathSync(path);
  } catch (e) {
    assert(false, `can't realpath ${path}: ${e.message}`);
    return path;
  }
}

function gitIn(at: string, args: string[]): string {
  return text(
    spawnSync("git", ["-c", "user.name=t", "-c", "user.email=t@t", ...args], {
      cwd: at,
    }).stdout,
  ).trim();
}

function gitRepo(
  root: string,
  name: string,
  all: Ref<[string, string][]>,
): [string, string] {
  const at = writeFiles(root, name, all);
  gitIn(at, ["init", "-q"]);
  gitIn(at, ["add", "."]);
  gitIn(at, ["commit", "-q", "-m", "init"]);
  return [at, gitIn(at, ["rev-parse", "HEAD"])];
}

// Create a local git-backed registry index holding the given packages.
type RegPkg = {
  name: string;
  version: string;
  deps: [string, string][];
  libSrc: string;
};

function makeRegistry(root: string, pkgs: Ref<RegPkg[]>): string {
  const idx = join(root, "registry");
  const archives = join(root, "archives");
  try {
    mkdirSync(idx, { recursive: true });
    mkdirSync(archives, { recursive: true });
    writeFile(
      join(idx, "config.json"),
      JSON.stringify({
        dl: `file://${archives}/{name}-{version}.tar.gz`,
      }) + "\n",
    );
    let byName = new Map<string, string[]>();
    for (const p of pkgs) {
      let depLines: string[] = [];
      let depObj: { [k: string]: string } = {};
      for (const [dn, dr] of p.deps) {
        depLines.push(`${dn} = ${JSON.stringify(dr)}`);
        depObj[dn] = dr;
      }
      const toml =
        `[package]\nname = ${JSON.stringify(p.name)}\nversion = ${JSON.stringify(p.version)}\n` +
        (depLines.length > 0 ? `[dependencies]\n${depLines.join("\n")}\n` : "");
      const enc = new TextEncoder();
      const tgz = new Uint8Array(
        gzipSync(
          tar([
            { path: "fish.toml", data: enc.encode(toml), executable: false },
            {
              path: "src/lib.fsh",
              data: enc.encode(p.libSrc),
              executable: false,
            },
          ]),
          { level: 9 },
        ),
      );
      const sha256 = createHash("sha256").update(tgz.slice()).digest("hex");
      writeFileSync(join(archives, `${p.name}-${p.version}.tar.gz`), tgz);
      const line = JSON.stringify({
        schemaVersion: 2,
        name: p.name,
        version: p.version,
        dependencies: depObj,
        sha256,
        yanked: false,
        unsafe: false,
        description: `test ${p.name}`,
      });
      const had = byName.get(p.name);
      let lines: string[] = had !== undefined ? [...had] : [];
      lines.push(line);
      byName.set(p.name, lines);
    }
    for (const [name, lines] of byName) {
      writeFile(join(idx, name.slice(0, 2), name), lines.join("\n") + "\n");
    }
  } catch (e) {
    assert(false, `makeRegistry failed: ${e.message}`);
  }
  gitIn(idx, ["init", "-q"]);
  gitIn(idx, ["add", "."]);
  gitIn(idx, ["commit", "-q", "-m", "index"]);
  return idx;
}

function parseManifestOk(src: string, dir: string): Manifest {
  try {
    return readManifest(src, dir);
  } catch (e) {
    assert(false, `readManifest failed: ${e.message}`);
    return {
      name: "",
      version: "0.0.0",
      entry: "src/main.fsh",
      lib: "src/lib.fsh",
      edition: "native",
      capabilities: [],
      dependencies: [],
      dir,
    };
  }
}

function resolveOk(
  entry: string,
  locked: boolean,
  offline: boolean = false,
): { packages: Package[]; warnings: string[] } {
  const opt: Locking = { locked, offline };
  try {
    const res = resolvePackagesWithWarnings(entry, opt);
    assert(res !== undefined, `resolvePackagesWithWarnings returned undefined for ${entry}`);
    return res!;
  } catch (e) {
    assert(false, `resolvePackagesWithWarnings failed: ${e.message}`);
    return { packages: [], warnings: [] };
  }
}

function readWsOk(file: string): Workspace {
  try {
    return readWorkspace(file);
  } catch (e) {
    assert(false, `readWorkspace failed: ${e.message}`);
    return {
      dir: "",
      file,
      members: [],
      typescript: [],
      dependencies: [],
      overrides: [],
    };
  }
}

function packOk(file: string): Packed {
  try {
    return pack(file);
  } catch (e) {
    assert(false, `pack failed: ${e.message}`);
    return {
      manifest: parseManifestOk('[package]\nname = "x"\nversion = "0.0.0"\n', ""),
      bytes: new Uint8Array(0),
      sha256: "",
      file: "",
      files: [],
      unsafe: [],
      api: [],
      source: undefined,
    };
  }
}

function findPkg(
  packages: Ref<Package[]>,
  name: string,
): Ref<Package> | undefined {
  for (const p of packages) {
    if (p.manifest.name === name) return p;
  }
  return undefined;
}

function renderGraph(
  packages: Ref<Package[]>,
  rootDir: string,
  inverse: boolean,
  startDir: string,
): string {
  let g: Graph = {
    labels: new Map<string, string>(),
    dirs: new Map<string, string>(),
    edges: new Map<string, string[]>(),
  };
  graphOf(g, packages, rootDir, inverse);
  return drawTree(g, startDir).join("\n");
}

test("manifest parsing of [overrides] (version, path, git, subtable) and schema parity", () => {
  const idx = manifestSectionIndex("overrides");
  assert(idx >= 0, "overrides should be in MANIFEST_SECTIONS");
  const spec = MANIFEST_SECTIONS[idx as usize]!.clone();
  assert(spec.open === true, "overrides should be an open table");
  same(spec.entryKind ?? "", "dependency", "overrides entryKind");

  const src =
    '[package]\nname = "app"\nversion = "0.1.0"\n' +
    "[overrides]\n" +
    'alpha = "2.0.0"\n' +
    'beta = { path = "../beta-local" }\n' +
    'gamma = { git = "https://example.com/gamma.git", rev = "0123456" }\n' +
    "[overrides.delta]\n" +
    'version = "^3.1.0"\n';
  const m = parseManifestOk(src, "/tmp/app");
  assert(m.overrides !== undefined, "overrides parsed");
  same(`${m.overrides!.length}`, "4", "four overrides");
  const alpha = m.overrides!.find((d) => d.name === "alpha")!;
  assert("version" in alpha && alpha.version === "2.0.0", "version override");
  const beta = m.overrides!.find((d) => d.name === "beta")!;
  assert("path" in beta && beta.path === "../beta-local", "path override");
  const gamma = m.overrides!.find((d) => d.name === "gamma")!;
  assert(
    "git" in gamma &&
      gamma.git === "https://example.com/gamma.git" &&
      gamma.rev === "0123456",
    "git override",
  );
  const delta = m.overrides!.find((d) => d.name === "delta")!;
  assert(
    "version" in delta && delta.version === "^3.1.0",
    "subtable override",
  );

  // `workspace = true` is refused inside `[overrides]`.
  let rejectedWorkspace = false;
  try {
    const _bad = readManifest(
      '[package]\nname = "app"\nversion = "0.1.0"\n[overrides]\na = { workspace = true }\n',
      "/tmp/app",
    );
  } catch (_e) {
    rejectedWorkspace = true;
  }
  assert(rejectedWorkspace, "workspace = true in [overrides] should be refused");

  // LSP completion and hover recognize `[overrides]` and `[overrides.<pkg>]`.
  const inlineItems = manifestCompletions("[overrides]\nutil = { ", 1, 9);
  assert(
    inlineItems.some((it) => it.label === "path") &&
      inlineItems.some((it) => it.label === "version") &&
      inlineItems.some((it) => it.label === "git"),
    "LSP inline completions inside [overrides]",
  );
  const subItems = manifestCompletions("[overrides.util]\n", 1, 0);
  assert(
    subItems.some((it) => it.label === "path"),
    "LSP subtable completions inside [overrides.util]",
  );
  const hover = manifestHover("[overrides]\n", 0, 4);
  assert(
    hover !== undefined && hover!.value.includes("overrides"),
    "LSP hover on [overrides]",
  );
});

test("direct and transitive path and git overrides, lockfile round-trip, tree and why", () => {
  const root = scratch("fish-overrides-path-");
  const prevCache = process.env.FISH_CACHE_DIR;
  process.env.FISH_CACHE_DIR = join(root, "cache");
  try {
    writeFiles(root, "leaf-orig", [
      ["fish.toml", '[package]\nname = "leaf"\nversion = "1.0.0"\n'],
      ["src/lib.fsh", 'export function v(): string { return "orig"; }\n'],
    ]);
    const leafLocal = writeFiles(root, "leaf-local", [
      ["fish.toml", '[package]\nname = "leaf"\nversion = "1.0.1"\n'],
      ["src/lib.fsh", 'export function v(): string { return "local"; }\n'],
    ]);
    writeFiles(root, "mid", [
      [
        "fish.toml",
        '[package]\nname = "mid"\nversion = "0.1.0"\n[dependencies]\nleaf = { path = "../leaf-orig" }\n',
      ],
      [
        "src/lib.fsh",
        'import { v } from "leaf";\nexport function m(): string { return v(); }\n',
      ],
    ]);
    writeFiles(root, "direct-orig", [
      ["fish.toml", '[package]\nname = "direct"\nversion = "1.0.0"\n'],
      ["src/lib.fsh", 'export function d(): string { return "orig"; }\n'],
    ]);
    const [directGit, directRev] = gitRepo(root, "direct-git", [
      ["fish.toml", '[package]\nname = "direct"\nversion = "1.2.0"\n'],
      ["src/lib.fsh", 'export function d(): string { return "git"; }\n'],
    ]);
    const app = writeFiles(root, "app", [
      [
        "fish.toml",
        `[package]\nname = "app"\nversion = "0.1.0"\n[dependencies]\nmid = { path = "../mid" }\ndirect = { path = "../direct-orig" }\n[overrides]\nleaf = { path = "../leaf-local" }\ndirect = { git = ${JSON.stringify(directGit)}, rev = ${JSON.stringify(directRev)} }\n`,
      ],
      [
        "src/main.fsh",
        'import { m } from "mid";\nimport { d } from "direct";\nfunction main() { console.log(m() + d()); }\n',
      ],
    ]);

    const res = resolveOk(join(app, "src/main.fsh"), false);
    same(`${res.warnings.length}`, "0", "no unused override warnings");

    const leafPkg = findPkg(res.packages, "leaf")!;
    same(
      leafPkg.dir,
      real(leafLocal),
      "transitive dep leaf resolved to overridden path",
    );
    assert(leafPkg.overridden === true, "leaf marked overridden");

    const directPkg = findPkg(res.packages, "direct")!;
    assert(directPkg.git !== undefined, "direct resolved to git override");
    same(directPkg.git!.commit, directRev, "direct git commit");
    assert(directPkg.overridden === true, "direct marked overridden");

    const midPkg = findPkg(res.packages, "mid")!;
    assert(midPkg.overridden !== true, "mid is not overridden");

    // Lockfile records overridden sources and provenance.
    const lockPath = join(app, LOCKFILE);
    assert(existsSync(lockPath), "fish.lock written");
    const lockText = read(lockPath);
    assert(
      lockText.includes('name = "leaf"') &&
        lockText.includes("leaf-local") &&
        lockText.includes("overridden = true"),
      `lockfile should record leaf override:\n${lockText}`,
    );
    assert(
      lockText.includes('name = "direct"') &&
        lockText.includes(`git+${directGit}#${directRev}`),
      `lockfile should record direct git override:\n${lockText}`,
    );

    // Locked round-trip succeeds with the same manifest.
    const lockedRes = resolveOk(join(app, "src/main.fsh"), true);
    same(
      findPkg(lockedRes.packages, "leaf")!.dir,
      real(leafLocal),
      "locked round-trip preserves leaf override",
    );

    // Tree and why output mark overridden packages clearly.
    const appReal = real(app);
    const treeOut = renderGraph(res.packages, appReal, false, appReal);
    assert(
      treeOut.includes("leaf 1.0.1 (path ../leaf-local) (overridden)"),
      `tree should mark leaf overridden:\n${treeOut}`,
    );
    assert(
      treeOut.includes(
        `direct 1.2.0 (git ${directGit}#${directRev.slice(0, 7)}) (overridden)`,
      ),
      `tree should mark direct overridden:\n${treeOut}`,
    );
    assert(
      !treeOut.includes("mid 0.1.0 (path ../mid) (overridden)"),
      `tree should not mark mid overridden:\n${treeOut}`,
    );

    const whyOut = renderGraph(res.packages, appReal, true, leafPkg.dir);
    assert(
      whyOut.includes("leaf 1.0.1 (path ../leaf-local) (overridden)"),
      `why should mark leaf overridden:\n${whyOut}`,
    );
    assert(
      whyOut.includes("mid 0.1.0 (path ../mid)"),
      `why should trace through mid:\n${whyOut}`,
    );
  } finally {
    if (prevCache === undefined) delete process.env.FISH_CACHE_DIR;
    else process.env.FISH_CACHE_DIR = prevCache;
  }
});

test("transitive registry override by version and by path, plus offline locked round-trip", () => {
  const root = scratch("fish-overrides-reg-");
  const prevCache = process.env.FISH_CACHE_DIR;
  process.env.FISH_CACHE_DIR = join(root, "cache");
  try {
    const reg = makeRegistry(root, [
      {
        name: "leaf",
        version: "1.0.0",
        deps: [],
        libSrc: 'export function tag(): string { return "1.0.0"; }\n',
      },
      {
        name: "leaf",
        version: "2.0.0",
        deps: [],
        libSrc: 'export function tag(): string { return "2.0.0"; }\n',
      },
      {
        name: "mid",
        version: "1.0.0",
        deps: [["leaf", "^1.0.0"]],
        libSrc:
          'import { tag } from "leaf";\nexport function mid(): string { return tag(); }\n',
      },
    ]);

    // 1. Override transitive registry dep `leaf` to version 2.0.0 (outside `mid`'s ^1.0.0 range).
    const appVer = writeFiles(root, "app-ver", [
      [
        "fish.toml",
        `[package]\nname = "app-ver"\nversion = "0.1.0"\n[registry]\nurl = ${JSON.stringify(reg)}\n[dependencies]\nmid = "^1.0.0"\n[overrides]\nleaf = "2.0.0"\n`,
      ],
      [
        "src/main.fsh",
        'import { mid } from "mid";\nfunction main() { console.log(mid()); }\n',
      ],
    ]);
    const resVer = resolveOk(join(appVer, "src/main.fsh"), false);
    same(
      `${resVer.warnings.length}`,
      "0",
      "no unused warnings for version override",
    );
    const leafVer = findPkg(resVer.packages, "leaf")!;
    assert(leafVer.registry !== undefined, "leaf from registry");
    same(leafVer.registry!.version, "2.0.0", "leaf overridden to 2.0.0");
    assert(leafVer.overridden === true, "leaf marked overridden");

    const verLock = read(join(appVer, LOCKFILE));
    assert(
      verLock.includes('name = "leaf"') &&
        verLock.includes('version = "2.0.0"') &&
        verLock.includes("overridden = true"),
      `lockfile should keep overridden version:\n${verLock}`,
    );

    // Offline + locked re-resolution succeeds from lock + cache.
    const resVerOffline = resolveOk(join(appVer, "src/main.fsh"), true, true);
    same(
      findPkg(resVerOffline.packages, "leaf")!.registry!.version,
      "2.0.0",
      "offline locked round-trip keeps overridden version",
    );

    const verTree = renderGraph(
      resVer.packages,
      real(appVer),
      false,
      real(appVer),
    );
    assert(
      verTree.includes("leaf 2.0.0 (overridden)"),
      `tree marks registry override:\n${verTree}`,
    );

    // 2. Override transitive registry dep `leaf` with a local path.
    const localLeaf = writeFiles(root, "local-leaf", [
      ["fish.toml", '[package]\nname = "leaf"\nversion = "9.9.9"\n'],
      ["src/lib.fsh", 'export function tag(): string { return "local"; }\n'],
    ]);
    const appPath = writeFiles(root, "app-path", [
      [
        "fish.toml",
        `[package]\nname = "app-path"\nversion = "0.1.0"\n[registry]\nurl = ${JSON.stringify(reg)}\n[dependencies]\nmid = "^1.0.0"\n[overrides]\nleaf = { path = "../local-leaf" }\n`,
      ],
      [
        "src/main.fsh",
        'import { mid } from "mid";\nfunction main() { console.log(mid()); }\n',
      ],
    ]);
    const resPath = resolveOk(join(appPath, "src/main.fsh"), false);
    same(
      `${resPath.warnings.length}`,
      "0",
      "no unused warnings for path override",
    );
    const leafPathPkg = findPkg(resPath.packages, "leaf")!;
    same(
      leafPathPkg.dir,
      real(localLeaf),
      "transitive registry dep overridden by local path",
    );
    assert(leafPathPkg.overridden === true, "local path override marked");
    const pathLock = read(join(appPath, LOCKFILE));
    assert(
      pathLock.includes('name = "leaf"') &&
        pathLock.includes("local-leaf") &&
        pathLock.includes("overridden = true"),
      `lockfile keeps path override of registry dep:\n${pathLock}`,
    );
  } finally {
    if (prevCache === undefined) delete process.env.FISH_CACHE_DIR;
    else process.env.FISH_CACHE_DIR = prevCache;
  }
});

test("root and workspace-only enforcement: transitive and member [overrides] are ignored", () => {
  const root = scratch("fish-overrides-scope-");
  const leafOrig = writeFiles(root, "leaf-orig", [
    ["fish.toml", '[package]\nname = "leaf"\nversion = "1.0.0"\n'],
    ["src/lib.fsh", 'export function v(): string { return "orig"; }\n'],
  ]);
  writeFiles(root, "leaf-hijack", [
    ["fish.toml", '[package]\nname = "leaf"\nversion = "9.0.0"\n'],
    ["src/lib.fsh", 'export function v(): string { return "hijack"; }\n'],
  ]);
  // Transitive dependency tries to override `leaf`, which must be ignored.
  writeFiles(root, "mid", [
    [
      "fish.toml",
      '[package]\nname = "mid"\nversion = "0.1.0"\n[dependencies]\nleaf = { path = "../leaf-orig" }\n[overrides]\nleaf = { path = "../leaf-hijack" }\n',
    ],
    [
      "src/lib.fsh",
      'import { v } from "leaf";\nexport function m(): string { return v(); }\n',
    ],
  ]);
  const app = writeFiles(root, "app", [
    [
      "fish.toml",
      '[package]\nname = "app"\nversion = "0.1.0"\n[dependencies]\nmid = { path = "../mid" }\n',
    ],
    [
      "src/main.fsh",
      'import { m } from "mid";\nfunction main() { console.log(m()); }\n',
    ],
  ]);
  const res = resolveOk(join(app, "src/main.fsh"), false);
  const leafPkg = findPkg(res.packages, "leaf")!;
  same(
    leafPkg.dir,
    real(leafOrig),
    "transitive dependency [overrides] is ignored",
  );
  assert(leafPkg.overridden !== true, "leaf is not marked overridden");

  // Workspace root [overrides] applies to members; member [overrides] is ignored.
  const wsLeafAlt = writeFiles(root, "ws-leaf-alt", [
    ["fish.toml", '[package]\nname = "leaf"\nversion = "2.0.0"\n'],
    ["src/lib.fsh", 'export function v(): string { return "ws-alt"; }\n'],
  ]);
  const wsRoot = writeFiles(root, "ws", [
    [
      "fish.toml",
      '[workspace]\nmembers = ["member-a"]\n[overrides]\nleaf = { path = "../ws-leaf-alt" }\n',
    ],
    [
      "member-a/fish.toml",
      '[package]\nname = "member-a"\nversion = "0.1.0"\n[dependencies]\nleaf = { path = "../../leaf-orig" }\n[overrides]\nleaf = { path = "../../leaf-hijack" }\n',
    ],
    [
      "member-a/src/main.fsh",
      'import { v } from "leaf";\nfunction main() { console.log(v()); }\n',
    ],
  ]);
  const ws = readWsOk(join(wsRoot, "fish.toml"));
  same(`${ws.overrides.length}`, "1", "workspace root parsed overrides");
  const wsRes = resolveOk(join(wsRoot, "member-a/src/main.fsh"), false);
  same(`${wsRes.warnings.length}`, "0", "workspace override matched");
  const wsLeaf = findPkg(wsRes.packages, "leaf")!;
  same(
    wsLeaf.dir,
    real(wsLeafAlt),
    "workspace root override applies instead of member override",
  );
  assert(wsLeaf.overridden === true, "workspace override marked overridden");
});

test("warning on unused [overrides] entry", () => {
  const root = scratch("fish-overrides-warn-");
  writeFiles(root, "used-dep", [
    ["fish.toml", '[package]\nname = "used-dep"\nversion = "1.0.0"\n'],
    ["src/lib.fsh", "export const x: i64 = 1;\n"],
  ]);
  const app = writeFiles(root, "app", [
    [
      "fish.toml",
      '[package]\nname = "app"\nversion = "0.1.0"\n[dependencies]\nused-dep = { path = "../used-dep" }\n[overrides]\nghost = { path = "../used-dep" }\n',
    ],
    [
      "src/main.fsh",
      'import { x } from "used-dep";\nfunction main() { console.log(x); }\n',
    ],
  ]);
  const res = resolveOk(join(app, "src/main.fsh"), false);
  same(`${res.warnings.length}`, "1", "one unused override warning");
  assert(
    res.warnings[0]!.includes("ghost") &&
      res.warnings[0]!.includes("[overrides]"),
    `warning mentions unused override name: ${res.warnings[0]!}`,
  );
});

test("fishc publish refuses packages with [overrides] or workspace [overrides]", () => {
  const root = scratch("fish-overrides-publish-");
  const [pkgWithOv] = gitRepo(root, "pkg-ov", [
    [
      "fish.toml",
      '[package]\nname = "pkg-ov"\nversion = "1.0.0"\ndescription = "test"\nlicense = "MIT"\n[overrides]\nsome-dep = "2.0.0"\n',
    ],
    ["src/lib.fsh", "export function ok(): i64 { return 1; }\n"],
  ]);
  let err1 = "";
  try {
    const _p = pack(join(pkgWithOv, "fish.toml"));
  } catch (e) {
    err1 = (e as Error).message;
  }
  assert(
    err1.includes("[overrides]"),
    `pack should refuse package with [overrides], got: ${err1}`,
  );

  // Workspace member inheriting workspace [overrides] is also refused by publish.
  const [wsDir] = gitRepo(root, "ws-pub", [
    [
      "fish.toml",
      '[workspace]\nmembers = ["member"]\n[overrides]\nsome-dep = "2.0.0"\n',
    ],
    [
      "member/fish.toml",
      '[package]\nname = "member"\nversion = "1.0.0"\ndescription = "test"\nlicense = "MIT"\n',
    ],
    ["member/src/lib.fsh", "export function ok(): i64 { return 1; }\n"],
  ]);
  let err2 = "";
  try {
    const _p = pack(join(wsDir, "member/fish.toml"));
  } catch (e) {
    err2 = (e as Error).message;
  }
  assert(
    err2.includes("[overrides]") && err2.includes("workspace"),
    `pack should refuse workspace member under workspace [overrides], got: ${err2}`,
  );

  // Clean package without [overrides] still packs cleanly.
  const [cleanDir] = gitRepo(root, "pkg-clean", [
    [
      "fish.toml",
      '[package]\nname = "pkg-clean"\nversion = "1.0.0"\ndescription = "test"\nlicense = "MIT"\n',
    ],
    ["src/lib.fsh", "export function ok(): i64 { return 1; }\n"],
  ]);
  const packed = packOk(join(cleanDir, "fish.toml"));
  same(packed.manifest.name, "pkg-clean", "clean package packs normally");
});
