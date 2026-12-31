import { createHash } from "std:crypto";
import {
  existsSync,
  lstatSync,
  readdirSync,
  readFileSync,
  realpathSync,
  statSync,
} from "std:fs";
import { homedir } from "std:os";
import { basename, dirname, isAbsolute, join, resolve, sep } from "std:path";
import { npmLicenseIn, type NpmPart } from "./bundle.fsh";
import { VERSION } from "./commands.fsh";
import { CompileError } from "./diag.fsh";
import {
  checksumOf,
  resolvePackages,
  sourceOf,
  type Package,
} from "./dependencies.fsh";
import { findManifest, type RustDependency } from "./manifest.fsh";
import type { Locking } from "./program.fsh";
import {
  tomlTables,
  type Entries,
  type Table,
  type TomlValue,
} from "./toml.fsh";
import { workspaceOf } from "./workspace.fsh";

// `fishc build --sbom`: a program's packages as a CycloneDX 1.6 bill of materials.

// One package of a program, or the lone file a program without a package is. `source` is where
// fish.lock says it came from, and `sha256` its content hash: for a fetched package the one
// fish.lock records, for a local one the same over its files less its build output.
// An npm package the build's bundle kept carries its package URL as `purl`.
export type Part = {
  ref: string;
  name: string;
  version: string | undefined;
  sha256: string;
  source: string | undefined;
  dependsOn: string[];
  purl?: string;
  license?: string;
};

// A dependency discovered across Fish packages, npm packages, and Rust crates.
export type GatheredPackage = {
  kind: "fish" | "npm" | "crate";
  name: string;
  version: string;
  license: string | undefined;
};

// Metadata read from a Rust crate's Cargo.toml.
export type CargoMeta = {
  name?: string;
  version?: string;
  license?: string;
};

// The bill of materials of the program whose entry is `entry`, as compact JSON, built after the
// program was, so its packages are fetched and locked. `epoch` is SOURCE_DATE_EPOCH: the time the
// bill is stamped with, which is left out without it, so the same inputs give the same bill. `npm`
// is the npm packages the build's bundle kept, listed as the bundle holds them rather than as any
// package.json declares them.
/** @throws {CompileError | Error | IoError} */
export function sbomOf(
  entry: string,
  epoch: string | undefined,
  npm: Ref<NpmPart[]>,
): string {
  const locking: Locking = { locked: true, offline: true };
  const packages = resolvePackages(entry, locking, false);
  let parts: Part[] = [];
  if (packages === undefined) {
    const name = basename(entry, ".fsh");
    parts.push({
      ref: name,
      name,
      version: undefined,
      sha256: createHash("sha256").update(readFileSync(entry)).digest("hex"),
      source: undefined,
      dependsOn: [],
    });
    withNpm(parts, npm);
    return cycloneDx(parts, timestampOf(epoch));
  }
  const root = packages[0]!.dir;
  const lockDir = workspaceOf(root)?.dir ?? root;
  let refs = new Map<string, string>();
  for (const p of packages)
    refs.set(p.dir, `${p.manifest.name}@${p.manifest.version}`);
  for (const p of packages) {
    const fetched = p.git !== undefined || p.registry !== undefined;
    let dependsOn: string[] = [];
    for (const dir of p.deps.values()) dependsOn.push(refs.get(dir)!);
    dependsOn.sort();
    let part: Part = {
      ref: refs.get(p.dir)!,
      name: p.manifest.name,
      version: p.manifest.version,
      sha256: checksumOf(p.dir, !fetched),
      source: sourceOf(p, lockDir),
      dependsOn,
    };
    if (p.manifest.license !== undefined) part.license = p.manifest.license;
    parts.push(part);
  }
  withNpm(parts, npm);
  withRustCrates(parts, packages);
  return cycloneDx(parts, timestampOf(epoch));
}

// The package URL of an npm package, its scope's `@` escaped as the purl spec has it.
export function npmPurl(name: string, version: string): string {
  return `pkg:npm/${name.replace(/^@/, "%40")}@${version}`;
}

// The package URL of a Rust crate.
export function cargoPurl(name: string, version: string): string {
  return version !== "" ? `pkg:cargo/${name}@${version}` : `pkg:cargo/${name}`;
}

