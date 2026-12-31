import { spawnSync, which } from "std:child_process";
import { createHash, randomUUID } from "std:crypto";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  realpathSync,
  renameSync,
  rmSync,
  statSync,
  symlinkSync,
  utimesSync,
} from "std:fs";
import { basename, dirname, join } from "std:path";
import { firstLine, gitWith, isLocalGit } from "./git.fsh";
import { validName, type Manifest } from "./manifest.fsh";
import {
  compare,
  formatVersion,
  parseRange,
  parseVersion,
  satisfies,
  type Range,
  type Version,
} from "./semver.fsh";
import { cacheDir } from "./target.fsh";
import {
  fetchWithAuth,
  redactSecret,
  resolveRegistryToken,
  sanitizeUrl,
} from "./registry_auth.fsh";

// The registry's index when nothing names another.
export const DEFAULT_REGISTRY = "https://github.com/fishlang-dev/registry";

// Current version of the registry index entry JSON schema.
// Unversioned lines are read as schemaVersion 1 for backward compatibility.
export const INDEX_SCHEMA_VERSION: i64 = 2;

// One version of a package as the index lists it.
export type IndexEntry = {
  schemaVersion: i64;
  name: string;
  version: Version;
  text: string;
  dependencies: Map<string, string>;
  sha256: string;
  yanked: boolean;
  unsafe: boolean;
  description?: string;
  provenance?: string;
};

// A registry's index, cloned into the cache: where its archives are, and each package's versions.
export class Index {
  readonly url: string;
  readonly dl: string;
  readonly dir: string;

  constructor(url: string, dl: string, dir: string) {
    this.url = url;
    this.dl = dl;
    this.dir = dir;
  }

  /** @throws {Error | IoError} */
  versions(name: string): IndexEntry[] {
    this.fetch(name);
    return versions(this.url, this.dir, name);
  }

  // The package's versions, none when the index doesn't have the package.
  /** @throws {Error | IoError} */
  listed(name: string): IndexEntry[] {
    this.fetch(name);
    if (validName(name) && !existsSync(join(this.dir, name.slice(0, 2), name)))
      return [];
    return versions(this.url, this.dir, name);
  }

  // The security advisories the index has on the package, none when it has none.
  /** @throws {Error | IoError} */
  advisories(name: string): Advisory[] {
    this.fetch(name);
    return advisoriesIn(this.dir, name);
  }

  // A sparse index's files for the package, its versions and its advisories, read again, so a
  // build that resolves through the index sees the advisories it would warn about.
  /** @throws {Error | IoError} */
  private fetch(name: string): void {
    if (sparseBase(this.url) === undefined || !validName(name)) return;
    fetchSparse(this.url, this.dir, join(name.slice(0, 2), name));
    fetchSparse(this.url, this.dir, advisoryPath(name));
  }
}

// A package a search found: its newest version not yanked, and that version's description.
export type Found = { name: string; version: string; description: string };

// The index's packages whose name or description holds every word of `query`, case ignored: an
// exact name first, then names holding the query, then the rest, each in name order. A package
// whose every version is yanked isn't found.
/** @throws {Error | IoError} */
export function search(index: Ref<Index>, query: string): Found[] {
  if (sparseBase(index.url) !== undefined)
    throw new Error(
      `the registry '${index.url}' is served over HTTP, whose index doesn't list its packages; search it at ${sparseBase(index.url)!.replace(/\/index$/, "")}/api/v1/search?q=<name>`,
    );
  const wanted = query.toLowerCase().trim();
  const words = wanted.split(/\s+/).filter((w) => w !== "");
  let found: Found[] = [];
  for (const prefix of readdirSync(index.dir)) {
    // Packages are filed under their name's first two letters; config.json, .git and archives aren't.
    if (prefix.length > 2 || !statSync(join(index.dir, prefix)).isDirectory())
      continue;
    for (const name of readdirSync(join(index.dir, prefix))) {
      if (!validName(name) || !name.startsWith(prefix)) continue;
      const listed = versions(index.url, index.dir, name);
      let best = listed.length;
      for (let i: usize = 0; i < listed.length; i++)
        if (
          !listed[i]!.yanked &&
          (best === listed.length ||
            compare(listed[i]!.version, listed[best]!.version) > 0)
        )
          best = i;
      if (best === listed.length) continue;
      const description = listed[best]!.description ?? "";
      const haystack = `${name} ${description.toLowerCase()}`;
      if (words.every((w) => haystack.includes(w)))
        found.push({ name, version: listed[best]!.text, description });
    }
  }
  const rank = (f: Ref<Found>): i64 =>
    f.name === wanted ? 0 : f.name.includes(wanted) ? 1 : 2;
  found.sort((a, b) =>
    rank(a) !== rank(b)
      ? rank(a) - rank(b)
      : a.name < b.name
        ? -1
        : a.name > b.name
          ? 1
          : 0,
  );
  return found;
}

