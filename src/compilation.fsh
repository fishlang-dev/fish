import { target } from "std:build";
import type { EarlyRead } from "./awaits.fsh";
import type { Reads } from "./reads.fsh";
import { spawnSync } from "std:child_process";
import { readFileSync } from "std:fs";
import {
  Arenas,
  type BodyId,
  type InstanceId,
  type LocalId,
  type DynNarrower,
  type DynSet,
  type DynTable,
  type DynTest,
  type Marks,
} from "./arenas.fsh";
import {
  catalogued,
  copyMade,
  copyNames,
  type BorrowEvent,
  type CompileError,
  type Names,
} from "./diag.fsh";
import { Generated, Rewrites, NodeMap, NodeSet, type Ids } from "./nodes.fsh";
import { NameInterner } from "./interner.fsh";
import type {
  ClassMember,
  ClassNode,
  Declarator,
  Expr,
  Func as Declared,
  Interface,
  JsName,
  ObjectProp,
  Param,
  Span,
  Stmt,
  TypeAlias,
  TypeNode,
  TypeParam,
} from "./parser.fsh";
import type { RegexTables } from "./regex.fsh";
import {
  copyRuntimeUnitOverrides,
  type RuntimeUnitOverride,
} from "./runtime_units.fsh";
import type { IsolationConfig } from "./isolation.fsh";
import type { StdCheckImage } from "./std_image.fsh";
import type { RustName, RustTables } from "./rust.fsh";
import type { Suppression } from "./suppress.fsh";
import {
  FILE_SPAN,
  writtenAt,
  type Locking,
  type SourceFile,
} from "./program.fsh";
import type { TopKeys } from "./keys.fsh";
import {
  TypeMap,
  Typing,
  type ClassType,
  type DynType,
  type FunctionType,
  type LiteralType,
  type Type,
  type ObjectType,
  type VariantType,
  type MapType,
  type RustClass,
} from "./typing.fsh";

// The stack src/target.fsh links a WebAssembly module with, and the one src/runtime/start.c starts a
// worker thread with.
export const WASM_STACK: usize = 8 << 20;
export const WORKER_STACK: usize = 64 << 20;
// How much of its stack comptime may take on each. A worker keeps the rest for the compiler that
// started the run and for what it calls between two steps, as a function's check. On WebAssembly,
// the browser worker catches engine call-stack exhaustion cleanly, so comptime can use more of the
// module's 8 MiB linear stack while checker recursion stays under the smaller 2 MiB budget.
export const WASM_NESTING: usize = (WASM_STACK / 4) * 3;
export const WORKER_NESTING: usize = (WORKER_STACK / 16) * 13;

// Where this thread's stack ends for now, near enough, as an address; it grows downwards.
export function stackEnd(): usize {
  const here: u8 = 0;
  return unsafe { ptrOf(here) as usize };
}

// The address a run starting now may not grow the stack past, when it may take `most` bytes of it.
export function stackFloorFor(most: usize): usize {
  const end = stackEnd();
  return end > most ? end - most : 0;
}

// Default stack floor for checker recursion on the current host target: stays under the ~2.2 MiB
// Wasm host stack limit on wasi and uses WORKER_NESTING on native worker threads.
export function defaultCheckFloor(): usize {
  return stackFloorFor(target.os === "wasi" ? WASM_STACK / 4 : WORKER_NESTING);
}

// Fails cleanly with a CompileError before the compiler's own stack overflows on wasm or worker threads.
export function checkStack(
  floor: usize | undefined,
  start: usize,
  end: usize,
): void throws CompileError {
  if (floor !== undefined && stackEnd() < floor)
    throw catalogued("E0801", "checker.stack", [], start, end);
}

// A public static member of an exported class or a base of one: `signature` for one of an overloaded
// method's, whose own is `overloaded`.
export type ExportedStatic = {
  owner: ClassType;
  name: string;
  of: "const" | "function" | "get" | "set";
  id: InstanceId;
  signature: boolean;
  overloaded: boolean;
};
// A name a js module exports: the program-wide name of the declaration it reaches, when one is
// found, and where the export is written. One in a namespace is written `N::f`.
export type ModuleExport = {
  name: string;
  unique: string | undefined;
  typeOnly: boolean;
  at: Span;
};
// What an exported name gives JavaScript. A function's `signatures` are its overloads'.
export type ModuleValue =
  | {
      kind: "function";
      name: string;
      id: InstanceId;
      signatures: InstanceId[];
    }
  | { kind: "const"; name: string; id: InstanceId }
  | { kind: "class"; name: string; type: ClassType }
  | { kind: "enum"; name: string; members: [string, Type][] }
  | { kind: "type"; name: string; type: Type };

// The warning for an export the js target refuses with `e`, which the module is written without.
export function leftOutOf(name: string, e: Ref<CompileError>): CompileError {
  return catalogued(
    "W0024",
    "jsgen.leftOut",
    [name.replaceAll("::", "."), e.message],
    e.start,
    e.end,
  );
}

// One compilation of a program. Its front end, which keeps no state of its own, is handed the
// counter node ids come from, the names its messages show as written, and the tables regexes are
// compiled with; every check of the program shares its types, interned in `typing`, its instances,
// bodies, locals and classes, kept in `arenas`, and `counts`.
// Whatever starts a compilation makes one, so nothing one program makes reaches another; what
// outlives it, the caches of a CLI run or a language server, is its `session`.
// `upcasts` are the spans of the `equals` methods `@derive(Eq)` wrote over a base class. Their
// `super.equals(other)` lends `other` to the base's `equals`, which reads the embedded base a
// reference to the class points at, though Fish code can't upcast it itself. A span outlives the
// copies macros make.
// `files` are the program's files once loaded, by the offset each starts at, for naming where a
// declaration is, each marked when it is one of std's modules. `rust` holds the Rust names its
// `rust:` modules declare.
// `enumInits` are the computed enum initializers being evaluated, innermost last, as the span and
// member name an error about one points at.
// `fileNames`: for the program `flatten` linked, each file's top-level names by its base offset:
// the name each declaration it reaches takes in the program, to the name the file writes for it.
// Checking that program reads them; checking macros, linked from copies, doesn't.
// `generated`: the nodes a macro made, which no warning points into, and where each macro was applied.
// `rewrites`: the nodes lowering replaced, by id, until each body's rebuild puts them in place.
// `looked`: every source file loading read or looked for, as an absolute path, missing ones included.
// `published`: the program-wide names of the functions a Fish package's lib exports to other
// packages, whose signatures stay as written.
// `editionWarnings`: what was found before checking, to report with the check's warnings: what
// lowering files in the reference-counted edition warned about, the locale files std:i18n is made
// from, and what the project's lints found.
// `syntax`: when present, a file's syntax errors are kept here as it loads, and the statements
// around them loaded, so an editor's check reports them with what checking the rest finds.
// `importWarnings`: the imports linking found unused.
// `reads`: the files the entry's package lets comptime read.
// `readsAt`: the reads of the package holding each of the program's files, by the file's base, in
// order, which comptime reads by.
// `sql`: the schema file the entry's package names under `[sql] schema`, as written and where it
// is, with its text when it could be read. `css`: the stylesheet it names under `[jsx] stylesheet`,
// the same way. `topology`: the topology file saying which services are linked into the binary
// and which are reached over HTTP.
// `tests`: the program is compiled with its tests, so its test files may import dev-dependencies.
// `moduleExports`: in a js build, every name the entry file exports, through its re-exports.
export type SqlSchemaFile = { written: string; path: string; text?: string };
// A `@version(n)` or `@version(n, migrateFn)` decorator parsed on a type, interface, or class.
export type VersionSpec = {
  version: i64;
  migrate?: string;
  from?: string;
  start: usize;
  end: usize;
  migrateStart?: usize;
  migrateEnd?: usize;
  fromStart?: usize;
  fromEnd?: usize;
};

// One verified step in a versioned type's migration chain: reads `type` (version `version`)
// and upgrades it to version `version + 1` by calling `migrate`.
export type VersionStep = {
  version: i64;
  type: Type;
  migrate?: InstanceId;
  migrateTakesRef?: boolean;
};

// The compile-time-verified version metadata for a versioned stored type (object or class).
export type VersionInfo = {
  version: i64;
  name: string;
  steps: VersionStep[];
};

export type Compilation = {
  session: Session;
  ids: Ids;
  rewrites: Rewrites;
  names: Names;
  interner: NameInterner;
  regex: RegexTables;
  typing: Typing;
  arenas: Arenas;
  counts: Counts;
  upcasts: Set<string>;
  files: SourceFile[];
  rust: RustTables;
  enumInits: [usize, usize, string][];
  versionSpecs: Map<usize, VersionSpec>;
  strictJsonTypes: Set<usize>;
  fileNames?: Map<usize, Map<string, string>>;
  generated: Generated;
  looked: string[];
  published?: Set<string>;
  initOrder?: string[];
  editionWarnings?: CompileError[];
  syntax?: CompileError[];
  importWarnings?: CompileError[];
  moduleExports?: ModuleExport[];
  reads?: Reads;
  readsAt?: ReadsAt;
  sql?: SqlSchemaFile;
  css?: SqlSchemaFile;
  topology?: SqlSchemaFile;
  tests?: boolean;
  packages?: Packages;
};
// For a program with dependencies: its own package's directory, and whether the place of code tells
// which package wrote it. `barred` holds the refusal of a package using a class of std's that needs
// what the package may not use, by `barredKey`.
export type Packages = {
  root: string;
  placed: boolean;
  barred: Map<string, CompileError>;
};

export function barredKey(dir: string, module: string, name: string): string {
  return `${dir}\0${module}\0${name}`;
}

export type ReadsAt = { base: usize; reads?: Reads }[];

// What a compilation numbers as it goes, from 0, so the same program is numbered the same way
// whatever was compiled before it: its enums, which tells enums of one name apart, macro
// expansions, and the constants macros give values. `checks` counts the instances checked, which a kept check repeats for few.
export type Counts = {
  enums: usize;
  expansions: usize;
  constants: usize;
  checks: usize;
};

// What lasts as long as whoever compiles: a CLI run, a language server, a test. Its options, and
// the caches that spare later compilations the work earlier ones did. The caches only building
// objects reads are on `mathlib.fsh`'s `BuildSession`, out of the checker's reach.
// `locking`: whether the lockfile may be rewritten, and which dependencies `fishc update` moves.
// `engineHook`: whether programs may import `std:engine` and use std's own `__` names, which only
// the compiler's own tests and `fishc dev`'s host do.
// `std`: by section of std, how many times it was parsed (`times`) and, from its second parse on,
// its statements (`kept`), each compilation taking a fresh copy; and how many times any section
// was parsed rather than copied (`parses`); `last` numbers the nodes of every parse of std.
// `timings`: each build stage's time, kept only when `--timings` asks.
// `failed`: when present, codegen goes on past a function it fails on, declaring it in place of
// its code and adding `symbol: message` here, so one build lists every failure.
// `checkCache`: false where a run must check rather than read a check from the cache directory.
// `borrows`: when present, the move checker adds each move and loan it makes here, for a run
// that shows them; no check reads it.
// `ownership`: when present, the checker records here where `fishc lint`'s ownership rules may
// apply; no check reads it.
// `comptimeSteps`, `comptimeDepth`: the limits `--comptime-steps` and `--comptime-depth` give comptime
// code in place of the interpreter's own.

