import {
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  realpathSync,
  writeFileSync,
} from "std:fs";
import {
  dirname,
  isAbsolute,
  join,
  normalize,
  relative,
  resolve,
  sep,
} from "std:path";
import { catalogued, CompileError } from "./diag.fsh";
import { listedFiles, type Reads } from "./reads.fsh";
import { RULES } from "./rules.fsh";
import { parseRange, parseVersion } from "./semver.fsh";
import { validCrate } from "./rust.fsh";
import {
  DIST_TARGET_VALUES,
  DEPENDENCY_KEY_SPECS,
  MANIFEST_SECTIONS,
  PROFILE_OPT_VALUES,
  PROFILE_PANIC_VALUES,
  RUST_DEPENDENCY_KEY_SPECS,
  manifestKeyNames,
  manifestSectionIndex,
  manifestSectionKeyNames,
  manifestValueNames,
} from "./manifest_schema.fsh";
import {
  tomlTables,
  type Entries,
  type Spanned,
  type SpannedValue,
  type Table,
  type TomlValue,
} from "./toml.fsh";

// A package another depends on, from a local path, a git repository pinned to a commit, or the
// registry by a version range, and where its entry is in the depending package's `fish.toml`.
// `capabilities` is what the depending package grants it, when it says. `workspace` takes the
// entry its workspace's [workspace.dependencies] gives, and `loadManifest` puts that in its place.
export type Dependency = {
  name: string;
  start: usize;
  end: usize;
  capabilities?: Capability[];
  isolated?: boolean;
} & (
  | { path: string }
  | { git: string; rev: string }
  | { version: string }
  | { workspace: true }
);

// A package as its `fish.toml` describes it, `dir` being where that file was found; `lib` is
// what a package depending on it imports, `entry` the program it builds.
// `edition`: "ts-compat" marks TypeScript not yet migrated, which a build refuses and `fishc lint`
// reads; "rc" holds objects reference-counted, as `src/refcounted.fsh` lowers them.
// `rustDependencies` is the `[rust-dependencies]` table, when the manifest has one.
// `devDependencies` is the `[dev-dependencies]` table, when it has one: packages only its tests import.
// `capabilities` is what the package says it uses of what a dependency must be granted, and
// `capabilitiesStated` says it gives that list: a dependency without one is refused once it uses any.
// `reads`: the globs `[comptime] reads` lists, the package's files comptime may read.
// `include` and `exclude`: globs choosing which of its tracked files `fishc publish` packs.
// `sqlSchema`: the file of CREATE TABLE statements `[sql] schema` names, relative to the package,
// which std:query's `sql` templates are checked against.
// `stylesheet`: the CSS file `[jsx] stylesheet` names, relative to the package, which JSX's
// classes are checked against and `Html.stylesheet()` shakes. `i18nSource`: the source locale's
// messages `[i18n] source` names, relative to the package, which std:i18n's catalog is made from.
// `paths`: the import aliases `[paths]` lists, as tsconfig's `paths`. `frontend`: the browser
// entry `[frontend] entry` names, relative to the package, which `router.frontend` bundles and serves.
// `devProfile` and `releaseProfile`: what `[profile.dev]` and `[profile.release]` set for a build
// without and with `--release`, each flag given on the command line overriding its key.
// `lint`: the level `[lint]` gives each `fishc lint` rule it names, by rule id.
// `description`, `license` (an SPDX expression), `repository` and `authors` describe the package
// to the registry; `fishc publish` needs the first two.
export type Manifest = {
  name: string;
  version: string;
  entry: string;
  lib: string;
  edition: Edition;
  capabilities: Capability[];
  capabilitiesStated?: true;
  isolated?: boolean;
  dependencies: Dependency[];
  devDependencies?: Dependency[];
  overrides?: Dependency[];
  rustDependencies?: RustDependency[];
  registry?: string;
  reads?: string[];
  include?: string[];
  exclude?: string[];
  fmtExclude?: string[];
  fmtWidth?: i64;
  fmtSortImports?: boolean;
  sqlSchema?: string;
  stylesheet?: string;
  i18nSource?: string;
  frontend?: string;
  paths?: PathAlias[];
  unstable?: string[];
  toolchain?: string;
  devProfile?: BuildProfile;
  releaseProfile?: BuildProfile;
  lint?: LintLevel[];
  description?: string;
  license?: string;
  repository?: string;
  authors?: string[];
  distTargets?: string[];
  scripts?: Script[];
  links?: string[];
  licenses?: LicensePolicy;
  app?: AppConfig;
  prebuilt?: PrebuiltConfig;
  boundaries?: BoundariesConfig;
  dir: string;
};
// One named layer under `[boundaries]`: package-relative globs selecting its files, and optional
// `allow` (whitelist) and/or `deny` (blacklist) lists of target layer names.
export type BoundaryLayer = {
  name: string;
  files: string[];
  allow?: string[];
  deny?: string[];
};
// `[boundaries]` module reachability rules enforced during `fishc check` and `fishc build`.
export type BoundariesConfig = {
  layers: BoundaryLayer[];
};
// `[prebuilt]` stable ABI prebuilt package metadata for `fishc build --lib=prebuilt`.
export type PrebuiltConfig = {
  abi?: i64;
  kind?: "static" | "shared";
};
// `[app]` desktop webview application metadata for `fishc build --app`.
export type AppConfig = {
  title?: string;
  identifier?: string;
  width?: i64;
  height?: i64;
  resizable?: boolean;
  icon?: string;
};
// `[licenses]` policy: the SPDX license identifiers allowed across dependencies, and any package
// names allowed regardless of license (including unknown licenses).
export type LicensePolicy = {
  allow?: string[];
  allowPackages?: string[];
};
// A `fishc lint` rule's level in `[lint]`: `off` neither reports nor fixes it, `warn` reports it
// without failing the lint, and `error`, every rule's level unless `[lint]` names it, fails it.
export type LintLevel = { rule: string; level: "off" | "warn" | "error" };
// A build profile's keys, named as the flags they stand for: `opt` as `--opt`, `debug` as `-g`,
// `overflow-checks` as `--overflow-checks` (false wraps a dev build's arithmetic) and `panic` as `--panic`.
export type BuildProfile = {
  opt?: string;
  debug?: boolean;
  overflowChecks?: boolean;
  panic?: "unwind" | "abort";
};

// A `[scripts]` entry: a name `fishc run <name>` runs, and the shell command it stands for.
export type Script = { name: string; command: string };
// An import alias, as one of tsconfig's `paths`: `pattern` is a specifier as written, its one `*`
// if it has one standing for any text, and `targets` the paths inside the package it stands for,
// tried in order, each taking that text in place of its own `*`.
export type PathAlias = { pattern: string; targets: string[] };
// A Rust crate the package's `declare module "rust:<crate>"` declarations call, in Cargo's terms.
// `package` is the crate's name on crates.io when `name` is an alias for it, as Cargo renames one.
export type RustDependency = {
  name: string;
  start: usize;
  end: usize;
  package?: string;
  version?: string;
  features?: string[];
  defaultFeatures?: boolean;
  path?: string;
  git?: string;
  rev?: string;
  tag?: string;
  branch?: string;
};
export type Edition = "native" | "ts-compat" | "rc";
// The edition a file is in when neither its directive nor its package names one. A breaking change
// ships behind a new edition, which a file or package opts into, so code in this one keeps
// compiling as it does.
export const CURRENT_EDITION: Edition = "native";

// The edition a name in `fish.toml` or a directive gives, or undefined for a name that isn't one.
export function editionNamed(name: string): Edition | undefined {
  return name === "native"
    ? "native"
    : name === "rc"
      ? "rc"
      : name === "ts-compat"
        ? "ts-compat"
        : undefined;
}
// What a dependency's code may reach beyond computing: the network, files, C and other native
// code, `unsafe`, and other programs.
export type Capability = "net" | "fs" | "ffi" | "unsafe" | "spawn";
export const CAPABILITIES: Capability[] = [
  "net",
  "fs",
  "ffi",
  "unsafe",
  "spawn",
];

export const MANIFEST = "fish.toml";

// Whether `text` is written as [package]'s version is: semver with no build metadata.
export function versionForm(text: string): boolean {
  return /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(-(0|[1-9]\d*|\d*[A-Za-z-][0-9A-Za-z-]*)(\.(0|[1-9]\d*|\d*[A-Za-z-][0-9A-Za-z-]*))*)?$/.test(
    text,
  );
}

// A package name: lowercase letters, digits and '-', starting with a letter, as npm's and cargo's.
export const NAME_RULE =
  "a package name is lowercase letters, digits and '-', starting with a letter, at most 64 characters";
export const validName = (name: string) => /^[a-z][a-z0-9-]{0,63}$/.test(name);

export type {
  Entries,
  Spanned,
  SpannedValue,
  Table,
  TomlValue,
} from "./toml.fsh";

// The TOML a manifest and a lockfile are written in, read as TOML 1.0 into tables by name: the
// top-level one as "", `[a.b]` and the table dotted keys `a.b = 1` make alike as "a.b", and an array
// of tables as its elements in order. A TOML error is a CompileError where it is.
/** @throws {CompileError} */
export function parseToml(src: string): Map<string, Table | Table[]> {
  try {
    return tomlTables(src);
  } catch (e) {
    throw new CompileError("E0904", e.message, e.start, e.end);
  }
}

