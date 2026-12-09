import { existsSync, mkdirSync, readdirSync, readFileSync, realpathSync, writeFileSync } from "node:fs";
import { dirname, isAbsolute, join, normalize, relative, resolve, sep } from "node:path";
import { CompileError } from "./diag.fsh";
import { listedFiles, type Reads } from "./reads.fsh";
import { parseRange, parseVersion } from "./semver.fsh";
import { validCrate } from "./rust.fsh";
import { tomlTables, type Entries, type Spanned, type SpannedValue, type Table, type TomlValue } from "./toml.fsh";

// A package another depends on, from a local path, a git repository pinned to a commit, or the
// registry by a version range, and where its entry is in the depending package's `fish.toml`.
// `capabilities` is what the depending package grants it, when it says. `workspace` takes the
// entry its workspace's [workspace.dependencies] gives, and `loadManifest` puts that in its place.
export type Dependency = { name: string; start: usize; end: usize; capabilities?: Capability[] } & ({ path: string } | { git: string; rev: string } | { version: string } | { workspace: true });

// A package as its `fish.toml` describes it, `dir` being where that file was found; `lib` is
// what a package depending on it imports, `entry` the program it builds.
// `edition`: "ts-compat" marks TypeScript not yet migrated, which a build refuses and `fishc lint`
// reads; "rc" holds objects reference-counted, as `src/refcounted.fsh` lowers them.
// `rustDependencies` is the `[rust-dependencies]` table, when the manifest has one.
// `devDependencies` is the `[dev-dependencies]` table, when it has one: packages only its tests import.
// `capabilities` is what the package says it uses of what a dependency must be granted.
// `reads`: the globs `[comptime] reads` lists, the package's files comptime may read.
// `include` and `exclude`: globs choosing which of its tracked files `fishc publish` packs.
// `sqlSchema`: the file of CREATE TABLE statements `[sql] schema` names, relative to the package,
// which std:query's `sql` templates are checked against.
// `stylesheet`: the CSS file `[jsx] stylesheet` names, relative to the package, which JSX's
// classes are checked against and `Html.stylesheet()` shakes.
// `description`, `license` (an SPDX expression), `repository` and `authors` describe the package
// to the registry; `fishc publish` needs the first two.
export type Manifest = { name: string; version: string; entry: string; lib: string; edition: Edition; capabilities: Capability[]; dependencies: Dependency[]; devDependencies?: Dependency[]; rustDependencies?: RustDependency[]; registry?: string; reads?: string[]; include?: string[]; exclude?: string[]; fmtExclude?: string[]; fmtWidth?: i64; sqlSchema?: string; stylesheet?: string; unstable?: string[]; description?: string; license?: string; repository?: string; authors?: string[]; dir: string };
// A Rust crate the package's `declare module "rust:<crate>"` declarations call, in Cargo's terms.
// `package` is the crate's name on crates.io when `name` is an alias for it, as Cargo renames one.
export type RustDependency = {
  name: string; start: usize; end: usize; package?: string; version?: string; features?: string[]; defaultFeatures?: boolean; path?: string; git?: string; rev?: string; tag?: string; branch?: string;
};
export type Edition = "native" | "ts-compat" | "rc";
// What a dependency's code may reach beyond computing: the network, files, C and other native
// code, `unsafe`, and other programs.
export type Capability = "net" | "fs" | "ffi" | "unsafe" | "spawn";
export const CAPABILITIES: Capability[] = ["net", "fs", "ffi", "unsafe", "spawn"];

export const MANIFEST = "fish.toml";

// A package name: lowercase letters, digits and '-', starting with a letter, as npm's and cargo's.
export const NAME_RULE = "a package name is lowercase letters, digits and '-', starting with a letter, at most 64 characters";
export const validName = (name: string) => /^[a-z][a-z0-9-]{0,63}$/.test(name);

