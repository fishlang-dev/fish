// What a program and its dependencies reach beyond computing, found in the code the program can
// reach, the check that each dependency stays within what the program grants it and what its own
// fish.toml states, and `fishc capabilities`' report of them.
import { lazyInit } from "./bodies.fsh";
import { catalogued, CompileError } from "./diag.fsh";
import type { Package } from "./dependencies.fsh";
import { knownKey, topKeys } from "./keys.fsh";
import { CAPABILITIES, type Capability, type Dependency } from "./manifest.fsh";
import type { Loaded, Module, MacroCode } from "./modules.fsh";
import { specifierOf } from "./modules.fsh";
import type { Expr, Pattern, PropertyName, Span, Stmt } from "./parser.fsh";
import { shapeOf } from "./printer.fsh";
import {
  bindings,
  boundNames,
  joined,
  namesOf as namesBound,
  paramsOf,
} from "./scoping.fsh";
import { STD, STD_MODULES } from "./std.fsh";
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

// What a part of std needs, and the names needing it, separated by spaces. Every std module, member
// of a module listed by member, and prelude name is in one of these tables, those needing nothing
// too: a dependency naming a part that is in none is refused, since nobody has said what it does.
type Row = [Capability[], string];

const MODULES: Row[] = [
  [
    ["fs"],
    "fs fs/promises sqlite bun:sqlite tar zip sim kv mmap migrations cassette test",
  ],
  [["fs", "net"], "site"],
  [["spawn"], "child_process services worker"],
  [
    ["net"],
    "tls net http dns/promises jsonrpc mcp oauth postgres redis grpc s3 kafka nats mqtt mongodb amqp mysql smtp sentry proxy systemd",
  ],
  [
    [],
    "mcu graphql query build i18n assert mem buffer os crypto util path zlib compress cors logger ratelimit cache httpcache pool io idempotency timers/promises timeout faults async etag problem zod decimal random math encoding text ulid secret date crdt csv toml ffi email peg xml markdown sanitize session csrf security async_hooks auth db jobs comptime log metrics pprof health collections webauthn search intl testclient load image wasm inspect stdin readline querystring url",
  ],
];

// The modules whose members need different things, listed by member.
const MEMBERS = new Map<string, Row[]>([
  [
    "Bun",
    [
      [["fs"], "file write BunFile"],
      [["spawn"], "$ ShellPromise spawn spawnSync Subprocess SyncSubprocess"],
      [["net"], "serve"],
      [
        [],
        "stdin env argv sleep sleepSync randomUUIDv7 version which hash BunHash CryptoHasher FileSink ShellOutput ShellError __envObject",
      ],
      [["fs", "net", "spawn"], "__envSet __envDelete"],
    ],
  ],
  // Signalling another process and changing who this one runs as are what starting one can do. A
  // WriteStream writes to any descriptor it is given, an open file's or connection's. The environment
  // says where std sends traces and keeps files and which programs are found, so setting it is all three.
  [
    "process",
    [
      [["spawn"], "kill setUser"],
      [["fs"], "chdir"],
      [["fs", "net"], "WriteStream"],
      [["fs", "net", "spawn"], "__envSet __envDelete"],
      [
        [],
        "argv env platform arch build execPath cwd nextTick on once signals pid ppid uptime hrtime memoryUsage resourceUsage getResourceLimit setResourceLimit stdout stdin stderr shutdown exitCode exit __envEntries __envKeys __envObject __hrtimeBigint __exitCodeSet",
      ],
    ],
  ],
  [
    "cli",
    [
      [["spawn"], "openExternal"],
      [
        [],
        "OpenError ProgressBar PromptError RawMode Spinner appDirs appDirsFor confirm displayWidth formatTable input keys parseKeys password printTable rawMode select",
      ],
    ],
  ],
  // loadEnv and liveEnv read the working directory's .env file.
  [
    "env",
    [
      [["fs"], "loadEnv liveEnv LiveEnv"],
      [[], "EnvValues envProblems parseDotenv"],
    ],
  ],
  [
    "durable",
    [
      [["fs"], "SqliteStore"],
      [[], "Durable"],
    ],
  ],
  [
    "trace",
    [
      [["net"], "configureTracing flushTraces span"],
      [[], "Span dbQueries spanTree takeSpans"],
    ],
  ],
  [
    "webhook",
    [
      [["net"], "WebhookSender"],
      [[], "verifyWebhook webhook"],
    ],
  ],
]);

// What a file reaches without an import.
const PRELUDE: Row[] = [
  [
    ["net"],
    "fetch serve Router StateRouter HttpServer WebSocket EventSource TcpStream TcpListener UdpSocket UnixStream UnixListener TlsListener",
  ],
  [
    [],
    "AbortController AbortError AbortSignal AggregateError Arena Atomic BinaryCursor BinaryError Blob Broadcast BroadcastReceiver Buffer Cell Channel ChannelSocket ClientError CompressionStream ConcurrentMap CookieJar CookieMap DataView Date DecompressionStream Error EvalError File FormData Headers Html Http1 Http2 Http2Hpack Http2Stream HttpHead IoError JsError JsonError LaggedError Lock Notify Parallel ParseArgsError Permit Performance PerformanceEntry PropRandom RangeError RawJSON ReadableStream ReadableStreamDefaultController ReadableStreamDefaultReader ReferenceError Request RequestCookies Response RwLock Semaphore ServerWebSocket Session SyntaxError TaskGroup TaskPanic TextDecoder TextDecoderStream TextEncoder TextEncoderStream TypeError URIError URL URLPattern URLSearchParams WaitGroup WeakMap WeakSet WebSocketSender WritableStream WritableStreamDefaultWriter atob blackBox btoa decodeURI decodeURIComponent encodeURI encodeURIComponent expectType httpsRedirect ident lastError panic parallel performance print prompt range readLine schedule serveConnection setPanicHook skip sleep spawn supervise todo trusted unreachable yieldNow",
  ],
];
// The start of each family of std's own helpers that JSX, derives, actors and lifted tests name in
// the code they write. A program can name a helper too, so any other is refused in a dependency.
const WRITTEN = [
  "__html",
  "__bin",
  "__mp",
  "__cbor",
  "__pack",
  "__prop",
  "__actor",
  "__Actor",
  "__FatalTextDecoder",
];