// The registry `--registry` named, ahead of every other source, once main has read it.
const CHOSEN = new Lock<string[]>([]);

export function useRegistry(url: string): void {
  CHOSEN.update((c) => {
    c.push(url);
  });
}

// The index a program uses: --registry, then FISH_REGISTRY, else its own package's [registry],
// else Fish's.
export function registryUrl(root: Ref<Manifest>): string {
  return chosenRegistry(root.registry);
}

// The same, with `own` the [registry] of the package, if any, a command runs in.
export function chosenRegistry(own: string | undefined): string {
  const chosen = CHOSEN.update((c): string =>
    c.length > 0 ? c[c.length - 1]! : "",
  );
  if (chosen !== "") return chosen;
  const env = process.env.FISH_REGISTRY;
  if (env !== undefined && env !== "") return env;
  if (own !== undefined && own !== "") return own;
  return DEFAULT_REGISTRY;
}

// The index at `url`, cloned into the cache once and cloned again only when `refresh` asks. Each
// clone is a directory of its own and `current` links to the newest, swapped in one rename, so a
// build reads one whole clone however many others are fetching at the same moment.
/** @throws {Error | IoError} */
export function openIndex(url: string, refresh: boolean = false): Index {
  if (url.startsWith("-"))
    throw new Error(`the registry '${url}' can't start with '-'`);
  const base = indexBase(url);
  const current = join(base, "current");
  const sparse = sparseBase(url) !== undefined;
  if (sparse) {
    mkdirSync(current, { recursive: true });
    if (refresh || !existsSync(join(current, "config.json")))
      fetchSparse(url, current, "config.json");
    if (!existsSync(join(current, "config.json")))
      throw new Error(`the registry '${url}' has no config.json`);
  } else if (refresh || !existsSync(join(current, "config.json")))
    clone(url, base);
  const dir = realpathSync(current);
  // A clone in use is kept fresh, so another build's cleanup of hour-old clones leaves it alone.
  utimesSync(dir, new Date(), new Date());
  return readIndex(url, dir);
}

// Where the cache keeps the index at `url`.
function indexBase(url: string): string {
  return join(
    cacheDir(),
    "index",
    `${url
      .replace(/^[a-z+]+:\/\//, "")
      .replace(/[^A-Za-z0-9._-]+/g, "-")
      .slice(
        -60,
      )}-${createHash("sha256").update(url).digest("hex").slice(0, 12)}`,
  );
}

// The index at `url` as the cache last held it, read without the network; undefined when the
// cache has never held it.
/** @throws {Error | IoError} */
export function cachedIndex(url: string): Index | undefined {
  const current = join(indexBase(url), "current");
  if (!existsSync(join(current, "config.json"))) return undefined;
  return readIndex(url, realpathSync(current));
}

/** @throws {Error | IoError} */
function readIndex(url: string, dir: string): Index {
  let dl: unknown = undefined;
  try {
    dl = JSON.parse<{ dl?: string }>(
      readFileSync(join(dir, "config.json"), "utf8"),
    ).dl;
  } catch (_e) {
    throw new Error(`the registry '${url}' has no readable config.json`);
  }
  if (
    typeof dl !== "string" ||
    !dl.includes("{name}") ||
    !dl.includes("{version}")
  )
    throw new Error(
      `the registry '${url}' has a config.json without a "dl" naming {name} and {version}`,
    );
  return new Index(url, dl, dir);
}

