// `fishc audit-unsafe`: each package of a program with its unsafe blocks, its calls into C and the
// capabilities it uses, and which packages fish.lock added or updated since an earlier lockfile.
import { existsSync, readFileSync } from "std:fs";
import { join } from "std:path";
import { described, usesOf } from "./capabilities.fsh";
import { LOCKFILE, lockChanges, type Package } from "./dependencies.fsh";
import { locate, type CompileError } from "./diag.fsh";
import { git } from "./git.fsh";
import type { Capability } from "./manifest.fsh";
import type { Loaded, Module } from "./modules.fsh";
import { forEachChild, type AnyNode } from "./walk.fsh";

export type Site = { file: string; line: usize; col: usize; what: string };

// One package's findings. `granted` is what the program grants a direct dependency; `change` is
// `added` or `updated` when the lock changed it since the earlier lockfile.
export type Audit = {
  name: string;
  version: string;
  own: boolean;
  stated: Capability[];
  granted?: Capability[];
  unsafe: Site[];
  calls: Site[];
  uses: Site[];
  change?: string;
};

function siteAt(m: Ref<Module>, start: usize, what: string): Site {
  const { line, col } = locate(m.src, start - m.base);
  return { file: m.file, line, col, what };
}

// The C functions a file declares: `declare function` with no body.
function cFunctions(n: AnyNode, names: Mut<Set<string>>): void {
  if (n.of === "stmt") {
    const s = n.node;
    if (
      s.kind === "declare" &&
      s.body.kind === "function" &&
      s.body.body === undefined
    )
      names.add(s.body.name);
  }
  forEachChild(n, (c) => cFunctions(c, names));
}

// ponytail: a C call is a call by the name of a C function its package declares, so a local
// function shadowing that name counts too; resolving the callee would need the checker.
function sitesIn(
  n: AnyNode,
  m: Ref<Module>,
  c: Ref<Set<string>>,
  unsafe: Mut<Site[]>,
  calls: Mut<Site[]>,
): void {
  if (n.of === "stmt") {
    if (n.node.kind === "unsafe")
      unsafe.push(siteAt(m, n.node.start, "unsafe block"));
  } else if (n.of === "expr") {
    const e = n.node;
    if (e.kind === "unsafe")
      unsafe.push(siteAt(m, e.start, "unsafe expression"));
    else if (
      e.kind === "call" &&
      e.callee.kind === "ident" &&
      c.has(e.callee.name)
    )
      calls.push(siteAt(m, e.start, `C function '${e.callee.name}'`));
  }
  forEachChild(n, (k) => sitesIn(k, m, c, unsafe, calls));
}

// What each package of a loaded program uses, its own first, the rest by name. A program without
// a fish.toml is one package, named by `entry`.
export function auditLoaded(loaded: Ref<Loaded>, entry: string): Audit[] {
  const packages: Ref<Package[] | undefined> = loaded.fish;
  let byKey = new Map<string, usize[]>();
  for (let i: usize = 0; i < loaded.modules.length; i++) {
    const m: Ref<Module> = loaded.modules[i]!;
    if (m.path.startsWith("std:") || m.src === "") continue;
    if (packages !== undefined && m.pkg === undefined) continue;
    const key = m.pkg ?? "";
    let had = byKey.get(key);
    let list: usize[] = had !== undefined ? had : [];
    list.push(i);
    byKey.set(key, list);
  }
  let audits: Audit[] = [];
  for (const [key, indices] of byKey) {
    let names = new Set<string>();
    for (const i of indices)
      cFunctions({ of: "stmts", node: loaded.modules[i]!.statements }, names);
    let unsafe: Site[] = [];
    let calls: Site[] = [];
    let uses: Site[] = [];
    let seen = new Set<Capability>();
    for (const i of indices) {
      const m: Ref<Module> = loaded.modules[i]!;
      sitesIn({ of: "stmts", node: m.statements }, m, names, unsafe, calls);
      for (const [c, u] of usesOf(m)) {
        if (seen.has(c)) continue;
        seen.add(c);
        uses.push(siteAt(m, u.start, `${c}, by ${described(u)}`));
      }
    }
    uses.sort((a, b) => (a.what < b.what ? -1 : a.what > b.what ? 1 : 0));
    let at: usize | undefined = undefined;
    if (packages !== undefined)
      for (let j: usize = 0; j < packages.length; j++)
        if (packages[j]!.dir === key) at = j;
    if (at === undefined) {
      audits.push({
        name: entry,
        version: "",
        own: true,
        stated: [],
        unsafe,
        calls,
        uses,
      });
      continue;
    }
    const p: Ref<Package> = packages![at!]!;
    const root: Ref<Package> = packages![0]!;
    const registry: Ref<
      { url: string; version: string; unsafe: boolean } | undefined
    > = p.registry;
    let audit: Audit = {
      name: p.manifest.name,
      version: registry !== undefined ? registry.version : p.manifest.version,
      own: p.dir === root.dir,
      stated: [...p.manifest.capabilities],
      unsafe,
      calls,
      uses,
    };
    for (const d of root.manifest.dependencies) {
      if (root.deps.get(d.name) !== p.dir) continue;
      const given: Ref<Capability[] | undefined> = d.capabilities;
      audit.granted = given !== undefined ? [...given] : [];
    }
    audits.push(audit);
  }
  audits.sort((a, b) =>
    a.own !== b.own
      ? a.own
        ? -1
        : 1
      : a.name < b.name
        ? -1
        : a.name > b.name
          ? 1
          : 0,
  );
  return audits;
}