function table(rows: Ref<Row[]>): Map<string, Capability[]> {
  let out = new Map<string, Capability[]>();
  for (const [needs, names] of rows)
    for (const name of names.split(" ")) out.set(name, [...needs]);
  return out;
}

const NEEDS = table(MODULES);
const PRELUDE_NEEDS = table(PRELUDE);

// What `name` of std's module `module` needs, `*` for all of it; undefined when no table has it.
export function moduleNeeds(
  module: string,
  name: string,
): Capability[] | undefined {
  const rows = MEMBERS.get(module);
  if (rows === undefined) {
    const all = NEEDS.get(module);
    return all !== undefined ? [...all] : undefined;
  }
  let any: Capability[] = [];
  for (const [needs, names] of rows) {
    if (names.split(" ").includes(name)) return [...needs];
    for (const c of needs) if (!any.includes(c)) any.push(c);
  }
  return name === "*" || name === "default" ? any : undefined;
}

// What a prelude name needs; undefined for a name no table has, which may not be std's.
export function preludeNeeds(name: string): Capability[] | undefined {
  const needs = PRELUDE_NEEDS.get(name);
  if (needs !== undefined) return [...needs];
  if (name.startsWith("__") && WRITTEN.some((w) => name.startsWith(w)))
    return [];
  return undefined;
}

// The names std's prelude declares.
export function preludeNames(): Set<string> {
  let names = new Set<string>();
  for (const m of STD.src.matchAll(
    /^(?:export )?(?:abstract )?(?:async )?(?:function\*?|class|const|let) +([A-Za-z_$][\w$]*)/gm,
  ))
    names.add(m[1]);
  return names;
}

// One use found in code: what it needs, or undefined for a part of std no table has, and what is
// there, in the module at `m`.
type Hit = {
  m: usize;
  need: Capability | undefined;
  start: usize;
  end: usize;
  how: string;
  name: string;
};

function hit(
  hits: Mut<Hit[]>,
  m: usize,
  needs: Capability[] | undefined,
  start: usize,
  end: usize,
  how: string,
  name: string = "",
): void {
  if (needs === undefined)
    hits.push({ m, need: undefined, start, end, how, name });
  else for (const need of needs) hits.push({ m, need, start, end, how, name });
}

const SETS_ENV = "process.env";

// The first use of each capability among `hits` in the module at `m`. A program setting its own
// environment, `own`, uses nothing by it.
function gathered(hits: Ref<Hit[]>, m: usize, own: boolean): Uses {
  let uses: Uses = new Map();
  for (const h of hits) {
    const capability = h.need;
    if (h.m !== m || capability === undefined || uses.has(capability)) continue;
    if (own && h.name === SETS_ENV) continue;
    const { start, end, how, name } = h;
    uses.set(capability, { capability, start, end, how, name });
  }
  return uses;
}

// The names a file declares or imports at its top, which hide std's prelude names.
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

// What a node itself uses, in the module `mod` at `m`, where `top` and `hidden`, the locals in scope,
// hide std's names. `unlisted` holds the prelude names no table has, and `router` says whether what
// has a member `static` may be a Router.
function usesAt(
  n: Ref<AnyNode>,
  mod: Ref<Module>,
  m: usize,
  top: Ref<Set<string>>,
  hidden: Ref<Set<string>>,
  unlisted: Ref<Set<string>>,
  router: boolean,
  hits: Mut<Hit[]>,
): void {
  if (n.of === "stmt") {
    const s = n.node;
    if (s.kind === "unsafe")
      hit(hits, m, ["unsafe"], s.start, s.end, "UnsafeBlock");
    else if (
      s.kind === "declare" &&
      s.body.kind === "function" &&
      s.body.body === undefined
    )
      hit(hits, m, ["ffi"], s.start, s.end, "CFunction");
    else if (
      s.kind === "class" &&
      s.derives !== undefined &&
      s.derives.includes("C")
    )
      hit(hits, m, ["ffi"], s.start, s.end, "CStruct");
  } else if (n.of === "objectProp") {
    const p = n.node;
    if (p.kind === "shorthand" && !top.has(p.name) && !hidden.has(p.name))
      preludeUse(p.name, m, p.start, p.end, unlisted, hits);
  } else if (n.of === "expr") {
    const e = n.node;
    if (e.kind === "unsafe")
      hit(hits, m, ["unsafe"], e.start, e.end, "UnsafeExpression");
    else if (e.kind === "ident" && !top.has(e.name) && !hidden.has(e.name))
      preludeUse(e.name, m, e.start, e.end, unlisted, hits);
    else if (e.kind === "member") {
      if (
        e.object.kind === "ident" &&
        mod.globals.has(e.object.name) &&
        !top.has(e.object.name) &&
        !hidden.has(e.object.name)
      ) {
        const name = e.object.name;
        const needs = moduleNeeds(name, e.name);
        hit(hits, m, needs, e.start, e.end, "Name", `${name}.${e.name}`);
      } else if (e.name === "static" && router)
        // Router's, which answers with the files of a directory.
        hit(hits, m, ["fs"], e.start, e.end, "Name", "static");
    }
  }
}

function preludeUse(
  name: string,
  m: usize,
  start: usize,
  end: usize,
  unlisted: Ref<Set<string>>,
  hits: Mut<Hit[]>,
): void {
  const needs = preludeNeeds(name);
  if (needs !== undefined || unlisted.has(name))
    hit(hits, m, needs, start, end, "Name", name);
}

const NOTHING = new Set<string>();

function walkUses(
  n: AnyNode,
  mod: Ref<Module>,
  top: Ref<Set<string>>,
  hits: Mut<Hit[]>,
): void {
  usesAt(n, mod, 0, top, NOTHING, NOTHING, true, hits);
  forEachChild(n, (c) => walkUses(c, mod, top, hits));
}