// The HTTP base of an index served over HTTP rather than git, written `sparse+<url>` as Cargo
// writes one, when `url` is one.
export function sparseBase(url: string): string | undefined {
  if (!url.startsWith("sparse+http://") && !url.startsWith("sparse+https://"))
    return undefined;
  return url.slice(7).replace(/\/+$/, "");
}

// Fetches one file of a sparse index into dir, at its path below the base; a file the index
// doesn't have is removed, so a package unpublished there is no longer found.
/** @throws {Error | IoError} */
function fetchSparse(url: string, dir: string, path: string): void {
  if (which("curl") === null)
    throw new Error(
      `reading the registry '${sanitizeUrl(url)}' needs the curl command, which isn't on PATH; install curl`,
    );
  const file = join(dir, path);
  mkdirSync(dirname(file), { recursive: true });
  const part = `${file}.${randomUUID()}`;
  const targetUrl = `${sparseBase(url)!}/${path}`;
  const token = resolveRegistryToken(targetUrl, url);
  const res = fetchWithAuth(targetUrl, {
    allowHttp: true,
    maxSize: 16777216,
    maxTime: 60,
    maxRedirects: 10,
    outputFile: part,
    registryUrl: url,
    token,
  });
  if (res.error !== "" || (res.status !== 200 && res.status !== 404)) {
    rmSync(part, { force: true });
    const detail = res.error !== "" ? res.error : `it answered ${res.status}`;
    throw new Error(
      redactSecret(
        `can't read the registry '${sanitizeUrl(url)}': ${detail}`,
        token,
      ),
    );
  }
  if (res.status === 404) {
    rmSync(part, { force: true });
    rmSync(file, { force: true });
    return;
  }
  renameSync(part, file);
}

// A fresh clone beside the others, then `current` pointed at it; clones an hour old are removed.
/** @throws {Error | IoError} */
function clone(url: string, base: string) {
  if (which("git") === null)
    throw new Error(
      `reading the registry '${url}' needs the git command, which isn't on PATH; install git`,
    );
  mkdirSync(base, { recursive: true });
  const work = mkdtempSync(join(base, "clone-"));
  const done = gitWith(
    work,
    isLocalGit(url),
    "clone",
    "--quiet",
    "--depth",
    "1",
    "--",
    url,
    ".",
  );
  if (done.status !== 0) {
    rmSync(work, { recursive: true, force: true });
    throw new Error(
      `can't read the registry '${url}': ${firstLine(new TextDecoder().decode(done.stderr))}`,
    );
  }
  const link = join(base, `current.${randomUUID()}`);
  rmSync(link, { force: true });
  symlinkSync(basename(work), link);
  renameSync(link, join(base, "current"));
  const keep = realpathSync(join(base, "current"));
  for (const e of readdirSync(base)) {
    const old = join(base, e);
    try {
      if (
        e.startsWith("clone-") &&
        old !== work &&
        realpathSync(old) !== keep &&
        (Date.now() as f64) - statSync(old).mtimeMs > 3_600_000
      )
        rmSync(old, { recursive: true, force: true });
    } catch (_e) {
      // Removed by another build meanwhile.
    }
  }
}

// An index file's line as JSON says it; what it holds is checked by `versions`, since TypeScript
// takes JSON.parse's word for the types and Fish doesn't.
type IndexLine = {
  schemaVersion?: i64;
  name?: string;
  version?: string;
  sha256?: string;
  dependencies?: { [name: string]: string };
  yanked?: boolean;
  unsafe?: boolean;
  description?: string;
  provenance?: string;
};

const isString = (v: Ref<unknown>): boolean => typeof v === "string";
// JSON's null is a value here, not a field left out, under TypeScript.
const present = (v: Ref<unknown>): boolean => v !== undefined && v !== null;
const isObject = (v: Ref<unknown>): boolean =>
  typeof v === "object" && v !== null && !Array.isArray(v);