// What a package's `fish.toml` says, checked: a `[package]` with a name and version, an optional
// entry, and nothing a manifest doesn't have, so a misspelled key isn't silently ignored.
/** @throws {CompileError} */
export function readManifest(src: string, dir: string): Manifest {
  const tables = parseToml(src);
  for (const [name, found] of tables) {
    // A workspace's dependencies are read with the workspace, which a package needn't be.
    if (
      name === "workspace.dependencies" ||
      name.startsWith("workspace.dependencies.")
    )
      continue;
    if (
      name.startsWith("dependencies.") ||
      name.startsWith("dev-dependencies.") ||
      name.startsWith("overrides.")
    ) {
      if (Array.isArray(found))
        throw catalogued(
          "E0905",
          "manifest.dependencyTableTwice",
          [name],
          found[0]!.start,
          found[0]!.end,
        );
      continue;
    }
    if (name.startsWith("boundaries.")) {
      if (Array.isArray(found))
        throw new CompileError(
          "E0905",
          `'[${name}]' must be a table, not an array of tables`,
          found[0]!.start,
          found[0]!.end,
        );
      const sub = name.slice("boundaries.".length as i64);
      if (sub === "" || sub.includes("."))
        throw new CompileError(
          "E0905",
          `invalid '[${name}]' table; declare layers as [boundaries.<layer>] or under [boundaries.layers]`,
          found.start,
          found.end,
        );
      continue;
    }
    const idx = manifestSectionIndex(name);
    if (Array.isArray(found))
      throw catalogued(
        "E0905",
        "manifest.noTable",
        [name],
        found[0]!.start,
        found[0]!.end,
      );
    if (idx < 0)
      throw catalogued(
        "E0905",
        "manifest.noTable",
        [name],
        found.start,
        found.end,
      );
    if (MANIFEST_SECTIONS[idx as usize]!.open === true) continue;
    const keys = manifestSectionKeyNames(idx as usize);
    for (const { key } of found.keys.values()) {
      if (!keys.includes(key.value)) {
        if (name === "profile")
          throw catalogued(
            "E0905",
            "manifest.profileTables",
            [key.value],
            key.start,
            key.end,
          );
        if (name === "")
          throw catalogued(
            "E0905",
            "manifest.keyOutsideTable",
            [key.value],
            key.start,
            key.end,
          );
        throw catalogued(
          "E0905",
          "manifest.noKey",
          [name, key.value, keys.join(", ")],
          key.start,
          key.end,
        );
      }
    }
  }
  const pkg = tables.get("package");
  if (pkg === undefined || Array.isArray(pkg))
    throw catalogued("E0905", "manifest.needsPackage", [MANIFEST], 0, 1);
  const name = required(pkg, "name");
  if (!validName(name.value))
    throw catalogued("E0905", "manifest.nameRule", [], name.start, name.end);
  const version = required(pkg, "version");
  if (!versionForm(version.value)) {
    throw catalogued(
      "E0905",
      "manifest.versionForm",
      [],
      version.start,
      version.end,
    );
  }
  if (parseVersion(version.value) === undefined)
    throw catalogued(
      "E0905",
      "manifest.versionTooLarge",
      [],
      version.start,
      version.end,
    );
  const entry = packageFile(pkg, "entry", "src/main.fsh");
  const lib = packageFile(pkg, "lib", "src/lib.fsh");
  const edition = textIn(pkg.keys, "edition", true);
  const named =
    edition !== undefined ? editionNamed(edition.value) : CURRENT_EDITION;
  if (named === undefined)
    throw catalogued(
      "E0905",
      "manifest.edition",
      [edition!.value],
      edition!.start,
      edition!.end,
    );
  const chosen: Edition = named;
  const dependencies = dependenciesIn(tables, "dependencies");
  const dev =
    tables.has("dev-dependencies") ||
    [...tables.keys()].some((t) => t.startsWith("dev-dependencies."))
      ? dependenciesIn(tables, "dev-dependencies")
      : undefined;
  if (dev !== undefined) {
    for (const d of dev)
      if (dependencies.some((o) => o.name === d.name))
        throw new CompileError(
          "E0905",
          `'${d.name}' is under [dependencies] already, which tests can import too; list it once`,
          d.start,
          d.end,
        );
  }
  const overrides =
    tables.has("overrides") ||
    [...tables.keys()].some((t) => t.startsWith("overrides."))
      ? dependenciesIn(tables, "overrides")
      : undefined;
  if (overrides !== undefined) {
    for (const o of overrides) {
      if ("workspace" in o)
        throw new CompileError(
          "E0905",
          `an [overrides] entry for '${o.name}' gives a version, path, or git source, not workspace = true`,
          o.start,
          o.end,
        );
    }
  }
  const capabilities = capabilityList(pkg.keys.get("capabilities"));
  let rustDependencies: RustDependency[] | undefined = undefined;
  const crates = tables.get("rust-dependencies");
  if (crates !== undefined && !Array.isArray(crates)) {
    let all: RustDependency[] = [];
    // Rust spells a crate's '-' as '_', so two such names would be one crate in Rust code.
    let spelled = new Map<string, string>();
    for (const e of crates.keys.values()) {
      const d = rustDependency(e.key, e.value);
      const other = spelled.get(d.name.replace(/-/g, "_"));
      if (other !== undefined)
        throw catalogued(
          "E0905",
          "manifest.sameCrate",
          [d.name, other],
          d.start,
          d.end,
        );
      spelled.set(d.name.replace(/-/g, "_"), d.name);
      all.push(d);
    }
    rustDependencies = all;
  }
  let registry: string | undefined = undefined;
  const index = tables.get("registry");
  if (index !== undefined && !Array.isArray(index)) {
    const url = index.keys.get("url");
    if (url !== undefined) {
      const written = url.value.value;
      if (typeof written !== "string" || written.startsWith("-"))
        throw catalogued(
          "E0905",
          "manifest.registryUrl",
          [],
          url.value.start,
          url.value.end,
        );
      registry = written;
    }
  }
  const section = tables.get("comptime");
  const reads =
    section === undefined || Array.isArray(section)
      ? undefined
      : globList(section.keys, "reads");
  const include = globList(pkg.keys, "include");
  const exclude = globList(pkg.keys, "exclude");
  const fmt = tables.get("fmt");
  const fmtExclude =
    fmt === undefined || Array.isArray(fmt)
      ? undefined
      : globList(fmt.keys, "exclude");
  const sortImports =
    fmt === undefined || Array.isArray(fmt)
      ? undefined
      : flagIn(fmt.keys, "sortImports");
  const fmtWidth =
    fmt === undefined || Array.isArray(fmt) ? undefined : columnsIn(fmt.keys);
  let made: Manifest = {
    name: name.value,
    version: version.value,
    entry,
    lib,
    edition: chosen,
    capabilities,
    dependencies,
    rustDependencies,
    registry,
    dir,
  };
  const isolated = flagIn(pkg.keys, "isolated");
  if (pkg.keys.has("capabilities")) made.capabilitiesStated = true;
  if (isolated === true) made.isolated = true;
  if (dev !== undefined) made.devDependencies = dev;
  if (overrides !== undefined) made.overrides = overrides;
  if (reads !== undefined) made.reads = reads;
  const schema = packagePath(tables.get("sql"), "schema");
  if (schema !== undefined) made.sqlSchema = schema;
  const stylesheet = packagePath(tables.get("jsx"), "stylesheet");
  if (stylesheet !== undefined) made.stylesheet = stylesheet;
  const i18n = packagePath(tables.get("i18n"), "source");
  if (i18n !== undefined) made.i18nSource = i18n;
  const front = tables.get("frontend");
  if (front !== undefined && !Array.isArray(front)) {
    const at = textIn(front.keys, "entry", true);
    // Every other file beside the entry is served, so the package's own root would serve it all.
    if (at !== undefined && !at.value.includes("/"))
      throw catalogued(
        "E0905",
        "manifest.frontendAtRoot",
        [at.value],
        at.start,
        at.end,
      );
    const frontend = packagePath(front, "entry");
    if (frontend !== undefined) made.frontend = frontend;
  }
  const paths = pathAliases(tables.get("paths"));
  if (paths !== undefined) made.paths = paths;
  if (include !== undefined) made.include = include;
  if (exclude !== undefined) made.exclude = exclude;
  if (fmtExclude !== undefined) made.fmtExclude = fmtExclude;
  if (sortImports !== undefined) made.fmtSortImports = sortImports;
  if (fmtWidth !== undefined) made.fmtWidth = fmtWidth;
  const unstable = featureList(pkg.keys);
  if (unstable !== undefined) made.unstable = unstable;
  const toolchain = toolchainIn(pkg);
  if (toolchain !== undefined) made.toolchain = toolchain;
  const devProfile = profileIn(tables.get("profile.dev"));
  if (devProfile !== undefined) made.devProfile = devProfile;
  const release = profileIn(tables.get("profile.release"));
  if (release !== undefined) made.releaseProfile = release;
  const lint = lintLevels(tables.get("lint"));
  if (lint !== undefined) made.lint = lint;
  const links = linkList(pkg.keys);
  if (links !== undefined) made.links = links;
  const prebuiltTable = tables.get("prebuilt");
  if (prebuiltTable !== undefined && !Array.isArray(prebuiltTable)) {
    let cfg: PrebuiltConfig = {};
    const abiEntry = prebuiltTable.keys.get("abi");
    if (abiEntry !== undefined) {
      if (typeof abiEntry.value.value !== "number") {
        throw new CompileError(
          "E0905",
          "unsupported '[prebuilt] abi' version; must be integer 1",
          abiEntry.value.start,
          abiEntry.value.end,
        );
      }
      if (abiEntry.value.value !== 1) {
        throw new CompileError(
          "E0905",
          `unsupported '[prebuilt] abi' version ${abiEntry.value.value}; supported stable ABI version is 1`,
          abiEntry.value.start,
          abiEntry.value.end,
        );
      }
      cfg.abi = 1;
    }
    const kindEntry = textIn(prebuiltTable.keys, "kind", false);
    if (kindEntry !== undefined) {
      if (kindEntry.value !== "static" && kindEntry.value !== "shared") {
        throw new CompileError(
          "E0905",
          `'[prebuilt] kind' must be "static" or "shared", not '${kindEntry.value}'`,
          kindEntry.start,
          kindEntry.end,
        );
      }
      cfg.kind = kindEntry.value === "shared" ? "shared" : "static";
    }
    made.prebuilt = cfg;
  }
  const dist = tables.get("dist");
  const distTargets =
    dist === undefined || Array.isArray(dist)
      ? undefined
      : targetList(dist.keys);
  if (distTargets !== undefined) made.distTargets = distTargets;
  const scripts = scriptsIn(tables);
  if (scripts.length > 0) made.scripts = scripts;
  const description = textIn(pkg.keys, "description", true);
  if (description !== undefined) {
    if (description.value.trim() === "")
      throw new CompileError(
        "E0905",
        "the description is empty; say in a sentence what the package does",
        description.start,
        description.end,
      );
    made.description = description.value;
  }
  const license = textIn(pkg.keys, "license", true);
  if (license !== undefined) {
    if (!spdxExpression(license.value))
      throw new CompileError(
        "E0905",
        `'${license.value}' isn't an SPDX license expression, such as "MIT", "Apache-2.0 OR MIT" or "GPL-2.0-or-later WITH Classpath-exception-2.0"`,
        license.start,
        license.end,
      );
    made.license = license.value;
  }
  const repository = textIn(pkg.keys, "repository", true);
  if (repository !== undefined) {
    if (!/^[a-z][a-z0-9+.-]*:\/\/[^\s/]+\S*$/i.test(repository.value))
      throw new CompileError(
        "E0905",
        `'${repository.value}' isn't a URL; name the repository as in repository = "https://github.com/owner/name"`,
        repository.start,
        repository.end,
      );
    made.repository = repository.value;
  }
  const authors = authorList(pkg.keys);
  if (authors !== undefined) made.authors = authors;
  const licenses = licensePolicyIn(tables.get("licenses"));
  if (licenses !== undefined) made.licenses = licenses;
  const app = appConfigIn(tables.get("app"));
  if (app !== undefined) made.app = app;
  const boundaries = boundariesIn(tables);
  if (boundaries !== undefined) made.boundaries = boundaries;
  return made;
}