// What one file of a dependency uses: the modules it imports, then what its code does.
export function usesOf(m: Ref<Module>): Uses {
  let hits: Hit[] = [];
  for (const s of m.statements) {
    const specifier = specifierOf(s);
    if (specifier === undefined) continue;
    const target = m.targets.get(s);
    if (target === undefined) continue;
    if (target.path.startsWith("pkg:"))
      hit(hits, 0, ["ffi"], s.start, s.end, "ImportNpm", specifier);
    else if (target.path.startsWith("rust:"))
      hit(hits, 0, ["ffi"], s.start, s.end, "ImportCrate", specifier);
    else if (target.path.startsWith("std:")) {
      // Named imports say which members it takes; a whole import may take any.
      let names: string[] = [];
      if (
        s.kind === "import" &&
        s.namespace === undefined &&
        s.default === undefined &&
        s.named !== undefined
      )
        for (const sp of s.named) names.push(sp.name);
      else names.push("*");
      const module = target.path.slice("std:".length as i64);
      for (const name of names)
        hit(
          hits,
          0,
          moduleNeeds(module, name),
          s.start,
          s.end,
          "Import",
          specifier,
        );
    }
  }
  walkUses(
    { of: "stmts", node: m.statements },
    m,
    topNames(m.statements),
    hits,
  );
  return gathered(hits, 0, false);
}

// A top-level statement of a loaded module, by their places in `Loaded.modules` and its statements.
type Slot = { m: usize; s: usize };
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
    case "exportDefault": {
      if (s.declaration === undefined) return undefined;
      const own: string[] = declared(s.declaration!) ?? [];
      return ["default", ...own];
    }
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

// Each loaded module's scope, and each one's place by path. `asked` holds the static methods the
// program's interfaces ask of a type, which code can call on a class it is only given as a type,
// `unlisted` the prelude names no table has, and `routers` says whether a dependency's code may hold
// a Router.
type Reaching = {
  scopes: Scope[];
  index: Map<string, usize>;
  asked: Set<string>;
  unlisted: Set<string>;
  routers: boolean;
};

// A type member's name, or undefined for a key that can't be told here and so may be any name. This
// runs before the checker names computed keys, a file at a time, so a const or an enum's member is
// read as it will be only by a type at the top of the file, `top`, declaring it: anywhere else the
// key may mean another declaration of that name. A well-known symbol's key is no name, "".
function keyName(
  key: Ref<PropertyName>,
  file: Ref<Stmt[]>,
  top: boolean,
): string | undefined {
  if (typeof key === "string") return key;
  if (
    key.kind === "member" &&
    key.object.kind === "ident" &&
    key.object.name === "Symbol"
  )
    return declares({ of: "stmts", node: file }, "Symbol") ? undefined : "";
  try {
    const names = topKeys(top ? file : []);
    return knownKey(key, (e) => names.read(e));
  } catch {
    return undefined;
  }
}

// Whether anything in `n` declares or imports `name`.
function declares(n: AnyNode, name: string): boolean {
  if (n.of === "stmt") {
    const s = n.node;
    if (s.kind === "import") {
      if (s.default === name || s.namespace === name) return true;
      return s.named?.some((x) => (x.alias ?? x.name) === name) ?? false;
    }
    if (s.kind === "namespace" || s.kind === "importEquals") {
      if (s.name === name) return true;
    } else if (namesBound(s).includes(name)) return true;
  }
  let found = false;
  forEachChild(n, (c) => {
    if (!found) found = declares(c, name);
  });
  return found;
}

// Whether `s` is a type a file declares at its top.
function topType(s: Ref<Stmt>): boolean {
  const kind = bare(s).kind;
  return kind === "interface" || kind === "typeAlias";
}

// What `asked` holds for a static method whose name can't be told: it may be any class's.
const ANY = "*";

// Adds the static methods the interfaces in `n` ask for to `into`.
function interfaceStatics(
  n: AnyNode,
  file: Ref<Stmt[]>,
  top: boolean,
  into: Mut<Set<string>>,
): void {
  if (n.of === "typeMember") {
    const t = n.node;
    if (t.kind === "method" && t.static === true)
      into.add(keyName(t.name, file, top) ?? ANY);
  }
  forEachChild(n, (c) => interfaceStatics(c, file, top, into));
}

const COMPUTED_TYPES = new Set<string>([
  "mapped",
  "conditional",
  "template",
  "operator",
  "query",
  "indexed",
  "import",
]);
const PRIMITIVES = new Set<string>([
  "boolean",
  "string",
  "number",
  "i64",
  "f64",
  "i32",
  "usize",
]);

// Whether code may hold a Router: it names one, or a type with a member `static` that a Router's
// could be, or a type whose members can't be read off it.
function mayHoldRouter(n: AnyNode, file: Ref<Stmt[]>, top: boolean): boolean {
  const named = (name: string) => /(^|\.)(State)?Router$/.test(name);
  if (n.of === "expr" && n.node.kind === "ident" && named(n.node.name))
    return true;
  if (n.of === "typeNode") {
    const t = n.node;
    if (t.kind === "ref" ? named(t.name) : COMPUTED_TYPES.has(t.kind))
      return true;
  }
  if (n.of === "typeMember") {
    const t = n.node;
    const typed =
      t.kind === "property" &&
      t.type?.kind === "ref" &&
      PRIMITIVES.has(t.type!.name);
    if (
      !typed &&
      (t.kind === "property" ||
        t.kind === "method" ||
        t.kind === "get" ||
        t.kind === "set") &&
      (keyName(t.name, file, top) ?? "static") === "static"
    )
      return true;
  }
  let may = false;
  forEachChild(n, (c) => {
    if (!may) may = mayHoldRouter(c, file, top);
  });
  return may;
}

// The kinds of expression that only compute, whatever they hold. A template and an operator can call
// an operand's `toString`, and a spread its iterator.
const INERT = new Set<string>([
  "int",
  "float",
  "bigint",
  "null",
  "bool",
  "string",
  "regex",
  "ident",
  "array",
  "object",
  "unary",
  "conditional",
  "nonNull",
  "as",
  "satisfies",
  "assertion",
  "comptime",
]);

// Whether a top-level statement runs as the program starts, whether or not anything names it. A
// const whose value may do more than compute is made then, one in a namespace too; any other const,
// and a `lazy` one, only where it is read. `lazies` holds the names that may be a lazy const's.
function runsAtLoad(
  s: Ref<Stmt>,
  program: Ref<Stmt[]>,
  top: Ref<Set<string>>,
  lazies: Ref<Set<string>>,
): boolean {
  if (s.kind === "export") return runsAtLoad(s.body, program, top, lazies);
  if (s.kind === "namespace")
    return (
      s.body !== undefined &&
      s.body!.some((x) => runsAtLoad(x, program, top, lazies))
    );
  if (s.kind === "let" && declared(s) !== undefined)
    return s.declarations.some(
      (d) =>
        d.init !== undefined &&
        (top.has("lazy") || lazyInit(program, d.init!) === undefined) &&
        mayAct({ of: "expr", node: d.init! }, lazies),
    );
  return declared(s) === undefined;
}

