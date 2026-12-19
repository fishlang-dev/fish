// What a program and its dependencies reach beyond computing, found in the code the program can
// reach, the check that each dependency stays within what the program grants it and what its own
// fish.toml states, and `fishc capabilities`' report of them.
import { catalogued, CompileError } from "./diag.fsh";
import type { Package } from "./dependencies.fsh";
import { CAPABILITIES, type Capability, type Dependency } from "./manifest.fsh";
import type { Loaded, Module } from "./modules.fsh";
import { specifierOf } from "./modules.fsh";
import type { Stmt } from "./parser.fsh";
import { forEachChild, type AnyNode } from "./walk.fsh";

// One place a package's code needs a capability, and what is there; `through` names the
// dependency a use came in by.
// `how` names the kind of use in its refusal's key, `name` what was used, if anything.
type Use = {
  capability: Capability;
  start: usize;
  end: usize;
  how: string;
  name: string;
  through?: string;
};
type Uses = Map<Capability, Use>;

// The std modules that reach outside the program, by the name `stdModule` gives.
const BY_MODULE = new Map<string, Capability>([
  ["fs", "fs"],
  ["fs/promises", "fs"],
  ["sqlite", "fs"],
  ["bun:sqlite", "fs"],
  ["tar", "fs"],
  ["zip", "fs"],
  ["sim", "fs"],
  ["child_process", "spawn"],
  ["tls", "net"],
  ["net", "net"],
  ["jsonrpc", "net"],
  ["mcp", "net"],
  ["oauth", "net"],
  ["postgres", "net"],
  ["redis", "net"],
  ["grpc", "net"],
  ["s3", "net"],
  ["kafka", "net"],
  ["nats", "net"],
  ["mqtt", "net"],
  ["kafka", "net"],
  ["nats", "net"],
  ["kafka", "net"],
  ["tls", "net"],
  ["postgres", "net"],
  ["redis", "net"],
  ["mongodb", "net"],
  ["amqp", "net"],
  ["grpc", "net"],
  ["s3", "net"],
  ["mysql", "net"],
  ["smtp", "net"],
  ["sentry", "net"],
  ["services", "spawn"],
]);

// Std's prelude names that open connections or listen, reached without an import.
const NET_NAMES = new Set<string>([
  "fetch",
  "serve",
  "Router",
  "TcpStream",
  "TcpListener",
  "UdpSocket",
]);

// What Bun's module needs when a file takes it whole.
const BUN_ALL: Capability[] = ["fs", "spawn", "net"];

// What a member of Bun's module needs, when it needs anything.
function bunMember(name: string): Capability | undefined {
  if (name === "file" || name === "write") return "fs";
  if (
    name === "spawn" ||
    name === "spawnSync" ||
    name === "Subprocess" ||
    name === "SyncSubprocess"
  )
    return "spawn";
  if (name === "serve") return "net";
  return undefined;
}

function note(
  found: Mut<Uses>,
  capability: Capability | undefined,
  start: usize,
  end: usize,
  how: string,
  name: string = "",
): void {
  if (capability !== undefined && !found.has(capability))
    found.set(capability, { capability, start, end, how, name });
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
      if (d.named !== undefined)
        for (const sp of d.named)
          names.add(sp.alias !== undefined ? sp.alias : sp.name);
    } else if (d.kind === "function") names.add(d.name);
    else if (d.kind === "class" && d.name !== undefined) names.add(d.name);
    else if (d.kind === "let")
      for (const x of d.declarations)
        if (x.target.kind === "ident") names.add(x.target.name);
  }
  return names;
}