export type Session = {
  locking: Locking;
  engineHook: boolean;
  std: {
    kept: Stmt[][];
    times: usize[];
    parses: usize;
    last: usize;
    eager?: boolean;
  };
  // Loaded and validated saved std check image, when present beside fishc or via FISH_STD_IMAGE.
  stdImage?: StdCheckImage;
  // True once this session has already attempted to auto-load a saved std check image.
  stdImageChecked?: boolean;
  regex?: RegexTables;
  timings?: Timings;
  failed?: string[];
  checkCache?: boolean;
  // False to disable reading/writing on-disk comptime cache entries; defaults to true unless
  // `--no-check-cache` disables caching.
  comptimeCache?: boolean;
  // Optional override for the on-disk comptime cache directory (defaults to `<cacheDir>/comptime`).
  comptimeCacheDir?: string;
  // Observability counters for on-disk comptime cache lookups in this session.
  comptimeCacheHits?: usize;
  comptimeCacheMisses?: usize;
  // A build that reads nothing of its check once the program is emitted, so the checker empties
  // the tables of instances that are never compiled as each one's check ends.
  plain?: boolean;
  // When true, check and compile only what entry roots (main, exports, startup, init, comptime)
  // reach rather than eagerly checking all declared functions and classes.
  reachableOnly?: boolean;
  borrows?: BorrowEvent[];
  ownership?: OwnershipLint;
  comptimeSteps?: i64;
  comptimeDepth?: i64;
  // Seed for shuffled-layout test mode (`--layout-seed`); undefined keeps canonical field order.
  layoutSeed?: u64;
  // Worker thread count for parallel move checking (`--move-workers <n>`); 1 forces sequential.
  moveWorkers?: usize;
  // Worker thread count for parallel body checking (`--check-workers <n>`); 1 forces sequential.
  checkWorkers?: usize;
  // Whether `--verify-contracts` was explicitly requested on the command line.
  verifyContracts?: boolean;
  // Per-unit runtime backend overrides (`--runtime-unit <unit>=<c|fish>`).
  runtimeUnits?: RuntimeUnitOverride[];
  // What `std:build` tells a program: the target, whether the build is a release one, and each
  // `--flag`; undefined is a dev build for the host with no flags.
  build?: BuildInfo;
  // Runs a package's build script for `build:`. The CLI's sessions set it to `runBuildScript`;
  // loading can't import that, since running a script loads and checks a program of its own.
  buildScripts?: BuildScripts;
  // Probes whether an npm package's TypeScript source passes Fish's checker natively.
  npmNativeProbe?: NpmNativeProbe;
  // Real paths of npm package directories whose `.ts` files compile as native Fish edition.
  nativeNpmRoots?: string[];
  // When set and enabled, enforces strict sandbox isolation across the compiled module graph.
  sandbox?: IsolationConfig;
};

// Outcome of probing an npm package's TypeScript source entry for native Fish compilation.
export type NpmNativeProbeOutcome = {
  ok: boolean;
  error?: string;
};
export type NpmNativeProbe = (
  entryFile: string,
  packageDir: string,
) => NpmNativeProbeOutcome;

// What running a build script gave: the source it returned, or the error saying why it gave none,
// with every file loading it read or looked for either way, which a rebuild depends on.
export type BuildScriptRun = {
  text?: string;
  error?: CompileError;
  looked: string[];
};
// What a build script's own session takes from the build importing `build:`.
export type ScriptSettings = {
  locked: boolean;
  offline?: boolean;
  build?: BuildInfo;
  comptimeSteps?: i64;
  comptimeDepth?: i64;
  // Seed for shuffled-layout test mode (`--layout-seed`); undefined keeps canonical field order.
  layoutSeed?: u64;
  // Worker thread count for parallel move checking (`--move-workers <n>`); 1 forces sequential.
  moveWorkers?: usize;
  // Worker thread count for parallel body checking (`--check-workers <n>`); 1 forces sequential.
  checkWorkers?: usize;
  // Whether `--verify-contracts` was explicitly requested on the command line.
  verifyContracts?: boolean;
  // Per-unit runtime backend overrides (`--runtime-unit <unit>=<c|fish>`).
  runtimeUnits?: RuntimeUnitOverride[];
};
export type BuildScripts = (
  from: ScriptSettings,
  script: string,
  at: Span,
) => BuildScriptRun;

// The settings a build script run for `session` takes.
export function scriptSettings(session: Ref<Session>): ScriptSettings {
  const build =
    session.build === undefined
      ? undefined
      : buildFor(session.build, undefined, session.build!.release);
  return {
    locked: session.locking.locked,
    offline: session.locking.offline,
    build,
    comptimeSteps: session.comptimeSteps,
    comptimeDepth: session.comptimeDepth,
    layoutSeed: session.layoutSeed,
    moveWorkers: session.moveWorkers,
    checkWorkers: session.checkWorkers,
    verifyContracts: session.verifyContracts,
    runtimeUnits:
      session.runtimeUnits === undefined
        ? undefined
        : copyRuntimeUnitOverrides(session.runtimeUnits!),
  };
}

// Where ownership may cost without buying anything, by where each site starts: `clones`, a
// `.clone()` of a whole variable whose copy is moved or lent shared, and `loops`, one a `for...of`
// loops over, each with where its `.clone()` begins; `params`, a parameter's `Mut` type, by its end;
// `needed`, the sites some instance of their body needs as written; `changed`, the variables a
// body changes, or changes through.
export type CloneSite = { end: usize; cut: usize; name: string };
export type OwnershipLint = {
  clones: Map<usize, CloneSite>;
  loops: Map<usize, CloneSite>;
  params: Map<usize, usize>;
  needed: Set<usize>;
  changed: Set<LocalId>;
};

// A `--flag name` or `--flag name=value` given to a build.
export type BuildFlag = { name: string; value: string | null };
// `triple` is the one `--target` gave, or empty for the host. `dev` is `fishc dev`'s build of a
// program's handlers, whose serve answers through the host that loads them. `overflowChecks` keeps
// a release build's arithmetic overflow panics, as `--overflow-checks` asks, and false drops a dev
// build's, as a profile's `overflow-checks = false` asks. `fuzzRoutes` is
// `fishc fuzz routes`'s build, whose serve fuzzes its handler in place of listening, and `proxy`
// `fishc proxy`'s, whose routers forward what no route takes.
export type BuildInfo = {
  triple: string;
  release: boolean;
  flags: BuildFlag[];
  dev?: boolean;
  overflowChecks?: boolean;
  fuzzRoutes?: boolean;
  proxy?: boolean;
};

// The build `given` describes, made a release one or not, and for `triple` when one is given.
export function buildFor(
  given: Ref<BuildInfo | undefined>,
  triple: string | undefined,
  release: boolean,
  dev?: boolean,
): BuildInfo {
  let flags: BuildFlag[] = [];
  if (given !== undefined)
    for (const f of given.flags) flags.push({ name: f.name, value: f.value });
  const handlers = dev ?? (given !== undefined && given.dev === true);
  const checks = given !== undefined ? given.overflowChecks : undefined;
  const fuzzing = given !== undefined && given.fuzzRoutes === true;
  const proxying = given !== undefined && given.proxy === true;
  return {
    triple: triple ?? (given !== undefined ? given.triple : ""),
    release,
    flags,
    dev: handlers,
    overflowChecks: checks,
    fuzzRoutes: fuzzing,
    proxy: proxying,
  };
}

export function newSession(): Session {
  return {
    locking: { locked: false },
    engineHook: false,
    std: { kept: [], times: [], parses: 0, last: 0 },
  };
}

function copyRegexTables(given: Ref<RegexTables | undefined>): RegexTables {
  let properties = new Map<string, [u32, u32][]>();
  let folds = new Map<string, u32[][]>();
  if (given !== undefined) {
    for (const [k, v] of given.properties)
      properties.set(
        k,
        v.map(([a, b]): [u32, u32] => [a, b]),
      );
    for (const [k, v] of given.folds)
      folds.set(
        k,
        v.map((m) => [...m]),
      );
  }
  return { properties, folds };
}

export function newCompilation(session: Session): Compilation {
  const regex = copyRegexTables(session.regex);
  let typing = new Typing();
  typing.layoutSeed = session.layoutSeed;
  return {
    session,
    ids: { last: 0 },
    rewrites: new Rewrites(),
    names: { local: new Set(), madeUp: new Map() },
    interner: new NameInterner(),
    regex,
    typing,
    arenas: new Arenas(),
    counts: { enums: 0, expansions: 0, constants: 0, checks: 0 },
    upcasts: new Set(),
    files: [],
    rust: {
      names: new NodeMap<Declared | ClassMember, RustName>(),
      classNodes: new NodeMap<ClassNode, RustClass>(),
    },
    enumInits: [],
    versionSpecs: new Map<usize, VersionSpec>(),
    strictJsonTypes: new Set<usize>(),
    generated: new Generated(),
    looked: [],
  };
}

// A compilation to check one round's macros with, so the check doesn't use up the compilation
// expanding them: what linking gave the program, its counters, names and files, with types,
// arenas and rewrites of its own. Its session holds no std tree, since linking added std already.
export function macroCompilation(c: Ref<Compilation>): Compilation {
  let copied = new Set<string>();
  for (const u of c.upcasts) copied.add(u);
  let fileNames: Map<usize, Map<string, string>> | undefined = undefined;
  if (c.fileNames !== undefined) {
    let copied = new Map<usize, Map<string, string>>();
    for (const [base, names] of c.fileNames) {
      let copy = new Map<string, string>();
      for (const [k, v] of names) copy.set(k, v);
      copied.set(base, copy);
    }
    fileNames = copied;
  }
  let typing = new Typing();
  typing.layoutSeed = c.session.layoutSeed;
  typing.names = c.typing.names.clone();
  return {
    session: {
      locking: { locked: false },
      engineHook: c.session.engineHook,
      std: { kept: [], times: [], parses: 0, last: 0 },
      checkCache: c.session.checkCache,
      comptimeCache: c.session.comptimeCache,
      comptimeCacheDir: c.session.comptimeCacheDir,
      build:
        c.session.build === undefined
          ? undefined
          : buildFor(c.session.build, undefined, c.session.build!.release),
      comptimeSteps: c.session.comptimeSteps,
      comptimeDepth: c.session.comptimeDepth,
      layoutSeed: c.session.layoutSeed,
      moveWorkers: c.session.moveWorkers,
      checkWorkers: c.session.checkWorkers,
      verifyContracts: c.session.verifyContracts,
      runtimeUnits:
        c.session.runtimeUnits === undefined
          ? undefined
          : copyRuntimeUnitOverrides(c.session.runtimeUnits!),
    },
    ids: { last: c.ids.last },
    rewrites: new Rewrites(),
    names: copyNames(c.names),
    interner: c.interner.clone(),
    regex: copyRegexTables(c.regex),
    typing,
    arenas: new Arenas(),
    counts: {
      enums: c.counts.enums,
      expansions: c.counts.expansions,
      constants: c.counts.constants,
      checks: c.counts.checks,
    },
    upcasts: copied,
    files: c.files.map((f) => ({
      base: f.base,
      made: f.made !== undefined ? copyMade(f.made!) : undefined,
      file: f.file,
      path: f.path,
      src: f.src,
      std: f.std,
      pkg: f.pkg,
      unstable: f.unstable === undefined ? undefined : [...f.unstable!],
      edition: f.edition,
    })),
    rust: { names: c.rust.names.copy(), classNodes: c.rust.classNodes.copy() },
    enumInits: c.enumInits.map(([a, b, name]): [usize, usize, string] => [
      a,
      b,
      name,
    ]),
    versionSpecs: new Map<usize, VersionSpec>(),
    strictJsonTypes: new Set<usize>(),
    fileNames,
    initOrder: c.initOrder === undefined ? undefined : [...c.initOrder!],
    generated: c.generated.copy(),
    looked: [...c.looked],
    reads:
      c.reads === undefined
        ? undefined
        : { dir: c.reads!.dir, globs: [...c.reads!.globs] },
    readsAt:
      c.readsAt === undefined
        ? undefined
        : c.readsAt!.map((r): { base: usize; reads?: Reads } =>
            r.reads === undefined
              ? { base: r.base }
              : {
                  base: r.base,
                  reads: { dir: r.reads!.dir, globs: [...r.reads!.globs] },
                },
          ),
    sql:
      c.sql === undefined
        ? undefined
        : { written: c.sql!.written, path: c.sql!.path, text: c.sql!.text },
    css:
      c.css === undefined
        ? undefined
        : { written: c.css!.written, path: c.css!.path, text: c.css!.text },
    topology:
      c.topology === undefined
        ? undefined
        : {
            written: c.topology!.written,
            path: c.topology!.path,
            text: c.topology!.text,
          },
    tests: c.tests,
  };
}