/** @throws {Error} */
function indexLine(line: string, at: string): IndexLine {
  try {
    JSON.parse(line);
  } catch (_e) {
    throw new Error(`${at}: it isn't JSON`);
  }
  if (!line.trimStart().startsWith("{"))
    throw new Error(`${at}: it names 'undefined'`);
  try {
    return JSON.parse<IndexLine>(line);
  } catch (_e) {
    throw new Error(`${at}: its fields aren't the types an index line's are`);
  }
}

// A semantic version as fish.toml has one written: no leading zeros, no `v`, no build metadata.
const PLAIN =
  /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(-(0|[1-9]\d*|\d*[A-Za-z-][0-9A-Za-z-]*)(\.(0|[1-9]\d*|\d*[A-Za-z-][0-9A-Za-z-]*))*)?$/;

// A package's versions from its index file, two letters deep as crates.io keeps it, each line one
// version; a line that isn't one is refused naming where it is.
/** @throws {Error | IoError} */
export function versions(url: string, dir: string, name: string): IndexEntry[] {
  if (!validName(name)) throw new Error(`'${name}' isn't a package name`);
  const file = join(dir, name.slice(0, 2), name);
  if (!existsSync(file))
    throw new Error(`the registry has no package '${name}'`);
  let seen = new Set<string>();
  let entries: IndexEntry[] = [];
  const lines = readFileSync(file, "utf8").split("\n");
  for (let i: usize = 0; i < lines.length; i++) {
    const line = lines[i]!;
    if (line.trim() === "") continue;
    const at = `the registry's entry for '${name}' is malformed at line ${i + 1}`;
    const raw = indexLine(line, at);
    const schemaVersion = raw.schemaVersion ?? 1;
    if (schemaVersion < 1 || schemaVersion > INDEX_SCHEMA_VERSION)
      throw new Error(
        `${at}: unsupported index schemaVersion ${schemaVersion}; this fishc supports versions 1..${INDEX_SCHEMA_VERSION}`,
      );
    const named = raw.name;
    if (named !== name)
      throw new Error(
        `${at}: it names '${named === undefined ? "undefined" : named}'`,
      );
    const written = raw.version;
    const text = written !== undefined && isString(written) ? written : "";
    const version = text !== "" ? parseVersion(text) : undefined;
    // A version written plainly that parseVersion still refuses has a part past what npm reads, as
    // a fishc that didn't check could publish; it leaves out that version alone, not the package.
    if (version === undefined && PLAIN.test(text)) continue;
    // Written exactly as it's printed, since it goes into URLs, cache paths and the lock.
    if (version === undefined || formatVersion(version) !== text)
      throw new Error(
        `${at}: its version isn't a semantic version written plainly, as in "1.2.0"`,
      );
    if (seen.has(text))
      throw new Error(`${at}: version ${text} is listed twice`);
    seen.add(text);
    const sum = raw.sha256;
    if (sum === undefined || !isString(sum) || !/^[0-9a-f]{64}$/.test(sum))
      throw new Error(`${at}: its sha256 isn't 64 hex digits`);
    const deps = raw.dependencies;
    const listed = present(deps);
    if (listed && !isObject(deps))
      throw new Error(`${at}: its dependencies aren't an object`);
    let dependencies = new Map<string, string>();
    if (deps !== undefined && listed) {
      for (const [dep, range] of Object.entries(deps)) {
        if (
          !validName(dep) ||
          !isString(range) ||
          parseRange(range) === undefined
        )
          throw new Error(
            `${at}: its dependency '${dep}' isn't a name with a version range`,
          );
        dependencies.set(dep, range);
      }
    }
    const unsafe = raw.unsafe;
    if (unsafe !== undefined && typeof (unsafe as unknown) !== "boolean")
      throw new Error(`${at}: its unsafe isn't true or false`);
    const description = raw.description;
    if (
      description !== undefined &&
      typeof (description as unknown) !== "string"
    )
      throw new Error(`${at}: its description isn't a string`);
    const provenance = raw.provenance;
    if (
      provenance !== undefined &&
      (!isString(provenance) || !/^[0-9a-f]{64}$/.test(provenance!))
    )
      throw new Error(`${at}: its provenance isn't 64 hex digits`);
    entries.push({
      schemaVersion,
      name,
      version,
      text,
      dependencies,
      sha256: sum,
      yanked: raw.yanked === true,
      unsafe: unsafe === true,
      description,
      provenance,
    });
  }
  return entries;
}