function walkUses(
  n: AnyNode,
  top: Ref<Set<string>>,
  globals: Ref<Map<string, Module>>,
  found: Mut<Uses>,
): void {
  if (n.of === "stmt") {
    const s = n.node;
    if (s.kind === "unsafe")
      note(found, "unsafe", s.start, s.end, "UnsafeBlock");
    else if (
      s.kind === "declare" &&
      s.body.kind === "function" &&
      s.body.body === undefined
    )
      note(found, "ffi", s.start, s.end, "CFunction");
    else if (
      s.kind === "class" &&
      s.derives !== undefined &&
      s.derives.includes("C")
    )
      note(found, "ffi", s.start, s.end, "CStruct");
  } else if (n.of === "expr") {
    const e = n.node;
    if (e.kind === "unsafe")
      note(found, "unsafe", e.start, e.end, "UnsafeExpression");
    else if (e.kind === "ident" && NET_NAMES.has(e.name) && !top.has(e.name))
      note(found, "net", e.start, e.end, "Name", e.name);
    else if (
      e.kind === "member" &&
      e.object.kind === "ident" &&
      globals.has(e.object.name) &&
      !top.has(e.object.name)
    ) {
      const name = e.object.name;
      note(
        found,
        name === "Bun" ? bunMember(e.name) : BY_MODULE.get(name),
        e.start,
        e.end,
        "Name",
        `${name}.${e.name}`,
      );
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
    if (target.path.startsWith("pkg:"))
      note(found, "ffi", s.start, s.end, "ImportNpm", specifier);
    else if (target.path.startsWith("rust:"))
      note(found, "ffi", s.start, s.end, "ImportCrate", specifier);
    else if (target.path === "std:Bun") {
      // Named imports say which members it takes; a whole import may take any.
      const named =
        s.kind === "import" &&
        s.namespace === undefined &&
        s.default === undefined;
      if (named && s.kind === "import" && s.named !== undefined)
        for (const sp of s.named)
          note(found, bunMember(sp.name), s.start, s.end, "Import", specifier);
      else
        for (const c of BUN_ALL)
          note(found, c, s.start, s.end, "Import", specifier);
    } else if (target.path.startsWith("std:"))
      note(
        found,
        BY_MODULE.get(target.path.slice("std:".length as i64)),
        s.start,
        s.end,
        "Import",
        specifier,
      );
  }
  walkUses(
    { of: "stmts", node: m.statements },
    topNames(m.statements),
    m.globals,
    found,
  );
  return found;
}

// A top-level statement of a loaded module, by their places in `Loaded.modules` and its statements.
type Slot = { m: usize; s: usize };
// One use found in reached code, in the module at `m`.
type Hit = { m: usize; use: Use };
// What a module's top level names: each declaration's statements (overloads give several), and each
// imported name with its import statement and the name it imports, `*` for a namespace.
type Scope = {
  names: Map<string, usize[]>;
  imports: Map<string, { s: usize; name: string }>;
  top: Set<string>;
};

// The names a declaration statement declares, or undefined for a statement that runs.
function declared(s: Ref<Stmt>): string[] | undefined {
  switch (s.kind) {
    case "export":
      return declared(s.body);
    case "declare":
      return declared(s.body);
    case "function":
    case "enum":
    case "typeAlias":
    case "interface":
      return [s.name];
    case "namespace":
      return [s.name];
    case "class":
      return s.name !== undefined ? [s.name!] : [];
    case "let": {
      let names: string[] = [];
      for (const d of s.declarations) {
        if (d.target.kind !== "ident") return undefined;
        names.push(d.target.name);
      }
      return names;
    }
    case "exportDefault":
      return s.declaration !== undefined ? ["default"] : undefined;
    case "import":
    case "importEquals":
    case "exportNamed":
    case "exportAll":
    case "empty":
      return [];
    default:
      return undefined;
  }
}

function scopeOf(m: Ref<Module>): Scope {
  let scope: Scope = {
    names: new Map(),
    imports: new Map(),
    top: topNames(m.statements),
  };
  for (let i: usize = 0; i < m.statements.length; i++) {
    const s: Ref<Stmt> = m.statements[i]!;
    if (s.kind === "import") {
      if (s.default !== undefined)
        scope.imports.set(s.default!, { s: i, name: "default" });
      if (s.namespace !== undefined)
        scope.imports.set(s.namespace!, { s: i, name: "*" });
      if (s.named !== undefined)
        for (const sp of s.named)
          scope.imports.set(sp.alias !== undefined ? sp.alias! : sp.name, {
            s: i,
            name: sp.name,
          });
      continue;
    }
    const names = declared(s);
    if (names === undefined) continue;
    for (const n of names) {
      let had = scope.names.get(n);
      let list: usize[] = had !== undefined ? had : [];
      list.push(i);
      scope.names.set(n, list);
    }
  }
  return scope;
}

// Each loaded module's scope, and each one's place by path.
type Reaching = { scopes: Scope[]; index: Map<string, usize> };

function hit(
  hits: Mut<Hit[]>,
  m: usize,
  capability: Capability | undefined,
  start: usize,
  end: usize,
  how: string,
  name: string,
): void {
  if (capability !== undefined)
    hits.push({ m, use: { capability, start, end, how, name } });
}

// Reaches every top-level statement of module `m`.
function whole(loaded: Ref<Loaded>, m: usize, queue: Mut<Slot[]>): void {
  const count = loaded.modules[m]!.statements.length;
  for (let s: usize = 0; s < count; s++) queue.push({ m, s });
}

// Reaches what `name` names at the top of module `m`, its own declaration or what it imports; a
// use of std, npm or a crate through an import is found at `start`..`end`. `depth` stops a cycle of
// re-exports.
function reachName(
  loaded: Ref<Loaded>,
  r: Ref<Reaching>,
  m: usize,
  name: string,
  start: usize,
  end: usize,
  depth: usize,
  queue: Mut<Slot[]>,
  hits: Mut<Hit[]>,
): void {
  if (depth > 32) return;
  const scope: Ref<Scope> = r.scopes[m]!;
  const own = scope.names.get(name);
  if (own !== undefined) {
    for (const s of own) queue.push({ m, s });
    return;
  }
  const imported = scope.imports.get(name);
  if (imported !== undefined) {
    reachImport(
      loaded,
      r,
      m,
      imported.s,
      imported.name,
      start,
      end,
      depth,
      queue,
      hits,
    );
    return;
  }
  // A name the module only re-exports.
  const mod: Ref<Module> = loaded.modules[m]!;
  for (let i: usize = 0; i < mod.statements.length; i++) {
    const s: Ref<Stmt> = mod.statements[i]!;
    if (s.kind === "exportNamed") {
      for (const sp of s.specifiers) {
        if ((sp.alias !== undefined ? sp.alias! : sp.name) !== name) continue;
        if (s.module === undefined)
          reachName(loaded, r, m, sp.name, start, end, depth + 1, queue, hits);
        else
          reachImport(
            loaded,
            r,
            m,
            i,
            sp.name,
            s.start,
            s.end,
            depth,
            queue,
            hits,
          );
      }
    } else if (s.kind === "exportAll") {
      if (s.alias === undefined)
        reachImport(loaded, r, m, i, name, s.start, s.end, depth, queue, hits);
      else if (s.alias === name)
        reachImport(loaded, r, m, i, "*", s.start, s.end, depth, queue, hits);
    }
  }
}

// Reaches `name` (`*` for all of it, `default` for its default) of the module that statement `s` of
// module `m` imports or re-exports from.
function reachImport(
  loaded: Ref<Loaded>,
  r: Ref<Reaching>,
  m: usize,
  s: usize,
  name: string,
  start: usize,
  end: usize,
  depth: usize,
  queue: Mut<Slot[]>,
  hits: Mut<Hit[]>,
): void {
  const mod: Ref<Module> = loaded.modules[m]!;
  const stmt: Ref<Stmt> = mod.statements[s]!;
  const target = mod.targets.get(stmt);
  if (target === undefined) return;
  const specifier = specifierOf(stmt) ?? "";
  const path = target.path;
  // npm code runs in the bundled engine, which nothing restricts yet.
  if (path.startsWith("pkg:"))
    for (const c of CAPABILITIES)
      hit(hits, m, c, start, end, "ImportNpm", specifier);
  else if (path.startsWith("rust:"))
    hit(hits, m, "ffi", start, end, "ImportCrate", specifier);
  else if (path === "std:Bun") {
    if (name === "*" || name === "default")
      for (const c of BUN_ALL) hit(hits, m, c, start, end, "Import", specifier);
    else hit(hits, m, bunMember(name), start, end, "Import", specifier);
  } else if (path.startsWith("std:")) {
    // A use of one of its functions is named by the function, as written where it is used.
    const whole = name === "*" || name === "default";
    hit(
      hits,
      m,
      BY_MODULE.get(path.slice("std:".length as i64)),
      start,
      end,
      whole ? "Import" : "Name",
      whole ? specifier : name,
    );
  } else {
    const t = r.index.get(path);
    if (t === undefined) return;
    if (name === "*" || name === "default") whole(loaded, t, queue);
    else reachName(loaded, r, t, name, start, end, depth + 1, queue, hits);
  }
}

// Walks reached code of module `m`: notes what it uses and reaches each top-level name it refers
// to. A name reached counts whether it is called, passed as a callback or stored, and a class
// reached brings every member, so a call through a callback or a `Dyn` is over-approximated by
// everything the code could hand it.
function walkReach(
  n: AnyNode,
  loaded: Ref<Loaded>,
  r: Ref<Reaching>,
  m: usize,
  queue: Mut<Slot[]>,
  hits: Mut<Hit[]>,
): void {
  const mod: Ref<Module> = loaded.modules[m]!;
  const top: Ref<Set<string>> = r.scopes[m]!.top;
  if (n.of === "stmt") {
    const s = n.node;
    if (s.kind === "unsafe")
      hit(hits, m, "unsafe", s.start, s.end, "UnsafeBlock", "");
    else if (
      s.kind === "declare" &&
      s.body.kind === "function" &&
      s.body.body === undefined
    )
      hit(hits, m, "ffi", s.start, s.end, "CFunction", "");
    else if (
      s.kind === "class" &&
      s.derives !== undefined &&
      s.derives.includes("C")
    )
      hit(hits, m, "ffi", s.start, s.end, "CStruct", "");
  } else if (n.of === "expr") {
    const e = n.node;
    if (e.kind === "unsafe")
      hit(hits, m, "unsafe", e.start, e.end, "UnsafeExpression", "");
    else if (e.kind === "ident") {
      if (NET_NAMES.has(e.name) && !top.has(e.name))
        hit(hits, m, "net", e.start, e.end, "Name", e.name);
      else reachName(loaded, r, m, e.name, e.start, e.end, 0, queue, hits);
    } else if (
      e.kind === "member" &&
      e.object.kind === "ident" &&
      mod.globals.has(e.object.name) &&
      !top.has(e.object.name)
    ) {
      const name = e.object.name;
      hit(
        hits,
        m,
        name === "Bun" ? bunMember(e.name) : BY_MODULE.get(name),
        e.start,
        e.end,
        "Name",
        `${name}.${e.name}`,
      );
    }
  }
  forEachChild(n, (c) => walkReach(c, loaded, r, m, queue, hits));
}

// What each loaded module uses in the code the program reaches, by its place in `loaded.modules`:
// from the entry's `main`, or every declaration of an entry without one, and every file's top-level
// statements that run, through each name reached to its declaration in whatever file declares it.
export function reachedUses(loaded: Ref<Loaded>): Uses[] {
  let r: Reaching = { scopes: [], index: new Map() };
  for (let i: usize = 0; i < loaded.modules.length; i++) {
    const m: Ref<Module> = loaded.modules[i]!;
    r.index.set(m.path.clone(), i);
    r.scopes.push(scopeOf(m));
  }
  let queue: Slot[] = [];
  let hits: Hit[] = [];
  for (let i: usize = 0; i < loaded.modules.length; i++) {
    const m: Ref<Module> = loaded.modules[i]!;
    if (
      m.path.startsWith("std:") ||
      m.path.startsWith("pkg:") ||
      m.path.startsWith("rust:")
    )
      continue;
    for (let s: usize = 0; s < m.statements.length; s++)
      if (declared(m.statements[s]!) === undefined) queue.push({ m: i, s });
  }
  if (loaded.modules.length > 0) {
    const main = r.scopes[0]!.names.get("main");
    if (main !== undefined) for (const s of main) queue.push({ m: 0, s });
    else whole(loaded, 0, queue);
  }
  let seen = new Set<string>();
  let head: usize = 0;
  while (head < queue.length) {
    const m = queue[head]!.m;
    const s = queue[head]!.s;
    head++;
    const key = `${m}:${s}`;
    if (seen.has(key)) continue;
    seen.add(key);
    walkReach(
      { of: "stmt", node: loaded.modules[m]!.statements[s]! },
      loaded,
      r,
      m,
      queue,
      hits,
    );
  }
  let out: Uses[] = [];
  for (let i: usize = 0; i < loaded.modules.length; i++) {
    let uses: Uses = new Map();
    for (const h of hits)
      if (h.m === i && !uses.has(h.use.capability))
        uses.set(h.use.capability, { ...h.use });
    out.push(uses);
  }
  return out;
}

// What the package at `dir` uses, its own and through its dependencies, the first place of each.
function effective(
  dir: string,
  packages: Ref<Package[]>,
  own: Ref<Map<string, Uses>>,
): Uses {
  let all: Uses = new Map();
  const mine = own.get(dir);
  if (mine !== undefined) for (const [c, u] of mine) all.set(c, { ...u });
  for (const p of packages) {
    if (p.dir !== dir) continue;
    for (const [name, depDir] of p.deps) {
      for (const [c, u] of effective(depDir, packages, own))
        if (!all.has(c)) all.set(c, { ...u, through: u.through ?? name });
    }
  }
  return all;
}

// What a use is, as `fishc audit-unsafe`'s and `fishc capabilities`' reports name it.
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
function refusal(
  kind: string,
  pkg: string,
  c: Capability,
  wanted: Ref<Capability[]>,
  u: Ref<Use>,
  table: string = "dependencies",
): CompileError {
  const args = [pkg, c, u.name, quoted(wanted), u.through ?? "", table];
  return catalogued(
    "E0910",
    `capabilities.${kind}${u.how}${u.through !== undefined ? "Through" : ""}`,
    args,
    u.start,
    u.end,
  );
}

// The refusal of a package whose fish.toml states no capabilities list using `c` at `u`, with the
// list to write, `wanted`, naming everything it uses.
function unlisted(
  pkg: string,
  c: Capability,
  wanted: Ref<Capability[]>,
  u: Ref<Use>,
): CompileError {
  let args = [pkg, c, described(u), quoted(wanted)];
  if (u.through !== undefined) args.push(u.through!);
  return catalogued(
    "E0910",
    u.through !== undefined
      ? "capabilities.unlistedThrough"
      : "capabilities.unlisted",
    args,
    u.start,
    u.end,
  );
}

// The site of `u` in module `m`, as `file:line, by <what>`.
function siteOf(m: Ref<Module>, u: Ref<Use>): string {
  const line = m.src.slice(0, (u.start - m.base) as i64).split("\n").length;
  return `${m.file}:${line}, by ${described(u)}`;
}

// What the whole program reaches, its own files and every dependency's, with the first place of each
// described, for a sandbox drawn from them.
export function programUses(loaded: Ref<Loaded>): Map<Capability, string> {
  const reached = reachedUses(loaded);
  let out = new Map<Capability, string>();
  for (let i: usize = 0; i < loaded.modules.length; i++) {
    const m: Ref<Module> = loaded.modules[i]!;
    if (m.path.startsWith("std:")) continue;
    for (const [c, u] of reached[i]!) if (!out.has(c)) out.set(c, siteOf(m, u));
  }
  return out;
}

// What each package reaches of its own code, by its directory.
function ownUses(loaded: Ref<Loaded>, reached: Ref<Uses[]>): Map<string, Uses> {
  let own = new Map<string, Uses>();
  for (let i: usize = 0; i < loaded.modules.length; i++) {
    const m: Ref<Module> = loaded.modules[i]!;
    if (m.pkg === undefined || m.path.startsWith("std:")) continue;
    let had = own.get(m.pkg!);
    let uses: Uses = had !== undefined ? had : new Map();
    for (const [c, u] of reached[i]!) if (!uses.has(c)) uses.set(c, { ...u });
    own.set(m.pkg!.clone(), uses);
  }
  return own;
}

// Refuses a dependency reaching a capability that the program's fish.toml doesn't grant it, or that
// its own fish.toml doesn't state, a package stating no list stating nothing. The program's own
// package may use anything.
/** @throws {CompileError} */
export function checkCapabilities(loaded: Ref<Loaded>): void {
  const packages: Ref<Package[] | undefined> = loaded.fish;
  if (packages === undefined || packages.length < 2) return;
  const root: Ref<Package> = packages[0]!;
  const own = ownUses(loaded, reachedUses(loaded));
  for (let i: usize = 1; i < packages.length; i++) {
    const p: Ref<Package> = packages[i]!;
    const uses = effective(p.dir, packages, own);
    if (p.manifest.capabilitiesStated !== true) {
      let wanted: Capability[] = [];
      for (const [c, _] of uses) wanted.push(c);
      for (const [c, u] of uses) throw unlisted(p.manifest.name, c, wanted, u);
    }
    for (const [c, u] of uses) {
      if (p.manifest.capabilities.includes(c)) continue;
      const wanted: Capability[] = [...p.manifest.capabilities, c];
      throw refusal("undeclared", p.manifest.name, c, wanted, u);
    }
  }
  let granting: [Dependency, string, string][] = [];
  for (const dep of root.manifest.dependencies)
    granting.push([dep.clone(), root.deps.get(dep.name) ?? "", "dependencies"]);
  const dev: Ref<Dependency[] | undefined> = root.manifest.devDependencies;
  if (dev !== undefined)
    for (const dep of dev)
      granting.push([
        dep.clone(),
        root.devDeps.get(dep.name) ?? "",
        "dev-dependencies",
      ]);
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

// One package's line of `fishc capabilities`: what it reaches, its dependencies' included, each
// with its first place.
export type Reached = {
  name: string;
  version: string;
  capabilities: { capability: Capability; at: string }[];
};

// What the program and each of its packages reach, the program first; without a fish.toml, the
// program alone, named by its file.
export function capabilityReport(loaded: Ref<Loaded>, file: string): Reached[] {
  const packages: Ref<Package[] | undefined> = loaded.fish;
  let out: Reached[] = [];
  let first: Reached = {
    name: packages !== undefined ? packages[0]!.manifest.name.clone() : file,
    version:
      packages !== undefined ? packages[0]!.manifest.version.clone() : "",
    capabilities: [],
  };
  for (const [c, at] of programUses(loaded))
    first.capabilities.push({ capability: c, at });
  out.push(first);
  if (packages === undefined) return out;
  const reached = reachedUses(loaded);
  const own = ownUses(loaded, reached);
  for (let i: usize = 1; i < packages.length; i++) {
    const p: Ref<Package> = packages[i]!;
    let line: Reached = {
      name: p.manifest.name.clone(),
      version: p.manifest.version.clone(),
      capabilities: [],
    };
    for (const [c, u] of effective(p.dir, packages, own)) {
      const at = loaded.modules.find(
        (m) => m.base <= u.start && u.start < m.base + (m.src.length as usize),
      );
      const site = at !== undefined ? siteOf(at, u) : described(u);
      line.capabilities.push({
        capability: c,
        at: u.through !== undefined ? `${site}, through ${u.through!}` : site,
      });
    }
    out.push(line);
  }
  return out;
}

function namesOf(r: Ref<Reached>): string {
  return r.capabilities.length === 0
    ? "nothing"
    : r.capabilities.map((c) => `${c.capability} (${c.at})`).join(", ");
}

export function formatReport(report: Ref<Reached[]>): string[] {
  return report.map(
    (r) => `${r.name}${r.version !== "" ? ` ${r.version}` : ""}: ${namesOf(r)}`,
  );
}

// What changed from an earlier report, such as the last release's saved `--json`: each capability a
// package reaches now and didn't, `+`, or reached and doesn't, `-`, and packages added or gone.
export function reportDiff(
  before: Ref<Reached[]>,
  after: Ref<Reached[]>,
): string[] {
  let lines: string[] = [];
  for (const a of after) {
    const b = before.find((x) => x.name === a.name);
    if (b === undefined) {
      lines.push(`+ ${a.name}: ${namesOf(a)}`);
      continue;
    }
    for (const c of a.capabilities)
      if (!b.capabilities.some((x) => x.capability === c.capability))
        lines.push(`+ ${a.name}: ${c.capability} (${c.at})`);
    for (const c of b.capabilities)
      if (!a.capabilities.some((x) => x.capability === c.capability))
        lines.push(`- ${a.name}: ${c.capability}`);
  }
  for (const b of before)
    if (!after.some((x) => x.name === b.name))
      lines.push(
        `- ${b.name}: ${b.capabilities.map((c) => c.capability).join(", ")}`,
      );
  return lines;
}

// A saved `fishc capabilities --json` report.
export function readReport(text: string): Reached[] throws Error {
  try {
    return JSON.parse<Reached[]>(text);
  } catch (e) {
    throw new Error(`isn't a 'fishc capabilities --json' report: ${e.message}`);
  }
}