// A call on one of std's routers that adds a route or, when `mount`, mounts the router `child`
// under `path`. `method` is in upper case, `ALL` for every method; `router` and `child` are the
// locals holding the routers; `body` and `response` are what a handler that says its types reads
// the request's body as and answers with. What a call doesn't write as a string, or holds in
// something other than a local, is left out. A `versioned` mount is an API version, `path` its name.
// A `channel` route is a typed WebSocket protocol: `body` is what the client sends, `response` what
// the server does, and `version` its version as written.
export type Route = {
  mount: boolean;
  method?: string;
  path?: string;
  router?: LocalId;
  child?: LocalId;
  body?: Type;
  response?: Type;
  handlerBody?: BodyId;
  handlerLocal?: LocalId;
  handlerId?: usize;
  handlerStart?: usize;
  handlerEnd?: usize;
  channel?: boolean;
  version?: string;
  versioned?: true;
};
// An OpenAPI security scheme attached to a router by auth middleware or explicit `use` options:
// "authz" marks authorization guards such as requireRole and Permissions.require that return
// 401/403 without defining a credential scheme; "none" marks known non-auth middleware; "opaque"
// marks custom middleware the compiler can't inspect and that wasn't marked by hand.
export type SecurityKind =
  | "bearer"
  | "basic"
  | "apiKeyHeader"
  | "apiKeyQuery"
  | "session"
  | "authz"
  | "none"
  | "opaque";
export type RouterAuthSpec = {
  kind: SecurityKind;
  name?: string;
  scheme?: string;
};
export type RouterAuth = {
  router: LocalId;
  kind: SecurityKind;
  name?: string;
  scheme?: string;
  start: usize;
  end: usize;
};
// A route a router declared in a body serves, in the order it is tried: its method in upper case,
// `ALL` for every method, its path as std's Router splits it, a mounted router's under its prefix,
// the call adding it and the router's name. `unknown` is set when the path or method is only known
// at run time.
export type RouteRow = {
  router: string;
  method: string;
  path: string;
  start: usize;
  end: usize;
  unknown?: true;
};
// A path a std Router serves with no route of its own: `static`'s prefix and everything under it,
// or the one path `docs`, `openapi` and `ws` answer, for GET; `path` is left out when computed.
export type Served = { router?: LocalId; path?: string; prefix: boolean };
// A name a JSX form's field submits, where it is written.
export type LinkField = { name: string; start: usize; end: usize };
// A JSX link checked against the routes once every body is: an `<a>`'s href or a form's action,
// its path with "\0" for each value a template computes, the method it is followed with ("" when
// computed) and, for a form, the names its fields submit, a hidden input's apart, and whether
// every field is in sight.
export type Link = {
  path: string;
  method: string;
  complete: boolean;
  names: LinkField[];
  hidden: LinkField[];
  start: usize;
  end: usize;
};

// The tables one check of a program fills in, by node and by type, for the rest of that check
// and for the passes after it: moves, comptime and codegen. `check` makes a fresh set, and every
// instance it makes holds it, so nothing one program records reaches another.
// The reads of the package holding the file at `offset`; the entry's package's for code the
// program's files don't hold, such as a macro's expansion.
export function readsFor(
  tables: Ref<Tables>,
  offset: usize,
): Reads | undefined {
  const all: Ref<ReadsAt | undefined> = tables.readsAt;
  if (all !== undefined) {
    const at = writtenAt(tables.files, offset);
    const found = all!.findLast((r) => at >= r.base);
    if (found !== undefined && at - found!.base < (FILE_SPAN as usize))
      return found!.reads === undefined ? undefined : found!.reads!.clone();
  }
  const entry: Ref<Reads | undefined> = tables.reads;
  return entry === undefined ? undefined : entry!.clone();
}