// How bad an advisory is, least first, as npm and GitHub's advisories grade them.
export const SEVERITIES = ["low", "moderate", "high", "critical"];

// A security advisory on a package: its id, how bad it is, the version range it affects, what it
// is, and where to read more.
export type Advisory = {
  id: string;
  severity: string;
  affected: string;
  title: string;
  url: string | undefined;
};

type AdvisoryLine = {
  id?: string;
  severity?: string;
  affected?: string;
  title?: string;
  url?: string;
};

// Where an index keeps a package's advisories: under advisories/, two letters deep as its versions are.
export function advisoryPath(name: string): string {
  return join("advisories", name.slice(0, 2), name);
}

// A package's advisories from the index at `dir`, each line one; a line that isn't one is refused
// naming where it is.
/** @throws {Error | IoError} */
export function advisoriesIn(dir: string, name: string): Advisory[] {
  if (!validName(name)) throw new Error(`'${name}' isn't a package name`);
  const file = join(dir, advisoryPath(name));
  if (!existsSync(file)) return [];
  let seen = new Set<string>();
  let found: Advisory[] = [];
  const lines = readFileSync(file, "utf8").split("\n");
  for (let i: usize = 0; i < lines.length; i++) {
    const line = lines[i]!;
    if (line.trim() === "") continue;
    const at = `the registry's advisories for '${name}' are malformed at line ${i + 1}`;
    if (!line.trimStart().startsWith("{"))
      throw new Error(`${at}: it isn't a JSON object`);
    let raw: AdvisoryLine = {};
    try {
      raw = JSON.parse<AdvisoryLine>(line);
    } catch (_e) {
      throw new Error(
        `${at}: it isn't JSON, or its fields aren't the types an advisory's are`,
      );
    }
    const id = raw.id;
    if (
      id === undefined ||
      !isString(id) ||
      !/^[A-Za-z0-9][A-Za-z0-9._:-]*$/.test(id)
    )
      throw new Error(`${at}: its id isn't letters, digits and . _ : -`);
    if (seen.has(id)) throw new Error(`${at}: ${id} is listed twice`);
    seen.add(id);
    const severity = raw.severity;
    if (
      severity === undefined ||
      !isString(severity) ||
      !SEVERITIES.includes(severity)
    )
      throw new Error(`${at}: its severity isn't ${SEVERITIES.join(", ")}`);
    const affected = raw.affected;
    if (
      affected === undefined ||
      !isString(affected) ||
      parseRange(affected) === undefined
    )
      throw new Error(
        `${at}: its affected versions aren't a version range, as in ">=1.0.0 <1.4.2"`,
      );
    const title = raw.title;
    if (
      title === undefined ||
      !isString(title) ||
      title.trim() === "" ||
      /[\n\r]/.test(title)
    )
      throw new Error(`${at}: its title isn't one line of text`);
    const link = raw.url;
    if (
      present(link) &&
      (link === undefined || !isString(link) || !/^https?:\/\/\S+$/.test(link))
    )
      throw new Error(`${at}: its url isn't an http or https address`);
    found.push({ id, severity, affected, title, url: link });
  }
  return found;
}

// The advisories among `all` whose affected range holds `version`.
export function affecting(all: Ref<Advisory[]>, version: string): Advisory[] {
  const v = parseVersion(version);
  if (v === undefined) return [];
  let hit: Advisory[] = [];
  for (const a of all)
    if (satisfies(v, parseRange(a.affected)!)) hit.push(a.clone());
  return hit;
}

// A range on a package, and who asked for it, for saying so when no version fits.
export type Request = { range: string; by: string };

// One version for each registry package a program needs: for every name, the highest version
// every range on it allows, the ranges coming from the program's own packages and from each
// chosen version's dependencies, repeated until no choice changes. A version the lock holds is
// kept while it still fits, yanked or not; otherwise yanked versions are passed over. A name no
// version fits in one round may fit once a version asking for it is dropped, so only the settled
// choice is refused.
// It doesn't backtrack: ranges only a lower version of another package could satisfy are refused.
// A resolution failure, and the package it is about, for pointing at who asked for it.
export class Unresolved extends Error {
  pkg: string;
  constructor(message: string, pkg: string) {
    super(message);
    this.pkg = pkg;
  }
}

