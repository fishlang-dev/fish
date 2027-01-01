import { spawnSync, which } from "std:child_process";
import { createHash, randomUUID } from "std:crypto";
import {
  closeSync,
  existsSync,
  fstatSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  openSync,
  readdirSync,
  readFileSync,
  readlinkSync,
  readSync,
  realpathSync,
  renameSync,
  rmSync,
  statSync,
  writeFileSync,
} from "std:fs";
import { basename, dirname, join, relative, resolve } from "std:path";
import { tmpdir } from "std:os";
import { fileURLToPath } from "std:url";
import { gunzipSync } from "std:zlib";
import { catalogued, CompileError } from "./diag.fsh";
import { firstLine, git as run, gitWith, isLocalGit } from "./git.fsh";
import {
  openIndex,
  registryUrl,
  resolveVersions,
  Unresolved,
  type Index,
  type IndexEntry,
  type Request,
} from "./registry_index.fsh";
import {
  compare,
  formatVersion,
  maxSatisfying,
  parseRange,
  parseVersion,
  satisfies,
  type Range,
  type Version,
} from "./semver.fsh";
import { untar, type TarFile } from "./tar.fsh";
import { walkWhile } from "./nodes.fsh";
import { parse, type Stmt } from "./parser.fsh";
import type { Locking } from "./program.fsh";
import {
  fieldError,
  findManifest,
  inManifest,
  MANIFEST,
  parseToml,
  type Dependency,
  type Manifest,
  type Table,
  type TomlValue,
} from "./manifest.fsh";
import { workspaceOf, loadManifest } from "./workspace.fsh";
import { cacheDir } from "./target.fsh";
import { scratchDir } from "./objectcache.fsh";
import {
  fetchWithAuth,
  redactSecret,
  resolveRegistryToken,
  sanitizeUrl,
} from "./registry_auth.fsh";
import {
  activeVendorDir,
  checksumOf,
  vendoredFishDir,
} from "./vendor.fsh";

export { checksumOf } from "./vendor.fsh";

// A Fish package of a program: its manifest, its real directory, the packages its dependencies
// name, by the names it imports them under, each by its directory, and for one from git, the
// commit it was fetched at. `devDeps` is its dev-dependencies the same way, resolved only for the
// program's own packages, and only its tests import them.
export type Package = {
  manifest: Manifest;
  dir: string;
  deps: Map<string, string>;
  devDeps: Map<string, string>;
  git?: { url: string; commit: string };
  registry?: { url: string; version: string; unsafe: boolean };
  overridden?: boolean;
};

// An active `[overrides]` entry from the root package or workspace root.
type ActiveOverride = {
  dep: Dependency;
  fromDir: string;
  file: string;
};

// Where in which manifest a dependency is written, for an error about it.
type Blame = { file: string; start: usize; end: usize };

// An error about a dependency, shown against the manifest that lists it.
/** @throws {IoError} */
function failure(at: Ref<Blame>, message: string): CompileError {
  return inManifest(
    new CompileError("E0906", message, at.start, at.end),
    at.file,
  );
}

// An error about a dependency, the catalog's `key` with `args`, shown against the manifest that
// lists it.
/** @throws {IoError} */
function refused(at: Ref<Blame>, key: string, args: string[]): CompileError {
  return inManifest(catalogued("E0906", key, args, at.start, at.end), at.file);
}

// A registry dependency of one of the program's own packages, by the package's place, and where
// it is written; `dev` when it is a dev-dependency.
type Wanted = {
  pkg: usize;
  name: string;
  version: string;
  blame: Blame;
  dev: boolean;
};

// A registry package resolution chose: from the index, with its listed dependencies, or from the
// lock and cache, whose own manifest was checked against the index when it was first unpacked.
type Chosen = {
  name: string;
  text: string;
  deps?: Map<string, string>;
  unsafe: boolean;
  dir?: string;
  entry?: IndexEntry;
};

// The packages found so far, the program's own first, each by its directory and by its name.
class Resolver {
  packages: Package[] = [];
  byDir = new Map<string, usize>();
  byName = new Map<string, usize>();
  // Registry dependencies wait until every range on each name is known, then take one version.
  wanted: Wanted[] = [];
  // Where fish.lock is: the workspace's root, or the package's own directory.
  lockDir: string = "";
  // Active vendor directory when `vendor/vendor.toml` exists for this workspace/package.
  vendorDir: string | undefined = undefined;
  // `--offline`: what isn't in the cache is refused rather than fetched.
  offline = false;
  // The directories of the program's own packages: the one built and its workspace's members.
  own = new Set<string>();
  // Active `[overrides]` entries from the root package or workspace root, by package name.
  overrides = new Map<string, ActiveOverride>();
  // Names of `[overrides]` entries that matched at least one package in the resolved graph.
  usedOverrides = new Set<string>();

  add(this: Mut<this>, pkg: Package): usize {
    const at = this.packages.length;
    this.byDir.set(pkg.dir, at);
    this.packages.push(pkg);
    return at;
  }

  take(this: Own<this>): Package[] {
    return this.packages;
  }

  /** @throws {CompileError | Error | IoError} */
  private resolvePathOrGit(
    this: Mut<this>,
    dep: Ref<Dependency>,
    fromDir: string,
    blame: Ref<Blame>,
    chain: usize[],
    pkgName: string,
    overridden: boolean,
  ): usize {
    let dir: string;
    let git: { url: string; commit: string } | undefined = undefined;
    if ("path" in dep) dir = located(fromDir, dep, blame);
    else if ("git" in dep) {
      if (this.vendorDir !== undefined) {
        const [d, g] = fromVendoredGit(
          this.lockDir,
          this.vendorDir!,
          dep,
          blame,
        );
        dir = d;
        git = g;
      } else {
        const [d, g] = fetched(dep, blame, this.offline);
        dir = d;
        git = g;
      }
    } else
      throw new Error(
        `'${dep.name}' from the workspace reached resolution unreplaced`,
      );
    for (let i: usize = 0; i < chain.length; i++) {
      if (this.packages[chain[i]!]!.dir !== dir) continue;
      let names: string[] = [];
      for (let k = i; k < chain.length; k++)
        names.push(this.packages[chain[k]!]!.manifest.name);
      throw refused(blame, "dependencies.cycle", [
        dep.name,
        pkgName,
        names.join(" -> "),
      ]);
    }
    // One commit is one package, however much of its hash a manifest wrote.
    let found = this.byDir.get(dir);
    if (found === undefined && git !== undefined) {
      for (let i: usize = 0; i < this.packages.length; i++) {
        const other: Ref<{ url: string; commit: string } | undefined> =
          this.packages[i]!.git;
        if (
          other !== undefined &&
          other.url === git.url &&
          other.commit === git.commit
        ) {
          found = i;
          break;
        }
      }
    }
    if (found === undefined) {
      if (git !== undefined && !existsSync(join(dir, MANIFEST)))
        throw refused(blame, "dependencies.gitNoManifest", [
          git.url,
          MANIFEST,
        ]);
      const manifest = loadManifest(join(dir, MANIFEST), "lib");
      named(manifest.name, dir, dep.name, fromDir, blame);
      const other = this.byName.get(dep.name);
      if (other !== undefined)
        throw refused(blame, "dependencies.twoPlaces", [
          dep.name,
          relative(fromDir, this.packages[other]!.dir),
          relative(fromDir, dir),
        ]);
      const made = this.add({
        manifest,
        dir,
        deps: new Map<string, string>(),
        devDeps: new Map<string, string>(),
        git,
        overridden: overridden ? true : undefined,
      });
      this.byName.set(dep.name, made);
      this.visit(made, chain);
      found = made;
    } else if (overridden) {
      this.packages[found]!.overridden = true;
    }
    named(
      this.packages[found]!.manifest.name,
      this.packages[found]!.dir,
      dep.name,
      fromDir,
      blame,
    );
    return found;
  }

  // Each package's dependencies come from its own manifest; a package reached twice from the
  // same place is one package. One of the program's own packages brings its dev-dependencies too.
  /** @throws {CompileError | Error | IoError} */
  visit(this: Mut<this>, at: usize, path: usize[]): void {
    const dev = this.own.has(this.packages[at]!.dir);
    let deps: [Dependency, boolean][] = [];
    for (const d of this.packages[at]!.manifest.dependencies)
      deps.push([d.clone(), false]);
    const devs: Ref<Dependency[] | undefined> =
      this.packages[at]!.manifest.devDependencies;
    if (dev && devs !== undefined)
      for (const d of devs) deps.push([d.clone(), true]);
    const here = this.packages[at]!.dir;
    const pkgName = this.packages[at]!.manifest.name;
    const fromGit = this.packages[at]!.git !== undefined;
    for (const [dep, isDev] of deps) {
      const ov = this.overrides.get(dep.name);
      const isOverridden = ov !== undefined;
      if (isOverridden) this.usedOverrides.add(dep.name);
      const effectiveDep: Dependency =
        ov !== undefined ? ov.dep.clone() : dep.clone();
      const effectiveFrom = ov !== undefined ? ov.fromDir : here;
      const blame: Blame =
        ov !== undefined
          ? { file: ov.file, start: ov.dep.start, end: ov.dep.end }
          : { file: join(here, MANIFEST), start: dep.start, end: dep.end };
      // What a commit pins can't reach past it to files on this machine, unless overridden by root.
      if (!isOverridden && fromGit && "path" in effectiveDep)
        throw refused(blame, "dependencies.gitPath", [pkgName]);
      if ("version" in effectiveDep) {
        this.wanted.push({
          pkg: at,
          name: dep.name,
          version: effectiveDep.version,
          blame,
          dev: isDev,
        });
        continue;
      }
      let chain = [...path];
      chain.push(at);
      const found = this.resolvePathOrGit(
        effectiveDep,
        effectiveFrom,
        blame,
        chain,
        pkgName,
        isOverridden,
      );
      const target = this.packages[found]!.dir;
      if (isDev) this.packages[at]!.devDeps.set(dep.name, target);
      else this.packages[at]!.deps.set(dep.name, target);
    }
  }

