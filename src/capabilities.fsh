// What a program and its dependencies reach beyond computing, found in the code the program can
// reach, the check that each dependency stays within what the program grants it and what its own
// fish.toml states, and `fishc capabilities`' report of them.
import { lazyInit } from "./bodies.fsh";
import {
  catalogued,
  CompileError,
  copyNote,
  noted,
  placeOf,
  type Note,
  type Source,
} from "./diag.fsh";
import type { Package } from "./dependencies.fsh";
import { knownKey, topKeys } from "./keys.fsh";
import { barredKey, type Packages } from "./compilation.fsh";
import { CAPABILITIES, type Capability, type Dependency } from "./manifest.fsh";
import type { Loaded, Module, MacroCode } from "./modules.fsh";
import { isWritten, specifierOf } from "./modules.fsh";
import type {
  ClassMember,
  Declarator,
  Expr,
  Func,
  Param,
  Pattern,
  PropertyName,
  Span,
  Stmt,
  TypeNode,
} from "./parser.fsh";
import { FILE_SPAN } from "./program.fsh";
import { shapeOf } from "./printer.fsh";
import { cloneStmt } from "./rebuild.fsh";
import {
  bindings,
  boundNames,
  headOf,
  joined,
  namedOf,
  namesOf as namesBound,
  paramsOf,
  typeParamsOf,
} from "./scoping.fsh";
import { STD, STD_MODULES, STD_PRELUDE_LENGTH } from "./std.fsh";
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
  // Why a macro answers for what the program's own code does.
  note?: Note;
};
type Uses = Map<Capability, Use>;

// What a part of std needs, and the names needing it, separated by spaces. Every std module, member
// of a module listed by member, and prelude name is in one of these tables, those needing nothing
// too: a dependency naming a part that is in none is refused, since nobody has said what it does.
type Row = [Capability[], string];

const MODULES: Row[] = [
  [
    ["fs"],
    "fs fs/promises bun:sqlite embedded_store sqlite_fish frame tar zip sim kv mmap migrations cassette test flags",
  ],
  [["fs", "net"], "site sqlite smtp acme"],
  [["net", "spawn"], "jsonrpc mcp"],
  [["spawn"], "child_process services worker git pty"],
  [
    ["net"],
    "actors tls tls13 dgram express dns dns/promises llm oauth github postgres redis grpc s3 kafka nats mqtt mongodb amqp mysql sentry proxy systemd",
  ],
  [
    [],
    "mcu gpu graphql query build i18n assert mem buffer os crypto util path zlib compress cors logger ratelimit cache httpcache pool io idempotency timers/promises timeout faults async etag events problem zod decimal random math encoding text diff ulid secret date csv toml yaml ffi email peg xml xlsx markdown sanitize session csrf security async_hooks perf_hooks diagnostics_channel auth db admin jobs comptime log metrics pprof health collections webauthn search intl testclient load image qr chart wasm interp inspect compiler stdin readline punycode querystring string_decoder url interleave",
  ],
];