// Whether making a value may do more than compute it. The body of a closure or class runs only
// when it is called, and a member read may be a getter's.
function mayAct(n: AnyNode, lazies: Ref<Set<string>>): boolean {
  if (n.of === "typeNode" || n.of === "param" || n.of === "stmts") return false;
  if (n.of === "expr") {
    const e = n.node;
    if (e.kind === "arrow" || e.kind === "function" || e.kind === "class")
      return false;
    if (!INERT.has(e.kind)) return true;
    if (e.kind === "ident" && lazies.has(e.name)) return true;
    if (e.kind === "unary" && (e.op === "await" || e.op === "delete"))
      return true;
  }
  if (n.of === "objectProp" && n.node.kind === "shorthand")
    return lazies.has(n.node.name);
  if (n.of === "objectProp" && n.node.kind === "spread") return true;
  let acts = false;
  forEachChild(n, (c) => {
    if (!acts) acts = mayAct(c, lazies);
  });
  return acts;
}

// Reaches every top-level statement of module `m`.
function whole(loaded: Ref<Loaded>, m: usize, queue: Mut<Slot[]>): void {
  const count = loaded.modules[m]!.statements.length;
  for (let s: usize = 0; s < count; s++) queue.push({ m, s });
}

// The module and the name a quote or a worker's start pinned a name to, as `f-fsh3`.
function pinnedTo(name: string): { m: usize; name: string } | undefined {
  const pin = name.includes("-fsh") ? name.match(/^(.*)-fsh([0-9]+)$/) : null;
  if (pin === null) return undefined;
  return { m: (parseInt(pin[2]) ?? 0) as usize, name: pin[1] };
}

// Reaches what `name` means in module `m`: its own declaration or what it imports; a use of std, npm
// or a crate through an import is found at `start`..`end`. `asType` is a name in a type. A class is
// reached whole by its type too, which an object literal, a derived codec or a static method call
// can run. `depth` stops a cycle of re-exports.
function reachLocal(
  loaded: Ref<Loaded>,
  r: Ref<Reaching>,
  m: usize,
  name: string,
  asType: boolean,
  start: usize,
  end: usize,
  depth: usize,
  queue: Mut<Slot[]>,
  hits: Mut<Hit[]>,
): void {
  const pin = pinnedTo(name);
  if (pin !== undefined) {
    if (pin.m >= loaded.modules.length) return;
    const path: Ref<string> = loaded.modules[pin.m]!.path;
    const of = pin.name;
    if (path.startsWith("std:"))
      hit(hits, m, stdNeeds(r, path, of, asType), start, end, "Name", of);
    else reachLocal(loaded, r, pin.m, of, asType, start, end, 1, queue, hits);
    return;
  }
  const scope: Ref<Scope> = r.scopes[m]!;
  const own = scope.names.get(name);
  if (own !== undefined) for (const s of own) queue.push({ m, s });
  const from = scope.imports.get(name);
  if (own === undefined && from !== undefined)
    reachImport(
      loaded,
      r,
      m,
      from.s,
      from.name,
      asType,
      start,
      end,
      depth,
      queue,
      hits,
    );
}

// Reaches what module `m` exports as `name`, its own private names left out, as the linker finds it:
// an export naming it, else one of the modules it re-exports whole. All of `m` is reached when
// nothing there says what it is.
function reachExport(
  loaded: Ref<Loaded>,
  r: Ref<Reaching>,
  m: usize,
  name: string,
  asType: boolean,
  start: usize,
  end: usize,
  depth: usize,
  queue: Mut<Slot[]>,
  hits: Mut<Hit[]>,
): void {
  if (depth > 32) {
    whole(loaded, m, queue);
    return;
  }
  const statements: Ref<Stmt[]> = loaded.modules[m]!.statements;
  let found = false;
  for (let i: usize = 0; i < statements.length; i++) {
    const s: Ref<Stmt> = statements[i]!;
    if (s.kind === "exportNamed") {
      for (const sp of s.specifiers) {
        if ((sp.alias !== undefined ? sp.alias! : sp.name) !== name) continue;
        found = true;
        if (s.module === undefined)
          reachLocal(
            loaded,
            r,
            m,
            sp.name,
            asType,
            start,
            end,
            depth + 1,
            queue,
            hits,
          );
        else
          reachImport(
            loaded,
            r,
            m,
            i,
            sp.name,
            asType,
            s.start,
            s.end,
            depth + 1,
            queue,
            hits,
          );
      }
    } else if (
      s.kind === "exportDefault"
        ? name === "default"
        : s.kind === "export" && (declared(s) ?? [name]).includes(name)
    ) {
      found = true;
      queue.push({ m, s: i });
    }
  }
  if (found) return;
  for (let i: usize = 0; i < statements.length; i++) {
    const s: Ref<Stmt> = statements[i]!;
    if (s.kind !== "exportAll" || name === "default") continue;
    found = true;
    reachImport(
      loaded,
      r,
      m,
      i,
      s.alias === undefined ? name : "*",
      asType,
      s.start,
      s.end,
      depth + 1,
      queue,
      hits,
    );
  }
  if (!found) whole(loaded, m, queue);
}

// What `name` of the std module at `path` needs. Named as a type it needs that only when the type
// alone can run its class.
function stdNeeds(
  r: Ref<Reaching>,
  path: string,
  name: string,
  asType: boolean,
): Capability[] | undefined {
  const module = path.slice("std:".length as i64);
  const needs = moduleNeeds(module, name);
  if (!asType || needs?.length === 0) return needs;
  return runsAsType(r, STD_MODULES[module] ?? "", name) ? needs : [];
}

