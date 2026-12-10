import { realpathSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { lockedRegistry, LOCKFILE } from "./dependencies.fsh";
import { CompileError } from "./diag.fsh";
import { findManifest } from "./manifest.fsh";
import { advisoriesIn, affecting, cachedIndex, openIndex, SEVERITIES, type Advisory } from "./registry_index.fsh";
import { workspaceOf } from "./workspace.fsh";

// A locked registry package and the advisories that affect its version, the worst first.
export type Affected = { name: string; version: string; advisories: Advisory[] };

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

function urlsOf(locked: Ref<{ name: string; version: string; url: string }[]>): string[] {
  let urls: string[] = [];
  for (const p of locked) if (!urls.includes(p.url)) urls.push(p.url);
  return urls;
}

// The worst first, then by id.
function ranked(hit: Advisory[]): Advisory[] {
  let sorted = hit;
  sorted.sort((a, b) => {
    const worse = SEVERITIES.indexOf(b.severity) - SEVERITIES.indexOf(a.severity);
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
    if (index === undefined) throw new Error(`the registry '${url}' isn't in the cache, and --offline keeps fishc from reading it; audit once without --offline`);
    for (const p of locked) {
      if (p.url !== url) continue;
      const all = offline ? advisoriesIn(index.dir, p.name) : index.advisories(p.name);
      const hit = ranked(affecting(all, p.version));
      if (hit.length > 0) affected.push({ name: p.name, version: p.version, advisories: hit });
    }
  }
  affected.sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));
  return { packages: locked.length, affected };
}

function plural(n: usize, one: string, many: string): string {
  return `${n} ${n === 1 ? one : many}`;
}

// What `fishc audit` prints: each affected package and its advisories, then a line counting them.
export function auditReport(audit: Ref<Audit>, lockShown: string): string[] {
  if (audit.packages === 0) return [`${lockShown} holds no packages from the registry`];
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
  if (count === 0) lines.push(`no advisories affect the ${packages} from the registry in ${lockShown}`);
  else lines.push(`${plural(count, "advisory affects", "advisories affect")} ${audit.affected.length} of the ${packages} from the registry in ${lockShown}`);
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
          for (const a of ranked(affecting(advisoriesIn(index.dir, p.name), p.version))) {
            out.push(`warning: '${p.name}' ${p.version} from the registry is affected by ${a.id} (${a.severity}): ${a.title}; run 'fishc audit' for more`);
          }
        }
      } catch (e) {
        out.push(`warning: can't read the advisories of the registry '${url}': ${(e as { message: string }).message}`);
      }
    }
  } catch (e) {
    out.push(`warning: can't read ${LOCKFILE} for its packages' advisories: ${(e as { message: string }).message}`);
  }
  return out;
}