export type Tables = {
  // What every check of the program shares: its types, its instances, bodies, locals and classes,
  // the upcasts its macros wrote, the counter for the nodes checking makes, its counts, its regex
  // tables, files and Rust names, the nodes lowering replaced, and the session's timings; and the
  // rest of the compilation it was made from, so the tables stand for the whole of it.
  session: Session;
  names: Names;
  interner: NameInterner;
  enumInits: Compilation["enumInits"];
  versionSpecs: Map<usize, VersionSpec>;
  strictJsonTypes: Set<usize>;
  versionedTypes: TypeMap<Type, VersionInfo>;
  fileNames?: Compilation["fileNames"];
  published?: Compilation["published"];
  initOrder?: Compilation["initOrder"];
  // `@init` function instances to run before `main`, in import-graph then source order.
  inits: InstanceId[];
  editionWarnings?: Compilation["editionWarnings"];
  checkFloor?: usize;
  syntax?: Compilation["syntax"];
  importWarnings?: Compilation["importWarnings"];
  // What turns warnings off, for those a js build finds once the program is checked.
  suppressions?: Suppression[];
  moduleExports?: Compilation["moduleExports"];
  // What those names give, and the instances of the exported classes' public members.
  moduleValues: ModuleValue[];
  // A warning for each name a program with a `main` runs without exporting.
  leftOut: CompileError[];
  exportedMembers: Set<InstanceId>;
  exportedStatics: ExportedStatic[];
  // Number of body instances merged directly from parallel check workers without re-checking on main.
  parallelMerged: usize;
  // What comptime code printed, as notes, until the check or codegen that ran it reports them.
  comptimeNotes: CompileError[];
  // The address the stack may not grow past while comptime code runs.
  comptimeFloor?: usize;
  looked: string[];
  reads?: Reads;
  readsAt?: ReadsAt;
  sql?: SqlSchemaFile;
  css?: SqlSchemaFile;
  topology?: SqlSchemaFile;
  tests?: boolean;
  packages?: Packages;
  // The classes the program's JSX writes as literals, checked against `css`, which
  // `Html.stylesheet()` keeps the rules of.
  cssUsed: Set<string>;
  // The classes `css` defines, read the first time a class is checked.
  cssDefined?: Set<string>;
  typing: Typing;
  arenas: Arenas;
  upcasts: Set<string>;
  ids: Ids;
  rewrites: Rewrites;
  counts: Counts;
  regex: RegexTables;
  files: Compilation["files"];
  rust: RustTables;
  generated: Compilation["generated"];
  // The `let` statements and parameters that declare a name, as the checker meets them; every
  // other node an instance's `locals` holds is a use of one.
  // The nodes that declare a binding, by id, apart from the names that only read one.
  declarations: Set<usize>;
  // The names a loop's pattern binds, made as declarations of the parts; a generic body checked
  // again for another instance meets them already made.
  loopParts: NodeSet<Declarator>;
  // The name each local const holding a number literal gives as a computed key, which its type,
  // a plain number type, doesn't say; and the names top-level consts and enums give.
  numberKeys: Map<LocalId, string>;
  symbolKeys: Map<LocalId, string>;
  // Where each `x[key]` read as a member whose name starts `__` ends.
  keyed: Set<usize>;
  topKeys?: TopKeys;
  // The arrows nested function declarations became, with their names; they lend what they capture
  // per call.
  nestedFunctions: NodeMap<Expr, string>;
  // The marks written on those declarations, by their arrows' ids.
  nestedMarks: Map<usize, Marks>;
  // The bindings nested function declarations make, and closures' captures of them.
  nestedBindings: Set<LocalId>;
  // Those of them something calls or passes on, outside the function itself.
  nestedUsed: Set<LocalId>;
  // Every local a check assigned to, wrote a field of, lent mutably or called a mutating method on,
  // and the `let`s `const` could declare as they are: one name, a value, and the type `const` gives.
  // A `let` in the second and not the first warns that it could be a `const`.
  changed: Set<LocalId>;
  constable: Set<LocalId>;
  // The generic functions written inside bodies, each lifted to a function of its own, by the
  // statement that declared it, or the generic arrow written as a value.
  liftedFunctions: NodeMap<Stmt | Expr, { name: string; symbol: string }>;
  // Every name a class or object literal gives a getter, so a destructuring source reading one
  // runs it once.
  getterNames: Set<string>;
  // The fresh variable a destructuring assignment's literal part goes into, by the target whose
  // type it takes; and the defaults it adds, which an Option's absence takes and anything else
  // never needs.
  destructuredParts: NodeMap<Stmt, Expr>;
  // Each read of such a fresh variable, with the end of the whole assignment: every part is read
  // before any target is written, so what a part borrows stays in use until the last write.
  heldUntil: NodeMap<Expr, usize>;
  // What checking put into a statement list beside a statement, by the statement: the parts a
  // destructuring declaration became after it, and the block a `for` head's declarations moved
  // into around it. A generic class's instances check copies of one body, with its nodes' ids, so
  // a copy checked after the first is given the same statements where the first was edited.
  insertedAfter: NodeMap<Stmt, Stmt[]>;
  wrappedIn: NodeMap<Stmt, Stmt>;
  unusedDefaults: NodeSet<Expr>;
  // The `as f64` a `Number` predicate writes around its argument, which converts whichever number
  // a union of numbers holds rather than requiring an `f64`.
  numericAs: NodeSet<Expr>;
  // Each `as` and `satisfies` replaced by the place it wraps, by its id, for a later check of the
  // same expression under other types, where it may convert.
  unwrapped: Map<usize, Expr>;
  // The reads written before an await or yield that are kept in a constant while it runs, by the
  // constant's declaration, until a check knows their types and says whether each has to be.
  earlyReads: Map<usize, EarlyRead>;
  // Each expression on the path of what is called, changed, lent or looped over, by its id.
  placesActedOn: Set<usize>;
  // Each default in a declaration's pattern whose part is never empty, so it was left out, by the
  // pattern's id.
  droppedDefaults: Set<usize>;
  timerMains: NodeSet<Declared>;
  // A nested function's calls of itself, which run with the calling closure's own captures.
  selfCalls: NodeSet<Expr>;
  // Each top-level function named as a C function pointer, by the argument naming it.
  cCallbacks: NodeMap<Expr, InstanceId>;
  // The C globals `declare const` and `declare let` name, by name, and each name read or written
  // as one.
  cGlobals: Map<string, { type: TypeNode; mutable: boolean }>;
  cGlobalUses: NodeSet<Expr>;
  // `@threadLocal let` top-level variables, by name, with their constant-initializer body and
  // checked instance/type, and each identifier read, written, or addressed as one.
  threadLocals: Map<
    string,
    {
      body: BodyId;
      instance: InstanceId | undefined;
      type: Type | undefined;
      exported: boolean;
      start: usize;
      end: usize;
    }
  >;
  threadLocalUses: NodeSet<Expr>;

  // The member reads a pipe wrote in for its topic. A generic body is checked once, so whether one
  // is a stored field or a getter's is only known for each instance.
  substituted: NodeSet<Expr>;
  // The element types written on `Array.of<T>(...)` calls, which became array literals.
  ofElements: NodeMap<Expr, TypeNode>;
  // The array literals `Object.keys`, `values` and `entries` calls became, with which it was and the
  // object it reads, so a generic body's next instance types the literal as the call did.
  objectReads: NodeMap<
    Expr,
    { name: "keys" | "values" | "entries"; object: Expr; forIn?: boolean }
  >;
  // `Object.keys(o)` calls synthesized by `for (const k in o)` so `k` gets the union of `o`'s
  // field names rather than `string`.
  forInKeys: NodeSet<Expr>;
  // The Map method calls a dictionary's reads, writes, deletes and key tests became, the only
  // method calls a dictionary takes. A generic body's next instance meets them already made.
  dictCalls: NodeSet<Expr>;
  // `{} as Dict` casts whose empty object literal became a `new Map()`; a generic body's next
  // instance meets the `new Map()` already made and still expects its dictionary type.
  dictAs: NodeSet<Expr>;
  // By pattern id, the member each typed arm of the match a method call on a union of classes became
  // tests for. Made by a generic body's first check, it and the T below name its placeholders,
  // which each instance swaps for what it binds them to.
  unionArms: Map<usize, Type>;
  // By match id, the T a method call on a union of classes proves, its members' `this is T`.
  thisPredicates: Map<usize, Type>;
  // The `update` calls a statement changing `m.get(k)!` in place became; a missing key panics, as
  // the `!` would.
  entryUpdates: NodeSet<Expr>;
  // `new Array(n).fill(x)` calls, rewritten into calls of the prelude's `array filled`.
  fills: NodeSet<Expr>;
  filling: NodeSet<Expr>;
  // Calls whose trailing arguments have been packed into their rest parameter's array.
  packed: NodeSet<Expr>;
  // The pairs of a `new Map([[k, v]])` given no types, and the array literals an array pattern
  // takes apart, each a tuple of what it holds.
  pairs: NodeSet<Expr>;
  // The literals of those a loop's pattern takes apart, all tuples of one type.
  pairLists: NodeSet<Expr>;
  // The empty arrays the rest of such a pattern takes, typed by the elements before it.
  emptyRests: NodeSet<Expr>;
  // By pattern id, the number literal a destructured name is given, declared as if written alone.
  partLiterals: Map<usize, Expr>;
  // The `FixedArray.filled` calls, by the fixed array each makes.
  fixedFills: NodeSet<Expr>;
  // `Array.from(fixed)` calls, an array of clones of a fixed array's elements.
  fixedArrays: NodeSet<Expr>;
  // `FixedArray.from(xs)` calls, a fixed array of clones of an array's elements when the length is right.
  fixedFroms: NodeSet<Expr>;
  // SIMD constructors and methods, by the operation each lowers to: make, splat, a reduction,
  // a lane comparison, select, any, all or toArray.
  simdCalls: NodeMap<Expr, string>;
  // `String.fromCharCode(...)` and `String.fromCodePoint(...)`, by their call, their arguments
  // gathered into one array.
  stringBuilds: NodeMap<Expr, "units" | "points">;
  // The array literals a spread into a built-in became: `push`'s, `unshift`'s, `Math.max`'s and
  // `Math.min`'s arguments gathered into one, and each spread a print is given. Their elements
  // are passed one by one.
  spreadArgs: NodeSet<Expr>;
  // The parameters of the closures declared functions named as values became: the function as
  // written, its parameters' names, and which of them take values a caller would have to clone.
  namedParams: NodeMap<
    Param,
    { fn: string; names: string[]; clones: boolean[] }
  >;
  // Their types, resolved where the function is declared.
  presetParams: NodeMap<Param, Type>;
  // The arrows the checker writes around a function given as a value or a timer's callback, which
  // keep no frame in a backtrace, since nobody wrote them.
  madeArrows: NodeSet<Expr>;
  // Synthetic arrows standing for a top-level declared function named as a value, mapped to that
  // function's body id so repeated references to the same function share one identity.
  fnValueBodies: Map<usize, BodyId>;
  // The calls `f.call`, `f.apply` and `f.bind` make of a function with a `this` parameter, the
  // only calls it takes.
  thisCalls: NodeSet<Expr>;
  // The name JavaScript gives each arrow, from where it is written or the function it stands for,
  // which `console.log` prints it under.
  arrowNames: NodeMap<Expr, string>;
  // The arguments given for a package's callback parameters, which may throw: JS gets the error
  // as an exception, and the call throws a JsError.
  jsThrowing: NodeSet<Expr>;
  // Inner forwarding arrows synthesized for MockFn -> callable Dyn coercions, keyed by Expr id.
  mockArrows: Map<usize, { fnType: FunctionType; dynType: DynType }>;
  // The arrows standing for a class named as a value, each constructing it, and the calls `new`
  // makes of such a value, the only calls it takes.
  constructArrows: NodeSet<Expr>;
  constructCalls: NodeSet<Expr>;
  // The arrows written as the callback of an array's `map` or `reduce`, which may give references.
  elementArrows: NodeSet<Expr>;
  // The `fill length` checks that panic on a negative length.
  lengthChecks: NodeSet<Expr>;
  // The `fileRead` and `fileWrite` calls of the std's file module.
  fileCalls: NodeSet<Expr>;
  // The blocking calls the std's sync file module is written over, by their name.
  syncFileCalls: NodeMap<Expr, string>;
  // The calls that print: `console.log` and the console methods printing as it does, and `print`.
  printCalls: NodeSet<Expr>;
  // The `console.group` calls, and whether the program makes any, so that it indents what it
  // prints while a group is open.
  consoleGroups: NodeSet<Expr>;
  grouped: boolean;
  // `console.time`, `timeEnd`, `count` and `groupEnd` calls, by name.
  consoleCalls: NodeMap<Expr, string>;
  // `handle.join()` calls, which take the handle over and give it back awaitable as a TaskPanic.
  joinCalls: NodeSet<Expr>;
  // `handle.abort()` calls and `handle.isFinished` reads.
  abortCalls: NodeSet<Expr>;
  finishedReads: NodeSet<Expr>;
  // Reads of a `!` field's own slot, `T | null`, under the `!` every other read of it became.
  definiteSlots: NodeSet<Expr>;
  // std:util's `format` calls.
  formatCalls: NodeSet<Expr>;
  // The timer calls written in a program, rewritten into the std's own, and the async arrows
  // running their callbacks.
  timerSets: NodeSet<Expr>;
  timerWrappers: NodeSet<Expr>;
  // The name each rewritten timer call was written with, for messages about it.
  timerNames: NodeMap<Expr, string>;
  // `Promise.all`, `race`, `allSettled` and `any` calls, each its own combined future.
  combinedCalls: NodeSet<Expr>;
  // `taskGroup` calls, each a group's future over its closure's call.
  groupCalls: NodeSet<Expr>;
  // The operands of an `await`, while they are checked.
  awaitedNow: NodeSet<Expr>;
  // std:util's `inspect` calls.
  inspectCalls: NodeSet<Expr>;
  // The `isDeepStrictEqual` and `Object.is` calls checked as the `===` they were turned into,
  // which compares floats as SameValue does.
  sameValues: NodeSet<Expr>;
  // std's `__sameValueZero` calls, checked as the `===` they were turned into.
  sameZeros: NodeSet<Expr>;
  // The calls `spawnBlocking` makes of a function it was given other than as an arrow.
  blockingRuns: NodeSet<Expr>;
  // Where each function `spawnBlocking` runs starts, which the closures made of it share: they
  // run on the blocking pool, where blocking is what they are for.
  blockingTasks: Set<usize>;
  // The expression statements `void` discards the value of, which no `@mustUse` warns about.
  discarded: NodeSet<Stmt>;
  // Each binding declared where one of the same name from an outer scope is in reach, by where
  // each is declared; only regions that opt in warn about them.
  shadows: { name: string; at: usize; outer: usize }[];
  // The `parseArgs` calls whose config has been turned into the arguments std's port takes.
  parsedArgs: NodeSet<Expr>;
  // The calls that add a route to one of std's routers or mount one router in another, which
  // nothing in codegen reads.
  routes: NodeMap<Expr, Route>;
  // The routes added with a string method and path straight in the body declaring their router,
  // of each router mounted in no other, as `fishc routes` lists them.
  routeTable: RouteRow[];
  // By the id of the call each was recorded from, once however often it is checked.
  served: Map<usize, Served>;
  links: Map<usize, Link>;
  // Auth or opaque middleware added to routers via `router.use(...)`, by call id.
  routerAuth: Map<usize, RouterAuth[]>;
  // Local variables initialized from a recognized middleware factory call.
  middlewareBindings: Map<LocalId, RouterAuthSpec[]>;
  // The values printed as Node's util.inspect prints them, whose types as written say how their
  // fields were spelled.
  printed: NodeSet<Expr>;
  // The `Date.now()`, `performance.now()` and `Math.random()` calls, by which each is: each reads
  // the world outside the program, so none has a value while compiling.
  clocks: NodeMap<Expr, "Date.now" | "performance.now" | "Math.random">;
  // The `JSON.stringify` and `JSON.parse` calls, by which each is.
  jsonCalls: NodeMap<Expr, "stringify" | "parse">;
  // The `parseInt`, `parseFloat` and `Number(s)` calls, by which each is.
  parses: NodeMap<Expr, "parseInt" | "parseFloat" | "Number">;
  // Calls of the global `assert`, which panics where it is called, each with its condition as written.
  asserts: NodeMap<Expr, string>;
  // In a debug build, each `dbg(x)`'s place: a call giving the header written before x's value,
  // keyed to x as written. Codegen puts the place in front, as it does a panic's.
  dbgTexts: NodeMap<Expr, string>;
  // Calls of the global `panic`, `todo` and `unreachable`, each with what its panic says before
  // any message: nothing for `panic`.
  panics: NodeMap<Expr, string>;
  // Calls of std:mem's functions, which move values in and out of the places they lend.
  memCalls: NodeMap<Expr, "take" | "replace" | "swap">;
  // Calls of std:math's bit operations and integer bit intrinsics, by canonical operation name.
  bitCalls: NodeMap<Expr, string>;
  // Calls of the branch-hint intrinsics (`likely`, `unlikely`, `assume`), by name.
  hintCalls: NodeMap<Expr, string>;
  // Loop `invariant(cond)` calls mapped to their source text.
  loopInvariants: NodeMap<Expr, string>;
  // `old(expr)` calls inside `@ensures(...)`.
  contractOlds: NodeSet<Expr>;
  // Instances whose contracts were statically proved by the SMT solver.
  verifiedContracts: Set<InstanceId>;
  regexStringCalls: NodeMap<Expr, string>;
  // The regex method calls, by method.
  regexCalls: NodeMap<Expr, "test" | "exec" | "testAt" | "execAt">;
  // The `new RegExp(...)` expressions, which are regexes known while compiling.
  regexNews: NodeSet<Expr>;
  // Calls rewritten from dynamic `new RegExp(pattern, flags?)`, mapped to the helper's compiled record type.
  dynamicRegexCalls: NodeMap<Expr, ObjectType>;
  // The `toFixed` calls.
  fixedPrints: NodeSet<Expr>;
  // The `toPrecision` and `toExponential` calls, by which each is.
  precisionPrints: NodeMap<Expr, "toPrecision" | "toExponential">;
  // The `Math` calls and constants, which codegen lowers itself.
  maths: NodeSet<Expr>;
  // The calls of the integer methods named for how they overflow, as `checkedAdd`.
  integerCalls: NodeSet<Expr>;
  // The `u8.from(x)` and `u8.saturate(x)` calls, converting between integer types by range.
  integerConversions: NodeSet<Expr>;
  // The `f64.toBits`, `f64.fromBits`, `f32.toBits` and `f32.fromBits` calls.
  floatBits: NodeMap<
    Expr,
    "f64ToBits" | "f64FromBits" | "f32ToBits" | "f32FromBits"
  >;
  // The calls a tagged template became, the only calls yet that fill a rest parameter.
  tagCalls: NodeSet<Expr>;
  // The `equals` each class's `===` calls.
  equalities: TypeMap<ClassType, InstanceId>;
  // Each class's own disposer, its `[Symbol.dispose]` method, which a drop of an instance runs.
  disposers: TypeMap<ClassType, InstanceId>;
  // Each class's computed `@json.default` static methods, by field name.
  jsonDefaults: TypeMap<ClassType, Map<string, InstanceId>>;
  // Each class's `toJSON()` method used by `JSON.stringify`, with its spelled return type.
  toJsons: TypeMap<ClassType, { id: InstanceId; returns: Type }>;
  // Those of `disposers` something in the program asks for, any of which dropping a boxed promise
  // may run.
  disposing: InstanceId[];
  // Each quote, by the Ast types it was checked with, for comptime to build its value from.
  quotes: NodeMap<Expr, Categories>;
  // The array literals that became tuples, as objects of fields `0`, `1` and on, which a generic
  // body's next instance checks again as tuples.
  tupleLiterals: NodeSet<Expr>;
  // A rest tuple's array, read as its field `...`, and how many fixed elements come before it.
  restStarts: NodeMap<Expr, usize>;
  // The reads of the fields an object pattern's rest takes that their type spells `f?`.
  restOptional: NodeSet<Expr>;
  // Member reads the runtime computes, like `c.signal` and `signal.aborted`, and fields read
  // through a Dyn: values, not places.
  computed: NodeSet<Expr>;
  // For each concrete type boxed into a Dyn, by the keys of the type and the Dyn: the instance
  // each interface method runs, then for each field the getter supplying it, or none when it is
  // a field. And each method call through a Dyn, with the receiver its interface declares.
  dynMembers: Map<string, DynTable>;
  // The same for the values comptime boxed, which it needs before every body is checked.
  comptimeDyns: Map<string, DynTable>;
  // A rewritten call of a prelude promise helper whose T, in a generic body, may be void in an
  // instance: its name and type arguments for a T that isn't, the void helper taking the rest.
  promiseVariants: NodeMap<Expr, { name: string; typeArgs: TypeNode[] }>;
  // The reads of a package's consts that can't be converted, refused once the program is checked.
  jsUses: Expr[];
  // The values given to `JSON.stringify` holding an `unknown`, checked once its members are known.
  unknownJson: Span[];
  // The fields written through a Dyn, and those a value stored in one holds more narrowly.
  dynSets: DynSet[];
  dynNarrower: DynNarrower[];
  // The tests of a class made of what may be a Dyn, refused once what the Dyns hold is known.
  dynTests: DynTest[];
  // The calls into a package, whose arguments cross by copy, so nothing moves into them.
  jsCrossings: NodeSet<Expr>;
  // The function each of a package's signatures is checked as, by its declaration.
  jsBodies: NodeMap<Stmt, BodyId>;
  // A package's classes, by name: what `new` and their statics are checked against.
  jsClasses: Map<string, Interface>;
  // Where each of a package's functions is first called, noted on a refusal of its declaration.
  jsCalledAt: Map<BodyId, Expr>;
  // The std's timer calls, by which one each is.
  timerCalls: NodeMap<Expr, "timerSet" | "timerNext" | "timerClear">;
  // The test hook's `jsEvaluate(source)` calls, each running a JS module.
  jsEvaluations: NodeSet<Expr>;
  // std's `exitHookSet` calls, which hand a listener to the runtime.
  exitHooks: NodeSet<Expr>;
  // The reads of a package's consts, by the export each reads.
  jsExports: NodeMap<Expr, JsName>;
  // The calls of a package's functions, by the export each calls, with the signature checked.
  jsCalls: NodeMap<Expr, JsName>;
  // The values given to JS, converted by the call or write that gives them.
  jsGiven: NodeSet<Expr>;
  // A handle's property reads and writes, and its method calls.
  jsMembers: NodeSet<Expr>;
  jsMethods: NodeSet<Expr>;
  // `new` of a package's class, and its static members read or called, by the class's export.
  jsNews: NodeMap<Expr, JsName>;
  jsStatics: NodeMap<Expr, JsName>;
  // Which declared parameters of a handle's method, a constructor or a static method a call takes
  // are optional, written with `?`, which JS may leave out: an empty value is undefined there.
  jsOptionalOf: NodeMap<Expr, boolean[]>;
  // The `get`, `at` and `has` calls on a JsValue.
  jsAccessors: NodeSet<Expr>;
  dynCalls: NodeMap<
    Expr,
    { index: usize; mutable: boolean; owned: boolean; callable?: Expr }
  >;
  // The `h.m?.()` calls of an interface's optional methods.
  optionalCalls: NodeSet<Expr>;
  // Each test of whether an optional method is there, `h.m !== undefined` or
  // `typeof h.m === "function"`: the receiver, the method, and what the test gives when it is.
  presenceTests: NodeMap<Expr, { object: Expr; name: string; when: boolean }>;
  // Each test of whether a `@weak declare function` symbol resolved at link time:
  // `fn !== null` or `fn === null`.
  weakTests: Map<usize, { instance: InstanceId; when: boolean }>;

  // Each generic class's statics, declared with its first instance.
  genericStatics: NodeMap<ClassNode, Map<string, BodyId>>;
  // A generic class's placeholders, by its first type parameter, shared by its definition
  // check and its members.
  classScopes: NodeMap<TypeParam, Map<string, Type>>;
  // The aliases being looked through by inference, so one that holds itself is looked into once.
  expanding: Set<string>;

  // The `instanceof Map`, `instanceof Set` and `instanceof Array` tests and the `Array.isArray`
  // calls, by the kind each tests a value for.
  kindTests: NodeMap<Expr, Kind>;
  // The chains of `typeof` tests each standing in for a `typeof` read as a value, by node id.
  typeofChains: Set<usize>;
  // Each `s matches T`, by the type T it narrows `s` to when true.
  patternTests: NodeMap<Expr, Type>;
  // Each `"x" in v` test, with whether each member type `v` was seen holding has key `x`.
  keyTests: NodeMap<Expr, TypeMap<Type, Verdict>>;
  // The key tests made of `Object.hasOwn` calls, which a class's methods and accessors fail, as
  // they live on its prototype.
  ownKeyTests: NodeSet<Expr>;
  // `BigInt.asIntN` and `BigInt.asUintN` calls.
  bigWraps: NodeSet<Expr>;
  symbolCalls: NodeSet<Expr>;

  // Each lowered parameter: its name as written, and whether its default is `null`.
  defaulted: NodeMap<Param, { name: string; empty: boolean }>;
  // Each `<it> ?? v` a default became, with the parameter's declared type, which `v` is checked
  // against.
  fallbacks: NodeMap<Expr, TypeNode>;
  // Each lowered parameter's declared type, resolved where the function is written.
  declaredTypes: NodeMap<Param, Type>;
  // Parameters renamed for the body, with the name shown for them in function types.
  renamed: NodeMap<Param, string>;
  // The statements binding defaults and destructured parameters, which come before a derived
  // constructor's `super(...)`.
  prologues: NodeSet<Stmt>;
  // The expression body of an arrow those statements came before, returned at the end of the
  // body made for it, so it may still be a call giving nothing.
  arrowValues: NodeSet<Expr>;

  // Type nodes the checker makes for a type it already knows, as a rewritten call's type arguments.
  // Made while checking a generic body's definition, they name its placeholders, which each
  // instance swaps for what it binds them to.
  presetTypes: NodeMap<TypeNode, Type>;
  // Each quote parsed, by the quote, so its holes are the same nodes wherever it is read.
  parsedQuotes: NodeMap<Expr, Quote>;
  // While a macro runs, the hygiene its quotes are built with, last, after any of the macros
  // whose run it is in.
  hygienes: Hygiene[];
  // The bindings each quote made while a macro runs, for a quote it is spliced into; the names it
  // left free, for that quote to bind; and the spans of the quotes its nodes came from, the only
  // nodes those names are renamed in, never the program's own, spliced in as input. Each is kept
  // by the number its value holds as `quote`, which `quoteValues` gives.
  quoteScopes: Map<usize, Map<string, string>>;
  quoteFrees: Map<usize, Free>;
  quotedSpans: Map<usize, Set<string>>;
  quoteValues: Ids;
  // A comptime string array's binding: a literal type standing for exactly that array, so equal
  // arrays share an instance, with the array it stands for.
  stringArrays: TypeMap<LiteralType, string[]>;
  // Each top-level const's value, once computed, and those being computed, which a const reading
  // itself would meet.
  constants: Map<InstanceId, Value>;
  // Per-const recorded comptime dependencies so transitive const reads across separate
  // ComptimeHost instances inherit file and callee dependencies.
  constDeps: Map<InstanceId, ComptimeDeps>;
  computing: Set<InstanceId>;
  // Every function run while compiling, whose result may be any const's, enum's or comptime
  // argument's value.
  ranWhileCompiling: Set<InstanceId>;
  // Compiled bytecode chunks for comptime functions, cached per InstanceId so each function is
  // lowered once and reused across repeated calls.
  comptimeBytecode: BytecodeCache;
};

