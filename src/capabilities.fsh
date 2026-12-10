// What a program's dependencies reach beyond computing, found in their files, and the check that
// each stays within what its own fish.toml states and what the program grants it.
import { catalogued, CompileError } from "./diag.fsh";
import type { Package } from "./dependencies.fsh";
import type { Capability, Dependency } from "./manifest.fsh";
import type { Loaded, Module } from "./modules.fsh";
import { specifierOf } from "./modules.fsh";
import type { Stmt } from "./parser.fsh";
import { forEachChild, type AnyNode } from "./walk.fsh";

// One place a package's code needs a capability, and what is there; `through` names the
// dependency a use came in by.
// `how` names the kind of use in its refusal's key, `name` what was used, if anything.
type Use = { capability: Capability; start: usize; end: usize; how: string; name: string; through?: string };
type Uses = Map<Capability, Use>;

// The std modules that reach outside the program, by the name `stdModule` gives.
const BY_MODULE = new Map<string, Capability>([
  ["fs", "fs"], ["fs/promises", "fs"], ["sqlite", "fs"], ["bun:sqlite", "fs"], ["tar", "fs"], ["zip", "fs"], ["sim", "fs"],
  ["child_process", "spawn"],
  ["tls", "net"], ["net", "net"], ["jsonrpc", "net"], ["oauth", "net"], ["postgres", "net"], ["redis", "net"], ["grpc", "net"], ["s3", "net"],
  ["kafka", "net"], ["nats", "net"], ["mqtt", "net"],
  ["kafka", "net"], ["nats", "net"],
  ["kafka", "net"],
  ["tls", "net"], ["postgres", "net"], ["redis", "net"], ["mongodb", "net"], ["amqp", "net"], ["grpc", "net"], ["s3", "net"], ["mysql", "net"],
  ["smtp", "net"], ["sentry", "net"], ["services", "spawn"],
]);

// Std's prelude names that open connections or listen, reached without an import.
const NET_NAMES = new Set<string>(["fetch", "serve", "Router", "TcpStream", "TcpListener", "UdpSocket"]);

// What Bun's module needs when a file takes it whole.
const BUN_ALL: Capability[] = ["fs", "spawn", "net"];

// What a member of Bun's module needs, when it needs anything.
function bunMember(name: string): Capability | undefined {
  if (name === "file" || name === "write") return "fs";
  if (name === "spawn" || name === "spawnSync" || name === "Subprocess" || name === "SyncSubprocess") return "spawn";
  if (name === "serve") return "net";
  return undefined;
}

function note(found: Mut<Uses>, capability: Capability | undefined, start: usize, end: usize, how: string, name: string = ""): void {
  if (capability !== undefined && !found.has(capability)) found.set(capability, { capability, start, end, how, name });
}

// The names a file declares or imports at its top, which hide std's prelude names.
// ponytail: top-level names only, so a local `fetch` inside a function still counts as net.
function topNames(statements: Ref<Stmt[]>): Set<string> {
  let names = new Set<string>();
  for (const s of statements) {
    const d: Ref<Stmt> = s.kind === "export" ? s.body : s;
    if (d.kind === "import") {
      if (d.default !== undefined) names.add(d.default);
      if (d.namespace !== undefined) names.add(d.namespace);
      if (d.named !== undefined) for (const sp of d.named) names.add(sp.alias !== undefined ? sp.alias : sp.name);
    } else if (d.kind === "function") names.add(d.name);
    else if (d.kind === "class" && d.name !== undefined) names.add(d.name);
    else if (d.kind === "let") for (const x of d.declarations) if (x.target.kind === "ident") names.add(x.target.name);
  }
  return names;
}

function walkUses(n: AnyNode, top: Ref<Set<string>>, globals: Ref<Map<string, Module>>, found: Mut<Uses>): void {
  if (n.of === "stmt") {
    const s = n.node;
    if (s.kind === "unsafe") note(found, "unsafe", s.start, s.end, "UnsafeBlock");
    else if (s.kind === "declare" && s.body.kind === "function" && s.body.body === undefined) note(found, "ffi", s.start, s.end, "CFunction");
    else if (s.kind === "class" && s.derives !== undefined && s.derives.includes("C")) note(found, "ffi", s.start, s.end, "CStruct");
  } else if (n.of === "expr") {
    const e = n.node;
    if (e.kind === "unsafe") note(found, "unsafe", e.start, e.end, "UnsafeExpression");
    else if (e.kind === "ident" && NET_NAMES.has(e.name) && !top.has(e.name)) note(found, "net", e.start, e.end, "Name", e.name);
    else if (e.kind === "member" && e.object.kind === "ident" && globals.has(e.object.name) && !top.has(e.object.name)) {
      const name = e.object.name;
      note(found, name === "Bun" ? bunMember(e.name) : BY_MODULE.get(name), e.start, e.end, "Name", `${name}.${e.name}`);
    }
  }
  forEachChild(n, (c) => walkUses(c, top, globals, found));
}