  // The registry packages the program's own packages ask for, one version of each name, fetched
  // and linked to whoever asked; a registry package's own dependencies are all the registry's
  // unless overridden by the root package or workspace.
  /** @throws {CompileError | Error | IoError} */
  fromRegistry(this: Mut<this>, locking: Ref<Locking>): void {
    const batch = [...this.wanted];
    this.wanted = [];
    let versionOverrides = new Map<string, string>();
    let skipRegistry = new Set<string>();
    for (const [name, ov] of this.overrides) {
      if ("version" in ov.dep) versionOverrides.set(name, ov.dep.version);
      else skipRegistry.add(name);
    }
    let first = new Map<string, Blame>();
    let roots = new Map<string, Request[]>();
    let pending: Wanted[] = [];
    for (const w of batch) {
      const other = this.byName.get(w.name);
      if (other !== undefined) {
        if (this.packages[other]!.registry !== undefined) {
          const target = this.packages[other]!.dir;
          if (w.dev) this.packages[w.pkg]!.devDeps.set(w.name, target);
          else this.packages[w.pkg]!.deps.set(w.name, target);
          continue;
        }
        throw refused(w.blame, "dependencies.alsoRegistry", [
          w.name,
          relative(this.packages[w.pkg]!.dir, this.packages[other]!.dir),
        ]);
      }
      const askerName = this.packages[w.pkg]!.manifest.name;
      pending.push(w.clone());
      if (!first.has(w.name))
        first.set(w.name, {
          file: w.blame.file,
          start: w.blame.start,
          end: w.blame.end,
        });
      const had = roots.get(w.name);
      let asked: Request[] = had !== undefined ? had : [];
      asked.push({ range: w.version, by: askerName });
      roots.set(w.name, asked);
    }
    if (roots.size === 0) return;
    const root: Ref<Package> = this.packages[0]!;
    const url = registryUrl(root.manifest);
    const rootDir = this.lockDir;
    let lockedHere = lockedVersions(rootDir, url);
    const update: Ref<Set<string> | "all" | undefined> = locking.update;
    if (update === "all") lockedHere.clear();
    else if (update !== undefined)
      for (const name of update) lockedHere.delete(name);
    let pinned = new Map<string, string>();
    for (const [name, l] of lockedHere) pinned.set(name, l.version);
    const fixing =
      locking.fixAdvisories !== undefined && locking.fixAdvisories!.size > 0;
    // When a vendor directory is active, read every registry package from it and verify checksums
    // against fish.lock instead of consulting the global cache or the network.
    const vendorDir = this.vendorDir;
    let cached: Chosen[] | undefined = undefined;
    if (vendorDir !== undefined && update === undefined && !fixing) {
      try {
        cached = fromVendor(vendorDir!, roots, lockedHere);
      } catch (e) {
        throw blamed(first, e, undefined);
      }
    } else if (update === undefined && !fixing) {
      cached = fromLock(url, roots, lockedHere, versionOverrides, skipRegistry);
    }
    if (cached === undefined && this.offline)
      throw blamed(
        first,
        new Error(
          `${LOCKFILE} and the cache don't hold every registry package this build needs, and --offline keeps fishc from reading the registry; build once without --offline to fetch them`,
        ),
        undefined,
      );
    let chosen: Chosen[] = [];
    let index: Index | undefined = undefined;
    if (cached !== undefined) chosen = cached;
    else {
      try {
        // What the lock can't answer is asked of the index as it is now, not as it was last cloned.
        const opened = openIndex(url, true);
        const picked = resolveVersions(
          opened,
          roots,
          pinned,
          versionOverrides.clone(),
          skipRegistry.clone(),
          locking.fixAdvisories !== undefined
            ? locking.fixAdvisories!.clone()
            : new Set<string>(),
        );
        for (const name of [...picked.keys()]) {
          const e = picked.get(name)!;
          let deps = new Map<string, string>();
          for (const [k, v] of e.dependencies) deps.set(k, v);
          chosen.push({
            name: e.name,
            text: e.text,
            deps,
            unsafe: e.unsafe,
            entry: e,
          });
        }
        index = opened;
      } catch (e) {
        throw blamed(first, e, undefined);
      }
    }
    // One name, one package: a registry pick can't stand for the program's own or a path or git one.
    for (const entry of chosen) {
      const other = this.byName.get(entry.name);
      if (other !== undefined) {
        if (
          this.packages[other]!.registry !== undefined &&
          this.packages[other]!.registry!.version === entry.text
        )
          continue;
        const shown = relative(rootDir, this.packages[other]!.dir);
        throw blamed(
          first,
          new Error(
            `'${entry.name}' comes from the registry for a registry package's dependency, but already comes from '${shown !== "" ? shown : "."}' in this program`,
          ),
          entry.name,
        );
      }
    }
    let made = new Map<string, usize>();
    for (const entry of chosen) {
      const existing = this.byName.get(entry.name);
      if (existing !== undefined) {
        made.set(entry.name, existing);
        continue;
      }
      let dir = "";
      try {
        const known = entry.dir;
        const listed: Ref<IndexEntry | undefined> = entry.entry;
        if (known !== undefined) dir = known;
        else if (index !== undefined && listed !== undefined)
          dir = unpacked(index, listed);
      } catch (e) {
        throw blamed(
          first,
          e instanceof Error
            ? new Error(
                `can't use '${entry.name}' ${entry.text} from the registry: ${e.message}`,
              )
            : e,
          entry.name,
        );
      }
      const manifest = loadManifest(join(dir, MANIFEST), "lib");
      if (manifest.name !== entry.name || manifest.version !== entry.text)
        throw blamed(
          first,
          new Error(
            `the registry's archive of '${entry.name}' ${entry.text} holds '${manifest.name}' ${manifest.version}`,
          ),
          entry.name,
        );
      const outside = manifest.dependencies.find((d) => !("version" in d));
      if (outside !== undefined)
        throw blamed(
          first,
          new Error(
            `'${entry.name}' ${entry.text} from the registry depends on '${outside.name}' by path or git; a registry package depends only on the registry`,
          ),
          entry.name,
        );
      // Resolution followed the index's dependencies, so the archive must declare the same ones.
      let declared = new Map<string, string>();
      for (const d of manifest.dependencies)
        if ("version" in d) declared.set(d.name, d.version);
      const listed: Ref<Map<string, string> | undefined> = entry.deps;
      if (listed !== undefined) {
        let differ = declared.size !== listed.size;
        for (const [n, r] of listed) if (declared.get(n) !== r) differ = true;
        if (differ)
          throw blamed(
            first,
            new Error(
              `the registry lists other dependencies for '${entry.name}' ${entry.text} than its own ${MANIFEST} declares`,
            ),
            entry.name,
          );
      }
      const actualUnsafe = entry.unsafe || hasUnsafeSource(dir);
      const isOverridden = versionOverrides.has(entry.name);
      if (isOverridden) this.usedOverrides.add(entry.name);
      const at = this.add({
        manifest,
        dir,
        deps: new Map<string, string>(),
        devDeps: new Map<string, string>(),
        registry: { url, version: entry.text, unsafe: actualUnsafe },
        overridden: isOverridden ? true : undefined,
      });
      made.set(entry.name, at);
      this.byName.set(entry.name, at);
    }
    for (const at of made.values()) {
      const deps = [...this.packages[at]!.manifest.dependencies];
      for (const d of deps) {
        if (skipRegistry.has(d.name)) {
          const ov = this.overrides.get(d.name)!;
          this.usedOverrides.add(d.name);
          const ovBlame: Blame = {
            file: ov.file,
            start: ov.dep.start,
            end: ov.dep.end,
          };
          const found = this.resolvePathOrGit(
            ov.dep,
            ov.fromDir,
            ovBlame,
            [at],
            this.packages[at]!.manifest.name,
            true,
          );
          this.packages[at]!.deps.set(d.name, this.packages[found]!.dir);
        } else {
          const depIdx = made.get(d.name) ?? this.byName.get(d.name)!;
          const target = this.packages[depIdx]!.dir;
          this.packages[at]!.deps.set(d.name, target);
        }
      }
    }
    for (const w of pending) {
      const target = this.packages[made.get(w.name)!]!.dir;
      if (w.dev) this.packages[w.pkg]!.devDeps.set(w.name, target);
      else this.packages[w.pkg]!.deps.set(w.name, target);
    }
    // As with path and git packages, registry packages can't depend on each other in a cycle.
    let visiting: string[] = [];
    let done = new Set<string>();
    for (const at of made.values()) this.cycles(at, visiting, done, first);
  }