const BOUNDARY_LAYER_NAME = /^[A-Za-z][A-Za-z0-9_-]{0,63}$/;

// Validates a glob list for a `[boundaries]` layer: non-empty array of package-relative globs.
/** @throws {CompileError} */
function boundaryGlobsIn(
  val: Ref<SpannedValue>,
  layerName: string,
): string[] {
  const list: Ref<TomlValue> = val.value;
  if (!Array.isArray(list) || list.length === 0)
    throw new CompileError(
      "E0905",
      `boundary layer '${layerName}' must list one or more file globs, as in ["src/${layerName}/**"]`,
      val.start,
      val.end,
    );
  let out: string[] = [];
  for (const item of list) {
    const g: Ref<TomlValue> = item.value;
    if (typeof g !== "string")
      throw new CompileError(
        "E0905",
        `boundary layer '${layerName}' file globs must be strings`,
        item.start,
        item.end,
      );
    if (
      g === "" ||
      g.startsWith("/") ||
      /^[A-Za-z]:/.test(g) ||
      g.split("/").includes("..")
    )
      throw new CompileError(
        "E0905",
        `boundary glob '${g}' in layer '${layerName}' must be a non-empty path inside the package`,
        item.start,
        item.end,
      );
    out.push(g);
  }
  return out;
}

// Validates a list of target layer names for `allow` or `deny`.
/** @throws {CompileError} */
function boundaryTargetListIn(
  val: Ref<SpannedValue>,
  layerName: string,
  kind: "allow" | "deny",
): Spanned<string>[] {
  const list: Ref<TomlValue> = val.value;
  if (!Array.isArray(list))
    throw new CompileError(
      "E0905",
      `boundary '${kind}' for layer '${layerName}' must be an array of layer names`,
      val.start,
      val.end,
    );
  let out: Spanned<string>[] = [];
  let seen = new Set<string>();
  for (const item of list) {
    const name: Ref<TomlValue> = item.value;
    if (typeof name !== "string" || name === "")
      throw new CompileError(
        "E0905",
        `boundary '${kind}' for layer '${layerName}' must contain layer name strings`,
        item.start,
        item.end,
      );
    if (seen.has(name))
      throw new CompileError(
        "E0905",
        `duplicate layer '${name}' in boundary '${kind}' for layer '${layerName}'`,
        item.start,
        item.end,
      );
    seen.add(name);
    out.push({ value: `${name}`, start: item.start, end: item.end });
  }
  return out;
}

// Reads a table-valued key from `[boundaries]` or `[boundaries.<subName>]` (rejecting both at once).
/** @throws {CompileError} */
function boundaryRuleMapIn(
  tables: Ref<Map<string, Table | Table[]>>,
  rootTable: Ref<Table | undefined>,
  subName: "layers" | "allow" | "deny",
): Map<string, { key: Spanned<string>; value: SpannedValue }> {
  let out = new Map<string, { key: Spanned<string>; value: SpannedValue }>();
  if (rootTable !== undefined) {
    const inlineEntry = rootTable!.keys.get(subName);
    if (inlineEntry !== undefined) {
      const v: Ref<TomlValue> = inlineEntry.value.value;
      if (!(v instanceof Map))
        throw new CompileError(
          "E0905",
          `'[boundaries] ${subName}' must be a table mapping layer names to arrays`,
          inlineEntry.value.start,
          inlineEntry.value.end,
        );
      for (const e of v.values())
        out.set(e.key.value, {
          key: { value: e.key.value, start: e.key.start, end: e.key.end },
          value: e.value.clone(),
        });
    }
  }
  const subTable = tables.get(`boundaries.${subName}`);
  if (subTable !== undefined && !Array.isArray(subTable)) {
    for (const e of subTable.keys.values()) {
      if (out.has(e.key.value))
        throw new CompileError(
          "E0905",
          `duplicate boundary '${subName}' entry for layer '${e.key.value}'`,
          e.key.start,
          e.key.end,
        );
      out.set(e.key.value, {
        key: { value: e.key.value, start: e.key.start, end: e.key.end },
        value: e.value.clone(),
      });
    }
  }
  return out;
}