// What one file of a dependency uses: the modules it imports, then what its code does.
export function usesOf(m: Ref<Module>): Uses {
  let found: Uses = new Map();
  for (const s of m.statements) {
    const specifier = specifierOf(s);
    if (specifier === undefined) continue;
    const target = m.targets.get(s);
    if (target === undefined) continue;
    if (target.path.startsWith("pkg:")) note(found, "ffi", s.start, s.end, "ImportNpm", specifier);
    else if (target.path.startsWith("rust:")) note(found, "ffi", s.start, s.end, "ImportCrate", specifier);
    else if (target.path === "std:Bun") {
      // Named imports say which members it takes; a whole import may take any.
      const named = s.kind === "import" && s.namespace === undefined && s.default === undefined;
      if (named && s.kind === "import" && s.named !== undefined) for (const sp of s.named) note(found, bunMember(sp.name), s.start, s.end, "Import", specifier);
      else for (const c of BUN_ALL) note(found, c, s.start, s.end, "Import", specifier);
    } else if (target.path.startsWith("std:")) note(found, BY_MODULE.get(target.path.slice("std:".length as i64)), s.start, s.end, "Import", specifier);
  }
  walkUses({ of: "stmts", node: m.statements }, topNames(m.statements), m.globals, found);
  return found;
}

// What the package at `dir` uses, its own and through its dependencies, the first place of each.
function effective(dir: string, packages: Ref<Package[]>, own: Ref<Map<string, Uses>>): Uses {
  let all: Uses = new Map();
  const mine = own.get(dir);
  if (mine !== undefined) for (const [c, u] of mine) all.set(c, { ...u });
  for (const p of packages) {
    if (p.dir !== dir) continue;
    for (const [name, depDir] of p.deps) {
      for (const [c, u] of effective(depDir, packages, own)) if (!all.has(c)) all.set(c, { ...u, through: u.through ?? name });
    }
  }
  return all;
}

// What a use is, as `fishc audit-unsafe`'s report names it.
export function described(u: Ref<Use>): string {
  switch (u.how) {
    case "UnsafeBlock":
      return "an unsafe block";
    case "CFunction":
      return "a C function's declaration";
    case "CStruct":
      return "a @c struct";
    case "UnsafeExpression":
      return "an unsafe expression";
    case "ImportNpm":
      return `importing '${u.name}', an npm package`;
    case "ImportCrate":
      return `importing '${u.name}', a Rust crate`;
    case "Import":
      return `importing '${u.name}'`;
    default:
      return `'${u.name}'`;
  }
}

function quoted(cs: Ref<Capability[]>): string {
  return cs.map((c) => `"${c}"`).join(", ");
}

// The refusal `capabilities.<kind><how>`, or `...Through` when a dependency's dependency uses
// it, with the package, the capability, what was used, the list to write, the dependency and the
// fish.toml table granting it.
function refusal(kind: string, pkg: string, c: Capability, wanted: Ref<Capability[]>, u: Ref<Use>, table: string = "dependencies"): CompileError {
  const args = [pkg, c, u.name, quoted(wanted), u.through ?? "", table];
  return catalogued("E0910", `capabilities.${kind}${u.how}${u.through !== undefined ? "Through" : ""}`, args, u.start, u.end);
}

// What the whole program uses, its own files and every dependency's, with the first place of each
// described, for a sandbox drawn from them.
export function programUses(loaded: Ref<Loaded>): Map<Capability, string> {
  let out = new Map<Capability, string>();
  for (const m of loaded.modules) {
    if (m.path.startsWith("std:")) continue;
    for (const [c, u] of usesOf(m)) {
      if (out.has(c)) continue;
      const line = m.src.slice(0, (u.start - m.base) as i64).split("\n").length;
      out.set(c, `${m.file}:${line}, by ${described(u)}`);
    }
  }
  return out;
}

// Refuses a dependency using a capability that its own fish.toml doesn't state, or that the
// program's doesn't grant it. The program's own package may use anything.
/** @throws {CompileError} */
export function checkCapabilities(loaded: Ref<Loaded>): void {
  const packages: Ref<Package[] | undefined> = loaded.fish;
  if (packages === undefined || packages.length < 2) return;
  const root: Ref<Package> = packages[0]!;
  let own = new Map<string, Uses>();
  for (const m of loaded.modules) {
    if (m.pkg === undefined || m.pkg === root.dir || m.path.startsWith("std:")) continue;
    let had = own.get(m.pkg);
    let uses: Uses = had !== undefined ? had : new Map();
    for (const [c, u] of usesOf(m)) if (!uses.has(c)) uses.set(c, { ...u });
    own.set(m.pkg, uses);
  }
  for (let i: usize = 1; i < packages.length; i++) {
    const p: Ref<Package> = packages[i]!;
    for (const [c, u] of effective(p.dir, packages, own)) {
      if (p.manifest.capabilities.includes(c)) continue;
      const wanted: Capability[] = [...p.manifest.capabilities, c];
      throw refusal("undeclared", p.manifest.name, c, wanted, u);
    }
  }
  let granting: [Dependency, string, string][] = [];
  for (const dep of root.manifest.dependencies) granting.push([dep.clone(), root.deps.get(dep.name) ?? "", "dependencies"]);
  const dev: Ref<Dependency[] | undefined> = root.manifest.devDependencies;
  if (dev !== undefined) for (const dep of dev) granting.push([dep.clone(), root.devDeps.get(dep.name) ?? "", "dev-dependencies"]);
  for (const [dep, dir, table] of granting) {
    if (dir === "") continue;
    const given: Ref<Capability[] | undefined> = dep.capabilities;
    const granted: Capability[] = given !== undefined ? [...given] : [];
    for (const [c, u] of effective(dir, packages, own)) {
      if (granted.includes(c)) continue;
      const wanted: Capability[] = [...granted, c];
      throw refusal("ungranted", dep.name, c, wanted, u, table);
    }
  }
}