  /** @throws {CompileError | IoError} */
  private cycles(
    this: Mut<this>,
    at: usize,
    visiting: Mut<string[]>,
    done: Mut<Set<string>>,
    first: Ref<Map<string, Blame>>,
  ): void {
    const name = this.packages[at]!.manifest.name;
    const loop = visiting.indexOf(name);
    if (loop >= 0)
      throw blamed(
        first,
        new Error(
          `the registry packages ${[...visiting.slice(loop), name].join(" -> ")} depend on each other in a cycle`,
        ),
        visiting[0],
      );
    if (done.has(name)) return;
    visiting.push(name);
    const deps = [...this.packages[at]!.deps.values()];
    for (const dir of deps)
      this.cycles(this.byDir.get(dir)!, visiting, done, first);
    visiting.pop();
    done.add(name);
  }
}

// Whether any .fsh file under `dir` uses `unsafe` or `declare`.
/** @throws {IoError} */
function hasUnsafeSource(dir: string): boolean {
  let stack = [dir];
  while (stack.length > 0) {
    const at = stack.pop()!;
    for (const name of readdirSync(at)) {
      const full = join(at, name);
      const info = lstatSync(full);
      if (info.isDirectory()) {
        stack.push(full);
        continue;
      }
      if (!info.isFile() || !name.endsWith(".fsh")) continue;
      const src = readFileSync(full, "utf8");
      let program: Stmt[];
      try {
        program = parse(src, { last: 0 });
      } catch (e) {
        if (e instanceof CompileError) continue;
        throw e;
      }
      let found = false;
      walkWhile({ of: "stmts", node: program }, (n) => {
        if (found) return false;
        if (
          n.of === "stmt" &&
          (n.node.kind === "unsafe" || n.node.kind === "declare")
        ) {
          found = true;
          return false;
        }
        if (n.of === "expr" && n.node.kind === "unsafe") {
          found = true;
          return false;
        }
        return true;
      });
      if (found) return true;
    }
  }
  return false;
}

// The packages a program whose entry is `entry` is built from, the one holding the entry first,
// or none when no `fish.toml` is at or above it. Each package's dependencies come from its own
// manifest; a package reached twice from the same place is one package. `locking` says how the
// lockfile may change. Without `dev`, what only the first package's dev-dependencies reach is left out.
/** @throws {CompileError | Error | IoError} */
export function resolvePackages(
  entry: string,
  locking: Ref<Locking>,
  dev = true,
): Package[] | undefined {
  const r = resolved(entry, locking, dev);
  if (r === undefined) return undefined;
  for (const w of r.warnings) console.error(w);
  return r.packages;
}

// Resolves packages and returns any warnings (such as unused `[overrides]` entries) alongside them.
/** @throws {CompileError | Error | IoError} */
export function resolvePackagesWithWarnings(
  entry: string,
  locking: Ref<Locking>,
  dev = true,
): { packages: Package[]; warnings: string[] } | undefined {
  const r = resolved(entry, locking, dev);
  return r === undefined
    ? undefined
    : { packages: r.packages, warnings: r.warnings };
}

// What `fishc update` changes in `fish.lock`, a line for each package, as `lockChanges` writes them.
/** @throws {CompileError | Error | IoError} */
export function updateLock(entry: string, locking: Ref<Locking>): string[] {
  const r = resolved(entry, locking);
  return r === undefined
    ? []
    : lockChanges(r.lock.file, r.lock.had, r.lock.text);
}

// The result of running `fishc update`'s resolution: the lock change lines, the resulting
// version of each locked package, and the resolved package graph.
export type LockUpdate = {
  changes: string[];
  versions: Map<string, string>;
  packages: Package[];
};

/** @throws {CompileError | Error | IoError} */
export function updateLockDetails(
  entry: string,
  locking: Ref<Locking>,
): LockUpdate | undefined {
  const r = resolved(entry, locking);
  if (r === undefined) return undefined;
  return {
    changes: lockChanges(r.lock.file, r.lock.had, r.lock.text),
    versions: shownVersions(r.lock.file, r.lock.text),
    packages: r.packages,
  };
}

// The C libraries a program links: `given`, as `--link` names them, then each package's `links`, in
// the packages' order, which puts a dependent before what it depends on, as static libraries need.
export function packageLinks(
  packages: Ref<Package[] | undefined>,
  given: Ref<string[]>,
): string[] {
  let out = [...given];
  if (packages === undefined) return out;
  for (const p of packages) {
    if (p.manifest.links === undefined) continue;
    for (const l of p.manifest.links!)
      if (!out.includes(`${l}`)) out.push(`${l}`);
  }
  return out;
}

// The packages, as resolvePackages gives them, and the lock as it was and as it is now.
/** @throws {CompileError | Error | IoError} */
function resolved(
  entry: string,
  locking: Ref<Locking>,
  dev = true,
): { packages: Package[]; lock: Written; warnings: string[] } | undefined {
  const file = findManifest(dirname(resolve(entry)));
  if (file === undefined) return undefined;
  let r = new Resolver();
  r.offline = locking.offline === true;
  const manifest = loadManifest(file);
  const name = manifest.name;
  const dir = realpathSync(dirname(file));
  // Every member of a workspace is resolved with the one being built, so they share one version of
  // each registry package and one lock.
  const ws = workspaceOf(dir);
  r.lockDir = ws !== undefined ? ws.dir : dir;
  // `[overrides]` applies only from the workspace root (when in a workspace) or the root package.
  if (ws !== undefined) {
    for (const o of ws.overrides)
      r.overrides.set(o.name, {
        dep: o.clone(),
        fromDir: ws.dir,
        file: ws.file,
      });
  } else if (manifest.overrides !== undefined) {
    const rootFile = join(dir, MANIFEST);
    for (const o of manifest.overrides!)
      r.overrides.set(o.name, {
        dep: o.clone(),
        fromDir: dir,
        file: rootFile,
      });
  }
  const root = r.add({
    manifest,
    dir,
    deps: new Map<string, string>(),
    devDeps: new Map<string, string>(),
  });
  r.byName.set(name, root);
  r.vendorDir = activeVendorDir(r.lockDir);
  let own = new Set<string>([dir]);
  if (ws !== undefined) for (const m of ws.members) own.add(m.dir);
  r.own = own.clone();
  r.visit(root, []);
  if (ws !== undefined) {
    for (const m of ws.members) {
      if (r.byDir.has(m.dir)) continue;
      const other = r.byName.get(m.name);
      if (other !== undefined)
        throw inManifest(
          catalogued(
            "E0906",
            "dependencies.memberName",
            [m.name, relative(ws.dir, r.packages[other]!.dir)],
            0,
            1,
          ),
          ws.file,
        );
      const at = r.add({
        manifest: loadManifest(join(m.dir, MANIFEST)),
        dir: m.dir,
        deps: new Map<string, string>(),
        devDeps: new Map<string, string>(),
      });
      r.byName.set(m.name, at);
      r.visit(at, []);
    }
  }
  while (r.wanted.length > 0) r.fromRegistry(locking);
  let warnings: string[] = [];
  let unusedNames: string[] = [];
  for (const ovName of r.overrides.keys()) {
    if (!r.usedOverrides.has(ovName)) unusedNames.push(ovName);
  }
  unusedNames.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  for (const ovName of unusedNames)
    warnings.push(
      `warning: [overrides] entry '${ovName}' matched no package in the dependency graph`,
    );
  const lockDir = r.lockDir;
  const all = r.take();
  const packages = reached(all.clone(), dev);
  // A lib inside a package nested in this one would build as that package's file, and reach
  // what is private to it.
  for (const p of packages) {
    const lib = join(p.dir, p.manifest.lib);
    const holder = existsSync(lib) ? packageOf(packages, lib) : undefined;
    if (holder !== undefined && holder.dir !== p.dir)
      throw fieldError(
        join(p.dir, MANIFEST),
        "lib",
        "dependencies.libInPackage",
        [p.manifest.lib, holder.manifest.name],
      );
  }
  // A crate's build script and macros run on the machine building, so for now only the package
  // being built chooses its crates.
  for (let i: usize = 1; i < packages.length; i++) {
    const p: Ref<Package> = packages[i]!;
    if (p.manifest.rustDependencies === undefined) continue;
    const manifestFile = join(p.dir, MANIFEST);
    const src = readFileSync(manifestFile, "utf8");
    const table = parseToml(src).get("rust-dependencies");
    const start =
      table !== undefined && !Array.isArray(table) ? table.start : 0;
    const end = table !== undefined && !Array.isArray(table) ? table.end : 1;
    throw inManifest(
      catalogued(
        "E0906",
        "dependencies.rustCrates",
        [p.manifest.name],
        start,
        end,
      ),
      manifestFile,
      src,
    );
  }
  const written = lock(locking, all, lockDir, own);
  return { packages, lock: written, warnings };
}