// A try/catch handler range in a compiled comptime bytecode chunk.
export type BcTryHandler = {
  tryStart: usize;
  tryEnd: usize;
  catchPc: usize;
  catchReg: i64;
};

// A compiled comptime function: flat 4-word register bytecode (`[op, a, b, c]`) with side tables.
export type BytecodeChunk = {
  code: i64[];
  spans: Span[];
  intConsts: i64[];
  floatConsts: f64[];
  strConsts: string[];
  callTargets: InstanceId[];
  types: Type[];
  paramCount: usize;
  numLocals: usize;
  numRegs: usize;
  handlers: BcTryHandler[];
};

export type BytecodeEntry =
  | { kind: "compiled"; chunk: BytecodeChunk }
  | { kind: "unsupported" };

export type CachedNote = { message: string; start: usize; end: usize };

export type ComptimeDeps = {
  files: Map<string, string>;
  callees: Set<InstanceId>;
  notes: CachedNote[];
  uncacheable: boolean;
};

export type BytecodeCache = {
  entries: Map<InstanceId, BytecodeEntry>;
  compiles: usize;
  hits: usize;
};

/** @throws {CompileError} */
export type Timed<T> = () => T;

// How a comparison takes floats: as `===` does, as `Object.is` does, where NaN equals NaN and -0
// isn't 0, or as `includes` does, where NaN equals NaN and -0 equals 0.
export type FloatEquality = "eq" | "same" | "zero";

// How the comparison `e` takes floats.
export function floatEquality(
  tables: Ref<Tables>,
  e: Ref<Expr>,
): FloatEquality {
  if (tables.sameValues.has(e)) return "same";
  return tables.sameZeros.has(e) ? "zero" : "eq";
}

// Moves the notes comptime code printed into `into`, after what it holds.
export function tookNotes(tables: Mut<Tables>, into: Mut<CompileError[]>) {
  while (tables.comptimeNotes.length > 0)
    into.push(tables.comptimeNotes.shift()!);
}