// `[boundaries]` module reachability rules: supports both `[boundaries]` with `layers`/`allow`/`deny`
// tables (inline or `[boundaries.layers]`/`[boundaries.allow]`/`[boundaries.deny]`) and per-layer
// sub-tables `[boundaries.<layer>]` with `files`, optional `allow`, and optional `deny`.
/** @throws {CompileError} */
function boundariesIn(
  tables: Ref<Map<string, Table | Table[]>>,
): BoundariesConfig | undefined {
  const rawRoot = tables.get("boundaries");
  const rootTable: Table | undefined =
    rawRoot !== undefined && !Array.isArray(rawRoot) ? rawRoot.clone() : undefined;
  let hasAny = rootTable !== undefined;
  for (const name of tables.keys()) {
    if (name.startsWith("boundaries.")) {
      hasAny = true;
      break;
    }
  }
  if (!hasAny) return undefined;

  let layerOrder: string[] = [];
  let layerFiles = new Map<string, string[]>();
  let layerAllows = new Map<string, { key: Spanned<string>; targets: Spanned<string>[] }>();
  let layerDenies = new Map<string, { key: Spanned<string>; targets: Spanned<string>[] }>();

  // 1. Collect from `layers` / `[boundaries.layers]`.
  const layersMap = boundaryRuleMapIn(tables, rootTable, "layers");
  for (const [layerName, entry] of layersMap) {
    if (!BOUNDARY_LAYER_NAME.test(layerName))
      throw new CompileError(
        "E0905",
        `invalid boundary layer name '${layerName}'; use letters, digits, '-' or '_', starting with a letter`,
        entry.key.start,
        entry.key.end,
      );
    const globs = boundaryGlobsIn(entry.value, layerName);
    layerOrder.push(layerName);
    layerFiles.set(layerName, globs);
  }

  // 2. Collect from `[boundaries.<layer>]` sub-tables (excluding reserved `layers`, `allow`, `deny`).
  for (const [tableName, found] of tables) {
    if (!tableName.startsWith("boundaries.") || Array.isArray(found)) continue;
    const layerName = tableName.slice("boundaries.".length as i64);
    if (layerName === "layers" || layerName === "allow" || layerName === "deny")
      continue;
    if (!BOUNDARY_LAYER_NAME.test(layerName))
      throw new CompileError(
        "E0905",
        `invalid boundary layer name '${layerName}'; use letters, digits, '-' or '_', starting with a letter`,
        found.start,
        found.end,
      );
    if (layerFiles.has(layerName))
      throw new CompileError(
        "E0905",
        `duplicate boundary layer '${layerName}'`,
        found.start,
        found.end,
      );
    for (const { key: k } of found.keys.values()) {
      if (k.value !== "files" && k.value !== "allow" && k.value !== "deny")
        throw new CompileError(
          "E0905",
          `unknown key '${k.value}' under [boundaries.${layerName}]; expected one of: files, allow, deny`,
          k.start,
          k.end,
        );
    }
    const filesEntry = found.keys.get("files");
    if (filesEntry === undefined)
      throw new CompileError(
        "E0905",
        `[boundaries.${layerName}] must specify 'files = [...]'`,
        found.start,
        found.end,
      );
    const globs = boundaryGlobsIn(filesEntry.value, layerName);
    layerOrder.push(layerName);
    layerFiles.set(layerName, globs);
    const allowEntry = found.keys.get("allow");
    if (allowEntry !== undefined) {
      const targets = boundaryTargetListIn(allowEntry.value, layerName, "allow");
      layerAllows.set(layerName, {
        key: { value: layerName, start: allowEntry.key.start, end: allowEntry.key.end },
        targets,
      });
    }
    const denyEntry = found.keys.get("deny");
    if (denyEntry !== undefined) {
      const targets = boundaryTargetListIn(denyEntry.value, layerName, "deny");
      layerDenies.set(layerName, {
        key: { value: layerName, start: denyEntry.key.start, end: denyEntry.key.end },
        targets,
      });
    }
  }

  // 3. Collect from `allow` / `[boundaries.allow]` and `deny` / `[boundaries.deny]`.
  const allowMap = boundaryRuleMapIn(tables, rootTable, "allow");
  for (const [layerName, entry] of allowMap) {
    if (layerAllows.has(layerName))
      throw new CompileError(
        "E0905",
        `duplicate boundary 'allow' rule for layer '${layerName}'`,
        entry.key.start,
        entry.key.end,
      );
    const targets = boundaryTargetListIn(entry.value, layerName, "allow");
    layerAllows.set(layerName, { key: entry.key.clone(), targets });
  }
  const denyMap = boundaryRuleMapIn(tables, rootTable, "deny");
  for (const [layerName, entry] of denyMap) {
    if (layerDenies.has(layerName))
      throw new CompileError(
        "E0905",
        `duplicate boundary 'deny' rule for layer '${layerName}'`,
        entry.key.start,
        entry.key.end,
      );
    const targets = boundaryTargetListIn(entry.value, layerName, "deny");
    layerDenies.set(layerName, { key: entry.key.clone(), targets });
  }

  // 4. Validate that every source and target layer name in `allow` and `deny` is a declared layer,
  //    and that no target layer appears in both `allow` and `deny` for the same source layer.
  for (const [srcLayer, rule] of layerAllows) {
    if (!layerFiles.has(srcLayer))
      throw new CompileError(
        "E0905",
        `unknown boundary layer '${srcLayer}' in 'allow'`,
        rule.key.start,
        rule.key.end,
      );
    for (const target of rule.targets) {
      if (!layerFiles.has(target.value))
        throw new CompileError(
          "E0905",
          `unknown boundary layer '${target.value}' in 'allow' for layer '${srcLayer}'`,
          target.start,
          target.end,
        );
    }
  }
  for (const [srcLayer, rule] of layerDenies) {
    if (!layerFiles.has(srcLayer))
      throw new CompileError(
        "E0905",
        `unknown boundary layer '${srcLayer}' in 'deny'`,
        rule.key.start,
        rule.key.end,
      );
    const allowRule = layerAllows.get(srcLayer);
    for (const target of rule.targets) {
      if (!layerFiles.has(target.value))
        throw new CompileError(
          "E0905",
          `unknown boundary layer '${target.value}' in 'deny' for layer '${srcLayer}'`,
          target.start,
          target.end,
        );
      if (
        allowRule !== undefined &&
        allowRule!.targets.some((a) => a.value === target.value)
      )
        throw new CompileError(
          "E0905",
          `boundary layer '${srcLayer}' lists '${target.value}' in both 'allow' and 'deny'`,
          target.start,
          target.end,
        );
    }
  }

  let layers: BoundaryLayer[] = [];
  for (const layerName of layerOrder) {
    let layer: BoundaryLayer = {
      name: layerName,
      files: [...layerFiles.get(layerName)!],
    };
    const allowRule = layerAllows.get(layerName);
    if (allowRule !== undefined) {
      let allowNames: string[] = [];
      for (const t of allowRule!.targets) allowNames.push(t.value);
      layer.allow = allowNames;
    }
    const denyRule = layerDenies.get(layerName);
    if (denyRule !== undefined) {
      let denyNames: string[] = [];
      for (const t of denyRule!.targets) denyNames.push(t.value);
      layer.deny = denyNames;
    }
    layers.push(layer);
  }
  return { layers };
}

// `[app]` desktop webview metadata: title, identifier (or bundle-id), width, height, resizable, icon.
/** @throws {CompileError} */
function appConfigIn(
  table: Ref<Table | Table[] | undefined>,
): AppConfig | undefined {
  if (table === undefined || Array.isArray(table)) return undefined;
  let cfg: AppConfig = {};
  const title = textIn(table.keys, "title", true);
  if (title !== undefined) {
    if (
      title.value.trim() === "" ||
      title.value.includes("\n") ||
      title.value.includes("\r") ||
      title.value.includes("\0")
    )
      throw new CompileError(
        "E0905",
        "[app] title must be a single-line non-empty string without control characters",
        title.start,
        title.end,
      );
    cfg.title = title.value;
  }
  const idEntry = textIn(table.keys, "identifier", true);
  const bundleIdEntry = textIn(table.keys, "bundle-id", true);
  if (idEntry !== undefined && bundleIdEntry !== undefined)
    throw new CompileError(
      "E0905",
      "use either 'identifier' or 'bundle-id' under [app], not both",
      bundleIdEntry.start,
      bundleIdEntry.end,
    );
  const chosenId = idEntry ?? bundleIdEntry;
  if (chosenId !== undefined) {
    if (!/^[A-Za-z][A-Za-z0-9-]*(\.[A-Za-z0-9-]+)+$/.test(chosenId.value))
      throw new CompileError(
        "E0905",
        `'${chosenId.value}' isn't a valid reverse-DNS app identifier, as in identifier = "com.example.myapp"`,
        chosenId.start,
        chosenId.end,
      );
    cfg.identifier = chosenId.value;
  }
  const widthEntry = table.keys.get("width");
  if (widthEntry !== undefined) {
    const written = widthEntry.value.value;
    if (typeof written !== "number" || written < 100 || written > 16384)
      throw new CompileError(
        "E0905",
        "[app] width must be an integer between 100 and 16384",
        widthEntry.value.start,
        widthEntry.value.end,
      );
    cfg.width = written;
  }
  const heightEntry = table.keys.get("height");
  if (heightEntry !== undefined) {
    const written = heightEntry.value.value;
    if (typeof written !== "number" || written < 100 || written > 16384)
      throw new CompileError(
        "E0905",
        "[app] height must be an integer between 100 and 16384",
        heightEntry.value.start,
        heightEntry.value.end,
      );
    cfg.height = written;
  }
  const resizable = flagIn(table.keys, "resizable");
  if (resizable !== undefined) cfg.resizable = resizable;
  const icon = packagePath(table, "icon");
  if (icon !== undefined) {
    if (
      icon.includes("\n") ||
      icon.includes("\r") ||
      icon.includes("\0")
    ) {
      const iconEntry = table.keys.get("icon")!;
      throw new CompileError(
        "E0905",
        "[app] icon path must not contain control characters",
        iconEntry.value.start,
        iconEntry.value.end,
      );
    }
    cfg.icon = icon;
  }
  return cfg;
}

// `[licenses]`: `allow = ["MIT", ...]` and optional `allow-packages` / `allowPackages = ["pkg", ...]`.
/** @throws {CompileError} */
function licensePolicyIn(
  table: Ref<Table | Table[] | undefined>,
): LicensePolicy | undefined {
  if (table === undefined || Array.isArray(table)) return undefined;
  let policy: LicensePolicy = {};
  const allowEntry = table.keys.get("allow");
  if (allowEntry !== undefined) {
    const form = `'allow' under [licenses] is a list of SPDX license identifiers, as in allow = ["MIT", "Apache-2.0"]`;
    const list = allowEntry.value.value;
    if (!Array.isArray(list))
      throw new CompileError(
        "E0905",
        form,
        allowEntry.value.start,
        allowEntry.value.end,
      );
    let allow: string[] = [];
    for (const item of list) {
      const val: Ref<TomlValue> = item.value;
      if (typeof val !== "string" || !spdxExpression(val))
        throw new CompileError("E0905", form, item.start, item.end);
      const trimmed = val.trim();
      if (!allow.includes(trimmed)) allow.push(trimmed);
    }
    policy.allow = allow;
  }
  const pkgKebab = table.keys.get("allow-packages");
  const pkgCamel = table.keys.get("allowPackages");
  if (pkgKebab !== undefined && pkgCamel !== undefined)
    throw new CompileError(
      "E0905",
      `use either 'allow-packages' or 'allowPackages' under [licenses], not both`,
      pkgCamel.key.start,
      pkgCamel.key.end,
    );
  const pkgEntry = pkgKebab ?? pkgCamel;
  if (pkgEntry !== undefined) {
    const form = `'${pkgEntry.key.value}' under [licenses] is a list of package names, as in ${pkgEntry.key.value} = ["my-pkg"]`;
    const list = pkgEntry.value.value;
    if (!Array.isArray(list))
      throw new CompileError(
        "E0905",
        form,
        pkgEntry.value.start,
        pkgEntry.value.end,
      );
    let pkgs: string[] = [];
    for (const item of list) {
      const val: Ref<TomlValue> = item.value;
      if (typeof val !== "string" || val.trim() === "")
        throw new CompileError("E0905", form, item.start, item.end);
      const trimmed = val.trim();
      if (!pkgs.includes(trimmed)) pkgs.push(trimmed);
    }
    policy.allowPackages = pkgs;
  }
  return policy;
}

