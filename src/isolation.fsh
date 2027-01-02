// Compile-time isolation for untrusted and sandboxed Fish modules.
// Enforces that isolated modules and their transitive imports hold no `unsafe` blocks or
// expressions, no raw pointers, no FFI (`declare function`, `@c`, `rust:`, `npm:`/`pkg:`,
// `std:ffi`), and no ambient host capabilities (fs, net, spawn, env, process-control, os,
// stdio, introspect, nested-vm) unless explicitly granted.
import { moduleNeeds, preludeNeeds } from "./capabilities.fsh";
import type { Package } from "./dependencies.fsh";
import { catalogued, type CompileError } from "./diag.fsh";
import type { Capability } from "./manifest.fsh";
import { specifierOf, type Loaded, type Module } from "./modules.fsh";
import type { Stmt } from "./parser.fsh";
import { scopedWalk, type Scoping } from "./scoping.fsh";
import type { AnyNode } from "./walk.fsh";

// Capabilities controlled in sandboxed/isolated mode: the five package capabilities plus the
// ambient host-access categories that normal safe Fish exposes without a manifest grant.
export type SandboxCapability =
  | Capability
  | "env"
  | "process-control"
  | "os"
  | "stdio"
  | "introspect"
  | "nested-vm";

export const SANDBOX_CAPABILITIES: SandboxCapability[] = [
  "net",
  "fs",
  "ffi",
  "unsafe",
  "spawn",
  "env",
  "process-control",
  "os",
  "stdio",
  "introspect",
  "nested-vm",
];

export function parseSandboxCapability(
  name: string,
): SandboxCapability | undefined {
  switch (name) {
    case "net":
      return "net";
    case "fs":
      return "fs";
    case "ffi":
      return "ffi";
    case "unsafe":
      return "unsafe";
    case "spawn":
      return "spawn";
    case "env":
      return "env";
    case "process-control":
      return "process-control";
    case "os":
      return "os";
    case "stdio":
      return "stdio";
    case "introspect":
      return "introspect";
    case "nested-vm":
      return "nested-vm";
    default:
      return undefined;
  }
}

export type IsolationConfig = {
  enabled: boolean;
  allowed: SandboxCapability[];
};

export type IsolationKind =
  | "unsafeBlock"
  | "unsafeExpr"
  | "rawPointer"
  | "cFunction"
  | "cStruct"
  | "importCrate"
  | "importNpm"
  | "import"
  | "name"
  | "unclassified";

export type IsolationFinding = {
  capability: SandboxCapability | undefined;
  kind: IsolationKind;
  name: string;
  file: string;
  start: usize;
  end: usize;
};

type SandboxRow = [SandboxCapability[], string];

const SANDBOX_MODULES = new Map<string, SandboxCapability[]>([
  ["ffi", ["ffi"]],
  ["inspect", ["introspect"]],
  ["pprof", ["introspect"]],
  ["wasm", ["nested-vm"]],
  ["interp", ["nested-vm"]],
  ["stdin", ["stdio"]],
  ["readline", ["stdio"]],
]);

const SANDBOX_MEMBERS = new Map<string, SandboxRow[]>([
  [
    "process",
    [
      [["env"], "env __envEntries __envKeys __envObject"],
      [
        ["process-control"],
        "exit exitCode __exitCodeSet shutdown on once __onExit setResourceLimit signals",
      ],
      [["stdio"], "stdin stdout stderr"],
      [
        ["os"],
        "argv execPath cwd pid ppid platform arch build uptime hrtime __hrtimeBigint memoryUsage resourceUsage getResourceLimit",
      ],
      [["spawn"], "kill setUser"],
      [["fs"], "chdir"],
      [["fs", "net"], "WriteStream"],
      [["fs", "net", "spawn", "env"], "__envSet __envDelete"],
      [[], "nextTick"],
    ],
  ],
  [
    "Bun",
    [
      [["env"], "env __envObject"],
      [["stdio"], "stdin"],
      [["os"], "argv version which"],
      [["fs", "net", "spawn", "env"], "__envSet __envDelete"],
    ],
  ],
  [
    "os",
    [
      [["process-control"], "setPriority"],
      [
        ["os"],
        "hostname homedir tmpdir userInfo networkInterfaces cpus loadavg platform arch release type uptime totalmem freemem endianness getPriority EOL constants devNull",
      ],
    ],
  ],
  [
    "comptime",
    [
      [["fs"], "readText readBytes"],
    ],
  ],
]);