export function newTables({
  session,
  names,
  interner,
  enumInits,
  versionSpecs,
  strictJsonTypes,
  fileNames,
  published,
  initOrder,
  editionWarnings,
  syntax,
  importWarnings,
  moduleExports,
  looked,
  reads,
  readsAt,
  sql,
  css,
  topology,
  tests,
  packages,
  typing,
  arenas,
  upcasts,
  ids,
  rewrites,
  counts,
  regex,
  files,
  rust,
  generated,
}: Compilation): Tables {
  return {
    session,
    names,
    interner,
    enumInits,
    versionSpecs,
    strictJsonTypes,
    versionedTypes: new TypeMap<Type, VersionInfo>(),
    fileNames,
    published,
    initOrder,
    inits: [],
    editionWarnings,
    syntax,
    importWarnings,
    moduleExports,
    moduleValues: [],
    leftOut: [],
    exportedMembers: new Set<InstanceId>(),
    exportedStatics: [],
    looked,
    reads,
    readsAt,
    sql,
    css,
    topology,
    tests,
    packages,
    cssUsed: new Set<string>(),
    parallelMerged: 0,
    comptimeNotes: [],
    typing,
    arenas,
    upcasts,
    ids,
    rewrites,
    counts,
    regex,
    files,
    rust,
    generated,
    declarations: new Set<usize>(),
    loopParts: new NodeSet<Declarator>(),
    numberKeys: new Map<LocalId, string>(),
    symbolKeys: new Map<LocalId, string>(),
    keyed: new Set<usize>(),
    nestedFunctions: new NodeMap<Expr, string>(),
    nestedMarks: new Map<usize, Marks>(),
    nestedBindings: new Set<LocalId>(),
    nestedUsed: new Set<LocalId>(),
    changed: new Set<LocalId>(),
    constable: new Set<LocalId>(),
    liftedFunctions: new NodeMap<
      Stmt | Expr,
      { name: string; symbol: string }
    >(),
    getterNames: new Set<string>(),
    destructuredParts: new NodeMap<Stmt, Expr>(),
    heldUntil: new NodeMap<Expr, usize>(),
    insertedAfter: new NodeMap<Stmt, Stmt[]>(),
    wrappedIn: new NodeMap<Stmt, Stmt>(),
    unusedDefaults: new NodeSet<Expr>(),
    numericAs: new NodeSet<Expr>(),
    unwrapped: new Map<usize, Expr>(),
    earlyReads: new Map<usize, EarlyRead>(),
    placesActedOn: new Set<usize>(),
    droppedDefaults: new Set<usize>(),
    timerMains: new NodeSet<Declared>(),
    selfCalls: new NodeSet<Expr>(),
    cCallbacks: new NodeMap<Expr, InstanceId>(),
    cGlobals: new Map<string, { type: TypeNode; mutable: boolean }>(),
    cGlobalUses: new NodeSet<Expr>(),
    threadLocals: new Map<
      string,
      {
        body: BodyId;
        instance: InstanceId | undefined;
        type: Type | undefined;
        exported: boolean;
        start: usize;
        end: usize;
      }
    >(),
    threadLocalUses: new NodeSet<Expr>(),
    substituted: new NodeSet<Expr>(),
    ofElements: new NodeMap<Expr, TypeNode>(),
    objectReads: new NodeMap<
      Expr,
      { name: "keys" | "values" | "entries"; object: Expr; forIn?: boolean }
    >(),
    forInKeys: new NodeSet<Expr>(),
    dictCalls: new NodeSet<Expr>(),
    dictAs: new NodeSet<Expr>(),
    unionArms: new Map<usize, Type>(),
    thisPredicates: new Map<usize, Type>(),
    entryUpdates: new NodeSet<Expr>(),
    fills: new NodeSet<Expr>(),
    filling: new NodeSet<Expr>(),
    packed: new NodeSet<Expr>(),
    pairs: new NodeSet<Expr>(),
    pairLists: new NodeSet<Expr>(),
    emptyRests: new NodeSet<Expr>(),
    partLiterals: new Map<usize, Expr>(),
    fixedFills: new NodeSet<Expr>(),
    fixedArrays: new NodeSet<Expr>(),
    fixedFroms: new NodeSet<Expr>(),
    simdCalls: new NodeMap<Expr, string>(),
    stringBuilds: new NodeMap<Expr, "units" | "points">(),
    spreadArgs: new NodeSet<Expr>(),
    namedParams: new NodeMap<
      Param,
      { fn: string; names: string[]; clones: boolean[] }
    >(),
    presetParams: new NodeMap<Param, Type>(),
    madeArrows: new NodeSet<Expr>(),
    fnValueBodies: new Map<usize, BodyId>(),
    thisCalls: new NodeSet<Expr>(),
    arrowNames: new NodeMap<Expr, string>(),
    jsThrowing: new NodeSet<Expr>(),
    mockArrows: new Map(),
    constructArrows: new NodeSet<Expr>(),
    constructCalls: new NodeSet<Expr>(),
    elementArrows: new NodeSet<Expr>(),
    lengthChecks: new NodeSet<Expr>(),
    fileCalls: new NodeSet<Expr>(),
    syncFileCalls: new NodeMap<Expr, string>(),
    printCalls: new NodeSet<Expr>(),
    consoleGroups: new NodeSet<Expr>(),
    grouped: false,
    consoleCalls: new NodeMap<Expr, string>(),
    joinCalls: new NodeSet<Expr>(),
    abortCalls: new NodeSet<Expr>(),
    finishedReads: new NodeSet<Expr>(),
    definiteSlots: new NodeSet<Expr>(),
    formatCalls: new NodeSet<Expr>(),
    timerSets: new NodeSet<Expr>(),
    timerWrappers: new NodeSet<Expr>(),
    timerNames: new NodeMap<Expr, string>(),
    combinedCalls: new NodeSet<Expr>(),
    groupCalls: new NodeSet<Expr>(),
    awaitedNow: new NodeSet<Expr>(),
    inspectCalls: new NodeSet<Expr>(),
    sameValues: new NodeSet<Expr>(),
    sameZeros: new NodeSet<Expr>(),
    blockingRuns: new NodeSet<Expr>(),
    blockingTasks: new Set<usize>(),
    discarded: new NodeSet<Stmt>(),
    shadows: [],
    parsedArgs: new NodeSet<Expr>(),
    routes: new NodeMap<Expr, Route>(),
    routeTable: [],
    served: new Map<usize, Served>(),
    links: new Map<usize, Link>(),
    routerAuth: new Map<usize, RouterAuth[]>(),
    middlewareBindings: new Map<LocalId, RouterAuthSpec[]>(),
    printed: new NodeSet<Expr>(),
    clocks: new NodeMap<Expr, "Date.now" | "performance.now" | "Math.random">(),
    jsonCalls: new NodeMap<Expr, "stringify" | "parse">(),
    parses: new NodeMap<Expr, "parseInt" | "parseFloat" | "Number">(),
    asserts: new NodeMap<Expr, string>(),
    dbgTexts: new NodeMap<Expr, string>(),
    panics: new NodeMap<Expr, string>(),
    memCalls: new NodeMap<Expr, "take" | "replace" | "swap">(),
    bitCalls: new NodeMap<Expr, string>(),
    hintCalls: new NodeMap<Expr, string>(),
    loopInvariants: new NodeMap<Expr, string>(),
    contractOlds: new NodeSet<Expr>(),
    verifiedContracts: new Set<InstanceId>(),
    regexStringCalls: new NodeMap<Expr, string>(),
    regexCalls: new NodeMap<Expr, "test" | "exec" | "testAt" | "execAt">(),
    regexNews: new NodeSet<Expr>(),
    dynamicRegexCalls: new NodeMap<Expr, ObjectType>(),
    fixedPrints: new NodeSet<Expr>(),
    precisionPrints: new NodeMap<Expr, "toPrecision" | "toExponential">(),
    maths: new NodeSet<Expr>(),
    integerCalls: new NodeSet<Expr>(),
    integerConversions: new NodeSet<Expr>(),
    floatBits: new NodeMap<
      Expr,
      "f64ToBits" | "f64FromBits" | "f32ToBits" | "f32FromBits"
    >(),
    tagCalls: new NodeSet<Expr>(),
    equalities: new TypeMap<ClassType, InstanceId>(),
    disposers: new TypeMap<ClassType, InstanceId>(),
    jsonDefaults: new TypeMap<ClassType, Map<string, InstanceId>>(),
    toJsons: new TypeMap<ClassType, { id: InstanceId; returns: Type }>(),
    disposing: [],
    quotes: new NodeMap<Expr, Categories>(),
    tupleLiterals: new NodeSet<Expr>(),
    restStarts: new NodeMap<Expr, usize>(),
    restOptional: new NodeSet<Expr>(),
    computed: new NodeSet<Expr>(),
    dynMembers: new Map<string, DynTable>(),
    comptimeDyns: new Map<string, DynTable>(),
    promiseVariants: new NodeMap<
      Expr,
      { name: string; typeArgs: TypeNode[] }
    >(),
    jsUses: [],
    unknownJson: [],
    dynSets: [],
    dynNarrower: [],
    dynTests: [],
    jsCrossings: new NodeSet<Expr>(),
    jsBodies: new NodeMap<Stmt, BodyId>(),
    jsClasses: new Map<string, Interface>(),
    jsCalledAt: new Map<BodyId, Expr>(),
    timerCalls: new NodeMap<Expr, "timerSet" | "timerNext" | "timerClear">(),
    jsEvaluations: new NodeSet<Expr>(),
    exitHooks: new NodeSet<Expr>(),
    jsExports: new NodeMap<Expr, JsName>(),
    jsCalls: new NodeMap<Expr, JsName>(),
    jsGiven: new NodeSet<Expr>(),
    jsMembers: new NodeSet<Expr>(),
    jsMethods: new NodeSet<Expr>(),
    jsNews: new NodeMap<Expr, JsName>(),
    jsStatics: new NodeMap<Expr, JsName>(),
    jsOptionalOf: new NodeMap<Expr, boolean[]>(),
    jsAccessors: new NodeSet<Expr>(),
    dynCalls: new NodeMap<
      Expr,
      { index: usize; mutable: boolean; owned: boolean; callable?: Expr }
    >(),
    optionalCalls: new NodeSet<Expr>(),
    presenceTests: new NodeMap<
      Expr,
      { object: Expr; name: string; when: boolean }
    >(),
    weakTests: new Map<usize, { instance: InstanceId; when: boolean }>(),
    genericStatics: new NodeMap<ClassNode, Map<string, BodyId>>(),
    classScopes: new NodeMap<TypeParam, Map<string, Type>>(),
    expanding: new Set<string>(),
    kindTests: new NodeMap<Expr, Kind>(),
    typeofChains: new Set<usize>(),
    patternTests: new NodeMap<Expr, Type>(),
    keyTests: new NodeMap<Expr, TypeMap<Type, Verdict>>(),
    ownKeyTests: new NodeSet<Expr>(),
    bigWraps: new NodeSet<Expr>(),
    symbolCalls: new NodeSet<Expr>(),
    defaulted: new NodeMap<Param, { name: string; empty: boolean }>(),
    fallbacks: new NodeMap<Expr, TypeNode>(),
    declaredTypes: new NodeMap<Param, Type>(),
    renamed: new NodeMap<Param, string>(),
    prologues: new NodeSet<Stmt>(),
    arrowValues: new NodeSet<Expr>(),
    presetTypes: new NodeMap<TypeNode, Type>(),
    parsedQuotes: new NodeMap<Expr, Quote>(),
    hygienes: [],
    quoteScopes: new Map<usize, Map<string, string>>(),
    quoteFrees: new Map<usize, Free>(),
    quotedSpans: new Map<usize, Set<string>>(),
    quoteValues: { last: 0 },
    stringArrays: new TypeMap<LiteralType, string[]>(),
    constants: new Map<InstanceId, Value>(),
    constDeps: new Map<InstanceId, ComptimeDeps>(),
    computing: new Set<InstanceId>(),
    ranWhileCompiling: new Set<InstanceId>(),
    comptimeBytecode: {
      entries: new Map<InstanceId, BytecodeEntry>(),
      compiles: 0,
      hits: 0,
    },
  };
}

// How long each stage of a build took, kept only when `--timings` asks. Each stage records its own
// time: a stage timed inside another is taken out of the outer one, so borrow checking inside the
// checker, or the comptime interpreter inside macro expansion, is counted once, under its own name.
// `inner` is the time the stages running inside the current one have taken so far. `objects` names
// the cached objects built, and counts those reused. `now` is the clock, which a test replaces.
// `manual`, when set, is the clock: a test sets it and moves it by hand.
// `report` prints the times; `memory`, kept when FISH_MEM=1 asks, is what the process held as each
// stage ended, the most a stage ended at when it runs more than once. `stop`, from FISH_MEM_STOP, is
// the stage the process ends after. `usage`, kept when FISH_USAGE=1 asks, is each stage's CPU time
// and peaks, read from getrusage alone, since FISH_MEM's `ps` at each body's end would skew the times.
// `files` is each file's share, by the offset it starts at, named in `names`; `fileInner` is to it
// what `inner` is to the stages. `json`, from `--timings-json`, is where the times are written.
export type Timings = {
  ms: Map<string, f64>;
  notes: Map<string, string>;
  inner: f64;
  objects: { built: string[]; cached: usize };
  manual?: f64;
  report: boolean;
  memory?: Map<string, Reading>;
  tables?: string;
  stop?: string;
  usage?: Usage;
  files: Map<usize, FileCost>;
  names: Map<usize, string>;
  fileInner: f64;
  functions?: FunctionTimings;
  json?: string;
};

// A file's share of a build in ms: the parse of its text; the checks of its bodies, their move
// checks and comptime included and the checks they needed of other bodies left out; the emission
// of its instances; and how many instances it was compiled to.
export type FileCost = {
  parse: f64;
  check: f64;
  codegen: f64;
  instances: usize;
};

// One function's accumulated check and codegen times and instance counts, keyed by file base and
// normalized name.
export type FunctionEntry = {
  name: string;
  base: usize;
  check: f64;
  codegen: f64;
  checked: usize;
  emitted: usize;
};

// Per-function check and codegen timings, allocated only when `--timings=functions` asks.
export type FunctionTimings = {
  costs: Map<string, FunctionEntry>;
  inner: f64;
};

// A function's reported cost in ms, with its file and how many instances it made.
export type FunctionCost = {
  name: string;
  file: string;
  check: f64;
  codegen: f64;
  total: f64;
  instances: usize;
};

export function newFunctionTimings(): FunctionTimings {
  return {
    costs: new Map<string, FunctionEntry>(),
    inner: 0,
  };
}

// Each stage's own CPU time in ms, fishc's and its children's, left out of the stage around it as
// `ms` is; the most fishc and the largest of its children had been resident as it last ended, in
// bytes; and `inner`, as Timings' own.
export type Usage = {
  cpu: Map<string, f64>;
  peaks: Map<string, Peaks>;
  inner: f64;
};
export type Peaks = { own: i64; children: i64 };

// The process's memory as a stage ended, in bytes: resident now and the most it has been resident.
// -1 where the system can't say.
export type Reading = { rss: i64; peak: i64 };

// POSIX's, so it links on every target: the compiler is linked against stage 0's runtime, which a
// function added to the runtime now can't reach until stage 0 moves past it.
declare function getrusage(who: i32, usage: MutPtr<u8>): i32;
declare function getpid(): i32;

const SELF: i32 = 0;
const CHILDREN: i32 = -1;

// struct rusage for `who`, or undefined when the system can't say.
function rusage(who: i32): u8[] | undefined {
  let usage: u8[] = new Array(144).fill(0 as u8);
  const ok = unsafe { getrusage(who, mutPtrOf(usage[0])) };
  return ok === 0 ? usage : undefined;
}

// The little-endian word at `at`, `bytes` long.
function word(usage: Ref<u8[]>, at: usize, bytes: usize): i64 {
  let n: i64 = 0;
  for (let i: usize = 0; i < bytes; i++)
    n = n | ((usage[at + i]! as i64) << ((8 * i) as i64));
  return n;
}