// `[scripts]`, as in `test = "fishc test"`: each a shell command, as package.json's scripts are.
/** @throws {CompileError} */
export function scriptsIn(tables: Ref<Map<string, Table | Table[]>>): Script[] {
  const table = tables.get("scripts");
  if (table === undefined || Array.isArray(table)) return [];
  let out: Script[] = [];
  for (const e of table.keys.values()) {
    const command: Ref<TomlValue> = e.value.value;
    if (typeof command !== "string" || command.trim() === "")
      throw catalogued(
        "E0905",
        "manifest.scriptForm",
        [],
        e.value.start,
        e.value.end,
      );
    out.push({ name: e.key.value, command: `${command}` });
  }
  return out;
}

// The targets `fishc dist` builds a self-contained binary for: macOS links only the system's own
// libraries, having no static libc, and Linux links musl in statically.
export const DIST_TARGETS: string[] = manifestValueNames(DIST_TARGET_VALUES);

// `targets = ["aarch64-apple-darwin", ...]` under [dist].
/** @throws {CompileError} */
function targetList(keys: Ref<Entries>): string[] | undefined {
  const found = keys.get("targets");
  if (found === undefined) return undefined;
  const list = found.value.value;
  if (!Array.isArray(list))
    throw catalogued(
      "E0905",
      "manifest.distForm",
      [],
      found.value.start,
      found.value.end,
    );
  let out: string[] = [];
  for (const t of list) {
    const triple: Ref<TomlValue> = t.value;
    if (typeof triple !== "string")
      throw catalogued("E0905", "manifest.distForm", [], t.start, t.end);
    if (triple.endsWith("-unknown-linux-gnu"))
      throw catalogued(
        "E0905",
        "manifest.distGlibc",
        [triple, triple.replace(/-gnu$/, "-musl")],
        t.start,
        t.end,
      );
    if (!DIST_TARGETS.some((d) => d === triple))
      throw catalogued(
        "E0905",
        "manifest.distTarget",
        [triple, DIST_TARGETS.join(", ")],
        t.start,
        t.end,
      );
    if (out.some((d) => d === triple))
      throw catalogued("E0905", "manifest.distTwice", [triple], t.start, t.end);
    out.push(triple);
  }
  return out;
}

// `authors = ["Ada <ada@example.com>", ...]` under [package].
/** @throws {CompileError} */
function authorList(keys: Ref<Entries>): string[] | undefined {
  const found = keys.get("authors");
  if (found === undefined) return undefined;
  const form = `'authors' is a list of names, each with an optional email, as in authors = ["Ada Lovelace <ada@example.com>"]`;
  const list = found.value.value;
  if (!Array.isArray(list))
    throw new CompileError("E0905", form, found.value.start, found.value.end);
  let out: string[] = [];
  for (const a of list) {
    const author: Ref<TomlValue> = a.value;
    if (typeof author !== "string" || author.trim() === "")
      throw new CompileError("E0905", form, a.start, a.end);
    out.push(author);
  }
  return out;
}

// Whether `text` is an SPDX license expression by its grammar: license ids (`MIT`, `GPL-2.0+`,
// `LicenseRef-x`) joined by AND and OR, an id optionally followed by WITH and an exception, and
// parentheses. The ids aren't checked against SPDX's list.
export function spdxExpression(text: string): boolean {
  const tokens = text.match(/\(|\)|[^\s()]+/g);
  if (tokens === null) return false;
  const id = /^[A-Za-z0-9][A-Za-z0-9.-]*\+?$/;
  // Whether a term has just ended, so an operator or ')' may follow; whether that term is a bare
  // license id, which alone takes WITH; and how many '(' are open.
  let ended = false;
  let bare = false;
  let depth = 0;
  for (let i = 0; i < tokens.length; i++) {
    const t = tokens[i]!;
    const named = t !== "AND" && t !== "OR" && t !== "WITH" && id.test(t);
    if (!ended && t === "(") depth++;
    else if (!ended && named) bare = true;
    else if (ended && t === ")" && depth > 0) {
      depth--;
      bare = false;
    } else if (ended && (t === "AND" || t === "OR")) {
      ended = false;
      continue;
    } else if (
      ended &&
      bare &&
      t === "WITH" &&
      i + 1 < tokens.length &&
      id.test(tokens[i + 1]!)
    ) {
      i++;
      bare = false;
    } else return false;
    ended = t !== "(";
  }
  return ended && depth === 0;
}

// `[lint]`, as in `R3 = "off"` or `A1 = "error"`: each key a `fishc lint` rule's id, each value its level.
/** @throws {CompileError} */
function lintLevels(
  table: Ref<Table | Table[] | undefined>,
): LintLevel[] | undefined {
  if (table === undefined || Array.isArray(table)) return undefined;
  let out: LintLevel[] = [];
  for (const e of table.keys.values()) {
    if (!RULES.includes(e.key.value))
      throw catalogued(
        "E0905",
        "manifest.lintRule",
        [e.key.value, RULES.join(", ")],
        e.key.start,
        e.key.end,
      );
    const written: Ref<TomlValue> = e.value.value;
    if (written !== "off" && written !== "warn" && written !== "error")
      throw catalogued(
        "E0905",
        "manifest.lintLevel",
        [e.key.value],
        e.value.start,
        e.value.end,
      );
    let level: "off" | "warn" | "error" = "error";
    if (written === "off") level = "off";
    else if (written === "warn") level = "warn";
    out.push({ rule: e.key.value, level });
  }
  return out;
}

// `[profile.dev]` or `[profile.release]`: `opt` 0 to 3, "s" or "z", `debug` and `overflow-checks`
// true or false, `panic` "unwind" or "abort".
/** @throws {CompileError} */
function profileIn(
  table: Ref<Table | Table[] | undefined>,
): BuildProfile | undefined {
  if (table === undefined || Array.isArray(table)) return undefined;
  let made: BuildProfile = {};
  const opt = table.keys.get("opt");
  if (opt !== undefined) {
    const written: Ref<TomlValue> = opt.value.value;
    const level =
      typeof written === "string"
        ? written
        : typeof written === "number"
          ? `${written}`
          : "";
    if (!manifestValueNames(PROFILE_OPT_VALUES).includes(level))
      throw catalogued(
        "E0905",
        "manifest.profileOpt",
        [],
        opt.value.start,
        opt.value.end,
      );
    made.opt = level;
  }
  const debug = table.keys.get("debug");
  if (debug !== undefined) {
    const written: Ref<TomlValue> = debug.value.value;
    if (typeof written !== "boolean")
      throw catalogued(
        "E0905",
        "manifest.profileBoolean",
        ["debug"],
        debug.value.start,
        debug.value.end,
      );
    made.debug = written;
  }
  const checks = table.keys.get("overflow-checks");
  if (checks !== undefined) {
    const written: Ref<TomlValue> = checks.value.value;
    if (typeof written !== "boolean")
      throw catalogued(
        "E0905",
        "manifest.profileBoolean",
        ["overflow-checks"],
        checks.value.start,
        checks.value.end,
      );
    made.overflowChecks = written;
  }
  const panic = textIn(table.keys, "panic", false);
  if (panic !== undefined) {
    if (!manifestValueNames(PROFILE_PANIC_VALUES).includes(panic.value))
      throw catalogued(
        "E0905",
        "manifest.profilePanic",
        [panic.value],
        panic.start,
        panic.end,
      );
    made.panic = panic.value === "abort" ? "abort" : "unwind";
  }
  return made;
}

// `toolchain = "0.1.5"` under [package]: the fishc release the package is built with, one exact
// version.
/** @throws {CompileError} */
function toolchainIn(pkg: Ref<Table>): string | undefined {
  const found = textIn(pkg.keys, "toolchain", true);
  if (found === undefined) return undefined;
  if (parseVersion(found.value) === undefined || /^v|\+/.test(found.value))
    throw catalogued(
      "E0905",
      "manifest.toolchainForm",
      [found.value],
      found.start,
      found.end,
    );
  return found.value;
}

// The toolchain a manifest's text pins, or undefined when it pins none or isn't TOML, which the
// command reading it reports.
/** @throws {CompileError} */
export function pinnedToolchain(src: string): string | undefined {
  let tables: Map<string, Table | Table[]>;
  try {
    tables = parseToml(src);
  } catch (_e) {
    return undefined;
  }
  const pkg = tables.get("package");
  if (pkg === undefined || Array.isArray(pkg)) return undefined;
  return toolchainIn(pkg);
}

// `unstable = ["fast-io", ...]` under [package]: the features whose `@unstable` APIs of other
// packages, std's included, the package may use.
/** @throws {CompileError} */
function featureList(keys: Ref<Entries>): string[] | undefined {
  const found = keys.get("unstable");
  if (found === undefined) return undefined;
  const list = found.value.value;
  if (!Array.isArray(list))
    throw catalogued(
      "E0905",
      "manifest.unstableForm",
      [],
      found.value.start,
      found.value.end,
    );
  let out: string[] = [];
  for (const f of list) {
    const feature: Ref<TomlValue> = f.value;
    if (typeof feature !== "string" || !/^[\w.-]+$/.test(feature))
      throw catalogued("E0905", "manifest.unstableForm", [], f.start, f.end);
    out.push(feature);
  }
  return out;
}

// `links = ["sqlite3", ...]` under [package]: the C libraries every program built from the package
// links, as `--link` names them. A dependency's manifest writes these, so none may be a flag or a path.
/** @throws {CompileError} */
function linkList(keys: Ref<Entries>): string[] | undefined {
  const found = keys.get("links");
  if (found === undefined) return undefined;
  const list = found.value.value;
  if (!Array.isArray(list))
    throw catalogued(
      "E0905",
      "manifest.linksForm",
      [],
      found.value.start,
      found.value.end,
    );
  let out: string[] = [];
  for (const l of list) {
    const name: Ref<TomlValue> = l.value;
    if (typeof name !== "string" || !/^\w[\w.+-]*$/.test(name))
      throw catalogued("E0905", "manifest.linksForm", [], l.start, l.end);
    if (!out.includes(`${name}`)) out.push(`${name}`);
  }
  return out;
}