const SANDBOX_PRELUDE = new Map<string, SandboxCapability[]>([
  ["setPanicHook", ["process-control"]],
  ["print", ["stdio"]],
  ["prompt", ["stdio"]],
  ["readLine", ["stdio"]],
  ["spawn", ["spawn"]],
  ["parallel", ["spawn"]],
  ["TaskGroup", ["spawn"]],
  ["supervise", ["spawn"]],
  ["ptrOf", ["unsafe"]],
  ["mutPtrOf", ["unsafe"]],
  ["nullPtr", ["unsafe"]],
  ["Ptr", ["unsafe"]],
  ["MutPtr", ["unsafe"]],
]);

// Capabilities required by `std:<module>` member `name` (or `*` / `default` for the whole module)
// in sandboxed mode. Returns undefined for unclassified std modules/members.
export function sandboxModuleNeeds(
  module: string,
  name: string,
): SandboxCapability[] | undefined {
  const whole = SANDBOX_MODULES.get(module);
  if (whole !== undefined) return [...whole];
  const rows = SANDBOX_MEMBERS.get(module);
  if (rows !== undefined) {
    let any: SandboxCapability[] = [];
    for (const [needs, names] of rows) {
      if (names.split(" ").includes(name)) return [...needs];
      for (const c of needs) if (!any.includes(c)) any.push(c);
    }
    const base = moduleNeeds(module, name);
    if (name === "*" || name === "default") {
      if (base !== undefined) {
        for (const c of base) if (!any.includes(c)) any.push(c);
      }
      return any;
    }
    if (base !== undefined) {
      let out: SandboxCapability[] = [];
      for (const c of base) out.push(c);
      return out;
    }
    if (module === "os") return ["os"];
    return undefined;
  }
  const base = moduleNeeds(module, name);
  if (base === undefined) return undefined;
  let out: SandboxCapability[] = [];
  for (const c of base) out.push(c);
  return out;
}

// Capabilities required by a prelude identifier in sandboxed mode.
export function sandboxPreludeNeeds(
  name: string,
): SandboxCapability[] | undefined {
  const special = SANDBOX_PRELUDE.get(name);
  if (special !== undefined) return [...special];
  const base = preludeNeeds(name);
  if (base === undefined) return undefined;
  let out: SandboxCapability[] = [];
  for (const c of base) out.push(c);
  return out;
}

function topImportedNames(statements: Ref<Stmt[]>): Set<string> {
  let names = new Set<string>();
  for (const s of statements) {
    const d: Ref<Stmt> = s.kind === "export" ? s.body : s;
    if (d.kind === "import") {
      if (d.default !== undefined) names.add(d.default);
      if (d.namespace !== undefined) names.add(d.namespace);
      if (d.named !== undefined)
        for (const sp of d.named)
          names.add(sp.alias !== undefined ? sp.alias : sp.name);
    } else if (d.kind === "typeAlias" || d.kind === "interface") {
      names.add(d.name);
    }
  }
  return names;
}

class IsolationWalker implements Scoping {
  mod: Module;
  allowed: Set<SandboxCapability>;
  findings: IsolationFinding[];
  firstOnly: boolean;

  constructor(
    mod: Module,
    allowed: Set<SandboxCapability>,
    firstOnly: boolean,
  ) {
    this.mod = mod;
    this.allowed = allowed;
    this.findings = [];
    this.firstOnly = firstOnly;
  }