// The packages the first one reaches through its dependencies, and with `dev` its dev-dependencies,
// itself first, in the order given: the members of its workspace it doesn't depend on aren't part
// of its program.
function reached(all: Package[], dev: boolean): Package[] {
  let at = new Map<string, usize>();
  for (let i: usize = 0; i < all.length; i++) at.set(all[i]!.dir, i);
  let seen = new Set<string>([all[0]!.dir]);
  let queue = [all[0]!.dir];
  if (dev) {
    for (const next of all[0]!.devDeps.values()) {
      if (seen.has(next)) continue;
      seen.add(next);
      queue.push(next);
    }
  }
  while (queue.length > 0) {
    const dir = queue.pop()!;
    for (const next of all[at.get(dir)!]!.deps.values()) {
      if (seen.has(next)) continue;
      seen.add(next);
      queue.push(next);
    }
  }
  let kept: Package[] = [];
  for (const p of all) if (seen.has(p.dir)) kept.push(p.clone());
  return kept;
}

export const LOCKFILE = "fish.lock";

// Where a package came from, as fish.lock in `rootDir` writes it.
export function sourceOf(p: Ref<Package>, rootDir: string): string {
  const git: Ref<{ url: string; commit: string } | undefined> = p.git;
  const registry: Ref<
    { url: string; version: string; unsafe: boolean } | undefined
  > = p.registry;
  const near = relative(rootDir, p.dir);
  return git !== undefined
    ? `git+${git.url}#${git.commit}`
    : registry !== undefined
      ? `registry+${sanitizeUrl(registry.url)}`
      : `path+${near !== "" ? near : "."}`;
}

// A lockfile table's string or boolean at `key`, when it has one of that kind there.
function stringAt(t: Ref<Table>, key: string): string | undefined {
  const found = t.keys.get(key);
  if (found === undefined) return undefined;
  const v = found.value.value;
  return typeof v === "string" ? v : undefined;
}

function trueAt(t: Ref<Table>, key: string): boolean {
  const found = t.keys.get(key);
  return found !== undefined && found.value.value === true;
}

type LockEntry = {
  name: string;
  source: string;
  checksum: string | undefined;
  version: string | undefined;
  unsafe: boolean;
  overridden: boolean;
};

// A lockfile's path, its text before a build, if it had one, and its text after.
type Written = { file: string; had: string | undefined; text: string };

// Writes `fish.lock` in `rootDir`, the workspace's root or the package's own directory, when what
// it resolves to has changed, after checking that each git package's files still hash to what the
// lock recorded. The packages in `own`, the one built and its workspace's members, aren't locked.
// Gives the lock as it was and as it is, written or, under `dryRun`, as it would be.
/** @throws {CompileError | IoError} */
function lock(
  locking: Ref<Locking>,
  packages: Ref<Package[]>,
  rootDir: string,
  own: Ref<Set<string>>,
): Written {
  const file = join(rootDir, LOCKFILE);
  const had = existsSync(file) ? readFileSync(file, "utf8") : undefined;
  if (packages.every((p) => own.has(p.dir)) && had === undefined)
    return { file, had, text: "" };
  const recorded =
    had === undefined ? new Map<string, Table>() : locked(file, had);
  let entries: LockEntry[] = [];
  for (let i: usize = 0; i < packages.length; i++) {
    const p: Ref<Package> = packages[i]!;
    if (own.has(p.dir)) continue;
    const git: Ref<{ url: string; commit: string } | undefined> = p.git;
    const registry: Ref<
      { url: string; version: string; unsafe: boolean } | undefined
    > = p.registry;
    const source = sourceOf(p, rootDir);
    const checksum =
      git !== undefined || registry !== undefined
        ? `sha256:${checksumOf(p.dir)}`
        : undefined;
    const before = recorded.get(p.manifest.name);
    // The same source at the same version should be the same files; a new version is just new.
    const same =
      before !== undefined &&
      stringAt(before, "source") === source &&
      stringAt(before, "version") ===
        (registry !== undefined ? registry.version : undefined);
    if (
      before !== undefined &&
      checksum !== undefined &&
      same &&
      stringAt(before, "checksum") !== checksum
    ) {
      throw inManifest(
        catalogued(
          "E0906",
          "dependencies.checksum",
          [p.manifest.name, p.dir, LOCKFILE],
          before.start,
          before.end,
        ),
        file,
        had,
      );
    }
    // The package manager flags a dependency that uses unsafe when it first enters the lock.
    if (
      registry !== undefined &&
      registry.unsafe &&
      (before === undefined || !trueAt(before, "unsafe"))
    )
      console.error(
        `note: '${p.manifest.name}' ${registry.version} from the registry uses unsafe`,
      );
    entries.push({
      name: p.manifest.name,
      source,
      checksum,
      version: registry !== undefined ? registry.version : undefined,
      unsafe: registry !== undefined && registry.unsafe,
      overridden: p.overridden === true,
    });
  }
  entries.sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));
  let lines = [
    "# Written by fishc build; it records exactly which packages a build used.",
    "version = 1",
  ];
  for (const e of entries) {
    const version = e.version !== undefined ? `\nversion = "${e.version}"` : "";
    const sum = e.checksum !== undefined ? `\nchecksum = "${e.checksum}"` : "";
    lines.push(
      `\n[[package]]\nname = "${e.name}"${version}\nsource = ${JSON.stringify(e.source)}${sum}${e.unsafe ? "\nunsafe = true" : ""}${e.overridden ? "\noverridden = true" : ""}`,
    );
  }
  const preserved = extraLockSections(had);
  const text =
    lines.join("\n") + (preserved !== "" ? `\n\n${preserved}` : "") + "\n";
  if (text === had || locking.dryRun === true) return { file, had, text };
  if (locking.locked)
    throw inManifest(
      catalogued("E0906", "dependencies.locked", [LOCKFILE, MANIFEST], 0, 1),
      had === undefined ? join(rootDir, MANIFEST) : file,
      had,
    );
  // Written beside it and moved over it, so a build reading it never sees half a lock.
  const next = `${file}.${randomUUID()}.tmp`;
  writeFileSync(next, text);
  renameSync(next, file);
  return { file, had, text };
}

// What changed between two texts of a lockfile, a line per package by name: `updated <name> <old>
// -> <new>`, `added <name> <version>` or `removed <name> <version>`. A registry package is shown by
// its version, a path or git one, which has none, by its source. A missing or empty lock has none.
/** @throws {CompileError | IoError} */
export function lockChanges(
  file: string,
  had: string | undefined,
  text: string,
): string[] {
  const before = shownVersions(file, had);
  const after = shownVersions(file, text);
  let names = new Set<string>();
  for (const n of before.keys()) names.add(n);
  for (const n of after.keys()) names.add(n);
  let sorted = [...names];
  sorted.sort();
  let out: string[] = [];
  for (const n of sorted) {
    const was = before.get(n);
    const now = after.get(n);
    if (was !== undefined && now !== undefined && was !== now)
      out.push(`updated ${n} ${was} -> ${now}`);
    else if (was === undefined && now !== undefined)
      out.push(`added ${n} ${now}`);
    else if (was !== undefined && now === undefined)
      out.push(`removed ${n} ${was}`);
  }
  return out;
}

// Each package a lockfile's text records, by name, shown by its version or else its source.
/** @throws {CompileError | IoError} */
function shownVersions(
  file: string,
  src: string | undefined,
): Map<string, string> {
  let shown = new Map<string, string>();
  if (src === undefined || src === "") return shown;
  for (const [name, t] of locked(file, src))
    shown.set(name, stringAt(t, "version") ?? stringAt(t, "source") ?? "");
  return shown;
}

// A registry dependency with a version newer than the lock pins: the pinned one, the newest its
// range allows and the newest released, a missing one shown as `-`.
export type Outdated = {
  name: string;
  current: string;
  wanted: string;
  latest: string;
};

// Each registry dependency in `deps` that the index at `url` has a newer version of than fish.lock
// in `rootDir` pins, within its range or beyond it, by name. The index is refreshed only when some
// dependency comes from it.
/** @throws {CompileError | Error | IoError} */
export function outdatedDependencies(
  deps: Ref<Dependency[]>,
  rootDir: string,
  url: string,
): Outdated[] {
  let ranges = new Map<string, string>();
  for (const dep of deps)
    if ("version" in dep && !ranges.has(dep.name))
      ranges.set(dep.name, dep.version);
  if (ranges.size === 0) return [];
  const index = openIndex(url, true);
  const pinned = lockedVersions(rootDir, url);
  let out: Outdated[] = [];
  for (const [name, range] of ranges) {
    let versions: Version[] = [];
    for (const e of index.listed(name))
      if (!e.yanked)
        versions.push({
          major: e.version.major,
          minor: e.version.minor,
          patch: e.version.patch,
          pre: [...e.version.pre],
        });
    const latest = maxSatisfying(versions, parseRange("*")!);
    if (latest === undefined) continue;
    const fits = parseRange(range);
    const wanted =
      fits !== undefined ? maxSatisfying(versions, fits) : undefined;
    const held = pinned.get(name);
    const current = held !== undefined ? parseVersion(held.version) : undefined;
    if (!newer(wanted, current) && !newer(latest, current)) continue;
    out.push({
      name,
      current: held !== undefined ? held.version : "-",
      wanted: wanted !== undefined ? formatVersion(wanted) : "-",
      latest: formatVersion(latest),
    });
  }
  out.sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));
  return out;
}

// Whether `v` is a version above `than`, any version being above none.
function newer(
  v: Ref<Version | undefined>,
  than: Ref<Version | undefined>,
): boolean {
  return v !== undefined && (than === undefined || compare(v, than) > 0);
}