export type { Entries, Spanned, SpannedValue, Table, TomlValue } from "./toml.fsh";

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
  const known = new Map<string, string[]>([["", []], ["package", ["name", "version", "entry", "lib", "edition", "capabilities", "include", "exclude", "unstable", "description", "license", "repository", "authors"]], ["dependencies", []], ["dev-dependencies", []], ["rust-dependencies", []], ["registry", ["url"]], ["comptime", ["reads"]], ["sql", ["schema"]], ["fmt", ["exclude", "width"]], ["jsx", ["stylesheet"]], ["workspace", ["members"]]]);
  for (const [name, found] of tables) {
    // A workspace's dependencies are read with the workspace, which a package needn't be.
    if (name === "workspace.dependencies" || name.startsWith("workspace.dependencies.")) continue;
    if (name.startsWith("dependencies.") || name.startsWith("dev-dependencies.")) {
      if (Array.isArray(found)) throw new CompileError("E0905", `a dependency is one table; write [${name}] once`, found[0]!.start, found[0]!.end);
      continue;
    }
    const keys = known.get(name);
    const missing = `a manifest has no table [${name}]; it has [package], [dependencies], [dev-dependencies], [rust-dependencies], [registry], [comptime], [sql], [fmt], [jsx], [workspace] and [workspace.dependencies]`;
    if (Array.isArray(found)) throw new CompileError("E0905", missing, found[0]!.start, found[0]!.end);
    if (keys === undefined) throw new CompileError("E0905", missing, found.start, found.end);
    for (const { key } of found.keys.values()) {
      if (name !== "dependencies" && name !== "dev-dependencies" && name !== "rust-dependencies" && !keys.includes(key.value)) {
        throw new CompileError("E0905", name === "" ? `'${key.value}' belongs in a table, such as [package]` : `[${name}] has no key '${key.value}'; it has ${keys.join(", ")}`, key.start, key.end);
      }
    }
  }
  const pkg = tables.get("package");
  if (pkg === undefined || Array.isArray(pkg)) throw new CompileError("E0905", `${MANIFEST} needs a [package] table with the package's name and version`, 0, 1);
  const name = required(pkg, "name");
  if (!validName(name.value)) throw new CompileError("E0905", NAME_RULE, name.start, name.end);
  const version = required(pkg, "version");
  if (!/^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(-(0|[1-9]\d*|\d*[A-Za-z-][0-9A-Za-z-]*)(\.(0|[1-9]\d*|\d*[A-Za-z-][0-9A-Za-z-]*))*)?$/.test(version.value)) {
    throw new CompileError("E0905", "a version is MAJOR.MINOR.PATCH, as in \"0.1.0\", with an optional pre-release such as \"1.0.0-beta.1\"", version.start, version.end);
  }
  if (parseVersion(version.value) === undefined) throw new CompileError("E0905", "a version's major, minor and patch are each at most 9007199254740991, as npm reads them", version.start, version.end);
  const entry = packageFile(pkg, "entry", "src/main.fsh");
  const lib = packageFile(pkg, "lib", "src/lib.fsh");
  const edition = textIn(pkg.keys, "edition", true);
  if (edition !== undefined && edition.value !== "native" && edition.value !== "ts-compat" && edition.value !== "rc") throw new CompileError("E0905", `'${edition.value}' isn't an edition; it is "native", the default, "rc" for reference-counted objects, or "ts-compat" for TypeScript not yet migrated`, edition.start, edition.end);
  const chosen: Edition = edition !== undefined && edition.value === "ts-compat" ? "ts-compat" : edition !== undefined && edition.value === "rc" ? "rc" : "native";
  const dependencies = dependenciesIn(tables, "dependencies");
  const dev = tables.has("dev-dependencies") || [...tables.keys()].some((t) => t.startsWith("dev-dependencies.")) ? dependenciesIn(tables, "dev-dependencies") : undefined;
  if (dev !== undefined) {
    for (const d of dev) if (dependencies.some((o) => o.name === d.name)) throw new CompileError("E0905", `'${d.name}' is under [dependencies] already, which tests can import too; list it once`, d.start, d.end);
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
      if (other !== undefined) throw new CompileError("E0905", `'${d.name}' and '${other}' are the same crate in Rust, which reads '-' as '_'; list it once`, d.start, d.end);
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
      if (typeof written !== "string" || written.startsWith("-")) throw new CompileError("E0905", "the registry's url is a string naming its index, as in url = \"https://...\"", url.value.start, url.value.end);
      registry = written;
    }
  }
  const section = tables.get("comptime");
  const reads = section === undefined || Array.isArray(section) ? undefined : globList(section.keys, "reads");
  const include = globList(pkg.keys, "include");
  const exclude = globList(pkg.keys, "exclude");
  const fmt = tables.get("fmt");
  const fmtExclude = fmt === undefined || Array.isArray(fmt) ? undefined : globList(fmt.keys, "exclude");
  const fmtWidth = fmt === undefined || Array.isArray(fmt) ? undefined : columnsIn(fmt.keys);
  let made: Manifest = { name: name.value, version: version.value, entry, lib, edition: chosen, capabilities, dependencies, rustDependencies, registry, dir };
  if (dev !== undefined) made.devDependencies = dev;
  if (reads !== undefined) made.reads = reads;
  const schema = packagePath(tables.get("sql"), "schema");
  if (schema !== undefined) made.sqlSchema = schema;
  const stylesheet = packagePath(tables.get("jsx"), "stylesheet");
  if (stylesheet !== undefined) made.stylesheet = stylesheet;
  if (include !== undefined) made.include = include;
  if (exclude !== undefined) made.exclude = exclude;
  if (fmtExclude !== undefined) made.fmtExclude = fmtExclude;
  if (fmtWidth !== undefined) made.fmtWidth = fmtWidth;
  const unstable = featureList(pkg.keys);
  if (unstable !== undefined) made.unstable = unstable;
  const description = textIn(pkg.keys, "description", true);
  if (description !== undefined) {
    if (description.value.trim() === "") throw new CompileError("E0905", "the description is empty; say in a sentence what the package does", description.start, description.end);
    made.description = description.value;
  }
  const license = textIn(pkg.keys, "license", true);
  if (license !== undefined) {
    if (!spdxExpression(license.value)) throw new CompileError("E0905", `'${license.value}' isn't an SPDX license expression, such as "MIT", "Apache-2.0 OR MIT" or "GPL-2.0-or-later WITH Classpath-exception-2.0"`, license.start, license.end);
    made.license = license.value;
  }
  const repository = textIn(pkg.keys, "repository", true);
  if (repository !== undefined) {
    if (!/^[a-z][a-z0-9+.-]*:\/\/[^\s/]+\S*$/i.test(repository.value)) throw new CompileError("E0905", `'${repository.value}' isn't a URL; name the repository as in repository = "https://github.com/owner/name"`, repository.start, repository.end);
    made.repository = repository.value;
  }
  const authors = authorList(pkg.keys);
  if (authors !== undefined) made.authors = authors;
  return made;
}

