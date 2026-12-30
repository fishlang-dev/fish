import { spawnSync, which } from "std:child_process";
import { randomUUID } from "std:crypto";
import {
  existsSync,
  lstatSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  realpathSync,
  renameSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { dirname, join, resolve } from "std:path";
import type { NpmPart } from "./bundle.fsh";
import { lockedRegistry, LOCKFILE } from "./dependencies.fsh";
import { CompileError } from "./diag.fsh";
import { findManifest } from "./manifest.fsh";
import {
  advisoriesIn,
  affecting,
  cachedIndex,
  openIndex,
  SEVERITIES,
  type Advisory,
} from "./registry_index.fsh";
import { parseRange } from "./semver.fsh";
import { cacheDir } from "./target.fsh";
import { workspaceOf } from "./workspace.fsh";

// A locked registry package and the advisories that affect its version, the worst first.
export type Affected = {
  name: string;
  version: string;
  advisories: Advisory[];
};

// What `fishc audit` found: how many registry packages the lock holds, and those advisories affect.
export type Audit = { packages: usize; affected: Affected[] };

// The directory holding the lock of the package whose fish.toml is `manifestFile`: its
// workspace's root, else its own.
/** @throws {CompileError | IoError} */
export function lockDirFor(manifestFile: string): string {
  const dir = realpathSync(dirname(manifestFile));
  const ws = workspaceOf(dir);
  return ws !== undefined ? ws.dir : dir;
}

function urlsOf(
  locked: Ref<{ name: string; version: string; url: string }[]>,
): string[] {
  let urls: string[] = [];
  for (const p of locked) if (!urls.includes(p.url)) urls.push(p.url);
  return urls;
}

// The worst first, then by id.
function ranked(hit: Advisory[]): Advisory[] {
  let sorted = hit;
  sorted.sort((a, b) => {
    const worse =
      SEVERITIES.indexOf(b.severity) - SEVERITIES.indexOf(a.severity);
    return worse !== 0 ? worse : a.id < b.id ? -1 : a.id > b.id ? 1 : 0;
  });
  return sorted;
}

// Each registry package in the lock in `lockDir` checked against its index's advisories, the index
// read again first unless `offline`, which reads the cache alone.
/** @throws {CompileError | Error | IoError} */
export function auditLock(lockDir: string, offline: boolean): Audit {
  const locked = lockedRegistry(lockDir);
  let affected: Affected[] = [];
  for (const url of urlsOf(locked)) {
    const index = offline ? cachedIndex(url) : openIndex(url, true);
    if (index === undefined)
      throw new Error(
        `the registry '${url}' isn't in the cache, and --offline keeps fishc from reading it; audit once without --offline`,
      );
    for (const p of locked) {
      if (p.url !== url) continue;
      const all = offline
        ? advisoriesIn(index.dir, p.name)
        : index.advisories(p.name);
      const hit = ranked(affecting(all, p.version));
      if (hit.length > 0)
        affected.push({ name: p.name, version: p.version, advisories: hit });
    }
  }
  affected.sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));
  return { packages: locked.length, affected };
}

function plural(n: usize, one: string, many: string): string {
  return `${n} ${n === 1 ? one : many}`;
}

// What `fishc audit` prints: each affected package and its advisories, then a line counting them.
export function auditReport(
  audit: Ref<Audit>,
  lockShown: string,
  from = "the registry",
): string[] {
  if (audit.packages === 0)
    return [`${lockShown} holds no packages from ${from}`];
  let lines: string[] = [];
  let count: usize = 0;
  for (const p of audit.affected) {
    lines.push(`${p.name} ${p.version}`);
    for (const a of p.advisories) {
      count++;
      lines.push(`  ${a.id} (${a.severity}): ${a.title}`);
      lines.push(`    affects ${a.affected}`);
      const link = a.url;
      if (link !== undefined) lines.push(`    ${link}`);
    }
  }
  const packages = plural(audit.packages, "package", "packages");
  if (count === 0)
    lines.push(
      `no advisories affect the ${packages} from ${from} in ${lockShown}`,
    );
  else
    lines.push(
      `${plural(count, "advisory affects", "advisories affect")} ${audit.affected.length} of the ${packages} from ${from} in ${lockShown}`,
    );
  return lines;
}