// Resolved packages as `fishc tree` and `fishc why` draw them, each by its directory: how it is
// shown, the directory of each name, and the packages below it.
export type Graph = {
  labels: Map<string, string>;
  dirs: Map<string, string>;
  edges: Map<string, string[]>;
};

// Adds one resolved program's packages to `g`, each package's dependencies below it, or under
// `inverse` the packages depending on it. A path package is shown relative to `rootDir`.
export function graphOf(
  g: Mut<Graph>,
  packages: Ref<Package[]>,
  rootDir: string,
  inverse: boolean,
): void {
  for (const p of packages) {
    if (!g.labels.has(p.dir)) g.labels.set(p.dir, shownPackage(p, rootDir));
    if (!g.dirs.has(p.manifest.name)) g.dirs.set(p.manifest.name, p.dir);
    for (const d of p.deps.values()) {
      const from = inverse ? d : p.dir;
      const to = inverse ? p.dir : d;
      const had = g.edges.get(from);
      let next: string[] = had !== undefined ? [...had] : [];
      if (!next.includes(to)) next.push(to);
      g.edges.set(from, next);
    }
  }
}

// A package as a graph shows it: its name and version, and where it comes from unless that is the
// registry or `rootDir` itself.
function shownPackage(p: Ref<Package>, rootDir: string): string {
  const git: Ref<{ url: string; commit: string } | undefined> = p.git;
  const registry: Ref<
    { url: string; version: string; unsafe: boolean } | undefined
  > = p.registry;
  const mark = p.overridden === true ? " (overridden)" : "";
  if (registry !== undefined)
    return `${p.manifest.name} ${registry.version}${mark}`;
  const shown = `${p.manifest.name} ${p.manifest.version}`;
  if (git !== undefined)
    return `${shown} (git ${git.url}#${git.commit.slice(0, 7)})${mark}`;
  const near = relative(rootDir, p.dir);
  return near === "" ? `${shown}${mark}` : `${shown} (path ${near})${mark}`;
}

// The lines of the tree from `top` down `g`'s edges, children sorted as shown. A package already
// expanded is shown again marked `(*)`, without what is below it.
export function drawTree(g: Ref<Graph>, top: string): string[] {
  let lines = [g.labels.get(top) ?? top];
  let expanded = new Set<string>([top]);
  drawBelow(g, top, "", expanded, lines);
  return lines;
}

function drawBelow(
  g: Ref<Graph>,
  at: string,
  indent: string,
  expanded: Mut<Set<string>>,
  lines: Mut<string[]>,
): void {
  const below = g.edges.get(at);
  if (below === undefined) return;
  let kids: [string, string][] = [];
  for (const k of below) kids.push([g.labels.get(k) ?? k, k]);
  kids.sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0));
  for (let i: usize = 0; i < kids.length; i++) {
    const label = kids[i]![0];
    const dir = kids[i]![1];
    const last = i + 1 === kids.length;
    const more = g.edges.get(dir);
    const again = expanded.has(dir) && more !== undefined && more.length > 0;
    lines.push(
      `${indent}${last ? "└── " : "├── "}${label}${again ? " (*)" : ""}`,
    );
    if (again) continue;
    expanded.add(dir);
    drawBelow(g, dir, indent + (last ? "    " : "│   "), expanded, lines);
  }
}

// An error at the program's own request for the package it is about, or its first one.
/** @throws {IoError} */
function blamed(
  first: Ref<Map<string, Blame>>,
  e: unknown,
  about: string | undefined,
): CompileError {
  const message =
    e instanceof Error
      ? e.message
      : e instanceof IoError
        ? e.message
        : "it failed";
  const name = about ?? (e instanceof Unresolved ? e.pkg : undefined);
  const at = first.get(name ?? "");
  if (at !== undefined) return failure(at, message);
  for (const b of first.values()) return failure(b, message);
  return new CompileError("E0906", message, 0, 1);
}

// The registry versions `fish.lock` holds for packages from this index, by name, and the checksum
// of each one's files.
/** @throws {CompileError | IoError} */
function lockedVersions(
  rootDir: string,
  url: string,
): Map<string, { version: string; checksum: string; unsafe: boolean }> {
  const file = join(rootDir, LOCKFILE);
  let found = new Map<
    string,
    { version: string; checksum: string; unsafe: boolean }
  >();
  if (!existsSync(file)) return found;
  for (const [name, t] of locked(file, readFileSync(file, "utf8"))) {
    const version = stringAt(t, "version");
    const checksum = stringAt(t, "checksum");
    if (
      stringAt(t, "source") === `registry+${sanitizeUrl(url)}` &&
      version !== undefined &&
      checksum !== undefined
    )
      found.set(name, {
        version,
        checksum: checksum.replace(/^sha256:/, ""),
        unsafe: trueAt(t, "unsafe"),
      });
  }
  return found;
}

// Every registry package `fish.lock` in `rootDir` records, by name, with its version and the
// index it came from; none when there is no lock.
/** @throws {CompileError | IoError} */
export function lockedRegistry(
  rootDir: string,
): { name: string; version: string; url: string }[] {
  const file = join(rootDir, LOCKFILE);
  let found: { name: string; version: string; url: string }[] = [];
  if (!existsSync(file)) return found;
  for (const [name, t] of locked(file, readFileSync(file, "utf8"))) {
    const version = stringAt(t, "version");
    const source = stringAt(t, "source");
    if (
      version !== undefined &&
      source !== undefined &&
      source.startsWith("registry+")
    )
      found.push({ name, version, url: source.slice(9) });
  }
  return found;
}

function safeCacheSegment(s: string): boolean {
  return (
    s !== "" &&
    s !== "." &&
    !s.includes("/") &&
    !s.includes("\\") &&
    !s.includes("..") &&
    !s.includes("\0")
  );
}

// The registry packages, straight from the lock and the cache, when the locked versions still fit
// every range and each is already unpacked; undefined when the index has to be asked.
/** @throws {CompileError | IoError} */
function fromLock(
  url: string,
  roots: Ref<Map<string, Request[]>>,
  pinned: Ref<
    Map<string, { version: string; checksum: string; unsafe: boolean }>
  >,
  versionOverrides: Ref<Map<string, string>>,
  skipRegistry: Ref<Set<string>>,
): Chosen[] | undefined {
  let chosen = new Map<string, string>();
  let queue: { name: string; ranges: string[] }[] = [];
  for (const [name, rs] of roots) {
    if (!skipRegistry.has(name))
      queue.push({ name, ranges: rs.map((r) => r.range) });
  }
  while (queue.length > 0) {
    const { name, ranges } = queue.pop()!;
    if (skipRegistry.has(name)) continue;
    const held = pinned.get(name);
    if (held === undefined) return undefined;
    if (
      !safeCacheSegment(name) ||
      !safeCacheSegment(held.version) ||
      !/^[0-9a-f]{64}$/.test(held.checksum)
    )
      return undefined;
    const version = parseVersion(held.version);
    if (version === undefined) return undefined;
    const overriddenRange = versionOverrides.get(name);
    if (overriddenRange !== undefined) {
      if (!satisfies(version, parseRange(overriddenRange)!)) return undefined;
    } else {
      for (const r of ranges)
        if (!satisfies(version, parseRange(r)!)) return undefined;
    }
    if (chosen.has(name)) continue;
    const dir = cachedCopy(url, name, held.version, held.checksum);
    if (dir === undefined) return undefined;
    chosen.set(name, dir);
    const listed = loadManifest(join(dir, MANIFEST)).dependencies;
    for (const d of listed) {
      if (skipRegistry.has(d.name)) continue;
      if (!("version" in d)) return undefined;
      queue.push({ name: d.name, ranges: [d.version] });
    }
  }
  let out: Chosen[] = [];
  for (const [name, dir] of chosen) {
    const held = pinned.get(name)!;
    out.push({ name, text: held.version, unsafe: held.unsafe, dir });
  }
  return out;
}

// Where a registry package's versions are unpacked in the cache, one directory per archive by its
// sha256, so builds unpacking the same archive at once write the same files to the same place.
function versionDir(url: string, name: string, version: string): string {
  return join(
    cacheDir(),
    "registry",
    createHash("sha256").update(url).digest("hex").slice(0, 12),
    name,
    version,
  );
}

// Whether `dir` holds a finished unpack whose files still hash to what its marker recorded.
/** @throws {IoError} */
function intact(dir: string): string | undefined {
  if (!existsSync(`${dir}.files`) || !existsSync(join(dir, MANIFEST)))
    return undefined;
  const sum = readFileSync(`${dir}.files`, "utf8").trim();
  return sum === checksumOf(dir) ? sum : undefined;
}

// The unpacked copy of this version whose files hash to `checksum`, as the lock recorded it.
/** @throws {IoError} */
function cachedCopy(
  url: string,
  name: string,
  version: string,
  checksum: string,
): string | undefined {
  const parent = versionDir(url, name, version);
  if (!existsSync(parent)) return undefined;
  for (const e of readdirSync(parent)) {
    const dir = join(parent, e);
    if (/^[0-9a-f]{64}$/.test(e) && intact(dir) === checksum)
      return realpathSync(dir);
  }
  return undefined;
}

export const MAX_DOWNLOAD = 64 * 1024 * 1024;
export const MAX_UNPACKED = 256 * 1024 * 1024;