// Whether a version is in every one of a name's ranges.
function fitsAll(e: Ref<IndexEntry>, ranges: Ref<Range[]>): boolean {
  for (const r of ranges) if (!satisfies(e.version, r)) return false;
  return true;
}

function messageOf(e: unknown): string {
  return e instanceof Error
    ? e.message
    : e instanceof IoError
      ? e.message
      : "it failed";
}

// The lowest non-yanked version >= `current` in `all` that no advisory in `advisories` affects
// (and, when `ranges` is non-empty, that fits every range in `ranges`), or undefined when none exists.
export function nearestSafe(
  all: Ref<IndexEntry[]>,
  advisories: Ref<Advisory[]>,
  current: Ref<Version | undefined>,
  ranges: Ref<Range[]>,
): IndexEntry | undefined {
  let fitting: IndexEntry[] = [];
  for (const e of all) {
    if (e.yanked) continue;
    if (current !== undefined && compare(e.version, current!) < 0) continue;
    if (ranges.length > 0) {
      if (!fitsAll(e, ranges)) continue;
    } else if (
      e.version.pre.length > 0 &&
      (current === undefined || current!.pre.length === 0)
    ) {
      continue;
    }
    if (affecting(advisories, e.text).length > 0) continue;
    fitting.push(e.clone());
  }
  fitting.sort((a, b) => compare(a.version, b.version));
  return fitting.length > 0 ? fitting[0]!.clone() : undefined;
}

/** @throws {Error | IoError | Unresolved} */
export function resolveVersions(
  index: Ref<Index>,
  roots: Ref<Map<string, Request[]>>,
  locked: Map<string, string> = new Map<string, string>(),
  versionOverrides: Map<string, string> = new Map<string, string>(),
  skipRegistry: Set<string> = new Set<string>(),
  fixAdvisories: Set<string> = new Set<string>(),
): Map<string, IndexEntry> {
  let chosen = new Map<string, IndexEntry>();
  let read = new Map<string, IndexEntry[]>();
  let advRead = new Map<string, Advisory[]>();
  // Only a round that changes a choice already made counts toward the limit, so a long chain of
  // new packages always settles.
  for (let changes = 0; changes < 100;) {
    let requests = new Map<string, Request[]>();
    for (const [name, rs] of roots) {
      if (!skipRegistry.has(name)) requests.set(name, [...rs]);
    }
    for (const entry of chosen.values()) {
      for (const [dep, range] of entry.dependencies) {
        if (skipRegistry.has(dep)) continue;
        const had = requests.get(dep);
        let asked: Request[] = had !== undefined ? had : [];
        asked.push({ range, by: `${entry.name} ${entry.text}` });
        requests.set(dep, asked);
      }
    }
    let next = new Map<string, IndexEntry>();
    let unfit = new Map<string, Request[]>();
    for (const [name, rs] of requests) {
      let ranges: Range[] = [];
      const overriddenRange = versionOverrides.get(name);
      if (overriddenRange !== undefined) {
        ranges.push(parseRange(overriddenRange)!);
      } else {
        for (const r of rs) ranges.push(parseRange(r.range)!);
      }
      if (!read.has(name)) {
        try {
          read.set(name, index.versions(name));
        } catch (e) {
          throw new Unresolved(messageOf(e), name);
        }
      }
      const all = read.get(name)!;
      const want = locked.get(name);
      // The index leaves such a version out, so resolving again would move off it without a word.
      if (want !== undefined && parseVersion(want) === undefined)
        throw new Unresolved(
          `the lock pins '${name}' at ${want}, a version with a part past 9007199254740991 that npm can't read and the registry's versions leave out; run 'fishc update ${name}' to move to one that fits`,
          name,
        );
      let best: IndexEntry | undefined = undefined;
      if (fixAdvisories.has(name)) {
        if (!advRead.has(name)) {
          try {
            advRead.set(name, index.advisories(name));
          } catch (e) {
            throw new Unresolved(messageOf(e), name);
          }
        }
        const cur = want !== undefined ? parseVersion(want) : undefined;
        best = nearestSafe(all, advRead.get(name)!, cur, ranges);
      }
      if (best === undefined) {
        best = all.find((e) => e.text === want && fitsAll(e, ranges));
      }
      if (best === undefined) {
        let fitting = all.filter((e) => !e.yanked && fitsAll(e, ranges));
        fitting.sort((a, b) => compare(a.version, b.version));
        best = fitting.at(-1);
      }
      if (best !== undefined) next.set(name, best);
      else if (overriddenRange !== undefined)
        unfit.set(name, [{ range: overriddenRange, by: "[overrides]" }]);
      else unfit.set(name, [...rs]);
    }
    let settled = next.size === chosen.size;
    for (const [name, e] of next) {
      const was = chosen.get(name);
      if (was === undefined || was.text !== e.text) settled = false;
    }
    if (settled) {
      for (const [name, rs] of unfit)
        throw new Unresolved(
          `no version of '${name}' fits every range on it: ${rs.map((r) => `'${r.range}' from ${r.by}`).join(", ")}`,
          name,
        );
      return next;
    }
    let moved = false;
    for (const [name, e] of chosen) {
      const now = next.get(name);
      if (now === undefined || now.text !== e.text) moved = true;
    }
    if (moved) changes++;
    chosen = next;
  }
  throw new Error(
    "the registry's versions keep changing which others fit; pin one of them to a narrower range",
  );
}