// `authors = ["Ada <ada@example.com>", ...]` under [package].
/** @throws {CompileError} */
function authorList(keys: Ref<Entries>): string[] | undefined {
  const found = keys.get("authors");
  if (found === undefined) return undefined;
  const form = `'authors' is a list of names, each with an optional email, as in authors = ["Ada Lovelace <ada@example.com>"]`;
  const list = found.value.value;
  if (!Array.isArray(list)) throw new CompileError("E0905", form, found.value.start, found.value.end);
  let out: string[] = [];
  for (const a of list) {
    const author: Ref<TomlValue> = a.value;
    if (typeof author !== "string" || author.trim() === "") throw new CompileError("E0905", form, a.start, a.end);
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
    } else if (ended && bare && t === "WITH" && i + 1 < tokens.length && id.test(tokens[i + 1]!)) {
      i++;
      bare = false;
    } else return false;
    ended = t !== "(";
  }
  return ended && depth === 0;
}

// `unstable = ["fast-io", ...]` under [package]: the features whose `@unstable` APIs of other
// packages, std's included, the package may use.
/** @throws {CompileError} */
function featureList(keys: Ref<Entries>): string[] | undefined {
  const found = keys.get("unstable");
  if (found === undefined) return undefined;
  const form = `'unstable' is a list of the features the package uses unstable APIs of, as in unstable = ["fast-io"]`;
  const list = found.value.value;
  if (!Array.isArray(list)) throw new CompileError("E0905", form, found.value.start, found.value.end);
  let out: string[] = [];
  for (const f of list) {
    const feature: Ref<TomlValue> = f.value;
    if (typeof feature !== "string" || !/^[\w.-]+$/.test(feature)) throw new CompileError("E0905", form, f.start, f.end);
    out.push(feature);
  }
  return out;
}