// The warnings a build of `entry` prints for the locked registry packages advisories affect, read
// from the cached indexes alone, so a build needs no network for them. An index whose advisories
// can't be read is a warning of its own, never a failed build.
export function advisoryWarnings(entry: string): string[] {
  let out: string[] = [];
  const manifest = findManifest(dirname(resolve(entry)));
  if (manifest === undefined) return out;
  try {
    const locked = lockedRegistry(lockDirFor(manifest));
    for (const url of urlsOf(locked)) {
      try {
        const index = cachedIndex(url);
        if (index === undefined) continue;
        for (const p of locked) {
          if (p.url !== url) continue;
          for (const a of ranked(
            affecting(advisoriesIn(index.dir, p.name), p.version),
          )) {
            out.push(
              `warning: '${p.name}' ${p.version} from the registry is affected by ${a.id} (${a.severity}): ${a.title}; run 'fishc audit' for more`,
            );
          }
        }
      } catch (e) {
        out.push(
          `warning: can't read the advisories of the registry '${url}': ${(e as { message: string }).message}`,
        );
      }
    }
  } catch (e) {
    out.push(
      `warning: can't read ${LOCKFILE} for its packages' advisories: ${(e as { message: string }).message}`,
    );
  }
  return out;
}

// npm's packages are checked against npm's own advisories, the GitHub Advisory Database as npm's
// registry serves it to `npm audit`: `fishc audit` asks for those on every package installed in
// node_modules and keeps each name's answer in the cache, and a build warns from the cache about
// the packages its bundle kept, with no network.

// An advisory as npm's bulk endpoint gives it.
type NpmAdvisory = {
  id?: f64;
  url?: string;
  title?: string;
  severity?: string;
  vulnerable_versions?: string;
};

// Where the advisories npm gave for a package are kept.
export function npmAdvisoryPath(name: string): string {
  return join(cacheDir(), "npm-advisories", `${name.replace("/", "+")}.json`);
}

// The registry npm reads, as npm's own configuration names it in the environment.
function npmRegistry(): string {
  const given = process.env.npm_config_registry;
  return (
    given !== undefined && given !== "" ? given! : "https://registry.npmjs.org"
  ).replace(/\/+$/, "");
}

// npm's advisories in the form the registry's are, the GHSA id read from the link when it has one.
// `info` is the lowest grade npm gives, below `low`, so it is counted as `low`.
export function fromNpm(given: Ref<NpmAdvisory[]>): Advisory[] {
  let out: Advisory[] = [];
  for (const a of given) {
    const url = a.url;
    const ghsa =
      url !== undefined ? /GHSA(?:-[0-9a-z]{4}){3}/.exec(url!) : null;
    const id =
      ghsa !== null
        ? ghsa[0]!
        : a.id !== undefined
          ? `npm-${a.id!}`
          : "npm-advisory";
    const graded = a.severity ?? "low";
    const severity = SEVERITIES.includes(graded) ? graded : "low";
    const title = (a.title ?? "an advisory with no title").replace(
      /[\r\n]+/g,
      " ",
    );
    out.push({
      id,
      severity,
      affected: a.vulnerable_versions ?? "*",
      title,
      url,
    });
  }
  return out;
}

// The kept advisories on `name`, or undefined when npm hasn't been asked about it.
function cachedNpm(name: string): Advisory[] | undefined {
  const file = npmAdvisoryPath(name);
  if (!existsSync(file)) return undefined;
  try {
    return fromNpm(JSON.parse<NpmAdvisory[]>(readFileSync(file, "utf8")));
  } catch (_e) {
    return undefined;
  }
}

// The advisories among `all` that affect `version`. A range npm writes that this reader can't
// parse is counted as affecting it, since npm answered for the versions it was asked about.
function npmAffecting(all: Ref<Advisory[]>, version: string): Advisory[] {
  let hit = affecting(all, version);
  for (const a of all)
    if (parseRange(a.affected) === undefined) hit.push(a.clone());
  return ranked(hit);
}

type Installed = { name: string; version: string };

// The packages installed under `dir`'s node_modules: nested ones, scoped ones and pnpm's store too,
// each place read once.
/** @throws {IoError} */
export function npmInstalled(dir: string): Installed[] {
  let found: Installed[] = [];
  let seen: string[] = [];
  walkModules(join(dir, "node_modules"), found, seen);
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
  let once: Installed[] = [];
  for (const p of found)
    if (!once.some((o) => o.name === p.name && o.version === p.version))
      once.push(p.clone());
  return once;
}

/** @throws {IoError} */
function walkModules(
  modules: string,
  found: Mut<Installed[]>,
  seen: Mut<string[]>,
): void {
  if (!existsSync(modules)) return;
  for (const entry of readdirSync(modules)) {
    const at = join(modules, entry);
    if (entry === ".pnpm") {
      for (const stored of readdirSync(at))
        walkModules(join(at, stored, "node_modules"), found, seen);
    } else if (entry.startsWith("@")) {
      for (const scoped of readdirSync(at))
        readPackage(join(at, scoped), found, seen);
    } else if (!entry.startsWith(".")) {
      readPackage(at, found, seen);
    }
  }
}

