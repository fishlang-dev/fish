// Compile-time isolation for untrusted and sandboxed Fish modules.
// Enforces that isolated modules and their transitive imports hold no `unsafe` blocks or
// expressions, no raw pointers, no FFI (`declare`, `@c`, `@weak`, `rust:`, `npm:`/`pkg:`,
// `std:ffi`), no `@init` startup hooks, no `build:` scripts, and no ambient host capabilities
// (fs, net, spawn, env, process-control, os, stdio, introspect, nested-vm) unless explicitly
// granted.
import { moduleNeeds, preludeNeeds } from "./capabilities.fsh";
import type { Package } from "./dependencies.fsh";
import { catalogued, type CompileError } from "./diag.fsh";
import type { Capability, Dependency } from "./manifest.fsh";
import { specifierOf, type Loaded, type Module } from "./modules.fsh";
import type { Stmt } from "./parser.fsh";
import {
  bindings,
  headBindings,
  joined,
  namesOf,
  paramsOf,
  typeParamsOf,
} from "./scoping.fsh";
import { forEachChild, type AnyNode } from "./walk.fsh";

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
  | "cDeclare"
  | "cStruct"
  | "initHook"
  | "weakSymbol"
  | "buildScript"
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
  ["diagnostics_channel", ["introspect"]],
  ["metrics", ["introspect"]],
  ["perf_hooks", ["introspect"]],
  ["wasm", ["nested-vm"]],
  ["interp", ["nested-vm"]],
  ["stdin", ["stdio"]],
  ["readline", ["stdio"]],
  ["log", ["stdio", "env", "net"]],
  ["logger", ["stdio", "env"]],
  ["faults", ["env"]],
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
    "env",
    [
      [["fs", "env"], "loadEnv liveEnv LiveEnv"],
      [["env"], "EnvValues envProblems parseDotenv"],
    ],
  ],
  [
    "util",
    [
      [["os", "process-control"], "parseArgs"],
      [["env", "stdio"], "styleText debuglog"],
    ],
  ],
  [
    "cli",
    [
      [["spawn"], "openExternal"],
      [
        ["stdio", "os", "env"],
        "OpenError ProgressBar PromptError RawMode Spinner appDirs appDirsFor confirm displayWidth formatTable input keys parseKeys password printTable rawMode select terminalSize",
      ],
    ],
  ],
  [
    "tty",
    [
      [["fs", "net", "stdio"], "WriteStream"],
      [["stdio"], "isatty ReadStream"],
    ],
  ],
  [
    "trace",
    [
      [["net", "introspect"], "configureTracing flushTraces span"],
      [["introspect"], "Span dbQueries spanTree takeSpans"],
    ],
  ],
  [
    "worker_threads",
    [
      [
        ["spawn"],
        "Worker __nodeWorkerNumber __runNodeWorker __runNodeWorkerSync __runNodeWorkerPort __runNodeWorkerPortSync __noNodeWorker",
      ],
      [
        ["introspect"],
        "MessageChannel MessagePort isMainThread threadId workerData parentPort SHARE_ENV receiveMessageOnPort getEnvironmentData setEnvironmentData markAsUntransferable isMarkedAsUntransferable moveMessagePortToContext SharedArrayBuffer",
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
  ["console", ["stdio"]],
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
    if (module === "env") return ["env"];
    if (module === "cli") return ["stdio", "os", "env"];
    if (module === "tty") return ["stdio"];
    if (module === "trace") return ["introspect"];
    if (module === "worker_threads") return ["introspect"];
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

function declareTargetName(body: Ref<Stmt>): string {
  switch (body.kind) {
    case "function":
      return body.name;
    case "class":
      return body.name ?? "<class>";
    case "let":
      for (const decl of body.declarations) {
        if (decl.target.kind === "ident") return decl.target.name;
      }
      return "variable";
    case "enum":
      return body.name;
    case "namespace":
      return body.name;
    case "typeAlias":
      return body.name;
    case "interface":
      return body.name;
    default:
      return body.kind;
  }
}

class IsolationScanner {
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

  // Walks `n` keeping value-namespace bindings (`valueHidden`) strictly separate from
  // type-namespace bindings (`typeHidden`), so a `type fetch = ...` cannot shadow prelude
  // value `fetch`, and `const Ptr = 1` cannot shadow raw pointer type `Ptr<T>`.
  walk(
    this: Mut<this>,
    n: AnyNode,
    valueHidden: Ref<Set<string>>,
    typeHidden: Ref<Set<string>>,
  ): void {
    if (this.stopped()) return;
    if (n.of === "stmts") {
      let valNames: string[] = [];
      let typeNames: string[] = [];
      for (const s of n.node) {
        const d: Ref<Stmt> = s.kind === "export" ? s.body : s;
        if (d.kind === "let") {
          for (const x of d.declarations)
            for (const b of bindings(x.target)) valNames.push(b);
        } else if (d.kind === "function") {
          valNames.push(d.name);
        } else if (d.kind === "class" || d.kind === "enum") {
          for (const b of namesOf(d)) {
            valNames.push(b);
            typeNames.push(b);
          }
        } else if (d.kind === "namespace") {
          valNames.push(d.name.split(".")[0]!);
          typeNames.push(d.name.split(".")[0]!);
        } else if (d.kind === "typeAlias" || d.kind === "interface") {
          typeNames.push(d.name);
        } else if (d.kind === "import") {
          if (d.default !== undefined) {
            if (!d.typeOnly) valNames.push(d.default);
            typeNames.push(d.default);
          }
          if (d.namespace !== undefined) {
            if (!d.typeOnly) valNames.push(d.namespace);
            typeNames.push(d.namespace);
          }
          if (d.named !== undefined) {
            for (const sp of d.named) {
              const local = sp.alias !== undefined ? sp.alias : sp.name;
              if (!d.typeOnly && !sp.typeOnly) valNames.push(local);
              typeNames.push(local);
            }
          }
        }
      }
      const nextVal =
        valNames.length > 0 ? joined(valueHidden, valNames) : valueHidden.clone();
      const nextType =
        typeNames.length > 0 ? joined(typeHidden, typeNames) : typeHidden.clone();
      for (const s of n.node) {
        if (this.stopped()) return;
        this.walk({ of: "stmt", node: s }, nextVal, nextType);
      }
      return;
    }

    if (n.of === "stmt") {
      const s = n.node;
      if (s.kind === "try" && s.param !== undefined) {
        const caught = bindings(s.param);
        this.walk({ of: "stmts", node: s.block }, valueHidden, typeHidden);
        if (s.handler !== undefined) {
          const nextVal =
            caught.length > 0 ? joined(valueHidden, caught) : valueHidden.clone();
          this.walk({ of: "stmts", node: s.handler }, nextVal, typeHidden);
        }
        if (s.finalizer !== undefined)
          this.walk({ of: "stmts", node: s.finalizer }, valueHidden, typeHidden);
        return;
      }
    }

    let ownVal: string[] = [];
    const params = paramsOf(n);
    if (params !== undefined)
      for (const p of params) for (const b of bindings(p.pattern)) ownVal.push(b);
    for (const b of headBindings(n)) ownVal.push(b);

    let ownType: string[] = [];
    const tparams = typeParamsOf(n);
    if (tparams !== undefined) for (const tp of tparams) ownType.push(tp.name);

    const innerVal =
      ownVal.length > 0 ? joined(valueHidden, ownVal) : valueHidden.clone();
    const innerType =
      ownType.length > 0 ? joined(typeHidden, ownType) : typeHidden.clone();

    this.visit(n, innerVal, innerType);
    if (this.stopped()) return;
    forEachChild(n, (c) => this.walk(c, innerVal, innerType));
  }

  visit(
    this: Mut<this>,
    n: Ref<AnyNode>,
    valueHidden: Ref<Set<string>>,
    typeHidden: Ref<Set<string>>,
  ): void {
    if (n.of === "stmt") {
      const s = n.node;
      if (s.kind === "unsafe") {
        this.record("unsafe", "unsafeBlock", "unsafe", s.start, s.end);
      } else if (s.kind === "declare") {
        if (s.body.kind === "function" && s.body.body === undefined) {
          this.record("ffi", "cFunction", s.body.name, s.start, s.end);
        } else {
          this.record(
            "ffi",
            "cDeclare",
            declareTargetName(s.body),
            s.start,
            s.end,
          );
        }
      } else if (s.kind === "function") {
        if (s.init === true) {
          this.record("process-control", "initHook", s.name, s.start, s.end);
        }
        if (s.weak === true) {
          this.record("ffi", "weakSymbol", s.name, s.start, s.end);
        }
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
        !typeHidden.has(t.name)
      ) {
        this.record("unsafe", "rawPointer", t.name, t.start, t.end);
      }
    } else if (n.of === "objectProp") {
      const p = n.node;
      if (p.kind === "shorthand" && !valueHidden.has(p.name)) {
        this.checkPrelude(p.name, p.start, p.end);
      }
    } else if (n.of === "expr") {
      const e = n.node;
      if (e.kind === "unsafe") {
        this.record("unsafe", "unsafeExpr", "unsafe", e.start, e.end);
      } else if (e.kind === "ident" && !valueHidden.has(e.name)) {
        this.checkPrelude(e.name, e.start, e.end);
      } else if (e.kind === "member") {
        if (
          e.object.kind === "ident" &&
          this.mod.globals.has(e.object.name) &&
          !valueHidden.has(e.object.name)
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
        } else if (e.name === "static") {
          // Router.static serves files from a directory on disk.
          this.record("fs", "name", "static", e.start, e.end);
        }
      }
    }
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
    if (specifier === "build:" || (target !== undefined && target.path === "build:")) {
      findings.push({
        capability: undefined,
        kind: "buildScript",
        name: "build:",
        file: m.file.clone(),
        start: s.start,
        end: s.end,
      });
      if (firstOnly) return findings;
      continue;
    }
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
  let scanner = new IsolationScanner(m.clone(), allowed.clone(), firstOnly);
  const emptyVal = new Set<string>();
  const emptyType = new Set<string>();
  scanner.walk({ of: "stmts", node: m.statements }, emptyVal, emptyType);
  for (const f of scanner.findings) findings.push(f.clone());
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
    case "cDeclare":
      return catalogued(
        "E0914",
        "isolation.cDeclare",
        [f.name],
        f.start,
        f.end,
      );
    case "cStruct":
      return catalogued("E0914", "isolation.cStruct", [f.name], f.start, f.end);
    case "initHook":
      return catalogued(
        "E0914",
        "isolation.initHook",
        [f.name],
        f.start,
        f.end,
      );
    case "weakSymbol":
      return catalogued(
        "E0914",
        "isolation.weakSymbol",
        [f.name],
        f.start,
        f.end,
      );
    case "buildScript":
      return catalogued("E0914", "isolation.buildScript", [], f.start, f.end);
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

// Collects `pkgDir` and every transitive dependency package directory reachable from it
// (including both dependencies and dev-dependencies).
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
      for (const depDir of p.devDeps.values()) {
        if (!seen.has(depDir)) queue.push(depDir);
      }
    }
  }
  return seen;
}

/** @throws {CompileError} */
function enforcePackageSubgraph(
  loaded: Ref<Loaded>,
  packages: Ref<Package[]>,
  startDir: string,
  allowSet: Ref<Set<SandboxCapability>>,
): void {
  const dirs = transitivePackageDirs(startDir, packages);
  for (const m of loaded.modules) {
    if (!isUserFile(m)) continue;
    if (m.pkg === undefined || !dirs.has(m.pkg!)) continue;
    const found = scanModule(m, allowSet, true);
    if (found.length > 0) throw isolationError(found[0]!);
  }
}

/** @throws {CompileError} */
function checkIsolatedDeps(
  loaded: Ref<Loaded>,
  packages: Ref<Package[]>,
  deps: Ref<Dependency[]>,
  depMap: Ref<Map<string, string>>,
): void {
  for (const dep of deps) {
    if (dep.isolated !== true) continue;
    const depDir = depMap.get(dep.name);
    if (depDir === undefined) continue;
    const depPkg = packages.find((p) => p.dir === depDir);
    if (depPkg === undefined) continue;
    let allowSet = new Set<SandboxCapability>();
    if (dep.capabilities !== undefined) {
      for (const c of dep.capabilities!) {
        if (depPkg.manifest.capabilities.includes(c)) allowSet.add(c);
      }
    }
    enforcePackageSubgraph(loaded, packages, depDir, allowSet);
  }
}

// Enforces `isolated = true` declared in `fish.toml` on any package or dependency anywhere in the
// dependency graph (both `[dependencies]` and `[dev-dependencies]`), applying transitively to all
// packages beneath it.
/** @throws {CompileError} */
export function checkManifestIsolation(loaded: Ref<Loaded>): void {
  const packages: Ref<Package[] | undefined> = loaded.fish;
  if (packages === undefined || packages.length === 0) return;

  for (let i: usize = 0; i < packages.length; i++) {
    const p: Ref<Package> = packages[i]!;
    if (p.manifest.isolated === true) {
      let allowSet = new Set<SandboxCapability>();
      for (const c of p.manifest.capabilities) allowSet.add(c);
      if (i === 0) {
        let allowed: SandboxCapability[] = [];
        for (const c of p.manifest.capabilities) allowed.push(c);
        checkIsolation(loaded, { enabled: true, allowed });
      } else {
        enforcePackageSubgraph(loaded, packages, p.dir, allowSet);
      }
    }
    checkIsolatedDeps(loaded, packages, p.manifest.dependencies, p.deps);
    if (p.manifest.devDependencies !== undefined) {
      checkIsolatedDeps(
        loaded,
        packages,
        p.manifest.devDependencies!,
        p.devDeps,
      );
    }
  }
}