  matters(name: string): boolean {
    if (
      name === "Ptr" ||
      name === "MutPtr" ||
      name === "ptrOf" ||
      name === "mutPtrOf" ||
      name === "nullPtr" ||
      this.mod.globals.has(name)
    )
      return true;
    const needs = sandboxPreludeNeeds(name);
    return needs !== undefined && needs.length > 0;
  }

  stopped(): boolean {
    return this.firstOnly && this.findings.length > 0;
  }

  record(
    this: Mut<this>,
    cap: SandboxCapability | undefined,
    kind: IsolationKind,
    name: string,
    start: usize,
    end: usize,
  ): void {
    if (cap !== undefined && this.allowed.has(cap)) return;
    this.findings.push({
      capability: cap,
      kind,
      name,
      file: this.mod.file.clone(),
      start,
      end,
    });
  }

  checkPrelude(
    this: Mut<this>,
    name: string,
    start: usize,
    end: usize,
  ): void {
    if (name === "ptrOf" || name === "mutPtrOf" || name === "nullPtr") {
      this.record("unsafe", "rawPointer", name, start, end);
      return;
    }
    const needs = sandboxPreludeNeeds(name);
    if (needs === undefined) return;
    for (const c of needs) {
      if (!this.allowed.has(c)) {
        this.record(c, "name", name, start, end);
        return;
      }
    }
  }

  visit(this: Mut<this>, n: Ref<AnyNode>, hidden: Ref<Set<string>>): boolean {
    if (n.of === "stmt") {
      const s = n.node;
      if (s.kind === "unsafe") {
        this.record("unsafe", "unsafeBlock", "unsafe", s.start, s.end);
      } else if (
        s.kind === "declare" &&
        s.body.kind === "function" &&
        s.body.body === undefined
      ) {
        this.record("ffi", "cFunction", s.body.name, s.start, s.end);
      } else if (
        s.kind === "class" &&
        s.derives !== undefined &&
        s.derives.includes("C")
      ) {
        this.record(
          "ffi",
          "cStruct",
          s.name ?? "<anonymous>",
          s.start,
          s.end,
        );
      }
    } else if (n.of === "typeNode") {
      const t = n.node;
      if (
        t.kind === "ref" &&
        (t.name === "Ptr" || t.name === "MutPtr") &&
        !hidden.has(t.name)
      ) {
        this.record("unsafe", "rawPointer", t.name, t.start, t.end);
      }
    } else if (n.of === "objectProp") {
      const p = n.node;
      if (p.kind === "shorthand" && !hidden.has(p.name)) {
        this.checkPrelude(p.name, p.start, p.end);
      }
    } else if (n.of === "expr") {
      const e = n.node;
      if (e.kind === "unsafe") {
        this.record("unsafe", "unsafeExpr", "unsafe", e.start, e.end);
      } else if (e.kind === "ident" && !hidden.has(e.name)) {
        this.checkPrelude(e.name, e.start, e.end);
      } else if (e.kind === "member") {
        if (
          e.object.kind === "ident" &&
          this.mod.globals.has(e.object.name) &&
          !hidden.has(e.object.name)
        ) {
          const objName = e.object.name;
          const needs = sandboxModuleNeeds(objName, e.name);
          if (needs === undefined) {
            this.record(
              undefined,
              "unclassified",
              `${objName}.${e.name}`,
              e.start,
              e.end,
            );
          } else {
            for (const c of needs) {
              if (!this.allowed.has(c)) {
                this.record(c, "name", `${objName}.${e.name}`, e.start, e.end);
                break;
              }
            }
          }
        }
      }
    }
    return false;
  }
}