// `[sql] schema = "schema.sql"` or `[jsx] stylesheet = "styles.css"`: a file inside the package,
// named relative to it.
/** @throws {CompileError} */
function packagePath(table: Ref<Table | Table[] | undefined>, key: string): string | undefined {
  if (table === undefined || Array.isArray(table)) return undefined;
  const found = textIn(table.keys, key, true);
  if (found === undefined) return undefined;
  const path = found.value;
  if (path === "" || path.startsWith("/") || /^[A-Za-z]:/.test(path) || path.split("/").includes("..")) throw new CompileError("E0905", `'${path}' isn't a file inside the package; name the ${key} relative to the directory holding fish.toml, with no '..'`, found.start, found.end);
  return path;
}

// `reads = ["assets/*.txt", ...]` under [comptime], or `include` or `exclude` under [package]:
// globs relative to the package's directory, none absolute or reaching out of it with '..'.
/** @throws {CompileError} */
function globList(keys: Ref<Entries>, key: string): string[] | undefined {
  const found = keys.get(key);
  if (found === undefined) return undefined;
  const form = `'${key}' is a list of globs relative to the package, as in ${key} = ["assets/*.txt", "schemas/**/*.json"]`;
  const list = found.value.value;
  if (!Array.isArray(list)) throw new CompileError("E0905", form, found.value.start, found.value.end);
  let out: string[] = [];
  for (const g of list) {
    const glob: Ref<TomlValue> = g.value;
    if (typeof glob !== "string") throw new CompileError("E0905", form, g.start, g.end);
    if (glob === "" || glob.startsWith("/") || glob.split("/").includes("..")) throw new CompileError("E0905", `'${glob}' reaches outside the package; a glob is relative to the directory holding fish.toml, with no '..'`, g.start, g.end);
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
  if (typeof written !== "number" || written < 1) throw new CompileError("E0905", "[fmt] width is a whole number of columns, as in width = 100", found.value.start, found.value.end);
  return written;
}

// The dependencies under the table `table`, written inline in it or each as `[<table>.<name>]`.
/** @throws {CompileError} */
export function dependenciesIn(tables: Ref<Map<string, Table | Table[]>>, table: string): Dependency[] {
  let dependencies: Dependency[] = [];
  const listed = tables.get(table);
  if (listed !== undefined && !Array.isArray(listed)) for (const e of listed.keys.values()) dependencies.push(dependency(e.key, e.value));
  const prefix = `${table}.`;
  for (const [tableName, found] of tables) {
    if (!tableName.startsWith(prefix) || Array.isArray(found)) continue;
    const named = tableName.slice(prefix.length as i64);
    // The header's span stands for the key, and the table for its value.
    const key: Spanned<string> = { value: named, start: found.start, end: found.end };
    const value: SpannedValue = { value: found.keys.clone(), start: found.start, end: found.end };
    dependencies.push(dependency(key, value));
  }
  return dependencies;
}

// A `capabilities = ["net", ...]` list, each name one of the five and given once; none when absent.
/** @throws {CompileError} */
function capabilityList(found: Ref<{ key: Spanned<string>; value: SpannedValue } | undefined>): Capability[] {
  if (found === undefined) return [];
  const form = `'capabilities' is a list of ${CAPABILITIES.map((c) => `"${c}"`).join(", ")}, as in capabilities = ["net"]`;
  const list: Ref<TomlValue> = found.value.value;
  if (!Array.isArray(list)) throw new CompileError("E0905", form, found.value.start, found.value.end);
  let all: Capability[] = [];
  for (const v of list) {
    const written: Ref<TomlValue> = v.value;
    if (typeof written !== "string") throw new CompileError("E0905", form, v.start, v.end);
    const known = CAPABILITIES.find((c) => c === written);
    if (known === undefined) throw new CompileError("E0905", `'${written}' isn't a capability; ${form}`, v.start, v.end);
    if (all.includes(known)) throw new CompileError("E0905", `'${written}' is listed twice`, v.start, v.end);
    all.push(known);
  }
  return all;
}

// The string at `field` in `keys`, if it is there; anything else there is refused, with how a
// string is written when `example` says so.
/** @throws {CompileError} */
function textIn(keys: Ref<Entries>, field: string, example: boolean): Spanned<string> | undefined {
  const found = keys.get(field);
  if (found === undefined) return undefined;
  const written = found.value.value;
  if (typeof written !== "string") throw new CompileError("E0905", example ? `'${field}' is a string, as in ${field} = "..."` : `'${field}' is a string`, found.value.start, found.value.end);
  return { value: written, start: found.value.start, end: found.value.end };
}

/** @throws {CompileError} */
function required(pkg: Ref<Table>, field: string): Spanned<string> {
  const found = textIn(pkg.keys, field, true);
  if (found === undefined) throw new CompileError("E0905", `[package] needs a '${field}'`, pkg.start, pkg.end);
  return found;
}

// The package's `entry` or `lib`, a .fsh file inside it, or `fallback` when it names none.
/** @throws {CompileError} */
function packageFile(pkg: Ref<Table>, field: string, fallback: string): string {
  const found = textIn(pkg.keys, field, true);
  if (found === undefined) return fallback;
  if (!found.value.endsWith(".fsh")) throw new CompileError("E0905", `the ${field} is a .fsh file, as in ${field} = "${fallback}"`, found.start, found.end);
  if (isAbsolute(found.value) || normalize(found.value).split(sep)[0] === "..") throw new CompileError("E0905", `the ${field} is a file inside the package, as in ${field} = "${fallback}"`, found.start, found.end);
  return found.value;
}

// A `[rust-dependencies]` entry in one of Cargo's forms: `name = "1.2"`, or a table with `version`,
// `features`, `default-features`, and `path`, or `git` with one of `rev`, `tag` and `branch`, and
// `package` when `name` is an alias for the crate.
/** @throws {CompileError} */
function rustDependency(key: Ref<Spanned<string>>, value: Ref<SpannedValue>): RustDependency {
  let made: RustDependency = { name: key.value, start: key.start, end: value.end };
  if (!validCrate(key.value)) throw new CompileError("E0905", `'${key.value}' isn't a crate name; a crate's name is letters, digits, '_' and '-', starting with a letter or '_'`, key.start, key.end);
  if (typeof value.value === "string") {
    made.version = value.value;
    return made;
  }
  const form = "a Rust dependency is a version, as in \"1.2\", or a table as Cargo takes it, as in { version = \"1.2\", features = [\"derive\"] }, { path = \"../crate\" } or { git = \"https://...\", rev = \"<commit>\" }";
  if (!(value.value instanceof Map)) throw new CompileError("E0905", form, value.start, value.end);
  const entries: Ref<Entries> = value.value;
  const keys = ["version", "features", "default-features", "path", "git", "rev", "tag", "branch", "package"];
  for (const { key: k } of entries.values()) {
    if (!keys.includes(k.value)) throw new CompileError("E0905", `a Rust dependency has no key '${k.value}'; it has ${keys.join(", ")}`, k.start, k.end);
  }
  const version = textIn(entries, "version", false);
  const path = textIn(entries, "path", false);
  const git = textIn(entries, "git", false);
  const rev = textIn(entries, "rev", false);
  const tag = textIn(entries, "tag", false);
  const branch = textIn(entries, "branch", false);
  const renamed = textIn(entries, "package", false);
  if (renamed !== undefined && !validCrate(renamed.value)) throw new CompileError("E0905", `'${renamed.value}' isn't a crate name; a crate's name is letters, digits, '_' and '-', starting with a letter or '_'`, renamed.start, renamed.end);
  let named: string[] | undefined = undefined;
  const features = entries.get("features");
  if (features !== undefined) {
    const list = features.value.value;
    const wrong = "'features' is a list of strings, as in features = [\"derive\"]";
    if (!Array.isArray(list)) throw new CompileError("E0905", wrong, features.value.start, features.value.end);
    let all: string[] = [];
    for (const f of list) {
      if (typeof f.value !== "string") throw new CompileError("E0905", wrong, features.value.start, features.value.end);
      all.push(f.value);
    }
    named = all;
  }
  let on: boolean | undefined = undefined;
  const defaults = entries.get("default-features");
  if (defaults !== undefined) {
    const written = defaults.value.value;
    if (typeof written !== "boolean") throw new CompileError("E0905", "'default-features' is true or false", defaults.value.start, defaults.value.end);
    on = written;
  }
  if (path !== undefined && git !== undefined) throw new CompileError("E0905", "a Rust dependency comes from a path or from git, not both", value.start, value.end);
  if (version === undefined && path === undefined && git === undefined) throw new CompileError("E0905", form, value.start, value.end);
  let pins: { start: usize; end: usize }[] = [];
  if (rev !== undefined) pins.push({ start: rev.start, end: rev.end });
  if (tag !== undefined) pins.push({ start: tag.start, end: tag.end });
  if (branch !== undefined) pins.push({ start: branch.start, end: branch.end });
  if (pins.length > 0 && git === undefined) throw new CompileError("E0905", "rev, tag and branch choose a git dependency's commit; this one isn't from git", pins[0]!.start, pins[0]!.end);
  if (pins.length > 1) throw new CompileError("E0905", "a git dependency takes one of rev, tag and branch", pins[1]!.start, pins[1]!.end);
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
function dependency(key: Ref<Spanned<string>>, value: Ref<SpannedValue>): Dependency {
  if (!validName(key.value)) throw new CompileError("E0905", `'${key.value}' isn't a package name: ${NAME_RULE}`, key.start, key.end);
  if (typeof value.value === "string") {
    const range = value.value;
    if (parseRange(range) === undefined) throw new CompileError("E0905", `'${range}' isn't a version range; write one as package.json does, as in "^1.2.0" or ">=1.0.0 <2.0.0"`, value.start, value.end);
    return { name: key.value, start: key.start, end: value.end, version: range };
  }
  const form = "a dependency is a version range, as in \"^1.2.0\", or a table naming where it comes from, as in { path = \"../util\" } or { git = \"https://...\", rev = \"<commit>\" }";
  if (!(value.value instanceof Map)) throw new CompileError("E0905", form, value.start, value.end);
  const entries: Ref<Entries> = value.value;
  for (const { key: k } of entries.values()) {
    if (!["version", "path", "git", "rev", "capabilities", "workspace"].includes(k.value)) throw new CompileError("E0905", `a dependency has no key '${k.value}'; it has version, path, or git and rev, workspace, and capabilities`, k.start, k.end);
  }
  const capabilities = entries.has("capabilities") ? capabilityList(entries.get("capabilities")) : undefined;
  const shared = entries.get("workspace");
  if (shared !== undefined) {
    if (shared.value.value !== true) throw new CompileError("E0905", "'workspace' is true, taking the dependency from the workspace's [workspace.dependencies]", shared.value.start, shared.value.end);
    for (const { key: k } of entries.values()) {
      if (k.value !== "workspace" && k.value !== "capabilities") throw new CompileError("E0905", `a dependency from the workspace takes where it comes from there; '${k.value}' doesn't go with workspace = true`, k.start, k.end);
    }
    return { name: key.value, start: key.start, end: value.end, capabilities, workspace: true };
  }
  const version = textIn(entries, "version", false);
  const path = textIn(entries, "path", false);
  const git = textIn(entries, "git", false);
  const rev = textIn(entries, "rev", false);
  const places = (version !== undefined ? 1 : 0) + (path !== undefined ? 1 : 0) + (git !== undefined ? 1 : 0);
  if (places > 1) throw new CompileError("E0905", "a dependency comes from one place: the registry by version, a path, or git", value.start, value.end);
  const name = key.value;
  const start = key.start;
  const end = value.end;
  if (version !== undefined) {
    if (rev !== undefined) throw new CompileError("E0905", "rev pins a git dependency; a registry one is chosen by its version range", rev.start, rev.end);
    if (parseRange(version.value) === undefined) throw new CompileError("E0905", `'${version.value}' isn't a version range; write one as package.json does, as in "^1.2.0" or ">=1.0.0 <2.0.0"`, version.start, version.end);
    return { name, start, end, capabilities, version: version.value };
  }
  if (path !== undefined) return { name, start, end, capabilities, path: path.value };
  if (git === undefined) throw new CompileError("E0905", form, value.start, value.end);
  if (git.value.startsWith("-")) throw new CompileError("E0905", "a git URL can't start with '-'", git.start, git.end);
  if (rev === undefined) throw new CompileError("E0905", "a git dependency is pinned to a commit, as in rev = \"3f2a9c1\"; branches and tags move", value.start, value.end);
  if (!/^[0-9a-f]{7,40}$/.test(rev.value)) throw new CompileError("E0905", "rev is a commit's hash, 7 to 40 lowercase hex digits; branches and tags move", rev.start, rev.end);
  return { name, start, end, capabilities, git: git.value, rev: rev.value };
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
    return globs !== undefined && globs!.length > 0 ? { dir, globs: [...globs!] } : undefined;
  } catch (_e) {
    return undefined;
  }
}

// The reads of the package holding each of `paths`, in order: none for std's modules, a
// playground's, and a file in no package or one whose package lists none. Each directory's package
// is looked up once.
export function readsFor(paths: Ref<string[]>): (Reads | undefined)[] {
  let byDir = new Map<string, Reads | undefined>();
  let out: (Reads | undefined)[] = [];
  for (const p of paths) {
    if (p.startsWith("std:") || p.startsWith("memory:")) {
      out.push(undefined);
      continue;
    }
    const dir = dirname(resolve(p));
    if (!byDir.has(dir)) byDir.set(dir, readsOf(p));
    const r = byDir.get(dir);
    out.push(r === undefined ? undefined : { dir: r!.dir, globs: [...r!.globs] });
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
export function sqlSchemaOf(entry: string): { written: string; path: string; text?: string } | undefined {
  return packageFileOf(entry, false);
}

// The same for the stylesheet the package names under `[jsx] stylesheet`.
export function stylesheetOf(entry: string): { written: string; path: string; text?: string } | undefined {
  return packageFileOf(entry, true);
}

function packageFileOf(entry: string, stylesheet: boolean): { written: string; path: string; text?: string } | undefined {
  let written: string | undefined = undefined;
  let dir = "";
  try {
    const manifest = findManifest(dirname(resolve(entry)));
    if (manifest === undefined) return undefined;
    dir = dirname(manifest!);
    const m = readManifest(readFileSync(manifest!, "utf8"), dir);
    written = stylesheet ? m.stylesheet : m.sqlSchema;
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
  if (pkg === undefined || Array.isArray(pkg)) throw new CompileError("E0905", `${MANIFEST} needs a [package] table with the package's name and version`, 0, 1);
  return pkg;
}

// Where a [package] table's `field` is written, or the table's own place without it.
export function spanOf(pkg: Ref<Table>, field: string): { start: usize; end: usize } {
  const entry = pkg.keys.get(field);
  return entry !== undefined ? { start: entry.value.start, end: entry.value.end } : { start: pkg.start, end: pkg.end };
}

// An error about the manifest at `file`, at its `entry` or `lib` key or else its [package] table.
/** @throws {CompileError | IoError} */
export function fieldError(file: string, field: "entry" | "lib", message: string): CompileError {
  const src = readFileSync(file, "utf8");
  const pkg = packageTable(src);
  const at = spanOf(pkg, field);
  return inManifest(new CompileError("E0905", message, at.start, at.end), file, src);
}

// Has a compile error found in the manifest at `file` render against that file.
/** @throws {IoError} */
export function inManifest(e: CompileError, file: string, given?: string): CompileError {
  if (e.sources.length === 0) {
    const src = given ?? readFileSync(file, "utf8");
    const shown = relative(resolve(), file);
    e.sources = [{ base: 0, src, file: shown !== "" ? shown : file }];
  }
  return e;
}

// A new package named `name` in `dir`: its manifest, and a greeting entry, or for a library a
// `lib` with an example test, and a `.gitignore` where there are none, so a directory already
// holding code keeps it.
/** @throws {IoError} */
export function createPackage(dir: string, name: string, lib = false): void {
  mkdirSync(join(dir, "src"), { recursive: true });
  writeFileSync(join(dir, MANIFEST), `[package]\nname = "${name}"\nversion = "0.1.0"\n${lib ? `lib = "src/lib.fsh"\n` : ""}\n[dependencies]\n`);
  const entry = join(dir, "src", lib ? "lib.fsh" : "main.fsh");
  if (!existsSync(entry)) writeFileSync(entry, lib ? LIB_TEMPLATE : `function main() {\n  console.log("Hello from ${name}!");\n}\n`);
  const ignore = join(dir, ".gitignore");
  if (!existsSync(ignore)) writeFileSync(ignore, "/target\n");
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

// `fish.toml`'s text with `line` added to its [dependencies], after the last entry there or a new
// table at the end, every other byte as it was.
export function withDependency(src: string, line: string): string {
  // A file written with CRLF line ends keeps them.
  const eol = src.includes("\r\n") ? "\r\n" : "\n";
  let lines = src.split("\n");
  const header = lines.findIndex((l) => /^\s*\[\s*("dependencies"|'dependencies'|dependencies)\s*\]\s*(#.*)?\r?$/.test(l));
  if (header < 0) return `${src}${src === "" || src.endsWith("\n") ? "" : eol}${eol}[dependencies]${eol}${line}${eol}`;
  let at = header as usize;
  for (let i = at + 1; i < lines.length && !/^\s*\[/.test(lines[i]!); i++) if (/^\s*[^\s#]/.test(lines[i]!)) at = i;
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
    for (let i = first + 1; i < lines.length && !/^\s*\[/.test(lines[i]!); i++) if (/^\s*[^\s#]/.test(lines[i]!)) last = i;
  }
  lines.splice(first as i64, (last - first + 1) as i64);
  return lines.join("\n");
}