// The most `who` has been resident: ru_maxrss, after its two timevals, in bytes on macOS and KiB on
// Linux.
function peakOf(who: i32): i64 {
  const usage = rusage(who);
  if (usage === undefined) return -1;
  const n = word(usage!, 32, 8);
  return process.platform === "darwin" ? n : n * 1024;
}

const PEAK_FOOTPRINT = new Atomic(-1);

function recordFootprint(fp: i64): i64 {
  const prev = PEAK_FOOTPRINT.load();
  if (fp > prev) {
    PEAK_FOOTPRINT.store(fp);
    return fp;
  }
  return prev;
}

function peakResident(): i64 {
  const ru = peakOf(SELF);
  if (process.platform === "darwin") {
    const peak = recordFootprint(process.memoryUsage().rss);
    if (peak > ru) return peak;
  }
  return ru;
}

// The user and system time fishc and the children it has waited for have taken, in ms: ru_utime
// and ru_stime, each a 64-bit tv_sec and a tv_usec read as 32 bits, as both macOS and Linux lay
// them out.
function cpuNow(): f64 {
  let total: f64 = 0;
  for (const who of [SELF, CHILDREN]) {
    const usage = rusage(who);
    if (usage === undefined) continue;
    for (const at of [0 as usize, 16 as usize])
      total +=
        (word(usage!, at, 8) as f64) * 1000 +
        (word(usage!, at + 8, 4) as f64) / 1000;
  }
  return total;
}

// What the process holds now: on macOS its physical footprint via process.memoryUsage() (counting
// compressed pages, with no subprocess), on Linux /proc/self/statm, or ps as a fallback.
function residentNow(): i64 {
  try {
    if (process.platform === "darwin") {
      const fp = process.memoryUsage().rss;
      if (fp > 0) return fp;
    }
    if (process.platform === "linux") {
      const fields = readFileSync("/proc/self/statm", "utf8").split(" ");
      return fields.length > 1 && /^\d+$/.test(fields[1]!)
        ? (Number(fields[1]!)! as i64) * 4096
        : -1;
    }
    const pid = unsafe { getpid() };
    const r = spawnSync("ps", ["-o", "rss=", "-p", `${pid}`], {
      encoding: "utf8",
    });
    const kib = r.stdout.trim();
    return r.status === 0 && /^\d+$/.test(kib)
      ? (Number(kib)! as i64) * 1024
      : -1;
  } catch (e) {
    return -1;
  }
}

function reading(): Reading {
  const rss = residentNow();
  const ru = peakOf(SELF);
  if (process.platform === "darwin") {
    const peak = recordFootprint(rss);
    return { rss, peak: peak > ru ? peak : ru };
  }
  return { rss, peak: ru };
}

export const FRONT_END = ["parse", "macros", "check", "moves", "comptime"];
// The stages FISH_MEM_STOP can name, in the order a build ends them. A body is move-checked as it is
// checked, so `moves` is when the last one has been, with the checker still live. `split` is just
// before clang starts, so a build with every object cached never reaches it. `comptime` runs inside
// the others, and flattening ends a stage named `check` before the check starts.
export const STOP_STAGES = ["parse", "moves", "check", "codegen", "split"];
// In the order a build runs them: the runtime and cached units, then the program, then the link.
export const NATIVE_STAGES = ["runtime", "compile", "link"];

export function newTimings(): Timings {
  const made: Timings = {
    ms: new Map(),
    notes: new Map(),
    inner: 0,
    objects: { built: [], cached: 0 },
    report: true,
    files: new Map(),
    names: new Map(),
    fileInner: 0,
  };
  return made;
}

function now(timings: Ref<Timings>): f64 {
  return timings.manual !== undefined ? timings.manual : performance.now();
}

// The program's type aliases and interfaces, by name, and the lifetimes each class and alias
// declares, which nothing changes once they are declared, so the checker reads them while
// changing its own state.
export type Declarations = {
  aliases: Map<string, TypeAlias>;
  interfaces: Map<string, Interface>;
  mergedInterfaces: Map<string, Map<usize, usize>>;
  mergedTypeParams: Map<string, TypeParam[][]>;
  slots: Map<string, boolean[]>;
};

export function newDeclarations(): Declarations {
  return {
    aliases: new Map<string, TypeAlias>(),
    interfaces: new Map<string, Interface>(),
    mergedInterfaces: new Map<string, Map<usize, usize>>(),
    mergedTypeParams: new Map<string, TypeParam[][]>(),
    slots: new Map<string, boolean[]>(),
  };
}

// When a timed stage started, and the time stages inside the one around it had taken by then.
export type Started = {
  timing: boolean;
  outer: f64;
  start: f64;
  cpuOuter: f64;
  cpuStart: f64;
};

// Starts timing a stage of a compilation, when it is timed.
export function timingStart(tables: Mut<Tables>): Started {
  return stageStart(tables.session);
}

// Adds a stage's own time to stage `name`, leaving out the stages inside it.
export function timingEnd(
  tables: Mut<Tables>,
  name: string,
  started: Ref<Started>,
) {
  stageEnd(tables.session, name, started);
}

// `timingStart` and `timingEnd` for a stage outside a check, timed on the session itself.
export function stageStart(session: Mut<Session>): Started {
  if (session.timings === undefined)
    return { timing: false, outer: 0, start: 0, cpuOuter: 0, cpuStart: 0 };
  const outer = session.timings.inner;
  session.timings.inner = 0;
  let cpuOuter: f64 = 0;
  let cpuStart: f64 = 0;
  if (session.timings.usage !== undefined) {
    cpuOuter = session.timings.usage.inner;
    session.timings.usage.inner = 0;
    cpuStart = cpuNow();
  }
  return {
    timing: true,
    outer,
    start: now(session.timings),
    cpuOuter,
    cpuStart,
  };
}

export function stageEnd(
  session: Mut<Session>,
  name: string,
  started: Ref<Started>,
) {
  if (!started.timing || session.timings === undefined) return;
  const spent = now(session.timings) - started.start;
  session.timings.ms.set(
    name,
    (session.timings.ms.get(name) ?? 0) + spent - session.timings.inner,
  );
  session.timings.inner = started.outer + spent;
  if (session.timings.memory !== undefined) {
    const now = reading();
    const was = session.timings.memory.get(name);
    const kept: Reading =
      was === undefined
        ? now
        : { rss: Math.max(was!.rss, now.rss), peak: now.peak };
    session.timings.memory.set(name, kept);
  }
  if (session.timings.usage !== undefined) {
    const spent = cpuNow() - started.cpuStart;
    session.timings.usage.cpu.set(
      name,
      (session.timings.usage.cpu.get(name) ?? 0) +
        spent -
        session.timings.usage.inner,
    );
    session.timings.usage.inner = started.cpuOuter + spent;
    const was = session.timings.usage.peaks.get(name);
    const own = peakResident();
    session.timings.usage.peaks.set(name, {
      own: was === undefined ? own : Math.max(was!.own, own),
      children: peakOf(CHILDREN),
    });
  }
}

// A part of a stage, timed apart while the stage keeps all of its own time.
export function partStart(session: Ref<Session>): Started {
  if (session.timings === undefined)
    return { timing: false, outer: 0, start: 0, cpuOuter: 0, cpuStart: 0 };
  return {
    timing: true,
    outer: 0,
    start: now(session.timings),
    cpuOuter: 0,
    cpuStart: 0,
  };
}

export function partEnd(
  session: Mut<Session>,
  name: string,
  started: Ref<Started>,
) {
  if (!started.timing || session.timings === undefined) return;
  session.timings.ms.set(
    name,
    (session.timings.ms.get(name) ?? 0) + now(session.timings) - started.start,
  );
}

// Starts timing a file's share of a stage, as `stageStart` does a stage.
export function fileStart(session: Mut<Session>): Started {
  if (session.timings === undefined)
    return { timing: false, outer: 0, start: 0, cpuOuter: 0, cpuStart: 0 };
  const outer = session.timings.fileInner;
  session.timings.fileInner = 0;
  return {
    timing: true,
    outer,
    start: now(session.timings),
    cpuOuter: 0,
    cpuStart: 0,
  };
}

// Adds the time since `started`, less the file shares timed inside it, to the `part` of the file
// holding source offset `at`, counting an instance when `instance`.
export function fileEnd(
  session: Mut<Session>,
  at: usize,
  part: "parse" | "check" | "codegen",
  started: Ref<Started>,
  instance = false,
) {
  if (!started.timing || session.timings === undefined) return;
  const spent = now(session.timings) - started.start;
  const own = spent - session.timings.fileInner;
  session.timings.fileInner = started.outer + spent;
  const base = at - (at % (FILE_SPAN as usize));
  const was = session.timings.files.get(base);
  let cost: FileCost =
    was === undefined
      ? { parse: 0, check: 0, codegen: 0, instances: 0 }
      : {
          parse: was!.parse,
          check: was!.check,
          codegen: was!.codegen,
          instances: was!.instances,
        };
  if (part === "parse") cost.parse += own;
  else if (part === "check") cost.check += own;
  else cost.codegen += own;
  if (instance) cost.instances++;
  session.timings.files.set(base, cost);
}

// Each file's costs, costliest first, named as the program writes them; std's prelude is in no
// file of the program.
export function fileCosts(
  timings: Ref<Timings>,
): ({ file: string } & FileCost)[] {
  let out: ({ file: string } & FileCost)[] = [];
  for (const [base, c] of timings.files)
    out.push({
      file: timings.names.get(base) ?? "<fish std>",
      parse: c.parse,
      check: c.check,
      codegen: c.codegen,
      instances: c.instances,
    });
  out.sort(
    (a, b) => b.parse + b.check + b.codegen - (a.parse + a.check + a.codegen),
  );
  return out;
}

// The `shown` costliest files, one line each, and how many more there are.
export function formatFiles(timings: Ref<Timings>, shown: usize): string {
  const costs = fileCosts(timings);
  if (costs.length === 0) return "";
  const ms = (n: f64) => `${n.toFixed(1)} ms`.padStart(13);
  let out = `${"file".padEnd(32)}${"parse".padStart(13)}${"check".padStart(13)}${"codegen".padStart(13)}${"instances".padStart(11)}\n`;
  for (let i: usize = 0; i < costs.length && i < shown; i++) {
    const c: Ref<{ file: string } & FileCost> = costs[i]!;
    out += `${c.file.padEnd(32)}${ms(c.parse)}${ms(c.check)}${ms(c.codegen)}${`${c.instances}`.padStart(11)}\n`;
  }
  if (costs.length > shown)
    out += `${costs.length - shown} more files; --timings-json <path> lists every one\n`;
  return out;
}

// Strips generic type arguments (`<...>`) from a function or method name so instantiations of a
// generic class method (e.g. `Box<i64>.get` and `Box<string>.get`) aggregate under `Box.get`.
export function functionDisplayName(name: string): string {
  if (!name.includes("<")) return name.clone();
  let out = "";
  let depth: i64 = 0;
  let from: i64 = 0;
  const len = name.length as i64;
  for (let i: i64 = 0; i < len; i++) {
    const c = name.charCodeAt(i as usize);
    if (c === 60) {
      if (depth === 0) out += name.slice(from, i);
      depth++;
    } else if (c === 62 && depth > 0) {
      depth--;
      if (depth === 0) from = i + 1;
    }
  }
  if (depth === 0 && from < len) out += name.slice(from);
  return out;
}

// Starts timing a function's share of check or codegen when `--timings=functions` is active.
// Costs nothing (no clock call, no allocation) when `session.timings.functions` is undefined.
export function fnStart(session: Mut<Session>): Started {
  if (session.timings === undefined || session.timings.functions === undefined)
    return { timing: false, outer: 0, start: 0, cpuOuter: 0, cpuStart: 0 };
  const outer = session.timings.functions.inner;
  session.timings.functions.inner = 0;
  return {
    timing: true,
    outer,
    start: now(session.timings),
    cpuOuter: 0,
    cpuStart: 0,
  };
}