// Scans a single module's imports and AST for isolation violations not in `allowed`.
function scanModule(
  m: Ref<Module>,
  allowed: Ref<Set<SandboxCapability>>,
  firstOnly: boolean,
): IsolationFinding[] {
  let findings: IsolationFinding[] = [];
  for (const s of m.statements) {
    const specifier = specifierOf(s);
    if (specifier === undefined) continue;
    const target = m.targets.get(s);
    if (target === undefined) continue;
    if (target.path.startsWith("pkg:")) {
      if (!allowed.has("ffi")) {
        findings.push({
          capability: "ffi",
          kind: "importNpm",
          name: specifier,
          file: m.file.clone(),
          start: s.start,
          end: s.end,
        });
        if (firstOnly) return findings;
      }
    } else if (target.path.startsWith("rust:")) {
      if (!allowed.has("ffi")) {
        findings.push({
          capability: "ffi",
          kind: "importCrate",
          name: specifier,
          file: m.file.clone(),
          start: s.start,
          end: s.end,
        });
        if (firstOnly) return findings;
      }
    } else if (target.path.startsWith("std:")) {
      let names: string[] = [];
      if (
        s.kind === "import" &&
        s.namespace === undefined &&
        s.default === undefined &&
        s.named !== undefined
      ) {
        for (const sp of s.named) names.push(sp.name);
      } else {
        names.push("*");
      }
      const stdMod = target.path.slice("std:".length as i64);
      for (const name of names) {
        const needs = sandboxModuleNeeds(stdMod, name);
        if (needs === undefined) {
          findings.push({
            capability: undefined,
            kind: "unclassified",
            name: name === "*" ? specifier : `${specifier} (${name})`,
            file: m.file.clone(),
            start: s.start,
            end: s.end,
          });
          if (firstOnly) return findings;
          continue;
        }
        for (const c of needs) {
          if (!allowed.has(c)) {
            findings.push({
              capability: c,
              kind: "import",
              name: name === "*" ? specifier : `${specifier} (${name})`,
              file: m.file.clone(),
              start: s.start,
              end: s.end,
            });
            if (firstOnly) return findings;
            break;
          }
        }
      }
    }
  }
  const hidden = topImportedNames(m.statements);
  let walker = new IsolationWalker(m.clone(), allowed.clone(), firstOnly);
  scopedWalk(walker, { of: "stmts", node: m.statements }, hidden);
  for (const f of walker.findings) findings.push(f.clone());
  return findings;
}

// Formats an IsolationFinding as an E0914 CompileError.
export function isolationError(f: Ref<IsolationFinding>): CompileError {
  switch (f.kind) {
    case "unsafeBlock":
      return catalogued("E0914", "isolation.unsafeBlock", [], f.start, f.end);
    case "unsafeExpr":
      return catalogued("E0914", "isolation.unsafeExpr", [], f.start, f.end);
    case "rawPointer":
      return catalogued(
        "E0914",
        "isolation.rawPointer",
        [f.name],
        f.start,
        f.end,
      );
    case "cFunction":
      return catalogued(
        "E0914",
        "isolation.cFunction",
        [f.name],
        f.start,
        f.end,
      );
    case "cStruct":
      return catalogued("E0914", "isolation.cStruct", [f.name], f.start, f.end);
    case "importCrate":
      return catalogued(
        "E0914",
        "isolation.importCrate",
        [f.name],
        f.start,
        f.end,
      );
    case "importNpm":
      return catalogued(
        "E0914",
        "isolation.importNpm",
        [f.name],
        f.start,
        f.end,
      );
    case "import":
      return catalogued(
        "E0914",
        "isolation.import",
        [f.name, f.capability ?? "unknown"],
        f.start,
        f.end,
      );
    case "name":
      return catalogued(
        "E0914",
        "isolation.name",
        [f.name, f.capability ?? "unknown"],
        f.start,
        f.end,
      );
    case "unclassified":
      return catalogued(
        "E0914",
        "isolation.unclassified",
        [f.name],
        f.start,
        f.end,
      );
  }
}