// A registry package's files, from its archive, unpacked once into the cache after its sha256
// matched the index's; the archive is refused rather than partly unpacked, and a copy whose files
// changed since is unpacked again.
/** @throws {Error | IoError} */
export function unpacked(index: Ref<Index>, entry: Ref<IndexEntry>): string {
  const dir = join(versionDir(index.url, entry.name, entry.text), entry.sha256);
  if (intact(dir) !== undefined) return realpathSync(dir);
  const url = index.dl
    .replaceAll("{name}", entry.name)
    .replaceAll("{version}", entry.text);
  const archive = download(url, index.url);
  if (
    createHash("sha256").update(archive.slice()).digest("hex") !== entry.sha256
  )
    throw new Error(
      `its archive at ${url} doesn't match the sha256 the registry lists`,
    );
  let files: TarFile[];
  try {
    // Capped while it expands, so a small archive can't blow up into a huge one in memory.
    const tar = gunzipSync(archive, {
      maxOutputLength: MAX_UNPACKED + 1024 * 1024,
    });
    files = untar(tar, MAX_UNPACKED as usize);
  } catch (e) {
    if (e instanceof Error && e.name === "RangeError")
      throw new Error(
        `its archive expands past ${MAX_UNPACKED / 1024 / 1024} MiB`,
      );
    throw new Error(
      e instanceof Error && e.message.startsWith("its archive")
        ? e.message
        : "its archive isn't a gzipped tar",
    );
  }
  mkdirSync(join(dir, ".."), { recursive: true });
  const work = mkdtempSync(`${dir}.unpack-`);
  const changed = `${dir}.changed-${randomUUID()}`;
  try {
    while (files.length > 0) {
      const f = files.shift()!;
      mkdirSync(join(work, dirname(f.path)), { recursive: true });
      writeFileSync(join(work, f.path), f.data);
    }
    const sum = checksumOf(work);
    // A copy here whose files were changed by hand since its marker was written is moved aside;
    // any other build unpacking this archive now writes these same files. One with no marker yet
    // is another build's, moved in whole and about to be marked, and moving it would pull it out
    // from under that build's own check of it.
    if (existsSync(`${dir}.files`) && intact(dir) === undefined) {
      try {
        renameSync(dir, changed);
      } catch (_e) {
        // Moved aside by another build meanwhile.
      }
    }
    try {
      renameSync(work, dir);
    } catch (e) {
      if (!existsSync(dir)) throw e;
    }
    const next = `${dir}.files.${randomUUID()}.tmp`;
    writeFileSync(next, sum + "\n");
    renameSync(next, `${dir}.files`);
    if (checksumOf(dir) !== sum)
      throw new Error(
        "its unpacked files changed while it was being unpacked; build again",
      );
  } finally {
    rmSync(work, { recursive: true, force: true });
    rmSync(changed, { recursive: true, force: true });
  }
  return realpathSync(dir);
}

function isLocalRegistry(indexUrl: string): boolean {
  return !indexUrl.startsWith("sparse+") && isLocalGit(indexUrl);
}

function isLoopbackHttp(u: string): boolean {
  const stripped = u.startsWith("sparse+") ? u.slice(7) : u;
  return /^http:\/\/(127\.0\.0\.1|localhost|\[::1\])(?::\d+)?(?:\/|$)/.test(
    stripped,
  );
}