// `[sql] schema = "schema.sql"` or `[jsx] stylesheet = "styles.css"`: a file inside the package,
// named relative to it.
/** @throws {CompileError} */
function packagePath(
  table: Ref<Table | Table[] | undefined>,
  key: string,
): string | undefined {
  if (table === undefined || Array.isArray(table)) return undefined;
  const found = textIn(table.keys, key, true);
  if (found === undefined) return undefined;
  const path = found.value;
  if (
    path === "" ||
    path.startsWith("/") ||
    /^[A-Za-z]:/.test(path) ||
    path.split("/").includes("..")
  )
    throw catalogued(
      "E0905",
      "manifest.pathOutside",
      [path, key],
      found.start,
      found.end,
    );
  return path;
}

// `[paths]`, as in `"@/*" = "src/*"` or `"@/*" = ["src/*", "generated/*"]`: each alias a bare
// specifier with at most one `*`, standing for paths inside the package.
/** @throws {CompileError} */
function pathAliases(
  table: Ref<Table | Table[] | undefined>,
): PathAlias[] | undefined {
  if (table === undefined || Array.isArray(table)) return undefined;
  let out: PathAlias[] = [];
  for (const e of table.keys.values()) {
    const pattern = e.key.value;
    const star = pattern.includes("*");
    if (pattern.split("*").length > 2)
      throw catalogued(
        "E0905",
        "manifest.aliasStars",
        [],
        e.key.start,
        e.key.end,
      );
    if (pattern === "" || /^(\.\.?(\/|$)|\/|node:|std:|rust:)/.test(pattern))
      throw catalogued(
        "E0905",
        "manifest.aliasReserved",
        [pattern],
        e.key.start,
        e.key.end,
      );
    const written: Ref<TomlValue> = e.value.value;
    const listed: SpannedValue[] =
      typeof written === "string"
        ? [e.value.clone()]
        : Array.isArray(written)
          ? written.clone()
          : [];
    if (listed.length === 0)
      throw catalogued(
        "E0905",
        "manifest.aliasForm",
        [],
        e.value.start,
        e.value.end,
      );
    let targets: string[] = [];
    for (const v of listed) {
      const target: Ref<TomlValue> = v.value;
      if (typeof target !== "string")
        throw catalogued("E0905", "manifest.aliasForm", [], v.start, v.end);
      if (
        target === "" ||
        target.startsWith("/") ||
        /^[A-Za-z]:/.test(target) ||
        target.split("/").includes("..")
      )
        throw catalogued(
          "E0905",
          "manifest.aliasOutside",
          [target],
          v.start,
          v.end,
        );
      if (target.split("*").length > (star ? 2 : 1))
        throw catalogued(
          "E0905",
          star ? "manifest.aliasPathStars" : "manifest.aliasPathNoStar",
          [pattern],
          v.start,
          v.end,
        );
      targets.push(target);
    }
    out.push({ pattern, targets });
  }
  return out;
}

// The paths inside the package `specifier` stands for under the alias matching it most closely,
// as TypeScript chooses: one without a `*` written exactly, else the one with the longest text
// before its `*`. None when no alias matches.
export function aliasTargets(
  aliases: Ref<PathAlias[]>,
  specifier: string,
): string[] | undefined {
  let best: string[] | undefined = undefined;
  let longest: i64 = -1;
  let rest = "";
  for (const a of aliases) {
    const star = a.pattern.indexOf("*");
    if (star < 0) {
      if (a.pattern === specifier) return a.targets.clone();
      continue;
    }
    const before = a.pattern.slice(0, star);
    const after = a.pattern.slice(star + 1);
    if (
      specifier.length < before.length + after.length ||
      !specifier.startsWith(before) ||
      !specifier.endsWith(after) ||
      star <= longest
    )
      continue;
    best = a.targets.clone();
    longest = star;
    rest = specifier.slice(
      before.length as i64,
      (specifier.length - after.length) as i64,
    );
  }
  if (best === undefined) return undefined;
  return best.map((t) => t.split("*").join(rest));
}

// The relative specifier from the file at `from` that `specifier` stands for under `aliases`, those
// of the package at `dir`: the first of the alias's paths found, as a file or a directory, else its
// first. None for a relative, `node:`, `std:` or `rust:` specifier, or one no alias matches.
export function aliasedSpecifier(
  dir: string,
  aliases: Ref<PathAlias[]>,
  from: string,
  specifier: string,
): string | undefined {
  if (/^(\.\.?(\/|$)|node:|std:|rust:)/.test(specifier)) return undefined;
  const targets = aliasTargets(aliases, specifier);
  if (targets === undefined) return undefined;
  const paths = targets.map((t) => join(dir, t));
  const chosen =
    paths.find(
      (p) =>
        existsSync(p) ||
        existsSync(`${p}.fsh`) ||
        existsSync(p.replace(/\.(ts|js|mts|mjs)$/, ".fsh")),
    ) ?? paths[0]!;
  const rel = relative(resolve(dirname(from)), chosen);
  return rel.startsWith("../") || rel === ".." ? rel : `./${rel}`;
}

// `reads = ["assets/*.txt", ...]` under [comptime], or `include` or `exclude` under [package]:
// globs relative to the package's directory, none absolute or reaching out of it with '..'.
/** @throws {CompileError} */
function globList(keys: Ref<Entries>, key: string): string[] | undefined {
  const found = keys.get(key);
  if (found === undefined) return undefined;
  const list = found.value.value;
  if (!Array.isArray(list))
    throw catalogued(
      "E0905",
      "manifest.globForm",
      [key],
      found.value.start,
      found.value.end,
    );
  let out: string[] = [];
  for (const g of list) {
    const glob: Ref<TomlValue> = g.value;
    if (typeof glob !== "string")
      throw catalogued("E0905", "manifest.globForm", [key], g.start, g.end);
    if (glob === "" || glob.startsWith("/") || glob.split("/").includes(".."))
      throw catalogued("E0905", "manifest.globOutside", [glob], g.start, g.end);
    out.push(glob);
  }
  return out;
}

// `width = 100` under [fmt]: the column the formatter lays lines out to.
/** @throws {CompileError} */
function columnsIn(keys: Ref<Entries>): i64 | undefined {
  const found = keys.get("width");
  if (found === undefined) return undefined;
  const written = found.value.value;
  if (typeof written !== "number" || written < 1)
    throw new CompileError(
      "E0905",
      "[fmt] width is a whole number of columns, as in width = 100",
      found.value.start,
      found.value.end,
    );
  return written;
}

// The dependencies under the table `table`, written inline in it or each as `[<table>.<name>]`.
/** @throws {CompileError} */
export function dependenciesIn(
  tables: Ref<Map<string, Table | Table[]>>,
  table: string,
): Dependency[] {
  let dependencies: Dependency[] = [];
  const listed = tables.get(table);
  if (listed !== undefined && !Array.isArray(listed))
    for (const e of listed.keys.values())
      dependencies.push(dependency(e.key, e.value));
  const prefix = `${table}.`;
  for (const [tableName, found] of tables) {
    if (!tableName.startsWith(prefix) || Array.isArray(found)) continue;
    const named = tableName.slice(prefix.length as i64);
    // The header's span stands for the key, and the table for its value.
    const key: Spanned<string> = {
      value: named,
      start: found.start,
      end: found.end,
    };
    const value: SpannedValue = {
      value: found.keys.clone(),
      start: found.start,
      end: found.end,
    };
    dependencies.push(dependency(key, value));
  }
  return dependencies;
}

// A `capabilities = ["net", ...]` list, each name one of the five and given once; none when absent.
/** @throws {CompileError} */
function capabilityList(
  found: Ref<{ key: Spanned<string>; value: SpannedValue } | undefined>,
): Capability[] {
  if (found === undefined) return [];
  const listed = CAPABILITIES.map((c) => `"${c}"`).join(", ");
  const list: Ref<TomlValue> = found.value.value;
  if (!Array.isArray(list))
    throw catalogued(
      "E0905",
      "manifest.capabilityForm",
      [listed],
      found.value.start,
      found.value.end,
    );
  let all: Capability[] = [];
  for (const v of list) {
    const written: Ref<TomlValue> = v.value;
    if (typeof written !== "string")
      throw catalogued(
        "E0905",
        "manifest.capabilityForm",
        [listed],
        v.start,
        v.end,
      );
    const known = CAPABILITIES.find((c) => c === written);
    if (known === undefined)
      throw catalogued(
        "E0905",
        "manifest.notCapability",
        [written, listed],
        v.start,
        v.end,
      );
    if (all.includes(known))
      throw catalogued(
        "E0905",
        "manifest.listedTwice",
        [written],
        v.start,
        v.end,
      );
    all.push(known);
  }
  return all;
}

// The string at `field` in `keys`, if it is there; anything else there is refused, with how a
// string is written when `example` says so.
/** @throws {CompileError} */
function textIn(
  keys: Ref<Entries>,
  field: string,
  example: boolean,
): Spanned<string> | undefined {
  const found = keys.get(field);
  if (found === undefined) return undefined;
  const written = found.value.value;
  if (typeof written !== "string")
    throw catalogued(
      "E0905",
      example ? "manifest.stringExample" : "manifest.string",
      [field],
      found.value.start,
      found.value.end,
    );
  return { value: written, start: found.value.start, end: found.value.end };
}