function isUserFile(m: Ref<Module>): boolean {
  return (
    !m.path.startsWith("std:") &&
    !m.path.startsWith("pkg:") &&
    !m.path.startsWith("rust:")
  );
}

// Audits every non-std module in `loaded` (entry, local imports, and transitive dependencies)
// against `allowed`, returning all findings.
export function auditIsolation(
  loaded: Ref<Loaded>,
  allowed: Ref<SandboxCapability[]>,
): IsolationFinding[] {
  let allowSet = new Set<SandboxCapability>();
  for (const c of allowed) allowSet.add(c);
  let all: IsolationFinding[] = [];
  for (const m of loaded.modules) {
    if (!isUserFile(m)) continue;
    for (const f of scanModule(m, allowSet, false)) all.push(f.clone());
  }
  return all;
}

// Enforces `--sandbox` isolation across the entire loaded module graph (entry + all transitive
// imports and dependencies). Throws E0914 on the first violation.
/** @throws {CompileError} */
export function checkIsolation(
  loaded: Ref<Loaded>,
  config: Ref<IsolationConfig>,
): void {
  if (!config.enabled) return;
  let allowSet = new Set<SandboxCapability>();
  for (const c of config.allowed) allowSet.add(c);
  for (const m of loaded.modules) {
    if (!isUserFile(m)) continue;
    const found = scanModule(m, allowSet, true);
    if (found.length > 0) throw isolationError(found[0]!);
  }
}

// Collects `pkgDir` and every transitive dependency package directory reachable from it.
function transitivePackageDirs(
  startDir: string,
  packages: Ref<Package[]>,
): Set<string> {
  let seen = new Set<string>();
  let queue: string[] = [startDir];
  while (queue.length > 0) {
    const cur = queue.pop()!;
    if (seen.has(cur)) continue;
    seen.add(cur);
    for (const p of packages) {
      if (p.dir !== cur) continue;
      for (const depDir of p.deps.values()) {
        if (!seen.has(depDir)) queue.push(depDir);
      }
    }
  }
  return seen;
}

// Enforces `isolated = true` declared in `fish.toml` on the root package or on any dependency
// (applying transitively to all dependencies of an isolated package).
/** @throws {CompileError} */
export function checkManifestIsolation(loaded: Ref<Loaded>): void {
  const packages: Ref<Package[] | undefined> = loaded.fish;
  if (packages === undefined || packages.length === 0) return;
  const root: Ref<Package> = packages[0]!;

  // 1. If the root package itself declares `isolated = true`, check the entire program against its
  //    declared `[package] capabilities`.
  if (root.manifest.isolated === true) {
    let allowed: SandboxCapability[] = [];
    for (const c of root.manifest.capabilities) allowed.push(c);
    checkIsolation(loaded, { enabled: true, allowed });
    return;
  }

  // 2. If any dependency is marked `isolated = true` (either by the root's dependency entry or in
  //    the dependency's own `[package]`), enforce strict sandbox isolation across that dependency
  //    and all of its transitive dependencies.
  for (const dep of root.manifest.dependencies) {
    const depDir = root.deps.get(dep.name);
    if (depDir === undefined) continue;
    const depPkg = packages.find((p) => p.dir === depDir);
    if (depPkg === undefined) continue;
    if (dep.isolated !== true && depPkg.manifest.isolated !== true) continue;
    let allowSet = new Set<SandboxCapability>();
    if (dep.capabilities !== undefined) {
      for (const c of dep.capabilities!) {
        if (depPkg.manifest.capabilities.includes(c)) allowSet.add(c);
      }
    }
    const dirs = transitivePackageDirs(depDir, packages);
    for (const m of loaded.modules) {
      if (!isUserFile(m)) continue;
      if (m.pkg === undefined || !dirs.has(m.pkg!)) continue;
      const found = scanModule(m, allowSet, true);
      if (found.length > 0) throw isolationError(found[0]!);
    }
  }
}