// The kept npm packages added as libraries, those the program imports itself as the application's
// dependencies.
export function withNpm(parts: Mut<Part[]>, npm: Ref<NpmPart[]>): void {
  for (const p of npm) {
    const ref = npmPurl(p.name, p.version);
    if (p.direct) {
      parts[0]!.dependsOn.push(ref);
      parts[0]!.dependsOn.sort();
    }
    const dependsOn = p.dependsOn.map((d) => {
      const at = d.lastIndexOf("@");
      return npmPurl(d.slice(0, at), d.slice(at + 1));
    });
    let part: Part = {
      ref,
      name: p.name,
      version: p.version,
      sha256: p.sha256,
      source: "npm",
      dependsOn,
      purl: ref,
    };
    if (p.license !== undefined) part.license = p.license;
    parts.push(part);
  }
}

// Rust crates declared in `[rust-dependencies]` of the resolved Fish packages added as libraries.
function withRustCrates(parts: Mut<Part[]>, packages: Ref<Package[]>): void {
  let seen = new Set<string>();
  const rootDir = packages[0]!.dir;
  const lockVersions = cargoLockVersions(rootDir);
  for (let i: usize = 0; i < packages.length; i++) {
    const p: Ref<Package> = packages[i]!;
    if (p.manifest.rustDependencies === undefined) continue;
    for (const d of p.manifest.rustDependencies!) {
      const info = resolveRustDep(p.dir, rootDir, d, lockVersions);
      const ref = cargoPurl(info.name, info.version);
      if (!parts[i]!.dependsOn.includes(ref)) {
        parts[i]!.dependsOn.push(ref);
        parts[i]!.dependsOn.sort();
      }
      if (seen.has(ref)) continue;
      seen.add(ref);
      let sha256 = "";
      if (info.dir !== undefined && existsSync(info.dir!)) {
        try {
          sha256 = checksumOf(info.dir!, true);
        } catch (_e) {}
      }
      let part: Part = {
        ref,
        name: info.name,
        version: info.version !== "" ? info.version : undefined,
        sha256,
        source: "cargo",
        dependsOn: [],
        purl: ref,
      };
      if (info.license !== undefined) part.license = info.license;
      parts.push(part);
    }
  }
}

// Gathers all dependencies of a project directory: Fish packages (from fish.toml/fish.lock),
// npm packages (from node_modules), and Rust crates (from [rust-dependencies], Cargo.toml,
// and Cargo.lock).
/** @throws {CompileError | Error | IoError} */
export function gatherDependencies(dir: string): GatheredPackage[] {
  const absDir = resolve(dir);
  let out: GatheredPackage[] = [];
  let fishPackages: Package[] | undefined = undefined;
  const manifestFile = findManifest(absDir);
  if (manifestFile !== undefined) {
    const locking: Locking = { locked: false, dryRun: true, offline: true };
    fishPackages = resolvePackages(manifestFile!, locking, false);
    if (fishPackages !== undefined) {
      for (let i: usize = 1; i < fishPackages!.length; i++) {
        const p: Ref<Package> = fishPackages![i]!;
        out.push({
          kind: "fish",
          name: p.manifest.name,
          version: p.manifest.version,
          license: p.manifest.license,
        });
      }
    }
  }
  const projectDir =
    manifestFile !== undefined ? dirname(manifestFile!) : absDir;
  for (const npm of npmPackagesIn(projectDir)) out.push(npm.clone());
  for (const crate of rustCratesIn(projectDir, fishPackages))
    out.push(crate.clone());
  out.sort((a, b) => {
    const ak: i64 = a.kind === "fish" ? 0 : a.kind === "npm" ? 1 : 2;
    const bk: i64 = b.kind === "fish" ? 0 : b.kind === "npm" ? 1 : 2;
    return ak < bk
      ? -1
      : ak > bk
        ? 1
        : a.name < b.name
          ? -1
          : a.name > b.name
            ? 1
            : a.version < b.version
              ? -1
              : a.version > b.version
                ? 1
                : 0;
  });
  return out;
}

// Installed npm packages under `dir/node_modules`, with their declared licenses.
export function npmPackagesIn(dir: string): GatheredPackage[] {
  let found: GatheredPackage[] = [];
  let seen: string[] = [];
  walkNpmModules(join(dir, "node_modules"), found, seen);
  found.sort((a, b) =>
    a.name < b.name
      ? -1
      : a.name > b.name
        ? 1
        : a.version < b.version
          ? -1
          : a.version > b.version
            ? 1
            : 0,
  );
  let once: GatheredPackage[] = [];
  for (const p of found)
    if (!once.some((o) => o.name === p.name && o.version === p.version))
      once.push(p.clone());
  return once;
}