// An archive's bytes: a file:// URL read directly for local registries, any other through curl, refused past the limit.
/** @throws {Error | IoError} */
function download(url: string, indexUrl: string): Uint8Array {
  if (url.startsWith("file://")) {
    if (!isLocalRegistry(indexUrl))
      throw new Error(
        `a remote registry can't download its archive from ${url}`,
      );
    let path: string;
    try {
      path = fileURLToPath(url);
    } catch (_e) {
      throw new Error(`its archive isn't at ${url}`);
    }
    if (!existsSync(path)) throw new Error(`its archive isn't at ${url}`);
    // A device, pipe or terminal could be read forever, so only a plain file is an archive.
    const fd = openSync(path, "r");
    try {
      const info = fstatSync(fd);
      if (!info.isFile()) throw new Error(`its archive at ${url} isn't a file`);
      if (info.size > MAX_DOWNLOAD)
        throw new Error(
          `its archive at ${url} is larger than ${MAX_DOWNLOAD / 1024 / 1024} MiB`,
        );
      let bytes = new Uint8Array(info.size);
      readSync(fd, bytes, 0, info.size, 0);
      return bytes;
    } finally {
      closeSync(fd);
    }
  }
  if (!/^https?:\/\//.test(url))
    throw new Error(`its archive's URL ${url} isn't http, https or file`);
  const allowHttp =
    isLoopbackHttp(url) &&
    (isLoopbackHttp(indexUrl) || isLocalRegistry(indexUrl));
  if (url.startsWith("http://") && !allowHttp)
    throw new Error(
      `its archive's URL ${sanitizeUrl(url)} must use https (http is only allowed for loopback registries)`,
    );
  if (which("curl") === null)
    throw new Error(
      "downloading needs the curl command, which isn't on PATH; install curl",
    );
  const token = resolveRegistryToken(url, indexUrl);
  const res = fetchWithAuth(url, {
    allowHttp,
    maxSize: MAX_DOWNLOAD,
    maxTime: 600,
    maxRedirects: 10,
    registryUrl: indexUrl,
    token,
  });
  if (res.error !== "" || res.status < 200 || res.status >= 300) {
    const detail = res.error !== "" ? res.error : `it answered ${res.status}`;
    throw new Error(
      redactSecret(
        `can't download ${sanitizeUrl(url)}: ${detail}`,
        token,
      ),
    );
  }
  return res.body;
}

// A package is depended on by the name its own manifest gives it, however it was reached.
/** @throws {CompileError | IoError} */
function named(
  own: string,
  dir: string,
  name: string,
  by: string,
  blame: Ref<Blame>,
): void {
  const shown = relative(by, dir);
  if (own !== name)
    throw refused(blame, "dependencies.namedOtherwise", [
      shown !== "" ? shown : ".",
      own,
      MANIFEST,
      name,
    ]);
}

// The packages a lockfile records, by name.
/** @throws {CompileError | IoError} */
function locked(file: string, src: string): Map<string, Table> {
  try {
    const toml = parseToml(src);
    const top = toml.get("");
    const version =
      top !== undefined && !Array.isArray(top)
        ? top.keys.get("version")
        : undefined;
    if (version === undefined || !isOne(version.value.value)) {
      throw catalogued(
        "E0906",
        "dependencies.lockVersion",
        [LOCKFILE],
        version !== undefined ? version.value.start : 0,
        version !== undefined ? version.value.end : 1,
      );
    }
    const found = toml.get("package");
    let tables: Table[] =
      found === undefined ? [] : Array.isArray(found) ? found : [found];
    let byName = new Map<string, Table>();
    while (tables.length > 0) {
      const t = tables.shift()!;
      byName.set(stringAt(t, "name") ?? "undefined", t);
    }
    return byName;
  } catch (e) {
    if (e instanceof CompileError) throw inManifest(e, file, src);
    throw e;
  }
}

function isOne(v: Ref<TomlValue>): boolean {
  return typeof v === "number" && v === 1;
}

// Preserves any `[[npm]]`, `[[rust]]`, or `[[crate]]` sections already in `fish.lock` when
// rewriting the `[[package]]` entries.
function extraLockSections(had: string | undefined): string {
  if (had === undefined || had === "") return "";
  let kept: string[] = [];
  let inExtra = false;
  for (const line of had.split("\n")) {
    const trimmed = line.trim();
    if (trimmed.startsWith("[[")) {
      inExtra =
        trimmed === "[[npm]]" ||
        trimmed === "[[rust]]" ||
        trimmed === "[[crate]]";
    } else if (trimmed.startsWith("[")) {
      inExtra = false;
    }
    if (inExtra) kept.push(line);
  }
  return kept.join("\n").trim();
}

// Resolves registry packages strictly from an active vendor directory, verifying each package's
// checksum against `fish.lock` without touching the global cache or the network.
/** @throws {CompileError | Error | IoError} */
function fromVendor(
  vendorDir: string,
  roots: Ref<Map<string, Request[]>>,
  pinned: Ref<
    Map<string, { version: string; checksum: string; unsafe: boolean }>
  >,
): Chosen[] {
  let chosen = new Map<string, string>();
  let queue: { name: string; ranges: string[] }[] = [];
  for (const [name, rs] of roots)
    queue.push({ name, ranges: rs.map((r) => r.range) });
  while (queue.length > 0) {
    const { name, ranges } = queue.pop()!;
    const held = pinned.get(name);
    if (held === undefined)
      throw new Error(
        `registry package '${name}' is not recorded in ${LOCKFILE}; run 'fishc build' and 'fishc vendor'`,
      );
    const version = parseVersion(held.version);
    if (version === undefined)
      throw new Error(
        `'${name}' has invalid locked version '${held.version}' in ${LOCKFILE}`,
      );
    for (const r of ranges)
      if (!satisfies(version, parseRange(r)!))
        throw new Error(
          `locked version '${held.version}' of '${name}' in ${LOCKFILE} does not satisfy '${r}'`,
        );
    if (chosen.has(name)) continue;
    const dir = vendoredFishDir(vendorDir, name, held.version, held.checksum);
    chosen.set(name, dir);
    const listed = loadManifest(join(dir, MANIFEST)).dependencies;
    for (const d of listed) {
      if (!("version" in d))
        throw new Error(
          `vendored registry package '${name}' depends on '${d.name}' by path or git`,
        );
      queue.push({ name: d.name, ranges: [d.version] });
    }
  }
  let out: Chosen[] = [];
  for (const [name, dir] of chosen) {
    const held = pinned.get(name)!;
    out.push({ name, text: held.version, unsafe: held.unsafe, dir });
  }
  return out;
}

// Resolves a git dependency from an active vendor directory using the commit and checksum in `fish.lock`.
/** @throws {CompileError | IoError} */
function fromVendoredGit(
  rootDir: string,
  vendorDir: string,
  dep: Ref<Extract<Dependency, { git: string }>>,
  blame: Ref<Blame>,
): [string, { url: string; commit: string }] {
  const file = join(rootDir, LOCKFILE);
  if (!existsSync(file))
    throw failure(
      blame,
      `there is no ${LOCKFILE} in '${rootDir}' to verify vendored git dependency '${dep.name}'`,
    );
  const entries = locked(file, readFileSync(file, "utf8"));
  const entry = entries.get(dep.name);
  if (entry === undefined)
    throw failure(
      blame,
      `git dependency '${dep.name}' is not recorded in ${LOCKFILE}; run 'fishc build' and 'fishc vendor'`,
    );
  const source = stringAt(entry, "source") ?? "";
  const checksum = stringAt(entry, "checksum");
  const prefix = `git+${dep.git}#`;
  if (!source.startsWith(prefix))
    throw failure(
      blame,
      `git dependency '${dep.name}' in ${LOCKFILE} has source '${source}', which does not match '${dep.git}'`,
    );
  const commit = source.slice(prefix.length as i64);
  if (!commit.startsWith(dep.rev))
    throw failure(
      blame,
      `git dependency '${dep.name}' in ${LOCKFILE} is pinned to '${commit}', which does not match rev '${dep.rev}'`,
    );
  if (checksum === undefined)
    throw failure(
      blame,
      `git dependency '${dep.name}' in ${LOCKFILE} has no checksum`,
    );
  try {
    const dir = vendoredFishDir(vendorDir, dep.name, undefined, checksum);
    return [dir, { url: dep.git, commit }];
  } catch (e) {
    if (e instanceof Error) throw failure(blame, e.message);
    throw e;
  }
}

// The first symbolic link under `dir`, as a path inside it.
/** @throws {IoError} */
function firstLink(dir: string, at: string = ""): string | undefined {
  for (const name of readdirSync(join(dir, at))) {
    const path = at !== "" ? `${at}/${name}` : name;
    const info = lstatSync(join(dir, path));
    if (info.isSymbolicLink()) return path;
    const inner = info.isDirectory() ? firstLink(dir, path) : undefined;
    if (inner !== undefined) return inner;
  }
  return undefined;
}

// The real directory a path dependency names, which must hold a Fish package.
/** @throws {CompileError | IoError} */
function located(
  from: string,
  dep: Ref<Extract<Dependency, { path: string }>>,
  blame: Ref<Blame>,
): string {
  const dir = resolve(from, dep.path);
  if (!existsSync(dir) || !statSync(dir).isDirectory())
    throw refused(blame, "dependencies.noDirectory", [dep.path, dep.name]);
  if (!existsSync(join(dir, MANIFEST)))
    throw refused(blame, "dependencies.pathNoManifest", [dep.path, MANIFEST]);
  return realpathSync(dir);
}

// A git dependency's files at its commit, as `fetchGit` gives them, its failures shown at its entry.
/** @throws {CompileError | IoError} */
function fetched(
  dep: Ref<Extract<Dependency, { git: string }>>,
  blame: Ref<Blame>,
  offline: boolean,
): [string, { url: string; commit: string }] {
  try {
    const [dir, commit] = fetchGit(dep.git, dep.rev, offline);
    return [dir, { url: dep.git, commit }];
  } catch (e) {
    if (e instanceof Error) throw failure(blame, e.message);
    throw e;
  }
}

// A git repository's files at `rev`, a commit or the start of its hash, and the full commit:
// fetched once into the cache and read from there after, each repository and commit in a
// directory of its own. The commit it resolved to is kept beside that directory, outside what the
// repository put in it. `offline` refuses a fetch rather than making one.
/** @throws {Error | IoError} */
export function fetchGit(
  url: string,
  rev: string,
  offline: boolean,
): [string, string] {
  const repo = join(
    cacheDir(),
    "git",
    `${url
      .replace(/^[a-z+]+:\/\//, "")
      .replace(/[^A-Za-z0-9._-]+/g, "-")
      .slice(
        -60,
      )}-${createHash("sha256").update(url).digest("hex").slice(0, 12)}`,
  );
  const dir = join(repo, rev);
  const marker = `${dir}.commit`;
  if (!existsSync(marker) || !existsSync(dir)) {
    if (offline)
      throw new Error(
        `'${url}' at '${rev}' isn't in the cache, and --offline keeps fishc from fetching it; build once without --offline to fetch it`,
      );
    if (which("git") === null)
      throw new Error(
        `fetching '${url}' needs the git command, which isn't on PATH; install git`,
      );
    mkdirSync(repo, { recursive: true });
    const work = mkdtempSync(join(repo, ".fetch-"));
    const text = (bytes: Uint8Array): string => new TextDecoder().decode(bytes);
    try {
      const clone = gitWith(
        work,
        isLocalGit(url),
        "clone",
        "--quiet",
        "--no-checkout",
        "--",
        url,
        ".",
      );
      if (clone.status !== 0)
        throw new Error(
          `can't fetch '${url}': ${firstLine(text(clone.stderr))}`,
        );
      // The commit whose hash starts with rev, never a branch or tag that happens to be named like it.
      const objects = text(
        run(work, "rev-parse", "--disambiguate=" + rev).stdout,
      )
        .split("\n")
        .filter((o) => o !== "");
      let commits: string[] = [];
      for (const o of objects)
        if (text(run(work, "cat-file", "-t", o).stdout).trim() === "commit")
          commits.push(o);
      if (commits.length === 0)
        throw new Error(`'${url}' has no commit '${rev}'`);
      if (commits.length > 1)
        throw new Error(
          `'${rev}' starts the hashes of ${commits.length} commits of '${url}'; give more of its digits`,
        );
      const commit = commits[0]!;
      // `^{commit}` makes the full hash an object name, so a branch named like it can't stand in.
      if (
        run(
          work,
          "-c",
          "advice.detachedHead=false",
          "checkout",
          "--quiet",
          "--detach",
          `${commit}^{commit}`,
        ).status !== 0
      )
        throw new Error(`can't check out '${rev}' of '${url}'`);
      if (text(run(work, "rev-parse", "HEAD").stdout).trim() !== commit)
        throw new Error(
          `checking out '${rev}' of '${url}' gave another commit`,
        );
      rmSync(join(work, ".git"), { recursive: true, force: true });
      const link = firstLink(work);
      if (link !== undefined)
        throw new Error(
          `'${url}' holds a symbolic link at '${link}'; a package from git can't, since a link reaches files its commit doesn't pin`,
        );
      // The commit is recorded first and the files moved into place whole, so a build sees both
      // only once the fetch is done; another build that fetched the same commit first has
      // already put the same files there.
      const next = `${marker}.${randomUUID()}.tmp`;
      writeFileSync(next, commit + "\n");
      renameSync(next, marker);
      try {
        renameSync(work, dir);
      } catch (e) {
        if (!existsSync(dir)) throw e;
      }
    } finally {
      rmSync(work, { recursive: true, force: true });
    }
  }
  const commit = readFileSync(marker, "utf8").trim();
  if (!/^[0-9a-f]{40}$/.test(commit))
    throw new Error(
      `the cached copy of '${url}' is damaged; delete ${dir} to fetch it again`,
    );
  return [realpathSync(dir), commit];
}

// The `[dependencies]` line `fishc add --path` or `--git` writes into the package at `into`, and
// the name it adds: the package's own, which `name`, when given, must be. `path` is from the
// working directory and is written from `into`; `git` is pinned to the full commit `rev` starts,
// or to the repository's HEAD when no `rev` is given, fetched as a build would fetch it.
/** @throws {CompileError | Error | IoError} */
export function localDependency(
  into: string,
  name: string | undefined,
  path: string | undefined,
  git: string | undefined,
  rev: string | undefined,
): { name: string; line: string } {
  let dir: string;
  let source: string;
  let shown: string;
  if (path !== undefined) {
    dir = resolve(path);
    shown = path;
    if (!existsSync(dir) || !statSync(dir).isDirectory())
      throw new Error(`can't find the directory '${path}'`);
    if (!existsSync(join(dir, MANIFEST)))
      throw new Error(
        `'${path}' has no ${MANIFEST}, so it isn't a Fish package`,
      );
    if (realpathSync(dir) === realpathSync(into))
      throw new Error(
        `'${path}' is this package, and a package can't depend on itself`,
      );
    const near = relative(into, dir);
    source = `path = ${JSON.stringify(near !== "" ? near : ".")}`;
  } else if (git !== undefined) {
    shown = git;
    if (git.startsWith("-")) throw new Error("a git URL can't start with '-'");
    if (rev !== undefined && !/^[0-9a-f]{7,40}$/.test(rev))
      throw new Error(
        `'${rev}' isn't a commit; --rev takes a commit's hash, 7 to 40 lowercase hex digits, since branches and tags move`,
      );
    let pinned = rev ?? "";
    if (rev === undefined) {
      if (which("git") === null)
        throw new Error(
          `fetching '${git}' needs the git command, which isn't on PATH; install git`,
        );
      const head = gitWith(
        tmpdir(),
        isLocalGit(git),
        "ls-remote",
        "--",
        git,
        "HEAD",
      );
      const said = new TextDecoder().decode(head.stdout).trim().split(/\s+/)[0];
      if (head.status !== 0)
        throw new Error(
          `can't fetch '${git}': ${firstLine(new TextDecoder().decode(head.stderr))}`,
        );
      if (!/^[0-9a-f]{40}$/.test(said))
        throw new Error(`'${git}' has no HEAD commit; give one with --rev`);
      pinned = said;
    }
    const [fetchedDir, commit] = fetchGit(git, pinned, false);
    dir = fetchedDir;
    if (!existsSync(join(dir, MANIFEST)))
      throw new Error(
        `'${git}' has no ${MANIFEST} at its top, so it isn't a Fish package`,
      );
    source = `git = ${JSON.stringify(git)}, rev = "${commit}"`;
  } else throw new Error("a local dependency comes from --path or --git");
  const own = loadManifest(join(dir, MANIFEST), "lib").name;
  if (name !== undefined && name !== own)
    throw new Error(
      `the package at '${shown}' is named '${own}' in its ${MANIFEST}, not '${name}'; add it by that name`,
    );
  return { name: own, line: `${own} = { ${source} }` };
}

// crates.io's sparse index, where `fishc add --rust` looks a crate up unless FISH_CRATES_INDEX
// names another.
export const CRATES_INDEX = "https://index.crates.io";

// A crate's file in a sparse index, laid out as Cargo lays it out: by its lowercased name's
// length up to 3, then by its first letters.
export function crateIndexPath(crate: string): string {
  const n = crate.toLowerCase();
  if (n.length <= 2) return `${n.length}/${n}`;
  if (n.length === 3) return `3/${n.slice(0, 1)}/${n}`;
  return `${n.slice(0, 2)}/${n.slice(2, 4)}/${n}`;
}

// A Cargo version requirement as the npm range it means: comparators separated by commas, and a
// bare version a caret one. Undefined when it isn't one.
export function cargoRange(req: string): Range | undefined {
  if (req.trim() === "" || /[\n\r"\\|]/.test(req)) return undefined;
  let parts: string[] = [];
  for (const raw of req.split(",")) {
    const p = raw.trim().replace(/^(\^|~|>=?|<=?|=)\s+/, "$1");
    if (p === "" || /\s/.test(p)) return undefined;
    parts.push(/^\d/.test(p) ? `^${p}` : p);
  }
  return parseRange(parts.join(" "));
}

// The newest version a crate's index file lists that isn't yanked and is in `range`; with no
// range, the newest release, or the newest pre-release when it has no release, as `cargo add`
// chooses.
export function newestCrate(
  index: string,
  range: Range | undefined,
): Version | undefined {
  let all: Version[] = [];
  for (const line of index.split("\n")) {
    if (line.trim() === "") continue;
    let entry: { vers?: string; yanked?: boolean };
    try {
      entry = JSON.parse<{ vers?: string; yanked?: boolean }>(line);
    } catch (_e) {
      continue;
    }
    const vers = entry.vers;
    if (vers === undefined || entry.yanked === true) continue;
    const v = parseVersion(vers);
    if (v !== undefined) all.push(v);
  }
  if (range !== undefined) return maxSatisfying(all, range!);
  let pool = all.filter((v) => v.pre.length === 0);
  if (pool.length === 0) pool = all;
  pool.sort(compare);
  return pool.at(-1);
}

// A crate's index file, fetched with curl; undefined when the index has no such crate.
/** @throws {Error | IoError} */
function crateIndex(crate: string): string | undefined {
  const given = process.env.FISH_CRATES_INDEX;
  const base = (
    given !== undefined && given !== "" ? given : CRATES_INDEX
  ).replace(/\/+$/, "");
  if (base.startsWith("-"))
    throw new Error(`the crates index '${base}' can't start with '-'`);
  if (which("curl") === null)
    throw new Error(
      `looking '${crate}' up on crates.io needs the curl command, which isn't on PATH; install curl`,
    );
  const work = scratchDir("fishc-crate-");
  try {
    const file = join(work, "index");
    // A file:// index, as tests give, answers no HTTP status; curl's exit 37 is a file it can't read.
    const got = spawnSync("curl", [
      "-q",
      "--silent",
      "--show-error",
      "--location",
      "--proto",
      "=https,http,file",
      "--proto-redir",
      "=https,http",
      "--max-filesize",
      "67108864",
      "--max-time",
      "60",
      "-o",
      file,
      "-w",
      "%{http_code}",
      "--",
      `${base}/${crateIndexPath(crate)}`,
    ]);
    const status = new TextDecoder().decode(got.stdout).trim();
    if (status === "404" || status === "410" || got.status === 37)
      return undefined;
    if (got.status !== 0 || (status !== "200" && status !== "000")) {
      const said = new TextDecoder()
        .decode(got.stderr)
        .trim()
        .replace(/^curl: \(\d+\) /, "");
      throw new Error(
        `can't read the crates index '${base}': ${said !== "" ? said : `it answered ${status}`}`,
      );
    }
    return readFileSync(file, "utf8");
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
}

// The `[rust-dependencies]` line `fishc add --rust` writes for `crate`, and the requirement in it:
// `req` as given once a version on crates.io fits it, else the newest version, which Cargo reads
// as a caret requirement.
/** @throws {Error | IoError} */
export function rustDependencyLine(
  crate: string,
  req: string | undefined,
): { line: string; written: string } {
  const range = req !== undefined ? cargoRange(req) : undefined;
  if (req !== undefined && range === undefined)
    throw new Error(
      `'${req}' isn't a version requirement; write one as Cargo.toml does, as in 1.0`,
    );
  const index = crateIndex(crate);
  if (index === undefined) throw new Error(`no crate '${crate}' on crates.io`);
  const newest = newestCrate(index!, range);
  if (newest === undefined)
    throw new Error(
      req !== undefined
        ? `no version of '${crate}' on crates.io fits '${req}'`
        : `'${crate}' has no version on crates.io that isn't yanked`,
    );
  const written = req ?? formatVersion(newest!);
  return { line: `${crate} = ${JSON.stringify(written)}`, written };
}

// The package holding `file`: the one whose directory holds it most closely, so a package nested
// in another's directory owns its own files.
/** @throws {IoError} */
export function packageOf(
  packages: Ref<Package[]>,
  file: string,
): Ref<Package> | undefined {
  let real: string;
  try {
    real = realpathSync(file);
  } catch (_e) {
    try {
      real = join(realpathSync(dirname(file)), basename(file));
    } catch (_e2) {
      real = resolve(file);
    }
  }
  let best: usize | undefined = undefined;
  for (let i: usize = 0; i < packages.length; i++) {
    const dir = packages[i]!.dir;
    if (
      real.startsWith(dir + "/") &&
      (best === undefined || dir.length > packages[best]!.dir.length)
    )
      best = i;
  }
  return best === undefined ? undefined : packages[best]!;
}

// The dependency package holding `file`, not the program's own, which may reach further.
/** @throws {IoError} */
export function dependencyOf(
  packages: Ref<Package[]>,
  file: string,
): Ref<Package> | undefined {
  const owner = packageOf(packages, file);
  return owner !== undefined && owner.dir === packages[0]!.dir
    ? undefined
    : owner;
}

// The library file a bare import names, when the package holding the importing file depends on
// a Fish package of that name; undefined sends it on to npm's packages. A dev-dependency is named
// only when `test` says the importing file is a test compiled with its tests.
/** @throws {CompileError | IoError} */
export function dependencyLib(
  packages: Ref<Package[]>,
  from: string,
  specifier: string,
  at: { start: usize; end: usize },
  test = false,
): string | undefined {
  const owner = packageOf(packages, from);
  if (owner === undefined) return undefined;
  const scoped = specifier.startsWith("@");
  const name = specifier
    .split("/")
    .slice(0, scoped ? 2 : 1)
    .join("/");
  let depDir = owner.deps.get(name);
  if (depDir === undefined) {
    depDir = owner.devDeps.get(name);
    if (depDir === undefined) return undefined;
    if (!test)
      throw new CompileError(
        "E0903",
        `'${name}' is a dev-dependency, which only tests import: a file under tests/ or one declaring tests, as fishc test builds it; to import it here, list it under [dependencies] in ${MANIFEST}`,
        at.start,
        at.end,
      );
  }
  for (const dep of packages) {
    if (dep.dir !== depDir) continue;
    // A package's lib is its public face: its other files' exports are for its own files alone.
    if (name !== specifier)
      throw catalogued(
        "E0903",
        "dependencies.privateFile",
        [specifier, name, dep.manifest.lib],
        at.start,
        at.end,
      );
    return join(dep.dir, dep.manifest.lib);
  }
  return undefined;
}