// The modules whose members need different things, listed by member.
const MEMBERS = new Map<string, Row[]>([
  [
    "Bun",
    [
      [["fs"], "file write BunFile Glob"],
      [["spawn"], "$ ShellPromise spawn spawnSync Subprocess SyncSubprocess"],
      [["net"], "serve"],
      [
        [],
        "stdin env argv sleep sleepSync randomUUIDv7 version which hash BunHash CryptoHasher password BunPassword FileSink ShellOutput ShellError __envObject",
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
        "argv env platform arch build execPath cwd nextTick on once signals pid ppid uptime hrtime memoryUsage resourceUsage getResourceLimit setResourceLimit stdout stdin stderr shutdown exitCode exit __envEntries __envKeys __envObject __hrtimeBigint __exitCodeSet __onExit",
      ],
    ],
  ],
  [
    "cli",
    [
      [["spawn"], "openExternal"],
      [
        [],
        "OpenError ProgressBar PromptError RawMode Spinner appDirs appDirsFor confirm displayWidth formatTable input keys parseKeys password printTable rawMode select terminalSize",
      ],
    ],
  ],
  [
    "tty",
    [
      [["fs", "net"], "WriteStream"],
      [[], "isatty ReadStream"],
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
      [[], "Durable JOURNAL_SCHEMA_VERSION"],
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
      [["net"], "WebhookSender PostgresWebhookStore"],
      [["fs"], "SqliteWebhookStore"],
      [[], "verifyWebhook webhook"],
    ],
  ],
  [
    "updater",
    [
      [["net"], "checkForUpdate"],
      [["fs"], "replaceExecutable"],
      [["fs", "net"], "applyUpdate"],
      [
        [],
        "UpdateError currentPlatform compareVersions parseManifest verifyArtifact",
      ],
    ],
  ],
  [
    "http",
    [
      [
        ["net"],
        "createServer createServerAsync Server ServerResponse ClientRequest request get RoomServer serveRooms",
      ],
      [
        [],
        "METHODS STATUS_CODES validateHeaderName validateHeaderValue IncomingMessage __httpCreateState __httpBuildResponse encodeRoomEnvelope decodeRoomEnvelope InProcessRoomAdapter inProcessRoomAdapter MemoryRoomBus MemoryRoomAdapter RoomConnection RoomHub",
      ],
    ],
  ],
  [
    "https",
    [
      [
        ["net"],
        "createServer createServerAsync Server ClientRequest request get",
      ],
      [[], "Agent globalAgent"],
    ],
  ],
  [
    "http2",
    [
      [
        ["net"],
        "connect createServer createSecureServer ClientHttp2Session ClientHttp2Stream Http2Server Http2ServerResponse ServerHttp2Stream",
      ],
      [[], "constants Http2ServerRequest"],
    ],
  ],
  [
    "crdt",
    [
      [["net"], "SyncServer SyncClient connectDocument"],
      [
        [],
        "CrdtError GCounter PNCounter LWWMap Text emptyDocSeen document MemoryDocStore docStateToDelta randomReplicaId",
      ],
    ],
  ],
  [
    "net",
    [
      [
        ["net"],
        "TcpServer listen Socket Server createServer connect createConnection",
      ],
      [
        [],
        "AddrParseError IpAddr SocketAddr CidrRange BlockList isIP isIPv4 isIPv6",
      ],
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
        [],
        "MessageChannel MessagePort isMainThread threadId workerData parentPort SHARE_ENV receiveMessageOnPort getEnvironmentData setEnvironmentData markAsUntransferable isMarkedAsUntransferable moveMessagePortToContext SharedArrayBuffer",
      ],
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
    "AbortController AbortError AbortSignal AcmeError AggregateError Arena Atomic BinaryCursor BinaryError Blob Broadcast BroadcastReceiver Buffer Cell Channel ChannelSocket ClientError CompressionStream ConcurrentMap CookieJar CookieMap CustomEvent DataView Date DecompressionStream Error EvalError Event EventTarget File FinalizationRegistry FormData Headers Html Http1 Http2 Http2Hpack Http2Pace Http2Stream HttpHead IoError JsError JsonError LaggedError Lock Notify Parallel ParseArgsError Permit Performance PerformanceEntry PerformanceObserver PerformanceObserverEntryList PropRandom RangeError RawJSON ReadableStream ReadableStreamDefaultController ReadableStreamDefaultReader ReferenceError Request RequestCookies Response RwLock Semaphore ServerWebSocket Session SyntaxError TaskGroup TaskPanic TextDecoder TextDecoderStream TextEncoder TextEncoderStream TypeError URIError URL URLPattern URLSearchParams WaitGroup WeakMap WeakRef WeakSet WebSocketSender WritableStream WritableStreamDefaultWriter atob blackBox btoa decodeURI decodeURIComponent encodeURI encodeURIComponent expectType httpsRedirect ident islandBeginPass islandEndPass lastError panic parallel performance print prompt range readLine schedule serveConnection setPanicHook skip sleep spawn supervise todo trusted unreachable useIslandEvent useState yieldNow",
  ],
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
  return isWritten(name) ? [] : undefined;
}

// The names std's prelude declares.
export function preludeNames(): Set<string> {
  let names = new Set<string>();
  for (const m of STD.src
    .slice(0, STD_PRELUDE_LENGTH as i64)
    .matchAll(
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
  note?: Note;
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
    let use: Use = { capability, start, end, how, name };
    if (h.note !== undefined) use.note = copyNote(h.note!);
    uses.set(capability, use);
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
  nonRouters: Ref<Set<string>>,
  ownClasses: Ref<Set<string>>,
  inOwnClass = false,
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
      } else if (
        e.name === "static" &&
        router &&
        !notARouterExpr(e.object, nonRouters, ownClasses, inOwnClass)
      )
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
  usesAt(n, mod, 0, top, NOTHING, NOTHING, true, hits, NOTHING, NOTHING);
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
  ownClasses: Set<string>[];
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

function isRouterNamed(name: string): boolean {
  return /(^|\.)(State)?Router$/.test(name);
}

// Whether a property's written type cannot hold Router's `static` method.
function nonRouterPropertyType(t: Ref<TypeNode>): boolean {
  if (t.kind === "ref") return PRIMITIVES.has(t.name);
  if (t.kind === "literal" || t.kind === "array" || t.kind === "tuple")
    return true;
  if (t.kind === "object")
    return t.members.every((m) => m.kind !== "call" && m.kind !== "construct");
  if (t.kind === "union") return t.types.every((m) => nonRouterPropertyType(m));
  return false;
}

// Whether a type annotation cannot hold a Router: a primitive, an object literal type whose
// `static` property (if any) isn't callable, a local non-Router class, or Ref/Mut of one.
function nonRouterHolderType(
  t: Ref<TypeNode>,
  ownClasses: Ref<Set<string>>,
): boolean {
  if (t.kind === "ref") {
    if ((t.name === "Ref" || t.name === "Mut") && t.args.length === 1)
      return nonRouterHolderType(t.args[0]!, ownClasses);
    return PRIMITIVES.has(t.name) || ownClasses.has(t.name);
  }
  if (t.kind === "object")
    return t.members.every(
      (m) =>
        m.kind !== "index" &&
        m.kind !== "call" &&
        m.kind !== "construct" &&
        (m.kind === "property"
          ? typeof m.name === "string" &&
            (m.name !== "static" ||
              (m.type !== undefined && nonRouterPropertyType(m.type!)))
          : (m.kind === "method" || m.kind === "get" || m.kind === "set") &&
            typeof m.name === "string" &&
            m.name !== "static"),
    );
  return false;
}

// Whether an expression is provably not a Router.
function notARouterExpr(
  e: Ref<Expr>,
  nonRouters: Ref<Set<string>>,
  ownClasses: Ref<Set<string>>,
  inOwnClass: boolean,
): boolean {
  if (e.kind === "object") return true;
  if (e.kind === "this") return inOwnClass;
  if (e.kind === "ident") return nonRouters.has(e.name);
  if (e.kind === "new" && e.callee.kind === "ident")
    return ownClasses.has(e.callee.name);
  return false;
}

function addSafeParams(
  params: Ref<Param[]>,
  ownClasses: Ref<Set<string>>,
  into: Mut<Set<string>>,
): void {
  for (const p of params) {
    if (p.pattern.kind === "ident") {
      if (p.type !== undefined && nonRouterHolderType(p.type!, ownClasses))
        into.add(p.pattern.name);
      else into.delete(p.pattern.name);
    } else for (const b of bindings(p.pattern)) into.delete(b);
  }
}

// Only a class with no superclass can be known not to inherit from Router.
function isNonRouterSuper(sup: Ref<Expr | undefined>): boolean {
  return sup === undefined;
}

// Whether code may hold a Router: it names one, or a type with a member `static` that a Router's
// could be, or a type whose members can't be read off it.
function mayHoldRouter(n: AnyNode, file: Ref<Stmt[]>, top: boolean): boolean {
  if (n.of === "expr" && n.node.kind === "ident" && isRouterNamed(n.node.name))
    return true;
  if (n.of === "typeNode") {
    const t = n.node;
    if (t.kind === "ref" ? isRouterNamed(t.name) : COMPUTED_TYPES.has(t.kind))
      return true;
  }
  if (n.of === "typeMember") {
    const t = n.node;
    const typed =
      t.kind === "property" &&
      t.type !== undefined &&
      nonRouterPropertyType(t.type!);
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
// an export naming it, else only the re-exported modules that export `name`. All of `m` is reached
// when nothing there says what it is.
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
  if (
    !tryReachExport(loaded, r, m, name, asType, start, end, depth, queue, hits)
  )
    whole(loaded, m, queue);
}

// Reaches `name` exported by module `m` without falling back to all of `m` when it isn't exported.
function tryReachExport(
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
): boolean {
  if (depth > 32) {
    whole(loaded, m, queue);
    return true;
  }
  const mod: Ref<Module> = loaded.modules[m]!;
  const statements: Ref<Stmt[]> = mod.statements;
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
    } else if (s.kind === "exportAll" && s.alias !== undefined) {
      if (s.alias !== name) continue;
      found = true;
      reachImport(
        loaded,
        r,
        m,
        i,
        "*",
        asType,
        s.start,
        s.end,
        depth + 1,
        queue,
        hits,
      );
    } else if (
      s.kind === "exportDefault"
        ? name === "default"
        : s.kind === "export" && (declared(s) ?? [name]).includes(name)
    ) {
      found = true;
      queue.push({ m, s: i });
    }
  }
  if (found) return true;
  for (let i: usize = 0; i < statements.length; i++) {
    const s: Ref<Stmt> = statements[i]!;
    if (s.kind !== "exportAll" || s.alias !== undefined || name === "default")
      continue;
    const target = mod.targets.get(s);
    if (target === undefined) continue;
    const file = r.index.get(target.path);
    if (file !== undefined) {
      if (
        tryReachExport(
          loaded,
          r,
          file,
          name,
          asType,
          s.start,
          s.end,
          depth + 1,
          queue,
          hits,
        )
      )
        found = true;
    } else {
      found = true;
      reachImport(
        loaded,
        r,
        m,
        i,
        name,
        asType,
        s.start,
        s.end,
        depth + 1,
        queue,
        hits,
      );
    }
  }
  return found;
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
  nonRouters: Ref<Set<string>>,
  inOwnClass = false,
): void {
  const ownClasses: Ref<Set<string>> = r.ownClasses[m]!;
  if (n.of === "stmts") {
    let before = joined(hidden, []);
    let safe = joined(nonRouters, []);
    for (const s of n.node) {
      walkReach(
        { of: "stmt", node: s },
        loaded,
        r,
        m,
        skip,
        before,
        queue,
        hits,
        safe,
        inOwnClass,
      );
      if (s.kind === "let" || s.kind === "function")
        for (const x of stdAmong(r, namesBound(s))) before.add(x);
      if (s.kind === "let") {
        for (const d of s.declarations) {
          if (d.target.kind === "ident") {
            const isSafe =
              (d.type !== undefined &&
                nonRouterHolderType(d.type!, ownClasses)) ||
              (s.keyword === "const" &&
                d.init !== undefined &&
                notARouterExpr(d.init!, safe, ownClasses, inOwnClass));
            if (isSafe) safe.add(d.target.name);
            else safe.delete(d.target.name);
          } else for (const b of bindings(d.target)) safe.delete(b);
        }
      } else if (s.kind === "function" || s.kind === "class")
        for (const x of namesBound(s)) safe.delete(x);
    }
    return;
  }
  const scope: Ref<Scope> = r.scopes[m]!;
  const router = r.routers || loaded.modules[m]!.pkg === loaded.modules[0]!.pkg;
  usesAt(
    n,
    loaded.modules[m]!,
    m,
    scope.top,
    hidden,
    r.unlisted,
    router,
    hits,
    nonRouters,
    ownClasses,
    inOwnClass,
  );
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
  let innerSafe = joined(nonRouters, []);
  let bodySafe = false;
  let allSafe = false;
  if (n.of === "stmt") {
    const s = n.node;
    if (s.kind === "function") {
      bodySafe = true;
      addSafeParams(s.params, ownClasses, innerSafe);
    } else if (
      s.kind === "for" &&
      s.init !== undefined &&
      s.init!.kind === "let"
    ) {
      allSafe = true;
      for (const b of namesBound(s.init!)) innerSafe.delete(b);
    } else if (
      (s.kind === "forOf" || s.kind === "forIn") &&
      s.left.kind === "let"
    ) {
      bodySafe = true;
      for (const b of namesBound(s.left)) innerSafe.delete(b);
    } else if (s.kind === "try" && s.param !== undefined) {
      allSafe = true;
      for (const b of bindings(s.param!)) innerSafe.delete(b);
    }
  } else if (
    n.of === "expr" &&
    (n.node.kind === "arrow" || n.node.kind === "function")
  ) {
    bodySafe = true;
    addSafeParams(n.node.params, ownClasses, innerSafe);
  } else if (
    n.of === "classMember" &&
    (n.node.kind === "method" ||
      n.node.kind === "constructor" ||
      n.node.kind === "set")
  ) {
    bodySafe = true;
    addSafeParams(n.node.params, ownClasses, innerSafe);
  } else if (n.of === "matchArm") {
    allSafe = true;
    for (const b of bindings(n.node.pattern)) innerSafe.delete(b);
  }
  let nextOwnClass = inOwnClass;
  if (n.of === "stmt" && n.node.kind === "class")
    nextOwnClass = isNonRouterSuper(n.node.extends);
  else if (n.of === "expr" && n.node.kind === "class")
    nextOwnClass = isNonRouterSuper(n.node.extends);
  else if (
    (n.of === "stmt" && n.node.kind === "function") ||
    (n.of === "expr" && n.node.kind === "function")
  )
    nextOwnClass = false;
  // `new` finds a class whatever a local of its name holds.
  const made =
    n.of === "expr" && n.node.kind === "new" ? n.node.callee.id : undefined;
  forEachChild(n.clone(), (c) => {
    if (letOff(c, skip)) return;
    const safeHere: Ref<Set<string>> =
      allSafe || (bodySafe && inBody(n, c)) ? innerSafe : nonRouters;
    if (made !== undefined && c.of === "expr" && c.node.id === made)
      walkReach(
        c,
        loaded,
        r,
        m,
        skip,
        NOTHING,
        queue,
        hits,
        safeHere,
        nextOwnClass,
      );
    else if (bound.length > 0 && inBody(n, c))
      walkReach(
        c,
        loaded,
        r,
        m,
        skip,
        inner,
        queue,
        hits,
        safeHere,
        nextOwnClass,
      );
    else
      walkReach(
        c,
        loaded,
        r,
        m,
        skip,
        hidden,
        queue,
        hits,
        safeHere,
        nextOwnClass,
      );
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

// Whether a macro's code at `n` is a call it was handed as an argument, whose shapes `skip` holds.
function letOff(n: Ref<AnyNode>, skip: Ref<Set<string>>): boolean {
  if (skip.size === 0 || n.of !== "expr" || n.node.kind !== "call")
    return false;
  return skip.has(shapeOf(n.clone()));
}

// The body of a function or method the program gave a macro, as shapes, and what the macro's package
// wrote around it, `own`. `calls` holds the functions that run the body once when called, `locals` the
// arrows that do, `results` the constants holding what it gave, and `passed` the arguments that hand a
// function's parameters on, undefined when a parameter isn't a plain name.
type Around = {
  body: string[];
  passed: string[] | undefined;
  async: boolean;
  generator: boolean;
  calls: Set<string>;
  locals: Set<string>;
  results: Set<string>;
  own: Own;
};
// Code a macro's package wrote of its own, and the names of the constants it held the given code in or put
// what that gave in.
type Own = { statements: Stmt[]; holding: string[] };

function around(
  body: Ref<Stmt[]>,
  params: Ref<Param[]>,
  async: boolean,
  generator: boolean,
): Around {
  let passed: string[] | undefined = undefined;
  if (params.every((p) => p.pattern.kind === "ident"))
    passed = params.map((p) => {
      const name = p.pattern.kind === "ident" ? p.pattern.name : "";
      return p.rest ? `...${name}` : name;
    });
  return {
    body: body.map((s) => shapeOf({ of: "stmt", node: s })),
    passed,
    async,
    generator,
    calls: new Set(),
    locals: new Set(),
    results: new Set(),
    own: { statements: [], holding: [] },
  };
}

// Whether `n` may throw, or return anything but what `results` names, from the function it is in. What a
// function written in it does is its own.
function leaves(n: AnyNode, results: Ref<Set<string>>): boolean {
  if (n.of === "stmt") {
    const s = n.node;
    if (s.kind === "function" || s.kind === "class") return false;
    if (s.kind === "throw") return true;
    if (s.kind === "return") {
      if (s.value === undefined) return false;
      const v: Ref<Expr> = s.value!;
      return v.kind !== "ident" || !results.has(v.name);
    }
  }
  if (n.of === "expr") {
    const e = n.node;
    if (e.kind === "arrow" || e.kind === "function" || e.kind === "class")
      return false;
    if (e.kind === "throw") return true;
  }
  let out = false;
  forEachChild(n, (c) => {
    if (!out) out = leaves(c, results);
  });
  return out;
}

// Whether `list` runs the given body whole and at most once. Code before it may leave early, as a function
// it calls could panic, but none after it may throw or change the result: the program could run it again
// for that. Notes the rest of the list as the macro's own.
function runsOnce(list: Ref<Stmt[]>, to: Mut<Around>): boolean {
  const count = to.body.length;
  const shapes = list.map((s) => shapeOf({ of: "stmt", node: s }));
  let given = new Set<usize>();
  let first = list.length;
  for (let i: usize = 0; i + count <= list.length && first === list.length; i++)
    if (to.body.every((b, k) => shapes[i + (k as usize)] === b)) {
      first = i;
      for (let k: usize = 0; k < count; k++) given.add(i + k);
    }
  if (first === list.length) {
    for (let i: usize = 0; i < list.length; i++)
      if (heldArrow(list[i]!, to)) given.add(i);
    for (let i: usize = 0; i < list.length && first === list.length; i++)
      if (!given.has(i) && runsIn(list[i]!, to)) {
        first = i;
        given.add(i);
      }
  }
  if (first === list.length) return false;
  for (let i: usize = 0; i < list.length; i++) {
    if (given.has(i)) continue;
    const s: Ref<Stmt> = list[i]!;
    const n: AnyNode = { of: "stmt", node: s };
    if (i > first && leaves(n, to.results)) return false;
    to.own.statements.push(cloneStmt(s));
  }
  return true;
}

// Whether `s` is `const f = () => { ... }` with a body that runs the given one.
function heldArrow(s: Ref<Stmt>, to: Mut<Around>): boolean {
  if (s.kind !== "let" || s.keyword !== "const") return false;
  if (s.declarations.length !== 1) return false;
  const d: Ref<Declarator> = s.declarations[0]!;
  if (d.target.kind !== "ident" || d.init === undefined) return false;
  if (!arrowRuns(d.init!, to)) return false;
  to.locals.add(d.target.name);
  to.own.holding.push(d.target.name);
  return true;
}

function arrowRuns(e: Ref<Expr>, to: Mut<Around>): boolean {
  if (e.kind !== "arrow" || e.async !== to.async || to.generator) return false;
  if (e.params.length > 0 || e.typeParams.length > 0) return false;
  return Array.isArray(e.body) && runsOnce(e.body, to);
}

// Whether the statement `s` runs the given body once: a block or a `try` around it, or a call that does.
function runsIn(s: Ref<Stmt>, to: Mut<Around>): boolean {
  if (s.kind === "block") return runsOnce(s.body, to);
  if (s.kind === "expr") return callRuns(s.expr, false, to);
  if (s.kind === "return")
    return s.value !== undefined && callRuns(s.value!, true, to);
  if (s.kind === "let") {
    if (s.keyword !== "const" || s.declarations.length !== 1) return false;
    const d: Ref<Declarator> = s.declarations[0]!;
    if (d.target.kind !== "ident" || d.init === undefined) return false;
    if (!callRuns(d.init!, false, to)) return false;
    to.results.add(d.target.name);
    to.own.holding.push(d.target.name);
    return true;
  }
  if (s.kind !== "try" || !runsOnce(s.block, to)) return false;
  if (s.handler !== undefined) {
    // A pattern could run code of its own.
    if (s.param !== undefined && s.param!.kind !== "ident") return false;
    for (const x of s.handler!) to.own.statements.push(cloneStmt(x));
  }
  if (s.finalizer !== undefined) {
    if (leaves({ of: "stmts", node: s.finalizer! }, to.results)) return false;
    for (const x of s.finalizer!) to.own.statements.push(cloneStmt(x));
  }
  return true;
}

// Whether `e` is a call that runs the given body, handing on the parameters as they came. One of an
// async function is awaited, or returned, so what follows it runs after.
function callRuns(e: Ref<Expr>, returned: boolean, to: Mut<Around>): boolean {
  if (e.kind === "unary" && e.op === "await")
    return to.async && callRuns(e.operand, true, to);
  if (e.kind !== "call" || e.optional || e.typeArgs.length > 0) return false;
  if (to.generator || (to.async && !returned)) return false;
  if (e.callee.kind === "arrow")
    return e.args.length === 0 && arrowRuns(e.callee, to);
  if (e.callee.kind !== "ident") return false;
  if (to.locals.has(e.callee.name)) return e.args.length === 0;
  if (!to.calls.has(e.callee.name) || to.passed === undefined) return false;
  const args = e.args.map((a) =>
    a.kind === "ident"
      ? a.name
      : a.kind === "spread" && a.value.kind === "ident"
        ? `...${a.value.name}`
        : "",
  );
  return (
    args.length === to.passed!.length &&
    args.every((a, i) => a === to.passed![i as usize])
  );
}

// The decorators left on a declaration, each of which may change what it does.
function marksOf(decorators: Ref<Expr[]>): string {
  return decorators.map((d) => shapeOf({ of: "expr", node: d })).join("\n");
}

// A function's shape but for its name, its body and what it gives: how it is called.
function calledAs(f: Ref<Func>): string {
  let parts = [`${f.async} ${f.generator}`];
  for (const t of f.typeParams)
    parts.push(shapeOf({ of: "typeParam", node: t }));
  for (const p of f.params) parts.push(shapeOf({ of: "param", node: p }));
  return parts.join("\n");
}

// What a macro's package wrote of its own around the function `given`, when every function of `code`
// that runs any of its body runs all of it once, given what that one was called with; undefined when
// none does, or the one named as it was doesn't. `held` takes the names of those functions.
function aroundFunction(
  loaded: Ref<Loaded>,
  given: Ref<Func>,
  code: Ref<Stmt[]>,
  held: Mut<Set<string>>,
): Own | undefined {
  if (given.body === undefined || given.body!.length === 0) return undefined;
  let to = around(given.body!, given.params, given.async, given.generator);
  const shape = calledAs(given);
  let done = new Set<usize>();
  // Again for each function found, for those that call it.
  for (let more = true; more;) {
    more = false;
    for (let i: usize = 0; i < code.length; i++) {
      const f = bare(code[i]!);
      if (done.has(i) || f.kind !== "function" || f.body === undefined)
        continue;
      if (f.macro || calledAs(f) !== shape) continue;
      // The one named as it was keeps the decorators the program wrote, and another has none.
      const kept = f.name === given.name ? marksOf(given.decorators ?? []) : "";
      if (marksOf(f.decorators ?? []) !== kept) continue;
      const before = to.own.statements.length;
      if (runsOnce(f.body!, to)) {
        done.add(i);
        to.calls.add(f.name);
        more = true;
      } else while (to.own.statements.length > before) to.own.statements.pop();
    }
  }
  for (const x of to.calls) held.add(x);
  if (to.calls.size === 0) return undefined;
  let named = false;
  for (let i: usize = 0; i < code.length; i++) {
    if (done.has(i)) continue;
    if (topNames([cloneStmt(code[i]!)]).has(given.name)) named = true;
    to.own.statements.push(cloneStmt(code[i]!));
  }
  // Without that one, the decorators it had are gone.
  if (!to.calls.has(given.name) && marksOf(given.decorators ?? []) !== "")
    return undefined;
  return named || !calledOnce(loaded, to) ? undefined : to.own;
}

// Whether the macro's own code names nothing that runs the given body but where that was found.
function calledOnce(loaded: Ref<Loaded>, to: Ref<Around>): boolean {
  let own = noNames();
  ownNames(loaded, to.own, NOTHING, own);
  return ![...to.calls, ...to.locals].some(
    (x) => own.values.has(x) || own.shown.has(x),
  );
}

// What a macro's package wrote of its own around the class `given`, when that has the members it had, as they
// were but for code around a method's body; undefined when it is more changed than that.
function aroundClass(
  loaded: Ref<Loaded>,
  given: Ref<Extract<Stmt, { kind: "class" }>>,
  code: Ref<Stmt[]>,
): Own | undefined {
  let own: Own = { statements: [], holding: [] };
  let found = false;
  const header = classHeader(given);
  for (const x of code) {
    const c = bare(x);
    if (c.kind !== "class" || c.name !== given.name) {
      own.statements.push(cloneStmt(x));
      continue;
    }
    if (found || classHeader(c) !== header) return undefined;
    if (marksOf(c.decorators) !== marksOf(given.decorators)) return undefined;
    if (c.members.length !== given.members.length) return undefined;
    found = true;
    for (let i: usize = 0; i < c.members.length; i++)
      if (!sameMember(loaded, c.members[i]!, given.members[i]!, own))
        return undefined;
  }
  return found ? own : undefined;
}

function classHeader(c: Ref<Stmt>): string {
  if (c.kind !== "class") return "";
  const head: Stmt = { ...c, members: [], decorators: [], marks: undefined };
  return shapeOf({ of: "stmt", node: head });
}

// Whether the member `m` is `was`, or runs its body once with code around it, noted in `own`.
function sameMember(
  loaded: Ref<Loaded>,
  m: Ref<ClassMember>,
  was: Ref<ClassMember>,
  own: Mut<Own>,
): boolean {
  if (
    shapeOf({ of: "classMember", node: m }) ===
    shapeOf({ of: "classMember", node: was })
  )
    return true;
  if (marksOf(m.decorators) !== marksOf(was.decorators)) return false;
  const body = memberBody(m);
  const wrote = memberBody(was);
  if (body === undefined || wrote === undefined || wrote.length === 0)
    return false;
  const head = memberHead(m);
  if (head === undefined || head !== memberHead(was)) return false;
  const none: Param[] = [];
  let to = around(
    wrote,
    none,
    was.modifiers.includes("async"),
    was.kind === "method" && was.generator,
  );
  if (!runsOnce(body, to) || !calledOnce(loaded, to)) return false;
  let names = noNames();
  ownNames(loaded, to.own, NOTHING, names);
  if (names.self) return false;
  for (const x of to.own.statements) own.statements.push(cloneStmt(x));
  for (const x of to.own.holding) own.holding.push(x);
  return true;
}

function memberBody(m: Ref<ClassMember>): Ref<Stmt[]> | undefined {
  if (m.kind === "method" && m.body !== undefined) return m.body!;
  if (m.kind === "constructor" && m.body !== undefined) return m.body!;
  return undefined;
}

// The shape of a method or constructor but for its body and decorators.
function memberHead(m: Ref<ClassMember>): string | undefined {
  let head: ClassMember | undefined = undefined;
  if (m.kind === "method") head = { ...m, body: [], decorators: [] };
  if (m.kind === "constructor") head = { ...m, body: [], decorators: [] };
  return head === undefined
    ? undefined
    : shapeOf({ of: "classMember", node: head });
}

// What some code names: `all` its names, those it `bound`, and those it reads as values, `shown` when
// it only makes a copy of what they hold; `self` says it used `this`.
type Names = {
  all: Set<string>;
  bound: Set<string>;
  values: Set<string>;
  shown: Set<string>;
  self: boolean;
};

function noNames(): Names {
  return {
    all: new Set(),
    bound: new Set(),
    values: new Set(),
    shown: new Set(),
    self: false,
  };
}

// Whether the function a quote pinned the name `callee` to takes its argument `at` as a primitive.
function takesCopy(loaded: Ref<Loaded>, callee: Ref<Expr>, at: usize): boolean {
  if (callee.kind !== "ident") return false;
  const pin = pinnedTo(callee.name);
  if (pin === undefined || pin.m >= loaded.modules.length) return false;
  const name = pin.name;
  const named = loaded.modules[pin.m]!.statements.filter((s) =>
    namesBound(bare(s)).includes(name),
  );
  if (named.length !== 1) return false;
  const f = bare(named[0]!);
  if (f.kind !== "function" || at >= f.params.length) return false;
  const p: Ref<Param> = f.params[at]!;
  return !p.rest && primitive(p.type);
}

// Adds what `n` names to `to`, but for the calls whose shapes are in `skip`. `copied` says what is at
// `n` is only copied.
function namesIn(
  loaded: Ref<Loaded>,
  n: AnyNode,
  skip: Ref<Set<string>>,
  copied: boolean,
  to: Mut<Names>,
): void {
  if (letOff(n, skip)) return;
  const name = namedOf(n);
  if (name !== undefined) to.all.add(headOf(name));
  let bound: string[] = [];
  const generic = typeParamsOf(n);
  if (generic !== undefined) for (const p of generic) bound.push(p.name);
  if (n.of === "stmt") {
    for (const x of namesBound(n.node)) bound.push(x);
    if (n.node.kind === "import")
      for (const x of topNames([cloneStmt(n.node)])) bound.push(x);
  }
  for (const x of bound) {
    to.all.add(x);
    to.bound.add(x);
  }
  if (n.of === "pattern" && n.node.kind === "ident") to.bound.add(n.node.name);
  if (n.of === "objectProp" && n.node.kind === "shorthand") {
    to.all.add(n.node.name);
    to.values.add(n.node.name);
  }
  if (n.of === "expr") {
    const e = n.node;
    if (e.kind === "ident") {
      if (copied) to.shown.add(e.name);
      else to.values.add(e.name);
    } else if (e.kind === "this" || e.kind === "super") to.self = true;
    else if (e.kind === "function" || e.kind === "class")
      if (e.name !== undefined) to.bound.add(e.name!);
  }
  const copies =
    n.of === "expr" &&
    (n.node.kind === "template" ||
      (n.node.kind === "binary" && n.node.op !== "??") ||
      (n.node.kind === "member" && n.node.name === "length") ||
      prints(n.node));
  if (n.of === "expr" && n.node.kind === "call" && !copies) {
    const e = n.node;
    namesIn(loaded, { of: "expr", node: e.callee }, skip, false, to);
    for (const t of e.typeArgs)
      namesIn(loaded, { of: "typeNode", node: t }, skip, false, to);
    for (let i: usize = 0; i < e.args.length; i++) {
      const given: AnyNode = { of: "expr", node: e.args[i]! };
      namesIn(loaded, given, skip, takesCopy(loaded, e.callee, i), to);
    }
    return;
  }
  forEachChild(n, (c) => namesIn(loaded, c, skip, copies, to));
}

// Adds what the code `own` names to `to`, as `namesIn` does.
function ownNames(
  loaded: Ref<Loaded>,
  own: Ref<Own>,
  skip: Ref<Set<string>>,
  to: Mut<Names>,
): void {
  for (const s of own.statements)
    namesIn(loaded, { of: "stmt", node: s }, skip, false, to);
  for (const x of own.holding) to.bound.add(x);
}

// All a macro gave.
function wholeCode(w: Ref<MacroCode>): Own {
  const statements = w.code.map((s) => cloneStmt(s));
  return { statements, holding: [] };
}

// Whether a call only writes out what it is given.
function prints(e: Ref<Expr>): boolean {
  return (
    e.kind === "call" &&
    e.callee.kind === "member" &&
    e.callee.object.kind === "ident" &&
    e.callee.object.name === "console"
  );
}

const GLOBALS = new Set<string>([
  "Array",
  "BigInt",
  "Boolean",
  "Date",
  "Error",
  "Intl",
  "JSON",
  "Math",
  "Number",
  "Object",
  "Promise",
  "Reflect",
  "RegExp",
  "String",
  "Symbol",
  "clearInterval",
  "clearTimeout",
  "console",
  "isFinite",
  "isNaN",
  "parseFloat",
  "parseInt",
  "queueMicrotask",
  "setImmediate",
  "setInterval",
  "setTimeout",
  "structuredClone",
]);

// Whether every file has `name` without declaring or importing it.
function globalName(name: string): boolean {
  return (
    GLOBALS.has(name) ||
    PRELUDE_NEEDS.has(name) ||
    MEMBERS.has(name) ||
    NEEDS.has(name)
  );
}

// Whether `t` is written as a type whose values hold nothing that can be changed through a copy.
function primitive(t: Ref<TypeNode | undefined>): boolean {
  return t !== undefined && t.kind === "ref" && PRIMITIVES.has(t.name);
}

// The parameters of the code given, primitives that code around it may read a copy of.
function plainParams(params: Ref<Param[]>, into: Mut<Set<string>>): void {
  for (const p of params)
    if (p.pattern.kind === "ident" && !p.optional && primitive(p.type))
      into.add(p.pattern.name);
}

// What of a macro's code is its package's own: all of `w.code` but what it was given, when that runs as
// the program wrote it, under its own conditions, in its order and with its values. `skip` holds the
// calls among its arguments, which it may make where it likes. Both are given up when the macro's own
// code could change what they do: it binds a name they read, or names a value of the program's. `why` is
// the key of the note saying what the macro did to have them given up.
function ownCode(
  loaded: Ref<Loaded>,
  r: Ref<Reaching>,
  w: Ref<MacroCode>,
): { own: Own; skip: Set<string>; why: string } {
  let skip = new Set<string>();
  let handed = noNames();
  for (const a of w.args)
    if (a.kind === "call") {
      skip.add(shapeOf({ of: "expr", node: a }));
      namesIn(loaded, { of: "expr", node: a }, NOTHING, false, handed);
    }
  let given = noNames();
  for (const s of w.given)
    namesIn(loaded, { of: "stmt", node: s }, NOTHING, false, given);
  const all = wholeCode(w);
  let why = "capabilities.macroRuns";
  if (w.given.length > 0) {
    const d = bare(w.given[0]!);
    let held = new Set<string>();
    let plain = new Set<string>();
    let kept: Own | undefined = undefined;
    if (d.kind === "function") {
      kept = aroundFunction(loaded, d, w.code, held);
      plainParams(d.params, plain);
    } else if (d.kind === "class") {
      kept = aroundClass(loaded, d, w.code);
      why = "capabilities.macroClass";
    } else {
      const shape = shapeOf({ of: "stmt", node: d });
      const at = w.code.findIndex(
        (s) => shapeOf({ of: "stmt", node: bare(s) }) === shape,
      );
      if (at >= 0) {
        let rest = wholeCode(w);
        rest.statements = rest.statements.filter((_, i) => i !== at);
        kept = rest;
      }
    }
    if (kept !== undefined) {
      let own = noNames();
      ownNames(loaded, kept!, skip, own);
      const apart = ![...held].some(
        (x) => !namesBound(d).includes(x) && given.all.has(x),
      );
      if (
        apart &&
        namesApart(
          loaded,
          r,
          w,
          own,
          NOTHING,
          plain,
          given,
          (x) => given.all.has(x) || handed.all.has(x),
        )
      )
        return { own: kept!, skip, why };
      why = "capabilities.macroNames";
    }
  }
  let own = noNames();
  ownNames(loaded, all, skip, own);
  // The code given is in there too, and names what it likes but for what the arguments read.
  const may = new Set<string>([...given.all].filter((x) => !handed.all.has(x)));
  const apart = namesApart(loaded, r, w, own, may, may, given, (x) =>
    handed.all.has(x),
  );
  return { own: all, skip: apart ? skip : new Set<string>(), why };
}

// Whether a macro's own code, naming `own`, binds none of the names `reads` says the code let off reads,
// and names no value of the program's but those in `may` and copies of those in `plain`.
function namesApart(
  loaded: Ref<Loaded>,
  r: Ref<Reaching>,
  w: Ref<MacroCode>,
  own: Ref<Names>,
  may: Ref<Set<string>>,
  plain: Ref<Set<string>>,
  given: Ref<Names>,
  reads: (name: string) => boolean,
): boolean {
  if (own.bound.has("console")) return false;
  for (const x of own.bound) if (reads(x)) return false;
  const app = loaded.modules[w.at]!.pkg;
  const scope: Ref<Scope> = r.scopes[w.at]!;
  const theirs = (x: string): boolean => {
    if (own.bound.has(x)) return false;
    const pin = pinnedTo(x);
    if (pin !== undefined)
      return pin.m >= loaded.modules.length
        ? true
        : loaded.modules[pin.m]!.pkg === app && isFile(loaded.modules[pin.m]!);
    return (
      scope.top.has(x) ||
      scope.names.has(x) ||
      scope.imports.has(x) ||
      given.bound.has(x)
    );
  };
  for (const x of own.values) if (theirs(x) && !may.has(x)) return false;
  for (const x of own.shown) if (theirs(x) && !plain.has(x)) return false;
  return true;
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
    ownClasses: [],
  };
  let someLazy = false;
  let lazies: Set<string>[] = [];
  for (let i: usize = 0; i < loaded.modules.length; i++) {
    const m: Ref<Module> = loaded.modules[i]!;
    r.index.set(m.path.clone(), i);
    r.scopes.push(scopeOf(m));
    let names = new Set<string>();
    let classes = new Set<string>();
    if (isFile(m)) {
      for (const s of m.statements) {
        const top = topType(s);
        interfaceStatics({ of: "stmt", node: s }, m.statements, top, r.asked);
        if (m.pkg !== loaded.modules[0]!.pkg && !r.routers)
          r.routers = mayHoldRouter({ of: "stmt", node: s }, m.statements, top);
        const d = bare(s);
        if (
          d.kind === "class" &&
          d.name !== undefined &&
          isNonRouterSuper(d.extends)
        )
          classes.add(d.name!);
        if (d.kind !== "let") continue;
        for (const x of d.declarations)
          if (
            x.init !== undefined &&
            lazyInit(m.statements, x.init!) !== undefined
          )
            for (const b of bindings(x.target)) names.add(b);
      }
    }
    r.ownClasses.push(classes);
    if (names.size > 0) someLazy = true;
    lazies.push(names);
  }
  const packages: Ref<Package[] | undefined> = loaded.fish;
  if (packages !== undefined && packages.length > 1)
    for (const name of preludeNames())
      if (preludeNeeds(name) === undefined) r.unlisted.add(name);
  let queue: Slot[] = [];
  let hits: Hit[] = [];
  const app = filesOf(loaded, 0);
  for (let i: usize = 0; i < loaded.modules.length; i++) {
    const m: Ref<Module> = loaded.modules[i]!;
    if (!isFile(m)) continue;
    if (!app.has(i))
      typeStatics(
        { of: "stmts", node: m.statements },
        loaded,
        r,
        i,
        false,
        NOTHING,
        hits,
      );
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

// The places in `loaded.modules` of the files of the package the module at `of` is in.
function filesOf(loaded: Ref<Loaded>, of: usize): Set<usize> {
  let out = new Set<usize>();
  for (let i: usize = 0; i < loaded.modules.length; i++)
    if (loaded.modules[i]!.pkg === loaded.modules[of]!.pkg)
      if (isFile(loaded.modules[i]!)) out.add(i);
  return out;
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
        NOTHING,
      );
  }
}

// What the code `own` of a macro uses, and what that code reaches.
function walkMade(
  loaded: Ref<Loaded>,
  r: Ref<Reaching>,
  w: Ref<MacroCode>,
  own: Ref<Own>,
  skip: Ref<Set<string>>,
): Hit[] {
  let queue: Slot[] = [];
  let made: Hit[] = [];
  let seen = new Set<string>();
  const names: Ref<Map<string, usize[]>> = r.scopes[w.at]!.names;
  let given = new Set<string>();
  for (const s of w.given) for (const x of namesBound(bare(s))) given.add(x);
  let hides = false;
  for (const s of w.code)
    for (const x of topNames([cloneStmt(s)])) {
      if ((globalName(x) || r.unlisted.has(x)) && !given.has(x)) hides = true;
      // Walked here, as the macro left it.
      const at = names.get(x);
      if (at !== undefined) for (const i of at) seen.add(`${w.at}:${i}`);
    }
  const walked = (n: AnyNode) => {
    walkReach(n.clone(), loaded, r, w.at, skip, NOTHING, queue, made, NOTHING);
    typeStatics(n, loaded, r, w.at, true, NOTHING, made);
  };
  // Each apart, since they may stand in different functions.
  for (const s of own.statements) walked({ of: "stmt", node: s });
  // A name every file has now means the macro's in all of this one.
  if (hides) whole(loaded, w.at, queue);
  drain(loaded, r, queue, seen, made);
  return made;
}

// Charges calls in `n`, in the module at `m`, of a static method that an interface asks for, on a type
// parameter or something no file declares, with what any class of std's having that method needs. The
// checker holds each such call of a dependency's to the class it runs, finding the package by the call's
// place, so this is for calls whose place, which a macro may choose, isn't in the package that holds
// them, and for `all` in code a macro wrote. `generic` holds the type parameters in scope.
function typeStatics(
  n: AnyNode,
  loaded: Ref<Loaded>,
  r: Ref<Reaching>,
  m: usize,
  all: boolean,
  generic: Ref<Set<string>>,
  hits: Mut<Hit[]>,
): void {
  if (r.asked.size === 0) return;
  const params = typeParamsOf(n);
  let inner = new Set<string>();
  if (params !== undefined)
    inner = joined(
      generic,
      params.map((p) => p.name),
    );
  const scope: Ref<Set<string>> = params !== undefined ? inner : generic;
  if (n.of === "expr" && n.node.kind === "call") {
    const e = n.node;
    const callee: Ref<Expr> = e.callee;
    if (
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      (scope.has(callee.object.name) ||
        !r.scopes[m]!.top.has(callee.object.name)) &&
      (r.asked.has(callee.name) || r.asked.has(ANY)) &&
      (all || !placedIn(loaded, m, e.start))
    )
      hit(
        hits,
        m,
        staticNeeds(callee.name),
        e.start,
        e.end,
        "Name",
        callee.name,
      );
  }
  forEachChild(n, (c) => typeStatics(c, loaded, r, m, all, scope, hits));
}

// Whether the offset `at` is in a file of the package the module at `m` is in.
function placedIn(loaded: Ref<Loaded>, m: usize, at: usize): boolean {
  const file = placeOf(loaded.sources, at) / (FILE_SPAN as usize);
  return (
    file < loaded.modules.length &&
    isFile(loaded.modules[file]!) &&
    loaded.modules[file]!.pkg === loaded.modules[m]!.pkg
  );
}

// What the classes of std's with a static method `name` need.
function staticNeeds(name: string): Capability[] {
  const has = (src: string) =>
    ["", "async "].some(
      (a) =>
        src.includes(`static ${a}${name}(`) ||
        src.includes(`static ${a}${name}<`),
    );
  let all: Capability[] = [];
  if (has(STD.src)) all.push("net");
  for (const module of Object.keys(STD_MODULES))
    if (has(STD_MODULES[module] ?? ""))
      for (const c of moduleNeeds(module, "*") ?? [])
        if (!all.includes(c)) all.push(c);
  return all;
}

// What a dependency's macro wrote into another package's file, and what that code reaches there, is
// the dependency's use, found at the macro, since the places it gives its code are its own to choose.
function macroHits(
  loaded: Ref<Loaded>,
  r: Ref<Reaching>,
  w: Ref<MacroCode>,
  hits: Mut<Hit[]>,
): void {
  let made = walkMade(loaded, r, w, wholeCode(w), NOTHING);
  if (made.length === 0) return;
  const { own, skip, why } = ownCode(loaded, r, w);
  made = walkMade(loaded, r, w, own, skip);
  if (made.length === 0) return;
  // What the program's own code does here, which the note explains being charged for.
  const statements = w.given.map((s) => cloneStmt(s));
  const theirs = walkMade(loaded, r, w, { statements, holding: [] }, NOTHING);
  const app = loaded.modules[w.at]!.pkg;
  for (const h of made) {
    const pkg = loaded.modules[h.m]!.pkg;
    if (pkg !== app) hits.push({ ...h });
    if (pkg !== loaded.modules[w.by]!.pkg)
      hits.push({
        ...h,
        m: w.by,
        start: w.start,
        end: w.end,
        note: theirs.some((x) => x.need === h.need)
          ? noteOf(w, why, h.need)
          : undefined,
      });
  }
}

// The note at what the macro of `w` was given saying why the macro answers for what that does.
function noteOf(
  w: Ref<MacroCode>,
  why: string,
  need: Capability | undefined,
): Note | undefined {
  if (w.given.length === 0 || need === undefined) return undefined;
  const d = bare(w.given[0]!);
  const names = namesBound(d);
  if (names.length === 0) return undefined;
  return noted(why, [w.name, names[0]!, need!], d.start, d.end);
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
  let e = catalogued(
    "E0910",
    `capabilities.${kind}${u.how}${u.through !== undefined ? "Through" : ""}`,
    args,
    u.start,
    u.end,
  );
  if (u.note !== undefined) e.notes.push(copyNote(u.note!));
  return e;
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
  let e = catalogued(
    "E0910",
    u.through !== undefined
      ? "capabilities.unlistedThrough"
      : "capabilities.unlisted",
    args,
    u.start,
    u.end,
  );
  if (u.note !== undefined) e.notes.push(copyNote(u.note!));
  return e;
}

// The site of `u`, as `file:line, by <what>`, in the file its place is in: a use through a re-export
// is where the name is used, which may be another file than the one it is counted for.
function siteOf(loaded: Ref<Loaded>, u: Ref<Use>): string {
  const at = placeOf(loaded.sources, u.start);
  const m = loaded.modules.find(
    (x) => x.base <= at && at <= x.base + (x.src.length as usize),
  );
  if (m === undefined) return described(u);
  const line = m.src.slice(0, (at - m.base) as i64).split("\n").length;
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
  const hits = reachedHits(loaded);
  refuseUnknown(loaded, hits);
  refuseUses(packages, ownUses(loaded, usesByModule(loaded, hits)));
}

// Whether `n` holds an expression placed in one of the files `app` holds.
function strays(
  n: AnyNode,
  app: Ref<Set<usize>>,
  sources: Ref<Source[]>,
): boolean {
  if (
    n.of === "expr" &&
    app.has(placeOf(sources, n.node.start) / (FILE_SPAN as usize))
  )
    return true;
  let found = false;
  forEachChild(n, (c) => {
    if (!found) found = strays(c, app, sources);
  });
  return found;
}

// What the checker holds a dependency's code to: a type's static method is named by an interface, so
// only the checker knows which class it is. Undefined for a program without dependencies.
export function packagesOf(loaded: Ref<Loaded>): Packages | undefined {
  const packages: Ref<Package[] | undefined> = loaded.fish;
  if (packages === undefined || packages.length < 2) return undefined;
  const app = filesOf(loaded, 0);
  let placed = loaded.written === undefined;
  let asking = false;
  for (let i: usize = 0; i < loaded.modules.length; i++) {
    const m: Ref<Module> = loaded.modules[i]!;
    if (app.has(i) || !isFile(m)) continue;
    if (m.src.includes("static")) asking = true;
    if (
      placed &&
      strays({ of: "stmts", node: m.statements }, app, loaded.sources)
    )
      placed = false;
  }
  const root = packages[0]!.dir;
  let barred = new Map<string, CompileError>();
  if (asking) {
    bar(packages, "", STD.src, barred);
    for (const module of Object.keys(STD_MODULES))
      bar(packages, module, STD_MODULES[module] ?? "", barred);
  }
  return { root, placed, barred };
}

// Adds to `barred` the refusal of each package using each class of std's `module`, "" for those every
// file has, that needs what the package may not use.
function bar(
  packages: Ref<Package[]>,
  module: string,
  src: string,
  barred: Mut<Map<string, CompileError>>,
): void {
  for (const m of src.matchAll(
    /^(?:export )?(?:abstract )?class +([A-Za-z_$][\w$]*)/gm,
  )) {
    const name = m[1];
    const needs =
      module === ""
        ? preludeNeeds(name)
        : (moduleNeeds(module, name) ?? moduleNeeds(module, "*"));
    if (needs === undefined || needs.length === 0) continue;
    for (let i: usize = 1; i < packages.length; i++) {
      const dir = packages[i]!.dir;
      let uses: Uses = new Map();
      for (const capability of needs)
        uses.set(capability, {
          capability,
          start: 0,
          end: 0,
          how: "Name",
          name,
        });
      let own = new Map<string, Uses>();
      own.set(dir, uses);
      try {
        refuseUses(packages, own);
      } catch (e) {
        barred.set(barredKey(dir, module, name), e);
      }
    }
  }
}

// Refuses what the packages use of their own code, `own`, by directory, and through their dependencies.
/** @throws {CompileError} */
function refuseUses(
  packages: Ref<Package[]>,
  own: Ref<Map<string, Uses>>,
): void {
  const root: Ref<Package> = packages[0]!;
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