function walkNpmModules(
  modules: string,
  found: Mut<GatheredPackage[]>,
  seen: Mut<string[]>,
): void {
  if (!existsSync(modules)) return;
  let entries: string[] = [];
  try {
    entries = readdirSync(modules);
  } catch (_e) {
    return;
  }
  for (const entry of entries) {
    const at = join(modules, entry);
    if (entry === ".pnpm") {
      let storedList: string[] = [];
      try {
        storedList = readdirSync(at);
      } catch (_e) {
        continue;
      }
      for (const stored of storedList)
        walkNpmModules(join(at, stored, "node_modules"), found, seen);
    } else if (entry.startsWith("@")) {
      let scopedList: string[] = [];
      try {
        scopedList = readdirSync(at);
      } catch (_e) {
        continue;
      }
      for (const scoped of scopedList)
        readNpmPackage(join(at, scoped), found, seen);
    } else if (!entry.startsWith(".")) {
      readNpmPackage(at, found, seen);
    }
  }
}

function readNpmPackage(
  at: string,
  found: Mut<GatheredPackage[]>,
  seen: Mut<string[]>,
): void {
  let real = "";
  try {
    real = realpathSync(at);
  } catch (_e) {
    return;
  }
  if (seen.includes(real)) return;
  seen.push(real);
  try {
    if (!lstatSync(real).isDirectory()) return;
    const text = readFileSync(join(real, "package.json"), "utf8");
    const meta = JSON.parse<{ name?: string; version?: string }>(text);
    if (meta.name !== undefined && meta.version !== undefined) {
      found.push({
        kind: "npm",
        name: meta.name!,
        version: meta.version!,
        license: npmLicenseIn(text),
      });
    }
  } catch (_e) {
    return;
  }
  walkNpmModules(join(real, "node_modules"), found, seen);
}

// Reads `name`, `version`, and `license` (or SPDX header from `license-file`) from a Cargo.toml.
export function readCargoMeta(cargoTomlPath: string): CargoMeta {
  let out: CargoMeta = {};
  if (!existsSync(cargoTomlPath)) return out;
  let tables: Map<string, Table | Table[]> = new Map();
  try {
    tables = tomlTables(readFileSync(cargoTomlPath, "utf8"));
  } catch (_e) {
    return out;
  }
  const pkg = tables.get("package");
  if (pkg === undefined || Array.isArray(pkg)) return out;
  const nameVal = tomlString(pkg.keys, "name");
  if (nameVal !== undefined) out.name = nameVal;
  const verVal = tomlString(pkg.keys, "version");
  if (verVal !== undefined) out.version = verVal;
  const licVal = tomlString(pkg.keys, "license");
  if (licVal !== undefined && licVal!.trim() !== "") {
    out.license = licVal!.trim();
    return out;
  }
  const licFile = tomlString(pkg.keys, "license-file");
  if (licFile !== undefined && licFile!.trim() !== "") {
    const trimmed = licFile!.trim();
    if (!isAbsolute(trimmed)) {
      try {
        const crateRoot = realpathSync(dirname(cargoTomlPath));
        const candidate = resolve(crateRoot, trimmed);
        const realTarget = realpathSync(candidate);
        const prefix = crateRoot.endsWith(sep)
          ? crateRoot
          : `${crateRoot}${sep}`;
        if (realTarget.startsWith(prefix) && statSync(realTarget).isFile()) {
          const content = readFileSync(realTarget, "utf8");
          const m = /SPDX-License-Identifier:\s*([^\r\n]+)/i.exec(content);
          if (m !== null && m[1]!.trim() !== "") out.license = m[1]!.trim();
        }
      } catch (_e) {}
    }
  }
  return out;
}

function tomlString(keys: Ref<Entries>, name: string): string | undefined {
  const entry = keys.get(name);
  if (entry === undefined) return undefined;
  const v: Ref<TomlValue> = entry.value.value;
  return typeof v === "string" ? v : undefined;
}

// Maps crate name -> version from `Cargo.lock` in `dir`, if present.
function cargoLockVersions(dir: string): Map<string, string> {
  let map = new Map<string, string>();
  const lockPath = join(dir, "Cargo.lock");
  if (!existsSync(lockPath)) return map;
  let tables: Map<string, Table | Table[]> = new Map();
  try {
    tables = tomlTables(readFileSync(lockPath, "utf8"));
  } catch (_e) {
    return map;
  }
  const pkgs = tables.get("package");
  if (pkgs === undefined || !Array.isArray(pkgs)) return map;
  for (const t of pkgs) {
    const name = tomlString(t.keys, "name");
    const version = tomlString(t.keys, "version");
    if (name !== undefined && version !== undefined && !map.has(name!))
      map.set(name!, version!);
  }
  return map;
}