// The boolean at `field` in `keys`, if it is there; anything else there is refused.
/** @throws {CompileError} */
function flagIn(keys: Ref<Entries>, field: string): boolean | undefined {
  const found = keys.get(field);
  if (found === undefined) return undefined;
  const written = found.value.value;
  if (typeof written !== "boolean")
    throw catalogued(
      "E0905",
      "manifest.boolean",
      [field],
      found.value.start,
      found.value.end,
    );
  return written;
}

/** @throws {CompileError} */
function required(pkg: Ref<Table>, field: string): Spanned<string> {
  const found = textIn(pkg.keys, field, true);
  if (found === undefined)
    throw catalogued(
      "E0905",
      "manifest.needsField",
      [field],
      pkg.start,
      pkg.end,
    );
  return found;
}

// The package's `entry` or `lib`, a .fsh file inside it, or `fallback` when it names none.
/** @throws {CompileError} */
function packageFile(pkg: Ref<Table>, field: string, fallback: string): string {
  const found = textIn(pkg.keys, field, true);
  if (found === undefined) return fallback;
  if (!found.value.endsWith(".fsh"))
    throw catalogued(
      "E0905",
      "manifest.fieldFsh",
      [field, fallback],
      found.start,
      found.end,
    );
  if (isAbsolute(found.value) || normalize(found.value).split(sep)[0] === "..")
    throw catalogued(
      "E0905",
      "manifest.fieldInside",
      [field, fallback],
      found.start,
      found.end,
    );
  return found.value;
}

// A `[rust-dependencies]` entry in one of Cargo's forms: `name = "1.2"`, or a table with `version`,
// `features`, `default-features`, and `path`, or `git` with one of `rev`, `tag` and `branch`, and
// `package` when `name` is an alias for the crate.
/** @throws {CompileError} */
function rustDependency(
  key: Ref<Spanned<string>>,
  value: Ref<SpannedValue>,
): RustDependency {
  let made: RustDependency = {
    name: key.value,
    start: key.start,
    end: value.end,
  };
  if (!validCrate(key.value))
    throw catalogued(
      "E0905",
      "manifest.crateName",
      [key.value],
      key.start,
      key.end,
    );
  if (typeof value.value === "string") {
    made.version = value.value;
    return made;
  }
  if (!(value.value instanceof Map))
    throw catalogued("E0905", "manifest.rustForm", [], value.start, value.end);
  const entries: Ref<Entries> = value.value;
  const keys = manifestKeyNames(RUST_DEPENDENCY_KEY_SPECS);
  for (const { key: k } of entries.values()) {
    if (!keys.includes(k.value))
      throw catalogued(
        "E0905",
        "manifest.rustNoKey",
        [k.value, keys.join(", ")],
        k.start,
        k.end,
      );
  }
  const version = textIn(entries, "version", false);
  const path = textIn(entries, "path", false);
  const git = textIn(entries, "git", false);
  const rev = textIn(entries, "rev", false);
  const tag = textIn(entries, "tag", false);
  const branch = textIn(entries, "branch", false);
  const renamed = textIn(entries, "package", false);
  if (renamed !== undefined && !validCrate(renamed.value))
    throw catalogued(
      "E0905",
      "manifest.crateName",
      [renamed.value],
      renamed.start,
      renamed.end,
    );
  let named: string[] | undefined = undefined;
  const features = entries.get("features");
  if (features !== undefined) {
    const list = features.value.value;
    if (!Array.isArray(list))
      throw catalogued(
        "E0905",
        "manifest.featuresForm",
        [],
        features.value.start,
        features.value.end,
      );
    let all: string[] = [];
    for (const f of list) {
      if (typeof f.value !== "string")
        throw catalogued(
          "E0905",
          "manifest.featuresForm",
          [],
          features.value.start,
          features.value.end,
        );
      all.push(f.value);
    }
    named = all;
  }
  let on: boolean | undefined = undefined;
  const defaults = entries.get("default-features");
  if (defaults !== undefined) {
    const written = defaults.value.value;
    if (typeof written !== "boolean")
      throw catalogued(
        "E0905",
        "manifest.defaultFeatures",
        [],
        defaults.value.start,
        defaults.value.end,
      );
    on = written;
  }
  if (path !== undefined && git !== undefined)
    throw catalogued(
      "E0905",
      "manifest.rustPathAndGit",
      [],
      value.start,
      value.end,
    );
  if (version === undefined && path === undefined && git === undefined)
    throw catalogued("E0905", "manifest.rustForm", [], value.start, value.end);
  let pins: { start: usize; end: usize }[] = [];
  if (rev !== undefined) pins.push({ start: rev.start, end: rev.end });
  if (tag !== undefined) pins.push({ start: tag.start, end: tag.end });
  if (branch !== undefined) pins.push({ start: branch.start, end: branch.end });
  if (pins.length > 0 && git === undefined)
    throw catalogued(
      "E0905",
      "manifest.rustPinNotGit",
      [],
      pins[0]!.start,
      pins[0]!.end,
    );
  if (pins.length > 1)
    throw catalogued(
      "E0905",
      "manifest.rustPins",
      [],
      pins[1]!.start,
      pins[1]!.end,
    );
  if (version !== undefined) made.version = version.value;
  if (named !== undefined) made.features = named;
  if (on !== undefined) made.defaultFeatures = on;
  if (path !== undefined) made.path = path.value;
  if (git !== undefined) made.git = git.value;
  if (rev !== undefined) made.rev = rev.value;
  if (tag !== undefined) made.tag = tag.value;
  if (branch !== undefined) made.branch = branch.value;
  if (renamed !== undefined) made.package = renamed.value;
  return made;
}

// A `[dependencies]` entry: a version range as Cargo's shorthand, `util = "^1.2.0"`, or
// `{ version = "..." }`, `{ path = "..." }`, `{ git = "...", rev = "..." }` pinned to a commit, or
// `{ workspace = true }`.
/** @throws {CompileError} */
function dependency(
  key: Ref<Spanned<string>>,
  value: Ref<SpannedValue>,
): Dependency {
  if (!validName(key.value))
    throw catalogued(
      "E0905",
      "manifest.notPackageName",
      [key.value],
      key.start,
      key.end,
    );
  if (typeof value.value === "string") {
    const range = value.value;
    if (parseRange(range) === undefined)
      throw catalogued(
        "E0905",
        "manifest.versionRange",
        [range],
        value.start,
        value.end,
      );
    return {
      name: key.value,
      start: key.start,
      end: value.end,
      version: range,
    };
  }
  if (!(value.value instanceof Map))
    throw catalogued(
      "E0905",
      "manifest.dependencyForm",
      [],
      value.start,
      value.end,
    );
  const entries: Ref<Entries> = value.value;
  const depKeys = manifestKeyNames(DEPENDENCY_KEY_SPECS);
  for (const { key: k } of entries.values()) {
    if (!depKeys.includes(k.value))
      throw catalogued(
        "E0905",
        "manifest.dependencyNoKey",
        [k.value],
        k.start,
        k.end,
      );
  }
  const capabilities = entries.has("capabilities")
    ? capabilityList(entries.get("capabilities"))
    : undefined;
  const isolated = flagIn(entries, "isolated");
  const shared = entries.get("workspace");
  if (shared !== undefined) {
    if (shared.value.value !== true)
      throw catalogued(
        "E0905",
        "manifest.workspaceTrue",
        [],
        shared.value.start,
        shared.value.end,
      );
    for (const { key: k } of entries.values()) {
      if (
        k.value !== "workspace" &&
        k.value !== "capabilities" &&
        k.value !== "isolated"
      )
        throw catalogued(
          "E0905",
          "manifest.workspaceOnly",
          [k.value],
          k.start,
          k.end,
        );
    }
    return {
      name: key.value,
      start: key.start,
      end: value.end,
      capabilities,
      isolated,
      workspace: true,
    };
  }
  const version = textIn(entries, "version", false);
  const path = textIn(entries, "path", false);
  const git = textIn(entries, "git", false);
  const rev = textIn(entries, "rev", false);
  const places =
    (version !== undefined ? 1 : 0) +
    (path !== undefined ? 1 : 0) +
    (git !== undefined ? 1 : 0);
  if (places > 1)
    throw catalogued("E0905", "manifest.onePlace", [], value.start, value.end);
  const name = key.value;
  const start = key.start;
  const end = value.end;
  if (version !== undefined) {
    if (rev !== undefined)
      throw catalogued("E0905", "manifest.revRegistry", [], rev.start, rev.end);
    if (parseRange(version.value) === undefined)
      throw catalogued(
        "E0905",
        "manifest.versionRange",
        [version.value],
        version.start,
        version.end,
      );
    return { name, start, end, capabilities, isolated, version: version.value };
  }
  if (path !== undefined)
    return { name, start, end, capabilities, isolated, path: path.value };
  if (git === undefined)
    throw catalogued(
      "E0905",
      "manifest.dependencyForm",
      [],
      value.start,
      value.end,
    );
  if (git.value.startsWith("-"))
    throw catalogued("E0905", "manifest.gitDash", [], git.start, git.end);
  if (rev === undefined)
    throw catalogued("E0905", "manifest.gitPinned", [], value.start, value.end);
  if (!/^[0-9a-f]{7,40}$/.test(rev.value))
    throw catalogued("E0905", "manifest.revHash", [], rev.start, rev.end);
  return {
    name,
    start,
    end,
    capabilities,
    isolated,
    git: git.value,
    rev: rev.value,
  };
}

// The nearest `fish.toml` at or above `from`.
export function findManifest(from: string): string | undefined {
  for (let dir = resolve(from); ; dir = dirname(dir)) {
    const file = join(dir, MANIFEST);
    if (existsSync(file)) return file;
    if (dirname(dir) === dir) return undefined;
  }
}