// Whether naming std's class `name`, in the source `src`, only as a type can run its code: an object
// literal can make one that has no private field, and an interface can ask for a static method of its.
function runsAsType(r: Ref<Reaching>, src: string, name: string): boolean {
  if (r.asked.has(ANY)) return true;
  for (const asked of r.asked)
    if (
      ["", "async "].some(
        (a) =>
          src.includes(`static ${a}${asked}(`) ||
          src.includes(`static ${a}${asked}<`),
      )
    )
      return true;
  const lines = src.split("\n");
  const at = lines.findIndex(
    (x) =>
      /^(export )?(abstract )?class /.test(x) &&
      [" ", "<"].some((after) => `${x} `.includes(`class ${name}${after}`)),
  );
  if (at < 0) {
    // A built-in is made by its own calls alone, and an alias or an interface makes no class.
    if (src === STD.src) return r.asked.size > 0;
    return !["type", "interface"].some((kind) =>
      lines.some((x) => x.startsWith(`export ${kind} ${name}`)),
    );
  }
  for (const x of lines.slice(at + 1)) {
    if (x.startsWith("}")) return true;
    if (/^  (readonly )?(private (readonly )?\w+|#\w+)\s*[:=?]/.test(x))
      return false;
  }
  return true;
}

// Reaches `name` (`*` for all of it, `default` for its default) of the module that statement `s` of
// module `m` imports or re-exports from.
function reachImport(
  loaded: Ref<Loaded>,
  r: Ref<Reaching>,
  m: usize,
  s: usize,
  name: string,
  asType: boolean,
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
  // A type from npm or a crate has no code of its own to run but a static method.
  if (
    asType &&
    r.asked.size === 0 &&
    (path.startsWith("pkg:") || path.startsWith("rust:"))
  )
    return;
  // npm code runs in the bundled engine, which nothing restricts yet.
  if (path.startsWith("pkg:"))
    hit(hits, m, [...CAPABILITIES], start, end, "ImportNpm", specifier);
  else if (path.startsWith("rust:"))
    hit(hits, m, ["ffi"], start, end, "ImportCrate", specifier);
  else if (path.startsWith("std:")) {
    // A use of one of its functions is named by the function, as written where it is used.
    const all = name === "*" || name === "default" || path === "std:Bun";
    hit(
      hits,
      m,
      stdNeeds(r, path, name, asType),
      start,
      end,
      all ? "Import" : "Name",
      all ? specifier : name,
    );
  } else {
    const file = r.index.get(path);
    if (file === undefined) return;
    if (name === "*") whole(loaded, file, queue);
    else
      reachExport(
        loaded,
        r,
        file,
        name,
        asType,
        start,
        end,
        depth + 1,
        queue,
        hits,
      );
  }
}

// The std module `name` is in module `m`, a global's or one imported whole.
function stdWhole(
  loaded: Ref<Loaded>,
  r: Ref<Reaching>,
  m: usize,
  name: string,
): string | undefined {
  const mod: Ref<Module> = loaded.modules[m]!;
  const scope: Ref<Scope> = r.scopes[m]!;
  const from = scope.imports.get(name);
  if (from === undefined)
    return mod.globals.has(name) && !scope.top.has(name) ? name : undefined;
  if (from.name !== "*" && from.name !== "default") return undefined;
  const target = mod.targets.get(mod.statements[from.s]!);
  return target !== undefined && target.path.startsWith("std:")
    ? target.path.slice("std:".length as i64)
    : undefined;
}

// The name whose `env` a node sets or deletes a variable of, as `process.env.NAME = value`.
function envSet(e: Ref<Expr>): string | undefined {
  const place: Ref<Expr> | undefined =
    e.kind === "assign"
      ? e.target
      : e.kind === "unary" && e.op === "delete"
        ? e.operand
        : undefined;
  if (place === undefined) return undefined;
  if (place.kind !== "member" && place.kind !== "index") return undefined;
  const table: Ref<Expr> = place.object;
  return table.kind === "member" &&
    table.name === "env" &&
    table.object.kind === "ident"
    ? table.object.name
    : undefined;
}

// The std names among `names`, which a local taking them hides.
function stdAmong(r: Ref<Reaching>, names: string[]): string[] {
  return names.filter(
    (x) =>
      PRELUDE_NEEDS.has(x) ||
      NEEDS.has(x) ||
      MEMBERS.has(x) ||
      r.unlisted.has(x),
  );
}

// The std names a node's parameters or loop head bind, which `inBody` says where they hide.
function boundBy(r: Ref<Reaching>, n: Ref<AnyNode>): string[] {
  let names: string[] = [];
  const params = paramsOf(n);
  if (params !== undefined)
    for (const p of params) {
      let found: { name: string; start: usize; end: usize }[] = [];
      boundNames(p.pattern, found);
      for (const b of found) names.push(b.name);
    }
  if (n.of === "stmt" && (n.node.kind === "forOf" || n.node.kind === "forIn")) {
    const left: Ref<Stmt | Pattern> = n.node.left;
    if (left.kind === "let") for (const b of namesBound(left)) names.push(b);
  }
  return stdAmong(r, names);
}

// Whether `c` is where the names `n` binds are in scope for certain: a body, and no parameter's
// default, key or loop head, which the language may read outside them.
function inBody(n: Ref<AnyNode>, c: Ref<AnyNode>): boolean {
  if (c.of === "stmts") return true;
  if (n.of === "expr" && n.node.kind === "arrow") return c.of === "expr";
  if (n.of !== "stmt" || c.of !== "stmt") return false;
  const s = n.node;
  return (s.kind === "forOf" || s.kind === "forIn") && c.node.id !== s.left.id;
}

// Walks reached code of module `m`: notes what it uses and reaches each top-level name it refers
// to, except in what `skip` lets off. A name reached counts whether it is called, passed as a
// callback or stored, and a class reached brings every member, so a call through a callback or a
// `Dyn` is over-approximated by everything the code could hand it. `hidden` holds the std names
// locals in scope take: only a declaration before a use hides one, as the language reads them.
function walkReach(
  n: AnyNode,
  loaded: Ref<Loaded>,
  r: Ref<Reaching>,
  m: usize,
  skip: Ref<Set<string>>,
  hidden: Ref<Set<string>>,
  queue: Mut<Slot[]>,
  hits: Mut<Hit[]>,
): void {
  if (n.of === "stmts") {
    let before = joined(hidden, []);
    for (const s of n.node) {
      if (!letOff(n, { of: "stmt", node: s }, skip))
        walkReach(
          { of: "stmt", node: s },
          loaded,
          r,
          m,
          skip,
          before,
          queue,
          hits,
        );
      if (s.kind === "let" || s.kind === "function")
        for (const x of stdAmong(r, namesBound(s))) before.add(x);
    }
    return;
  }
  const scope: Ref<Scope> = r.scopes[m]!;
  const router = r.routers || loaded.modules[m]!.pkg === loaded.modules[0]!.pkg;
  usesAt(n, loaded.modules[m]!, m, scope.top, hidden, r.unlisted, router, hits);
  if (n.of === "expr") {
    const e = n.node;
    const table = envSet(e);
    if (table !== undefined && !hidden.has(table)) {
      const module = stdWhole(loaded, r, m, table);
      if (module !== undefined)
        hit(
          hits,
          m,
          moduleNeeds(module, "__envSet"),
          e.start,
          e.end,
          "Name",
          SETS_ENV,
        );
    }
    if (e.kind === "ident")
      reachLocal(loaded, r, m, e.name, false, e.start, e.end, 0, queue, hits);
    else if (e.kind === "member" && e.object.kind === "ident") {
      // One member of a module imported whole is what is used, not all of it.
      const from = scope.imports.get(e.object.name);
      const module = stdWhole(loaded, r, m, e.object.name);
      if (from !== undefined && module !== undefined) {
        const needs = moduleNeeds(module, e.name);
        hit(hits, m, needs, e.start, e.end, "Name", e.name);
        return;
      }
      if (from !== undefined && from.name === "*") {
        reachImport(
          loaded,
          r,
          m,
          from.s,
          e.name,
          false,
          e.start,
          e.end,
          0,
          queue,
          hits,
        );
        return;
      }
    }
  } else if (n.of === "objectProp") {
    const p = n.node;
    if (p.kind === "shorthand")
      reachLocal(loaded, r, m, p.name, false, p.start, p.end, 0, queue, hits);
  } else if (n.of === "typeNode") {
    const t = n.node;
    if (t.kind === "ref") reachType(loaded, r, m, t.name, t, queue, hits);
  }
  const bound = boundBy(r, n);
  let inner = new Set<string>();
  if (bound.length > 0) inner = joined(hidden, bound);
  // `new` finds a class whatever a local of its name holds.
  const made =
    n.of === "expr" && n.node.kind === "new" ? n.node.callee.id : undefined;
  forEachChild(n.clone(), (c) => {
    if (letOff(n, c, skip)) return;
    if (made !== undefined && c.of === "expr" && c.node.id === made)
      walkReach(c, loaded, r, m, skip, NOTHING, queue, hits);
    else if (bound.length > 0 && inBody(n, c))
      walkReach(c, loaded, r, m, skip, inner, queue, hits);
    else walkReach(c, loaded, r, m, skip, hidden, queue, hits);
  });
}

// Reaches what the name of a type can run, `a.B` being what a namespace import `a` has as `B`.
function reachType(
  loaded: Ref<Loaded>,
  r: Ref<Reaching>,
  m: usize,
  name: string,
  at: Ref<Span>,
  queue: Mut<Slot[]>,
  hits: Mut<Hit[]>,
): void {
  const parts = name.split(".");
  const head = parts[0]!;
  const { start, end } = at;
  const scope: Ref<Scope> = r.scopes[m]!;
  const from = scope.imports.get(head);
  if (from !== undefined && from.name === "*" && parts.length > 1)
    reachImport(
      loaded,
      r,
      m,
      from.s,
      parts[1]!,
      true,
      start,
      end,
      0,
      queue,
      hits,
    );
  else reachLocal(loaded, r, m, head, true, start, end, 0, queue, hits);
  if (scope.top.has(head)) return;
  const needs = preludeNeeds(head);
  if (needs === undefined ? r.unlisted.has(head) : needs.length > 0)
    if (runsAsType(r, STD.src, head))
      hit(hits, m, needs, start, end, "Name", head);
}

// The name of the function or method a node is.
function functionName(n: Ref<AnyNode>): string | undefined {
  if (n.of === "stmt" && n.node.kind === "function") return n.node.name;
  if (n.of === "classMember" && n.node.kind === "method") {
    const name: Ref<string | Expr> = n.node.name;
    return typeof name === "string" ? name : undefined;
  }
  return undefined;
}

// Whether `s` only makes such a call, or returns what it gives.
function plainStmt(s: Ref<Stmt>, skip: Ref<Set<string>>): boolean {
  if (s.kind === "expr") return plainCall(s.expr, skip);
  return (
    s.kind === "return" && s.value !== undefined && plainCall(s.value!, skip)
  );
}

// Whether `e` calls, with no arguments, a function whose calls `skip` lets off.
function plainCall(e: Ref<Expr>, skip: Ref<Set<string>>): boolean {
  if (e.kind === "unary" && e.op === "await") return plainCall(e.operand, skip);
  return (
    e.kind === "call" &&
    e.callee.kind === "ident" &&
    e.args.length === 0 &&
    skip.has(`${e.callee.name}()`)
  );
}

// Whether a macro's code at `c`, in `parent`, is what it was given: a whole statement or class member
// left unchanged, a parameter or the return type of the function it was given, a call it was handed
// as an argument, or a call of a function holding such code with no arguments, its result unused or
// returned.
function letOff(
  parent: Ref<AnyNode>,
  c: Ref<AnyNode>,
  skip: Ref<Set<string>>,
): boolean {
  if (skip.size === 0) return false;
  if (c.of === "stmt") {
    const s = c.node;
    if (plainStmt(s, skip)) return true;
    return skip.has(shapeOf(c.clone()));
  }
  if (c.of === "classMember") return skip.has(shapeOf(c.clone()));
  if (c.of === "expr")
    return c.node.kind === "call" && skip.has(`=${shapeOf(c.clone())}`);
  if (c.of !== "param" && c.of !== "typeNode") return false;
  const name = functionName(parent);
  return name !== undefined && skip.has(`${name}:${shapeOf(c.clone())}`);
}

// Adds what `letOff` may let off of the code a macro was given to `into`.
function givenIn(n: AnyNode, into: Mut<Set<string>>): void {
  if (n.of === "stmt" || n.of === "classMember") into.add(shapeOf(n.clone()));
  const name = functionName(n);
  if (name !== undefined)
    forEachChild(n.clone(), (c) => {
      if (c.of === "typeNode" || c.of === "param")
        into.add(`${name}:${shapeOf(c.clone())}`);
    });
  forEachChild(n, (c) => givenIn(c, into));
}

// The names some code reads and the names it binds, `this` among them.
type Names = { read: Set<string>; bound: Set<string> };

function addNames(n: Ref<AnyNode>, to: Mut<Names>): void {
  if (n.of === "expr") {
    const e = n.node;
    if (e.kind === "ident") to.read.add(e.name);
    else if (e.kind === "this") to.read.add("this");
  } else if (n.of === "objectProp") {
    const p = n.node;
    if (p.kind === "shorthand") to.read.add(p.name);
  } else if (n.of === "pattern") {
    const p = n.node;
    if (p.kind === "ident") to.bound.add(p.name);
  } else if (n.of === "stmt")
    for (const x of namesBound(n.node)) to.bound.add(x);
}

function namesIn(n: AnyNode, to: Mut<Names>): void {
  addNames(n, to);
  forEachChild(n, (c) => namesIn(c, to));
}

// Notes the names of a macro's own code under `n`, a child of `parent`, in `made`, and in `free` those
// the code it was given reads from around it. Gives whether any of that code is there.
function parted(
  parent: Ref<AnyNode>,
  n: AnyNode,
  skip: Ref<Set<string>>,
  made: Mut<Names>,
  free: Mut<Set<string>>,
): boolean {
  if (letOff(parent, n, skip)) {
    // It hands the function nothing, and whatever this code makes of its name is read itself.
    if (n.of === "stmt" && plainStmt(n.node, skip)) return true;
    let names: Names = { read: new Set(), bound: new Set() };
    namesIn(n.clone(), names);
    // What a statement declares is read by those after it, and a class's `this` is its own.
    let after: string[] = [];
    if (n.of === "stmt") {
      after = namesBound(n.node);
      if (n.node.kind === "class") names.bound.add("this");
    }
    for (const x of names.read) if (!names.bound.has(x)) free.add(x);
    for (const x of after) free.add(x);
    return n.of !== "typeNode" && n.of !== "param";
  }
  addNames(n, made);
  if (n.of === "classMember") made.bound.add("this");
  if (n.of === "expr" && n.node.kind === "this") made.bound.add("this");
  // A value console only prints is changed by nothing.
  const printed =
    n.of === "expr" &&
    n.node.kind === "call" &&
    n.node.callee.kind === "member" &&
    n.node.callee.object.kind === "ident" &&
    n.node.callee.object.name === "console";
  let held = false;
  forEachChild(n.clone(), (c) => {
    if (printed && c.of === "expr" && c.node.kind === "ident") return;
    if (parted(n, c, skip, made, free)) held = true;
  });
  return held;
}

// What a macro is let off of the code it wrote at `w`. Nothing, when its own code could change what
// the code it was given does: it binds or uses a variable that code reads, or calls a function
// holding some of it with arguments of its own.
function lettingOff(loaded: Ref<Loaded>, w: Ref<MacroCode>): Set<string> {
  let skip = new Set<string>();
  let given: Names = { read: new Set(), bound: new Set() };
  for (const s of w.given) {
    givenIn({ of: "stmt", node: s }, skip);
    namesIn({ of: "stmt", node: s }, given);
    for (const x of namesBound(bare(s))) skip.add(`${x}()`);
  }
  for (const a of w.args)
    if (a.kind === "call") skip.add(`=${shapeOf({ of: "expr", node: a })}`);
  for (const s of loaded.modules[w.at]!.statements) {
    const d = bare(s);
    if (d.kind === "let" && d.keyword !== "const")
      for (const x of namesBound(d)) given.bound.add(x);
  }
  let made: Names = { read: new Set(), bound: new Set() };
  let free = new Set<string>();
  let holding: string[] = [];
  // Read again once the functions holding given code are known, for the calls of those.
  for (const _ of [1, 2]) {
    made = { read: new Set(), bound: new Set() };
    free = new Set();
    holding = [];
    for (const s of w.code)
      if (
        parted(
          { of: "stmts", node: w.code },
          { of: "stmt", node: s },
          skip,
          made,
          free,
        )
      )
        for (const x of namesBound(bare(s))) holding.push(x);
    for (const x of holding) skip.add(`${x}()`);
  }
  let safe = !holding.some((x) => made.read.has(x));
  for (const x of free)
    if (made.bound.has(x) || (made.read.has(x) && given.bound.has(x)))
      safe = false;
  return safe ? skip : new Set<string>();
}

// A declaration without the `export` before it.
function bare(s: Ref<Stmt>): Ref<Stmt> {
  return s.kind === "export" ? s.body : s;
}

// Refuses a dependency naming a part of std no table has, whatever it states: what it needs isn't
// known.
/** @throws {CompileError} */
function refuseUnknown(loaded: Ref<Loaded>, hits: Ref<Hit[]>): void {
  const packages: Ref<Package[] | undefined> = loaded.fish;
  if (packages === undefined) return;
  for (const h of hits) {
    if (h.need !== undefined) continue;
    const p = packages.find((x) => x.dir === loaded.modules[h.m]!.pkg);
    if (p === undefined || p.dir === packages[0]!.dir) continue;
    throw catalogued(
      "E0910",
      "capabilities.unclassified",
      [p.manifest.name, h.name],
      h.start,
      h.end,
    );
  }
}

// What the code the program reaches uses: from the entry's `main`, or every declaration of an entry
// without one, and every file's top-level statements that run, through each name reached to its
// declaration in whatever file declares it.
function reachedHits(loaded: Ref<Loaded>): Hit[] {
  let r: Reaching = {
    scopes: [],
    index: new Map(),
    asked: new Set(),
    unlisted: new Set(),
    routers: false,
  };
  let someLazy = false;
  let lazies: Set<string>[] = [];
  for (let i: usize = 0; i < loaded.modules.length; i++) {
    const m: Ref<Module> = loaded.modules[i]!;
    r.index.set(m.path.clone(), i);
    r.scopes.push(scopeOf(m));
    let names = new Set<string>();
    if (isFile(m)) {
      for (const s of m.statements) {
        const top = topType(s);
        interfaceStatics({ of: "stmt", node: s }, m.statements, top, r.asked);
        if (m.pkg !== loaded.modules[0]!.pkg && !r.routers)
          r.routers = mayHoldRouter({ of: "stmt", node: s }, m.statements, top);
        const d = bare(s);
        if (d.kind !== "let") continue;
        for (const x of d.declarations)
          if (
            x.init !== undefined &&
            lazyInit(m.statements, x.init!) !== undefined
          )
            for (const b of bindings(x.target)) names.add(b);
      }
    }
    if (names.size > 0) someLazy = true;
    lazies.push(names);
  }
  const packages: Ref<Package[] | undefined> = loaded.fish;
  if (packages !== undefined && packages.length > 1)
    for (const name of preludeNames())
      if (preludeNeeds(name) === undefined) r.unlisted.add(name);
  let queue: Slot[] = [];
  let hits: Hit[] = [];
  for (let i: usize = 0; i < loaded.modules.length; i++) {
    const m: Ref<Module> = loaded.modules[i]!;
    if (!isFile(m)) continue;
    // A lazy const another file exports may be read here under any name.
    if (someLazy)
      for (const name of r.scopes[i]!.imports.keys()) lazies[i]!.add(name);
    for (let s: usize = 0; s < m.statements.length; s++) {
      const stmt: Ref<Stmt> = m.statements[s]!;
      if (runsAtLoad(stmt, m.statements, r.scopes[i]!.top, lazies[i]!))
        queue.push({ m: i, s });
      // The bundle runs each npm module a file imports, whatever is reached of it.
      const target = m.targets.get(stmt);
      if (
        target !== undefined &&
        target.path.startsWith("pkg:") &&
        !(stmt.kind === "import" && stmt.typeOnly)
      )
        hit(
          hits,
          i,
          [...CAPABILITIES],
          stmt.start,
          stmt.end,
          "ImportNpm",
          specifierOf(stmt) ?? "",
        );
    }
  }
  if (loaded.modules.length > 0) {
    const main = r.scopes[0]!.names.get("main");
    if (main !== undefined) for (const s of main) queue.push({ m: 0, s });
    else whole(loaded, 0, queue);
  }
  const written: Ref<MacroCode[] | undefined> = loaded.written;
  if (written !== undefined)
    for (const w of written) macroHits(loaded, r, w, hits);
  let seen = new Set<string>();
  drain(loaded, r, queue, seen, hits);
  return hits;
}

// Whether a module is a file of the program's or a dependency's.
function isFile(m: Ref<Module>): boolean {
  return (
    !m.path.startsWith("std:") &&
    !m.path.startsWith("pkg:") &&
    !m.path.startsWith("rust:")
  );
}

// Walks each statement `queue` holds and those they reach, but for the ones already `seen`.
function drain(
  loaded: Ref<Loaded>,
  r: Ref<Reaching>,
  queue: Mut<Slot[]>,
  seen: Mut<Set<string>>,
  hits: Mut<Hit[]>,
): void {
  let head: usize = 0;
  while (head < queue.length) {
    const m = queue[head]!.m;
    const s = queue[head]!.s;
    head++;
    const key = `${m}:${s}`;
    if (seen.has(key)) continue;
    seen.add(key);
    const stmt: Ref<Stmt> = loaded.modules[m]!.statements[s]!;
    const { start, end } = stmt;
    // Reached as part of a module imported whole, which gives what it re-exports too.
    if (stmt.kind === "exportAll")
      reachImport(loaded, r, m, s, "*", false, start, end, 0, queue, hits);
    else if (stmt.kind === "exportNamed") {
      for (const sp of stmt.specifiers)
        if (stmt.module === undefined)
          reachLocal(loaded, r, m, sp.name, false, start, end, 0, queue, hits);
        else
          reachImport(
            loaded,
            r,
            m,
            s,
            sp.name,
            false,
            start,
            end,
            0,
            queue,
            hits,
          );
    } else
      walkReach(
        { of: "stmt", node: stmt },
        loaded,
        r,
        m,
        NOTHING,
        NOTHING,
        queue,
        hits,
      );
  }
}

// What a dependency's macro wrote into another package's file, and what that code reaches there, is
// the dependency's use, found at the macro, since the places it gives its code are its own to choose.
function macroHits(
  loaded: Ref<Loaded>,
  r: Ref<Reaching>,
  w: Ref<MacroCode>,
  hits: Mut<Hit[]>,
): void {
  const skip = lettingOff(loaded, w);
  const top: AnyNode = { of: "stmts", node: w.code };
  let queue: Slot[] = [];
  let made: Hit[] = [];
  let seen = new Set<string>();
  const names: Ref<Map<string, usize[]>> = r.scopes[w.at]!.names;
  for (const s of w.code) {
    const n: AnyNode = { of: "stmt", node: s };
    if (!letOff(top, n, skip))
      walkReach(n, loaded, r, w.at, skip, NOTHING, queue, made);
    // Walked here, as the macro left it.
    for (const x of namesBound(bare(s))) {
      const at = names.get(x);
      if (at !== undefined) for (const i of at) seen.add(`${w.at}:${i}`);
    }
  }
  drain(loaded, r, queue, seen, made);
  const app = loaded.modules[w.at]!.pkg;
  for (const h of made) {
    const pkg = loaded.modules[h.m]!.pkg;
    if (pkg !== app) hits.push({ ...h });
    if (pkg !== loaded.modules[w.by]!.pkg)
      hits.push({ ...h, m: w.by, start: w.start, end: w.end });
  }
}

// What each loaded module uses in reached code, by its place in `loaded.modules`.
function usesByModule(loaded: Ref<Loaded>, hits: Ref<Hit[]>): Uses[] {
  let out: Uses[] = [];
  for (let i: usize = 0; i < loaded.modules.length; i++)
    out.push(
      gathered(hits, i, loaded.modules[i]!.pkg === loaded.modules[0]!.pkg),
    );
  return out;
}

function reachedUses(loaded: Ref<Loaded>): Uses[] {
  return usesByModule(loaded, reachedHits(loaded));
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

// The site of `u`, as `file:line, by <what>`, in the file its place is in: a use through a re-export
// is where the name is used, which may be another file than the one it is counted for.
function siteOf(loaded: Ref<Loaded>, u: Ref<Use>): string {
  const m = loaded.modules.find(
    (x) => x.base <= u.start && u.start <= x.base + (x.src.length as usize),
  );
  if (m === undefined) return described(u);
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
    for (const [c, u] of reached[i]!)
      if (!out.has(c)) out.set(c, siteOf(loaded, u));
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
  const hits = reachedHits(loaded);
  refuseUnknown(loaded, hits);
  const own = ownUses(loaded, usesByModule(loaded, hits));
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
      const site = siteOf(loaded, u);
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