// Searches local Cargo registry cache and vendor directories for a crate's Cargo.toml.
function findCachedCrateDir(
  projectDir: string,
  name: string,
  version: string,
): string | undefined {
  const vendorWithVer = join(projectDir, "vendor", `${name}-${version}`);
  if (version !== "" && existsSync(join(vendorWithVer, "Cargo.toml")))
    return vendorWithVer;
  const vendorPlain = join(projectDir, "vendor", name);
  if (existsSync(join(vendorPlain, "Cargo.toml"))) return vendorPlain;
  if (version === "") return undefined;
  const cargoHome = process.env.CARGO_HOME ?? join(homedir(), ".cargo");
  const registrySrc = join(cargoHome, "registry", "src");
  if (!existsSync(registrySrc)) return undefined;
  let indexes: string[] = [];
  try {
    indexes = readdirSync(registrySrc);
  } catch (_e) {
    return undefined;
  }
  for (const idx of indexes) {
    const candidate = join(registrySrc, idx, `${name}-${version}`);
    if (existsSync(join(candidate, "Cargo.toml"))) return candidate;
  }
  return undefined;
}

type ResolvedCrate = {
  name: string;
  version: string;
  license: string | undefined;
  dir?: string;
};

function resolveRustDep(
  pkgDir: string,
  projectDir: string,
  d: Ref<RustDependency>,
  lockVersions: Ref<Map<string, string>>,
): ResolvedCrate {
  const crateName = d.package ?? d.name;
  if (d.path !== undefined) {
    const crateDir = resolve(pkgDir, d.path!);
    const meta = readCargoMeta(join(crateDir, "Cargo.toml"));
    return {
      name: meta.name ?? crateName,
      version: meta.version ?? d.version ?? "",
      license: meta.license,
      dir: crateDir,
    };
  }
  const version = lockVersions.get(crateName) ?? d.version ?? "";
  const cachedDir = findCachedCrateDir(projectDir, crateName, version);
  if (cachedDir !== undefined) {
    const meta = readCargoMeta(join(cachedDir!, "Cargo.toml"));
    return {
      name: meta.name ?? crateName,
      version: meta.version ?? version,
      license: meta.license,
      dir: cachedDir,
    };
  }
  return { name: crateName, version, license: undefined };
}

function addCrate(
  out: Mut<GatheredPackage[]>,
  name: string,
  version: string,
  license: string | undefined,
): void {
  const idx = out.findIndex((c) => c.name === name && c.version === version);
  if (idx < 0) {
    out.push({ kind: "crate", name, version, license });
  } else if (out[idx as usize]!.license === undefined && license !== undefined) {
    out[idx as usize]!.license = license;
  }
}