// Adds the time since `started`, less any inner functions timed inside it, to `name` in the file
// holding source offset `at`, counting an instance for `part`.
export function fnEnd(
  session: Mut<Session>,
  at: usize,
  name: string,
  part: "check" | "codegen",
  started: Ref<Started>,
  countInstance = true,
) {
  if (
    !started.timing ||
    session.timings === undefined ||
    session.timings.functions === undefined
  )
    return;
  const spent = now(session.timings) - started.start;
  const own = spent - session.timings.functions.inner;
  session.timings.functions.inner = started.outer + spent;
  const base = at - (at % (FILE_SPAN as usize));
  const fnName = functionDisplayName(name);
  const key = `${base}:${fnName}`;
  const was = session.timings.functions.costs.get(key);
  let entry: FunctionEntry =
    was === undefined
      ? {
          name: fnName,
          base,
          check: 0,
          codegen: 0,
          checked: 0,
          emitted: 0,
        }
      : {
          name: was!.name.clone(),
          base: was!.base,
          check: was!.check,
          codegen: was!.codegen,
          checked: was!.checked,
          emitted: was!.emitted,
        };
  if (part === "check") {
    entry.check += own;
    if (countInstance) entry.checked++;
  } else {
    entry.codegen += own;
    if (countInstance) entry.emitted++;
  }
  session.timings.functions.costs.set(key, entry);
}

// Each function's costs, costliest first by check + codegen time.
export function functionCosts(timings: Ref<Timings>): FunctionCost[] {
  if (timings.functions === undefined) return [];
  let out: FunctionCost[] = [];
  for (const [_, c] of timings.functions!.costs) {
    const instances = c.checked > c.emitted ? c.checked : c.emitted;
    out.push({
      name: c.name.clone(),
      file: timings.names.get(c.base) ?? "<fish std>",
      check: c.check,
      codegen: c.codegen,
      total: c.check + c.codegen,
      instances,
    });
  }
  out.sort((a, b) => b.total - a.total);
  return out;
}

// The `shown` costliest functions, one line each, and how many more there are.
export function formatFunctions(timings: Ref<Timings>, shown: usize): string {
  const costs = functionCosts(timings);
  if (costs.length === 0) return "";
  const ms = (n: f64) => `${n.toFixed(1)} ms`.padStart(13);
  let out = `${"function".padEnd(32)}${"check".padStart(13)}${"codegen".padStart(13)}${"total".padStart(13)}${"instances".padStart(11)}  file\n`;
  for (let i: usize = 0; i < costs.length && i < shown; i++) {
    const c: Ref<FunctionCost> = costs[i]!;
    out += `${c.name.padEnd(32)}${ms(c.check)}${ms(c.codegen)}${ms(c.total)}${`${c.instances}`.padStart(11)}  ${c.file}\n`;
  }
  if (costs.length > shown)
    out += `${costs.length - shown} more functions; --timings-json <path> lists every one\n`;
  return out;
}

// Runs `run`, adding its own time to stage `name` when timing.
/** @throws {CompileError} */
export function timed<T>(
  timings: Timings | undefined,
  name: string,
  run: Timed<T>,
): T {
  if (timings === undefined) return run();
  const outer = timings.inner;
  timings.inner = 0;
  const start = now(timings);
  try {
    return run();
  } finally {
    const spent = now(timings) - start;
    timings.ms.set(name, (timings.ms.get(name) ?? 0) + spent - timings.inner);
    timings.inner = outer + spent;
  }
}

// One line per stage of `stages`, in that order, a stage that never ran as 0.0, then the total.
export function formatTimings(
  timings: Ref<Timings>,
  stages: Ref<string[]>,
  total: f64,
): string {
  const line = (name: string, ms: f64, note?: string) =>
    `${name.padEnd(9)}${ms.toFixed(1).padStart(9)} ms${note !== undefined ? ` (${note})` : ""}\n`;
  return (
    stages
      .map((s) => line(s, timings.ms.get(s) ?? 0, timings.notes.get(s)))
      .join("") + line("total", total)
  );
}

// FISH_MEM's table: for each stage that ran, in order, what the process held as it ended.
export function formatMemory(
  memory: Ref<Map<string, Reading>>,
  stages: Ref<string[]>,
): string {
  const mib = (n: i64) =>
    (n < 0 ? "?" : `${((n as f64) / 1048576).toFixed(1)} MiB`).padStart(14);
  const label = process.platform === "darwin" ? "footprint" : "resident";
  let out = `${"stage".padEnd(12)}${label.padStart(14)}${"peak".padStart(14)}\n`;
  for (const s of stages) {
    const r = memory.get(s);
    if (r !== undefined)
      out += `${s.padEnd(12)}${mib(r!.rss)}${mib(r!.peak)}\n`;
  }
  const end = reading();
  return out + `${"end".padEnd(12)}${mib(end.rss)}${mib(end.peak)}\n`;
}

// FISH_USAGE's table: for each stage that ran, in order, its own CPU time and the peaks as it ended.
export function formatUsage(usage: Ref<Usage>, stages: Ref<string[]>): string {
  const mib = (n: i64) =>
    (n < 0 ? "?" : `${((n as f64) / 1048576).toFixed(1)} MiB`).padStart(14);
  let out = `${"stage".padEnd(12)}${"cpu".padStart(14)}${"peak".padStart(14)}${"children".padStart(14)}\n`;
  for (const s of stages) {
    const p = usage.peaks.get(s);
    if (p !== undefined)
      out += `${s.padEnd(12)}${`${(usage.cpu.get(s) ?? 0).toFixed(1)} ms`.padStart(14)}${mib(p!.own)}${mib(p!.children)}\n`;
  }
  return out;
}

// libc's `exit`, not `process.exit`: that marks the program abandoned, and a `--leaks` build's
// runtime then reports nothing of what is live.
declare function exit(status: i32): void;

// Ends the process here when FISH_MEM_STOP names `stage`, which has just ended, after FISH_MEM's
// table: what a `--leaks` build of fishc then reports as leaked is what the stage left live.
export function stopAfter(session: Ref<Session>, stage: string): void {
  if (session.timings === undefined || session.timings.stop !== stage) return;
  if (session.timings.memory !== undefined)
    process.stderr.write(
      formatMemory(session.timings.memory!, [...FRONT_END, "codegen", "split"]),
    );
  if (session.timings.tables !== undefined)
    process.stderr.write(session.timings.tables!);
  console.error(`fishc: stopped after ${stage}, as FISH_MEM_STOP asked`);
  unsafe {
    exit(0);
  }
}

// Which cached objects a build made and how many it reused, as the runtime stage's note. The
// program's file units are counted rather than named, since a large program has hundreds.
export function objectsNote(timings: Ref<Timings>): string {
  let named: string[] = [];
  let files: usize = 0;
  for (const b of timings.objects.built) {
    if (b.startsWith("file-")) files++;
    else named.push(b.clone());
  }
  if (files > 0) named.push(`${files} file unit${files === 1 ? "" : "s"}`);
  const cachedNote = `${timings.objects.cached} cached`;
  return named.length > 0
    ? `built ${named.join(", ")}; ${cachedNote}`
    : cachedNote;
}

export type Category = "AstExpr" | "AstStmt" | "AstType";

// The Ast type each category of node is.
export type Categories = { AstExpr: Type; AstStmt: Type; AstType: Type };

// A quote's tree as parsed: an expression, a statement or a type.
export type QuoteTree =
  | { of: "expr"; node: Expr }
  | { of: "stmt"; node: Stmt }
  | { of: "typeNode"; node: TypeNode };

// `asExpressions` are the splices written as statements that are expressions, each the
// expression of its statement, as `e;` is; `names` are those where a name goes, each taking an
// identifier's name; `listed` are the splices written as statements in a list of statements, and
// `lists` those of them that splice an `AstStmt[]`, its statements put in the list in its place.
export type Quote = {
  tree: QuoteTree;
  category: Category;
  holes: Expr[];
  asExpressions: Set<usize>;
  names: Set<usize>;
  listed: Set<usize>;
  lists: Set<usize>;
};

// While a macro runs: the private names of the top-level declarations its quotes make, known to
// all of them; the names each file declares or imports, which a quote written there means
// wherever its expansion lands; the spellings that pin them, `name-fsh<file>`, which the linker
// gives the declaration the name means in that file; and the names of the program's enum
// members, which a bare name in a quoted match means rather than binds. A fresh name is a name
// with the expansion's `suffix`, noted in `made` for the compilation's made-up names. Each name
// the decorated declaration's file declares or imports has the declaration it refers to in
// `declarations`, for std:comptime's `declarationOf`.
export type Hygiene = {
  declared: Map<string, string>;
  namesIn: Map<usize, Set<string>>;
  pins: Set<string>;
  members: Set<string>;
  suffix: string;
  made: Set<string>;
  declarations: Map<string, Stmt>;
};

// The names left free in a quote, each with the spelling it was given there, for a quote it is
// spliced into to bind.
export type Free = Map<string, string>;

// An object or a class instance, its fields by name (a base's among them).
// A quote's value, and a clone of one, holds `quote`, naming its entries in the quote tables.
export type Record = {
  kind: "record";
  type: ObjectType | ClassType;
  fields: Map<string, Value>;
  quote?: usize;
};

// `storage`, stamped while `fishc test --check-unsafe` runs when a raw pointer is first taken into
// the array, names its buffer: growing, shrinking or replacing the array leaves it unstamped, so a
// pointer taken before then is known to dangle.
export type Items = {
  kind: "array";
  items: Value[];
  quote?: usize;
  storage?: usize;
};

// A data-carrying enum's member and its payload.
export type Variant = { kind: "variant"; type: VariantType; args: Value[] };

// An Atomic or a Lock a top-level const holds: a global the program changes at run time, made
// while compiling but never used then.
export type Interior = { kind: "interior"; value: Value };

// A Map, a Set (each value undefined) or a dictionary: its entries in the order they were made,
// by a string naming the key, as JavaScript's Map compares keys by value.
export type Table = {
  kind: "map";
  type: MapType;
  entries: Map<string, [Value, Value]>;
};

// A value in a union, and which member it is, as the program's tag says.
export type Member = { kind: "member"; type: Type; value: Value };

// A step from a value into one of its parts: a field by name, or an element by index.
export type Step =
  { kind: "field"; name: string } | { kind: "element"; index: bigint };

// Where a value lives, as a `Mut` holds it: reading and writing go through to it. Values are
// owned trees, so a local's place, or a temporary's, is its frame and the steps into it. A
// string's character can't be written. An element's or character's index was checked against
// the length when the place was taken, `before` counting a rest tuple's fixed elements. An
// accessor's runs its getter and setter, which only the interpreter can; one read through a Dyn is
// `through` the type its interface declares, and has neither where the value keeps a field.
export type Place =
  | { kind: "place"; of: "local"; frame: usize; local: LocalId; path: Step[] }
  | { kind: "place"; of: "temp"; frame: usize; index: usize; path: Step[] }
  | {
      kind: "place";
      of: "accessor";
      self: Place;
      name: string;
      getter: InstanceId | undefined;
      setter: InstanceId | undefined;
      through?: Type;
      at: Span;
    }
  | {
      kind: "place";
      of: "char";
      text: string;
      index: bigint;
      length: bigint;
      before: bigint;
      at: Span;
    };

// A raw pointer while `fishc test --check-unsafe` interprets unsafe code: the place it points into,
// an array's when `inArray` and the value's own otherwise, or none for a null pointer; the element
// it is at and how many the allocation holds; the serial of the call the place lives in, as a
// returned call's frame index is used again; the array's storage stamp; and the size and alignment
// of what it points at, which an address made from it counts bytes by.
export type PointerAt = {
  to: Place | undefined;
  inArray: boolean;
  index: bigint;
  length: bigint;
  serial: usize;
  storage: usize;
  size: bigint;
  align: bigint;
};
// Held in a one-element array, so a Value is no larger than its other members: the interpreter's
// frames hold many, and how deep comptime calls can nest depends on their size.
export type Pointer = { kind: "pointer"; at: PointerAt[] };

// A value while compiling: an integer as a bigint, a float as a number, a boolean, a string,
// null for an empty Option, or an aggregate. Objects are values in Fish, moved rather than shared,
// so a JS reference stands for one.
export type Value =
  | bigint
  | f64
  | boolean
  | string
  | null
  | undefined
  | Record
  | Items
  | Variant
  | Interior
  | Table
  | Member
  | Place
  | Pointer;

export type Kind = "Map" | "Set" | "Array" | "Promise" | "Error" | "RawJSON";

// Whether a member of `v` has key `x`, for `"x" in v`: "both" when its `x` is optional, since a
// value may have left it out.
export type Verdict = "yes" | "no" | "both";