/** @throws {IoError} */
function readPackage(
  at: string,
  found: Mut<Installed[]>,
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
    const meta = JSON.parse<{ name?: string; version?: string }>(
      readFileSync(join(real, "package.json"), "utf8"),
    );
    if (meta.name !== undefined && meta.version !== undefined)
      found.push({ name: meta.name!, version: meta.version! });
  } catch (_e) {
    return;
  }
  walkModules(join(real, "node_modules"), found, seen);
}

// Asks npm's registry for the advisories on `installed`, keeping each name's answer.
/** @throws {Error | IoError} */
function fetchNpm(installed: Ref<Installed[]>): void {
  if (installed.length === 0) return;
  if (which("curl") === null)
    throw new Error(
      "reading npm's advisories needs the curl command, which isn't on PATH; install curl",
    );
  let asked = new Map<string, string[]>();
  for (const p of installed) {
    const had = asked.get(p.name);
    let versions: string[] = had !== undefined ? had! : [];
    versions.push(p.version);
    asked.set(p.name, versions);
  }
  let body: string[] = [];
  for (const [name, versions] of asked)
    body.push(
      `${JSON.stringify(name)}:[${versions.map((v) => JSON.stringify(v)).join(",")}]`,
    );
  const dir = join(cacheDir(), "npm-advisories");
  mkdirSync(dir, { recursive: true });
  const request = join(dir, `request.${randomUUID()}`);
  const response = join(dir, `response.${randomUUID()}`);
  writeFileSync(request, `{${body.join(",")}}`);
  const url = `${npmRegistry()}/-/npm/v1/security/advisories/bulk`;
  const got = spawnSync("curl", [
    "-q",
    "--silent",
    "--show-error",
    "--location",
    "--proto",
    "=https,http",
    "--proto-redir",
    "=https,http",
    "--max-filesize",
    "67108864",
    "--max-time",
    "60",
    "-X",
    "POST",
    "-H",
    "content-type: application/json",
    "--data-binary",
    `@${request}`,
    "-o",
    response,
    "-w",
    "%{http_code}",
    "--",
    url,
  ]);
  rmSync(request, { force: true });
  const status = new TextDecoder().decode(got.stdout).trim();
  if (got.status !== 0 || status !== "200") {
    rmSync(response, { force: true });
    const said = new TextDecoder()
      .decode(got.stderr)
      .trim()
      .replace(/^curl: \(\d+\) /, "");
    throw new Error(
      `can't read npm's advisories from '${url}': ${said !== "" ? said : `it answered ${status}`}`,
    );
  }
  let answer: Record<string, NpmAdvisory[]> = {};
  try {
    answer = JSON.parse<Record<string, NpmAdvisory[]>>(
      readFileSync(response, "utf8"),
    );
  } catch (_e) {
    rmSync(response, { force: true });
    throw new Error(
      `npm's advisories from '${url}' aren't the JSON npm audit reads`,
    );
  }
  rmSync(response, { force: true });
  for (const name of asked.keys()) {
    const file = npmAdvisoryPath(name);
    const temp = `${file}.${randomUUID()}`;
    mkdirSync(dirname(file), { recursive: true });
    writeFileSync(temp, JSON.stringify(answer[name] ?? []));
    renameSync(temp, file);
  }
}

// Each package installed under `dir`'s node_modules checked against npm's advisories, asked for
// again first unless `offline`, which reads the cache alone.
/** @throws {Error | IoError} */
export function auditNpm(dir: string, offline: boolean): Audit {
  const installed = npmInstalled(dir);
  if (!offline) fetchNpm(installed);
  let affected: Affected[] = [];
  for (const p of installed) {
    const all = cachedNpm(p.name);
    if (all === undefined) continue;
    const hit = npmAffecting(all!, p.version);
    if (hit.length > 0)
      affected.push({ name: p.name, version: p.version, advisories: hit });
  }
  return { packages: installed.length, affected };
}

// The warnings a build prints for the npm packages its bundle kept that a kept advisory affects.
export function npmAdvisoryWarnings(parts: Ref<NpmPart[]>): string[] {
  let out: string[] = [];
  for (const p of parts) {
    const all = cachedNpm(p.name);
    if (all === undefined) continue;
    for (const a of npmAffecting(all!, p.version))
      out.push(
        `warning: '${p.name}' ${p.version} from npm, bundled into the binary, is affected by ${a.id} (${a.severity}): ${a.title}; run 'fishc audit' for more`,
      );
  }
  return out;
}