// fish.lock as the last commit holds it, when `dir` is in a git repository that tracks one.
export function committedLock(dir: string): string | undefined {
  try {
    const shown = git(dir, "show", `HEAD:./${LOCKFILE}`);
    return shown.exitCode === 0
      ? new TextDecoder().decode(shown.stdout)
      : undefined;
  } catch {
    return undefined;
  }
}

// What changed in `dir`'s fish.lock since `earlier`, as `fishc update` says it, with each added or
// updated package's audit marked.
/** @throws {CompileError | IoError} */
export function markChanges(
  audits: Mut<Audit[]>,
  dir: string,
  earlier: string,
): string[] {
  const file = join(dir, LOCKFILE);
  const now = existsSync(file) ? readFileSync(file, "utf8") : "";
  const changes = lockChanges(file, earlier, now);
  for (const line of changes) {
    const words = line.split(" ");
    const kind = words[0]!;
    if (kind === "removed") continue;
    for (let i: usize = 0; i < audits.length; i++)
      if (audits[i]!.name === words[1] && !audits[i]!.own)
        audits[i]!.change = kind;
  }
  return changes;
}

function list(cs: Ref<Capability[]>): string {
  return cs.length > 0 ? cs.join(", ") : "none";
}

function siteLine(s: Ref<Site>): string {
  return `  ${s.what}: ${s.file}:${s.line}:${s.col}`;
}

// The report's lines: each package's findings, then what changed since the earlier lockfile, or
// why nothing was compared when `changes` is undefined, then the totals.
export function auditReport(
  audits: Ref<Audit[]>,
  changes: Ref<string[] | undefined>,
  since: string,
): string[] {
  let out: string[] = [];
  let unsafe: usize = 0;
  let calls: usize = 0;
  let flagged: string[] = [];
  for (const a of audits) {
    const version = a.version !== "" ? ` ${a.version}` : "";
    const marks = a.own
      ? " (this package)"
      : a.change !== undefined
        ? ` (${a.change} since ${since})`
        : "";
    out.push(`${a.name}${version}${marks}`);
    if (!a.own)
      out.push(
        `  states: ${list(a.stated)}${a.granted !== undefined ? `; granted: ${list(a.granted)}` : ""}`,
      );
    if (a.unsafe.length === 0 && a.calls.length === 0 && a.uses.length === 0)
      out.push("  nothing unsafe, no C calls and no capabilities");
    for (const s of a.uses)
      out.push(`  uses ${s.what}: ${s.file}:${s.line}:${s.col}`);
    for (const s of a.unsafe) out.push(siteLine(s));
    for (const s of a.calls) out.push(siteLine(s));
    unsafe += a.unsafe.length;
    calls += a.calls.length;
    if (a.change !== undefined && (a.unsafe.length > 0 || a.calls.length > 0))
      flagged.push(a.name);
  }
  out.push("");
  if (changes === undefined)
    out.push(
      `no earlier ${LOCKFILE} to compare with; commit it, or give one with --since <file>`,
    );
  else if (changes.length === 0) out.push(`no packages changed since ${since}`);
  else {
    out.push(`changed since ${since}:`);
    for (const c of changes) out.push(`  ${c}`);
    if (flagged.length > 0)
      out.push(`  with unsafe code or C calls: ${flagged.join(", ")}`);
  }
  out.push(
    `${audits.length} ${audits.length === 1 ? "package" : "packages"}: ${unsafe} unsafe ${unsafe === 1 ? "site" : "sites"}, ${calls} C ${calls === 1 ? "call" : "calls"}`,
  );
  return out;
}