// What `fishc info` prints for `name`: its newest version not yanked (the newest when every one
// is) and that version's description, every version newest first with yanked and unsafe marked,
// and that version's dependencies resolved as a build would, each marked when the version picked
// uses unsafe, with the indirect ones that do after them. None when the index lacks the package.
/** @throws {Error | IoError} */
export function info(index: Ref<Index>, name: string): string[] {
  let listed = index.listed(name);
  if (listed.length === 0) return [];
  listed.sort((a, b) => compare(b.version, a.version));
  let at: usize = 0;
  for (let i = listed.length; i > 0; i--)
    if (!listed[i - 1]!.yanked) at = i - 1;
  const version = listed[at]!.text;
  const description = (listed[at]!.description ?? "")
    .replace(/\s+/g, " ")
    .trim();
  let lines: string[] = [
    description === ""
      ? `${name} ${version}`
      : `${name} ${version}    # ${description}`,
    "versions:",
  ];
  for (const e of listed) {
    let marks: string[] = [];
    if (e.yanked) marks.push("yanked");
    if (e.unsafe) marks.push("uses unsafe");
    lines.push(
      marks.length === 0 ? `  ${e.text}` : `  ${e.text} (${marks.join(", ")})`,
    );
  }
  let roots = new Map<string, Request[]>();
  let direct: string[] = [];
  for (const [dep, range] of listed[at]!.dependencies) {
    direct.push(dep);
    roots.set(dep, [{ range, by: `${name} ${version}` }]);
  }
  if (direct.length === 0) {
    lines.push("dependencies: none");
    return lines;
  }
  direct.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  lines.push(`dependencies of ${version}:`);
  let picked = new Map<string, IndexEntry>();
  let unresolved = "";
  try {
    picked = resolveVersions(index, roots);
  } catch (e) {
    unresolved = messageOf(e);
  }
  for (const dep of direct) {
    const range = roots.get(dep)![0]!.range;
    const p = picked.get(dep);
    lines.push(
      p === undefined
        ? `  ${dep} = "${range}"`
        : `  ${dep} = "${range}" -> ${p.text}${p.unsafe ? ", uses unsafe" : ""}`,
    );
  }
  let indirect: string[] = [];
  for (const [dep, e] of picked)
    if (!roots.has(dep) && e.unsafe) indirect.push(dep);
  indirect.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  for (const dep of indirect)
    lines.push(`  ${dep} ${picked.get(dep)!.text} (indirect), uses unsafe`);
  if (unresolved !== "") lines.push(`  they don't resolve: ${unresolved}`);
  return lines;
}