// Rust crates declared in `[rust-dependencies]` of Fish packages, `Cargo.toml`, and `Cargo.lock`.
export function rustCratesIn(
  projectDir: string,
  fishPackages: Ref<Package[] | undefined>,
): GatheredPackage[] {
  let out: GatheredPackage[] = [];
  const lockVersions = cargoLockVersions(projectDir);

  if (fishPackages !== undefined) {
    for (const p of fishPackages!) {
      if (p.manifest.rustDependencies === undefined) continue;
      for (const d of p.manifest.rustDependencies!) {
        const info = resolveRustDep(p.dir, projectDir, d, lockVersions);
        addCrate(out, info.name, info.version, info.license);
      }
    }
  }

  let rootCrateName: string | undefined = undefined;
  const cargoTomlPath = join(projectDir, "Cargo.toml");
  if (existsSync(cargoTomlPath)) {
    let tables: Map<string, Table | Table[]> = new Map();
    try {
      tables = tomlTables(readFileSync(cargoTomlPath, "utf8"));
    } catch (_e) {}
    const rootPkg = tables.get("package");
    if (rootPkg !== undefined && !Array.isArray(rootPkg))
      rootCrateName = tomlString(rootPkg.keys, "name");
    const depsTable = tables.get("dependencies");
    if (depsTable !== undefined && !Array.isArray(depsTable)) {
      for (const e of depsTable.keys.values()) {
        const depKey = e.key.value;
        const val: Ref<TomlValue> = e.value.value;
        if (typeof val === "string") {
          const ver: string = lockVersions.get(depKey) ?? `${val}`;
          const cached = findCachedCrateDir(projectDir, depKey, ver);
          const meta =
            cached !== undefined
              ? readCargoMeta(join(cached!, "Cargo.toml"))
              : {};
          addCrate(out, meta.name ?? depKey, meta.version ?? ver, meta.license);
        } else if (val instanceof Map) {
          const crateName = tomlString(val, "package") ?? depKey;
          const depPath = tomlString(val, "path");
          if (depPath !== undefined) {
            const crateDir = resolve(projectDir, depPath!);
            const meta = readCargoMeta(join(crateDir, "Cargo.toml"));
            addCrate(
              out,
              meta.name ?? crateName,
              meta.version ?? tomlString(val, "version") ?? "",
              meta.license,
            );
          } else {
            const ver =
              lockVersions.get(crateName) ?? tomlString(val, "version") ?? "";
            const cached = findCachedCrateDir(projectDir, crateName, ver);
            const meta =
              cached !== undefined
                ? readCargoMeta(join(cached!, "Cargo.toml"))
                : {};
            addCrate(out, meta.name ?? crateName, meta.version ?? ver, meta.license);
          }
        }
      }
    }
  }

  const lockPath = join(projectDir, "Cargo.lock");
  if (existsSync(lockPath)) {
    let tables: Map<string, Table | Table[]> = new Map();
    try {
      tables = tomlTables(readFileSync(lockPath, "utf8"));
    } catch (_e) {}
    const pkgs = tables.get("package");
    if (pkgs !== undefined && Array.isArray(pkgs)) {
      for (const t of pkgs) {
        const name = tomlString(t.keys, "name");
        const version = tomlString(t.keys, "version");
        if (name === undefined || version === undefined) continue;
        if (rootCrateName !== undefined && name === rootCrateName) continue;
        if (out.some((c) => c.name === name!)) continue;
        const cached = findCachedCrateDir(projectDir, name!, version!);
        const meta =
          cached !== undefined
            ? readCargoMeta(join(cached!, "Cargo.toml"))
            : {};
        addCrate(out, name!, version!, meta.license);
      }
    }
  }

  return out;
}

// SOURCE_DATE_EPOCH, seconds since 1970, as an ISO 8601 time, or nothing when it isn't set.
/** @throws {Error} */
export function timestampOf(epoch: string | undefined): string | undefined {
  if (epoch === undefined || epoch === "") return undefined;
  if (!/^[0-9]{1,12}$/.test(epoch))
    throw new Error(
      `fishc build: SOURCE_DATE_EPOCH is a count of seconds since 1970, not '${epoch}'`,
    );
  return new Date(parseInt(epoch)! * 1000).toISOString();
}

// The bill as CycloneDX 1.6 JSON: the first part is the application, the rest its libraries.
export function cycloneDx(
  parts: Ref<Part[]>,
  timestamp: string | undefined,
): string {
  const stamp = timestamp !== undefined ? `"timestamp":"${timestamp}",` : "";
  const tool = `{"type":"application","name":"fishc","version":"${VERSION}"}`;
  let libraries: string[] = [];
  for (let i: usize = 1; i < parts.length; i++)
    libraries.push(component(parts[i]!, "library"));
  const dependencies = parts.map(
    (p) =>
      `{"ref":${JSON.stringify(p.ref)},"dependsOn":[${p.dependsOn.map((d) => JSON.stringify(d)).join(",")}]}`,
  );
  return `{"bomFormat":"CycloneDX","specVersion":"1.6","version":1,"metadata":{${stamp}"tools":{"components":[${tool}]},"component":${component(parts[0]!, "application")}},"components":[${libraries.join(",")}],"dependencies":[${dependencies.join(",")}]}`;
}

function component(p: Ref<Part>, type: string): string {
  let fields = [
    `"type":"${type}"`,
    `"bom-ref":${JSON.stringify(p.ref)}`,
    `"name":${JSON.stringify(p.name)}`,
  ];
  if (p.version !== undefined)
    fields.push(`"version":${JSON.stringify(p.version!)}`);
  if (p.purl !== undefined) fields.push(`"purl":${JSON.stringify(p.purl!)}`);
  if (p.license !== undefined && p.license !== "")
    fields.push(`"licenses":[{"expression":${JSON.stringify(p.license!)}}]`);
  fields.push(`"hashes":[{"alg":"SHA-256","content":"${p.sha256}"}]`);
  if (p.source !== undefined)
    fields.push(
      `"properties":[{"name":"fish:source","value":${JSON.stringify(p.source!)}}]`,
    );
  return `{${fields.join(",")}}`;
}