// The reads the package holding `entry` declares, or undefined when it has no manifest or lists
// none. A manifest that doesn't read is reported by the load, which reads it first.
export function readsOf(entry: string): Reads | undefined {
  try {
    const manifest = findManifest(dirname(resolve(entry)));
    if (manifest === undefined) return undefined;
    const dir = realpathSync(dirname(manifest!));
    const globs = readManifest(readFileSync(manifest!, "utf8"), dir).reads;
    return globs !== undefined && globs!.length > 0
      ? { dir, globs: [...globs!] }
      : undefined;
  } catch (_e) {
    return undefined;
  }
}

// The reads of the package holding each of `paths`, in order: none for std's modules, a
// playground's, the module a build script gives, and a file in no package or one whose package lists none. Each directory's package
// is looked up once.
export function readsFor(paths: Ref<string[]>): (Reads | undefined)[] {
  let byDir = new Map<string, Reads | undefined>();
  let out: (Reads | undefined)[] = [];
  for (const p of paths) {
    if (p.startsWith("std:") || p.startsWith("memory:") || p === "build:") {
      out.push(undefined);
      continue;
    }
    const dir = dirname(resolve(p));
    if (!byDir.has(dir)) byDir.set(dir, readsOf(p));
    const r = byDir.get(dir);
    out.push(
      r === undefined ? undefined : { dir: r!.dir, globs: [...r!.globs] },
    );
  }
  return out;
}

// Every file the packages in `all` let comptime read, each package listed once.
export function readableFiles(all: Ref<(Reads | undefined)[]>): string[] {
  let dirs = new Set<string>();
  let out: string[] = [];
  for (const r of all) {
    if (r === undefined || dirs.has(r!.dir)) continue;
    dirs.add(r!.dir);
    for (const f of listedFiles(r!)) out.push(f);
  }
  return out;
}

// The schema file the package holding `entry` names under `[sql] schema`: as written, as an
// absolute path, and its text when it can be read. Undefined when there is no manifest or it
// names none.
export function sqlSchemaOf(
  entry: string,
): { written: string; path: string; text?: string } | undefined {
  return packageFileOf(entry, "sql");
}

// The same for the stylesheet the package names under `[jsx] stylesheet`.
export function stylesheetOf(
  entry: string,
): { written: string; path: string; text?: string } | undefined {
  return packageFileOf(entry, "css");
}

// The same for the source locale's messages the package names under `[i18n] source`.
export function i18nSourceOf(
  entry: string,
): { written: string; path: string; text?: string } | undefined {
  return packageFileOf(entry, "i18n");
}

// The same for the browser entry the package names under `[frontend] entry`.
export function frontendOf(
  entry: string,
): { written: string; path: string; text?: string } | undefined {
  return packageFileOf(entry, "frontend");
}

function packageFileOf(
  entry: string,
  which: "sql" | "css" | "i18n" | "frontend",
): { written: string; path: string; text?: string } | undefined {
  let written: string | undefined;
  let dir: string;
  try {
    const manifest = findManifest(dirname(resolve(entry)));
    if (manifest === undefined) return undefined;
    dir = dirname(manifest!);
    const m = readManifest(readFileSync(manifest!, "utf8"), dir);
    written =
      which === "css"
        ? m.stylesheet
        : which === "i18n"
          ? m.i18nSource
          : which === "frontend"
            ? m.frontend
            : m.sqlSchema;
  } catch (_e) {
    return undefined;
  }
  if (written === undefined) return undefined;
  const path = join(dir, written!);
  try {
    return { written: written!, path, text: readFileSync(path, "utf8") };
  } catch (_e) {
    return { written: written!, path };
  }
}

// The [package] table of a manifest `readManifest` has already accepted.
/** @throws {CompileError} */
export function packageTable(src: string): Table {
  const pkg = parseToml(src).get("package");
  if (pkg === undefined || Array.isArray(pkg))
    throw catalogued("E0905", "manifest.needsPackage", [MANIFEST], 0, 1);
  return pkg;
}

// Where a [package] table's `field` is written, or the table's own place without it.
export function spanOf(
  pkg: Ref<Table>,
  field: string,
): { start: usize; end: usize } {
  const entry = pkg.keys.get(field);
  return entry !== undefined
    ? { start: entry.value.start, end: entry.value.end }
    : { start: pkg.start, end: pkg.end };
}

// An error about the manifest at `file`, at its `entry` or `lib` key or else its [package] table.
/** @throws {CompileError | IoError} */
export function fieldError(
  file: string,
  field: "entry" | "lib",
  key: string,
  args: string[],
): CompileError {
  const src = readFileSync(file, "utf8");
  const pkg = packageTable(src);
  const at = spanOf(pkg, field);
  return inManifest(
    catalogued("E0905", key, args, at.start, at.end),
    file,
    src,
  );
}

// Has a compile error found in the manifest at `file` render against that file.
/** @throws {IoError} */
export function inManifest(
  e: CompileError,
  file: string,
  given?: string,
): CompileError {
  if (e.sources.length === 0) {
    const src = given ?? readFileSync(file, "utf8");
    const shown = relative(resolve(), file);
    e.sources = [{ base: 0, src, file: shown !== "" ? shown : file }];
  }
  return e;
}

// What a template adds to a new package: its files, the manifest's tables between [package] and
// [dependencies], its `.gitignore`, and whether it is a library package.
export type PackageTemplate = {
  files: { path: string; text: string }[];
  manifest: string;
  ignore: string;
  lib?: boolean;
};

// A new package named `name` in `dir`: its manifest, with `notes` under its [dependencies], and
// the template's files, or else a greeting entry, or for a library a `lib` with an example test,
// and a `.gitignore`, each only where there is none, so a directory already holding code keeps it.
/** @throws {IoError} */
export function createPackage(
  dir: string,
  name: string,
  lib = false,
  template?: PackageTemplate,
  version: string = "0.1.0",
  notes: string = "",
): void {
  mkdirSync(join(dir, "src"), { recursive: true });
  const tables = template !== undefined ? template.manifest : "";
  writeFileSync(
    join(dir, MANIFEST),
    `[package]\nname = "${name}"\nversion = "${version}"\n${lib ? `lib = "src/lib.fsh"\n` : ""}${tables}\n[dependencies]\n${notes}`,
  );
  if (template !== undefined) {
    for (const f of template.files) {
      const at = join(dir, f.path);
      if (existsSync(at)) continue;
      mkdirSync(dirname(at), { recursive: true });
      writeFileSync(at, f.text);
    }
  }
  const entry = join(dir, "src", lib ? "lib.fsh" : "main.fsh");
  if (!existsSync(entry))
    writeFileSync(
      entry,
      lib
        ? LIB_TEMPLATE
        : `function main() {\n  console.log("Hello from ${name}!");\n}\n`,
    );
  const ignore = join(dir, ".gitignore");
  if (!existsSync(ignore))
    writeFileSync(
      ignore,
      template !== undefined ? template.ignore : "/target\n",
    );
}

const LIB_TEMPLATE = `export function add(a: i64, b: i64): i64 {
  return a + b;
}

test("add sums two numbers", () => {
  assert(add(2, 3) === 5);
});
`;

// Whether `dir` is missing or holds nothing, so a new package can be made there.
/** @throws {IoError} */
export function vacant(dir: string): boolean {
  return !existsSync(dir) || readdirSync(dir).length === 0;
}

// `fish.toml`'s text with `line` added to its `table`, [dependencies] or [rust-dependencies], after
// the last entry there or a new table at the end, every other byte as it was.
export function withDependency(
  src: string,
  line: string,
  table: string = "dependencies",
): string {
  // A file written with CRLF line ends keeps them.
  const eol = src.includes("\r\n") ? "\r\n" : "\n";
  let lines = src.split("\n");
  const headers = [`[${table}]`, `["${table}"]`, `['${table}']`];
  const header = lines.findIndex((l) =>
    headers.includes(l.replace(/#.*$/, "").replace(/\s+/g, "")),
  );
  if (header < 0)
    return `${src}${src === "" || src.endsWith("\n") ? "" : eol}${eol}[${table}]${eol}${line}${eol}`;
  let at = header as usize;
  for (let i = at + 1; i < lines.length && !/^\s*\[/.test(lines[i]!); i++)
    if (/^\s*[^\s#]/.test(lines[i]!)) at = i;
  // A line added after a last line that has no line end takes over that missing end: the old last
  // line gets one, and the new one, now last, goes without.
  const last = at === lines.length - 1 && !src.endsWith("\n");
  if (last) lines[at] += eol === "\r\n" ? "\r" : "";
  else if (eol === "\r\n") line += "\r";
  lines.splice((at + 1) as i64, 0, line);
  return lines.join("\n");
}

// `fish.toml`'s text without the dependency `dep`: the lines its entry is written over, or a
// `[dependencies.<name>]` table from its header through its last entry, every other byte as it was.
export function withoutDependency(src: string, dep: Ref<Dependency>): string {
  let lines = src.split("\n");
  const first = src.slice(0, dep.start as i64).split("\n").length - 1;
  let last = src.slice(0, (dep.end - 1) as i64).split("\n").length - 1;
  if (src.slice(dep.start as i64, (dep.start + 1) as i64) === "[") {
    for (let i = first + 1; i < lines.length && !/^\s*\[/.test(lines[i]!); i++)
      if (/^\s*[^\s#]/.test(lines[i]!)) last = i;
  }
  lines.splice(first as i64, (last - first + 1) as i64);
  return lines.join("\n");
}
