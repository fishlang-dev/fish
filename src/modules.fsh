import { createHash } from "std:crypto";
import {
  existsSync,
  readdirSync,
  readFileSync,
  realpathSync,
  statSync,
} from "std:fs";
import { didYouMean, nearest } from "./suggest.fsh";
import { basename, dirname, join, relative, resolve } from "std:path";
import { pathToFileURL } from "std:url";
import {
  buildFor,
  fileEnd,
  fileStart,
  scriptSettings,
  type BuildInfo,
  type Compilation,
  type ModuleExport,
  type ReadsAt,
} from "./compilation.fsh";
import {
  dependencyLib,
  dependencyOf,
  packageOf,
  resolvePackages,
  type Package as FishPackage,
} from "./dependencies.fsh";
import { catalogued, CompileError, type Source } from "./diag.fsh";
import { message } from "./messages.fsh";
import { NODE_MODULES } from "./noderesolve.fsh";
import {
  discoverNpmTsForSpecifier,
  insideTsFile,
  lookupNpmNativeLock,
  npmLockRootFor,
  npmSourceDigest,
  writeNpmNativeLock,
  type NpmCompileMode,
  type NpmNativeRecord,
} from "./npm_native_lock.fsh";
import { jsDeclaration, jsOverloads, referenced } from "./js.fsh";
import {
  DeclarationReader,
  findTypings,
  type Declared,
  type Exports,
} from "./typings.fsh";
import {
  parse,
  parseExpression,
  parseRecovering,
  type ClassMember,
  type ClassNode,
  type Declarator,
  type EnumMember,
  type Expr,
  type Func,
  type Interface,
  type MatchArm,
  type ObjectProp,
  type Param,
  type Pattern,
  type PatternProp,
  type Span,
  type Specifier,
  type Stmt,
  type SwitchCase,
  type TupleElement,
  type TypeAlias,
  type TypeMember,
  type TypeNode,
  type TypeParam,
} from "./parser.fsh";
import { fishFiles } from "./fmt.fsh";
import {
  aliasedSpecifier,
  CURRENT_EDITION,
  i18nSourceOf,
  MANIFEST,
  readsFor,
  type Edition,
  type RustDependency,
} from "./manifest.fsh";
import type { Reads } from "./reads.fsh";
import { HANDLE, RUST_NAME, rustSymbol, type RustTables } from "./rust.fsh";
import {
  bunOnly,
  CRYPTO,
  CRYPTO_OPENSSL_NAMES,
  ENGINE_HOOK,
  STD,
  STD_MODULES,
  STD_NAME_ONLY,
  STD_ONLY,
  STD_SOURCE,
  STD_VALUES,
  stdModule,
  stdModuleNames,
} from "./std.fsh";
import { editionOf, refuseCompat } from "./migrate.fsh";
import { lowerRcEdition } from "./refcounted.fsh";
import { lowerZod } from "./zod.fsh";
import {
  copied,
  copySpace,
  importNamespaces,
  INTL_MEMBERS,
  lowerNamespaces,
  memberPath,
  qualifyIntl,
  reexportSpaces,
  shownPath,
  type Reexported,
  type Space as NamespaceSpace,
  type Spaces as Namespaces,
} from "./namespaces.fsh";
import {
  bindings,
  boundNames as boundIn,
  Edits,
  isEncoding,
  joined,
  namesOf,
  renameIn,
  scopedWalk,
  type Scoping,
} from "./scoping.fsh";
import { unsupported } from "./unsupported.fsh";
import { lowerDynamicImports, lowerImportTypes } from "./dynimports.fsh";
import {
  findNodeWorkerEntry,
  lowerNodeWorkers,
  lowerWorkerSpawns,
  nodeWorkerCalls,
  startNodeWorkers,
  startWorkers,
  workerCalls,
  type NodeWorkerEntry,
  type WorkerCall,
} from "./workers.fsh";
import {
  dup,
  forEachChild,
  nextId,
  someNode,
  reborrowNode,
  NodeMap,
  Rewrites,
  shiftSpansStmt,
  shiftSpansStmts,
  walk,
  type AnyNode,
  type Ids,
} from "./nodes.fsh";
import {
  cloneClassMember,
  cloneExpr,
  cloneStmt,
  cloneTypeNode,
  rebuiltStmts,
  type Replacements,
} from "./rebuild.fsh";
import { quoteTree, type QuoteValue } from "./walk.fsh";
import { FILE_SPAN } from "./program.fsh";
import {
  callsMain,
  evaluationOrder,
  makings,
  runsAtStartUp,
  startUp,
} from "./startup.fsh";
import { clientSource, clientStatements } from "./apiclient.fsh";
import { buildFacts, buildModule } from "./target.fsh";
import { catalogModule, type LocaleText } from "./i18n.fsh";
import {
  lowerAssetCalls,
  lowerStaticEmbeds,
  newFingerprintedAssets,
  type FingerprintedAssets,
} from "./embeds.fsh";
import { lowerFrontend } from "./frontend.fsh";
import { lowerMemos } from "./memo.fsh";
import { lowerStates } from "./states.fsh";

// A program spread over files: the entry and every file it imports, each parsed once with its own
// offset range, so a position anywhere in the program says which file it is in.

// `targets` is the file each import and re-export names.
// `globals`: the std modules a file names as globals, as `os` in `os.hostname()`, without
// importing them.
// `whole`: a package's module an import names whole, as a namespace, reached through its name.
// `owner`: on a Fish package's lib, the package, whose other files' exports are private to it.
// `pkg`: the directory of the Fish package a file belongs to, when the program has a fish.toml.
// `rc`: the file is in the reference-counted edition, and was lowered as it loaded.
// `embedded`: a file imported as JSON, text or bytes, its statements the default export of its value,
// or as an OpenAPI document, its statements the client it describes.
// `spaces`: the namespaces the file exports, by path; `spaced`: the file declares or imports
// namespaces, which loading lowered.
// The module each import and re-export names, by the statement; named apart so the type can hold
// the module type it is part of.
export type Targets = NodeMap<Stmt, Module>;
// `stripped`: a build left out the file's tests, fuzz targets or benchmarks, which its imports may
// serve alone.
export type Module = {
  path: string;
  file: string;
  base: usize;
  src: string;
  statements: Stmt[];
  targets: Targets;
  globals: Map<string, Module>;
  whole?: boolean;
  owner?: { name: string; dir: string; lib: string };
  pkg?: string;
  rc?: true;
  spaces?: Namespaces;
  spaced?: true;
  stripped?: true;
  embedded?: true;
  // Whether it is a program's file with macros or decorators, which may still declare or drop names
  // it uses.
  expands?: true;
  // Names read or dropped by folded `comptime` `std:build` branches, so they stay marked used.
  foldedUsed?: Set<string>;
};
// `packages`: each package specifier the program imports, by the directory its import resolves
// from, its index naming it in the bundle.
export type Package = { specifier: string; dir: string; at: Span };
// `rust`: each Rust crate the program imports, with the directory of the Fish package listing it.
// `links` is what linking made of each file, kept once the program is linked.
// `fish` is the program's Fish packages, its own first, when it has a fish.toml.
// `startUp` says some file has top-level code that runs before `main`.
export type Loaded = {
  modules: Module[];
  sources: Source[];
  packages: Package[];
  rust: RustCrate[];
  links?: Linked[];
  fish?: FishPackage[];
  startUp?: "sync" | "async";
  written?: MacroCode[];
  // The files, by index, holding code the program's macros ran as they were expanded.
  macroFiles?: usize[];
};
// Code the macro at `start`..`end` in the module at `by` wrote into another package's file, at `at`:
// what it made, and what it was given, its arguments among it.
export type MacroCode = {
  name: string;
  by: usize;
  at: usize;
  start: usize;
  end: usize;
  code: Stmt[];
  given: Stmt[];
  args: Expr[];
};
export type RustCrate = { dependency: RustDependency; dir: string };

// What reads a file the program imports before the disk does: an editor's unsaved text, or
// undefined for a file it doesn't hold.
type Reader = ((path: string) => string | undefined) | undefined;
type Namespace = Extract<Stmt, { kind: "namespace" }>;
// What an import from a package is gathering: the declarations of the names it imports, each by
// the name it is declared under here, and the names those refer to, still to declare.
type Gathering = {
  reader: DeclarationReader;
  specifier: string;
  index: usize;
  statements: Stmt[];
  declaredHere: Map<string, Declared>;
  pending: { declared: Declared; name: string }[];
  // The name the package exports each declaration under, by where it is declared.
  exportedAs: Map<string, string>;
  // The classes declared here for the first time, and the modules of those declared before.
  classes: { key: string; name: string }[];
  targets: Targets;
};

// Where a package declares something, which is the same whichever import reaches it.
function declaredAt(d: Ref<Declared>): string {
  return `${d.file}:${d.at.start}`;
}

/** @throws {IoError} */
function readWith(read: Ref<Reader>, path: string): string {
  const given = read !== undefined ? read(path) : undefined;
  return given !== undefined ? given : readFileSync(path, "utf8");
}

// An entry named `memory:<name>` is only the text given for it, with no file or package around
// it, as a program written in the playground is: it may import std's modules and nothing else.
export const MEMORY = "memory:";

// The module a program's build script gives the source of, and the script: `build.fsh` in the
// directory of the entry package's fish.toml, whose `export function build(): string` runs while
// compiling, as in `import { VERSION } from "build:"`.
export const BUILD_MODULE = "build:";
export const BUILD_SCRIPT = "build.fsh";

// Loads `entry`, given as `src` when it is already read, and every file it imports, each read by
// `read`, before the disk: an editor's unsaved text is newer than the disk's. The program's files are noted in the
// compilation's `files`.
/** @throws {CompileError | Error | IoError} */
export function load(
  compilation: Mut<Compilation>,
  entry: string,
  src: string = readFileSync(entry, "utf8"),
  read?: (path: string) => string | undefined,
  fish?: FishPackage[],
): Loaded {
  let loader = new Loader(
    entry,
    fish !== undefined
      ? fish
      : entry.startsWith(MEMORY)
        ? undefined
        : resolvePackages(entry, compilation.session.locking),
  );
  if (compilation.session.nativeNpmRoots !== undefined) {
    for (const root of compilation.session.nativeNpmRoots!)
      loader.addNativeNpmRoot(root);
  }
  try {
    loader.visit(compilation, read, entry, src, entry);
  } catch (e) {
    if (e instanceof CompileError) e.sources = withStd(loader.sources);
    throw e;
  }
  withoutUnusedOpenSsl(loader.modules);
  try {
    for (let i: usize = 0; i < loader.modules.length; i++) {
      const modPath = loader.modules[i]!.path;
      if (
        modPath.startsWith("std:") ||
        modPath.startsWith("dts:") ||
        modPath.startsWith("pkg:") ||
        modPath.startsWith("rust:")
      )
        continue;
      lowerAssetCalls(
        compilation.ids,
        loader.modules[i]!.statements,
        loader.assets,
      );
    }
  } catch (e) {
    if (e instanceof CompileError) e.sources = withStd(loader.sources);
    throw e;
  }
  if (loader.workers.length > 0) {
    let at: usize[] = [];
    for (const key of loader.workers)
      at.push(loader.modules.findIndex((m) => m.path === key) as usize);
    const std = loader.modules.findIndex(
      (m) => m.path === "std:worker",
    ) as usize;
    try {
      startWorkers(compilation.ids, loader.modules[0]!.statements, at, std);
    } catch (e) {
      if (e instanceof CompileError) e.sources = withStd(loader.sources);
      throw e;
    }
  }
  if (loader.nodeWorkers.length > 0) {
    let entries: NodeWorkerEntry[] = [];
    for (let num: usize = 0; num < loader.nodeWorkers.length; num++) {
      const key = loader.nodeWorkers[num]!;
      const mod = loader.modules.findIndex((m) => m.path === key) as usize;
      const found = findNodeWorkerEntry(
        loader.modules[mod]!.statements,
        mod,
        num,
      );
      if (found !== undefined) entries.push(found);
    }
    const std = loader.modules.findIndex(
      (m) => m.path === "std:worker_threads",
    ) as usize;
    if (entries.length > 0 && std < loader.modules.length) {
      try {
        startNodeWorkers(
          compilation.ids,
          loader.modules[0]!.statements,
          entries,
          std,
        );
      } catch (e) {
        if (e instanceof CompileError) e.sources = withStd(loader.sources);
        throw e;
      }
    }
  }
  for (const m of loader.modules) {
    const enabled =
      m.pkg === undefined || loader.fish === undefined
        ? undefined
        : loader.fish!.find((p) => p.dir === m.pkg)?.manifest.unstable;
    const std = m.path.startsWith("std:");
    // Only a file of the program has a package to take its edition from: a declaration file,
    // a package's JS or a crate's module is keyed by a name, not a path.
    const named = /^(?:std|dts|pkg|rust|build):/.test(m.path);
    const edition =
      named || m.embedded === true
        ? CURRENT_EDITION
        : loader.editionAt(m.path, m.src);
    compilation.files.push({
      base: m.base,
      file: m.base === 0 ? basename(entry) : m.file,
      path: named ? undefined : m.path,
      src: m.src,
      std,
      pkg: m.pkg,
      unstable: enabled === undefined ? undefined : [...enabled!],
      edition: edition === CURRENT_EDITION ? undefined : edition,
    });
  }
  const reads = readsFor(loader.modules.map((m) => m.path));
  let at: ReadsAt = [];
  for (let i: usize = 0; i < loader.modules.length; i++) {
    let entry: { base: usize; reads?: Reads } = {
      base: loader.modules[i]!.base,
    };
    if (reads[i] !== undefined) entry.reads = reads[i]!.clone();
    at.push(entry);
  }
  at.sort((a, b) => (a.base < b.base ? -1 : a.base > b.base ? 1 : 0));
  compilation.readsAt = at;
  if (compilation.session.timings !== undefined)
    for (const f of compilation.files)
      compilation.session.timings!.names.set(f.base, f.file.clone());
  // std's text sits past every file's, so it goes last, where an offset past them finds it.
  const sources = withStd(loader.sources);
  return {
    modules: loader.modules,
    sources,
    packages: loader.packages,
    rust: loader.rust,
    fish: loader.fish,
  };
}

// std:crypto's OpenSSL half, past CRYPTO in its text, is dropped unless a file using the module
// names one of its declarations or re-exports the module whole, so its calls don't link OpenSSL.
function withoutUnusedOpenSsl(modules: Mut<Module[]>): void {
  let at: usize | undefined = undefined;
  for (let i: usize = 0; i < modules.length; i++)
    if (modules[i]!.path === "std:crypto") at = i;
  if (at === undefined) return;
  let wanted = false;
  for (const m of modules) {
    if (wanted) break;
    let using = m.globals.has("crypto");
    for (const s of m.statements) {
      const specifier = specifierOf(s);
      if (specifier === undefined || stdModule(specifier) !== "crypto")
        continue;
      using = true;
      if (s.kind === "exportAll") wanted = true;
      if (s.kind === "import" && s.named !== undefined)
        for (const sp of s.named)
          if (CRYPTO_OPENSSL_NAMES.has(sp.name)) wanted = true;
      if (s.kind === "exportNamed")
        for (const sp of s.specifiers)
          if (CRYPTO_OPENSSL_NAMES.has(sp.name)) wanted = true;
    }
    // A std module must import what it uses of the OpenSSL half by name: its other names, as
    // std:auth's own, don't count.
    if (!using || wanted || m.path.startsWith("std:")) continue;
    walk({ of: "stmts", node: m.statements }, (n) => {
      const name =
        n.of === "expr" && n.node.kind === "ident"
          ? n.node.name
          : n.of === "expr" && n.node.kind === "member"
            ? n.node.name
            : n.of === "typeNode" && n.node.kind === "ref"
              ? n.node.name
              : undefined;
      if (name !== undefined && CRYPTO_OPENSSL_NAMES.has(name)) wanted = true;
    });
  }
  if (wanted) return;
  const cut = modules[at!]!.base + CRYPTO.length;
  modules[at!]!.statements = modules[at!]!.statements.filter(
    (s) => s.start < cut,
  );
}

function withStd(sources: Ref<Source[]>): Source[] {
  let out: Source[] = [];
  for (const s of sources) out.push({ base: s.base, src: s.src, file: s.file });
  out.push({ base: STD.base, src: STD.src, file: STD.file });
  return out;
}

// A program's files as loading finds them, each by the key it is known by: its real path, or
// `std:`, `dts:`, `pkg:` or `rust:` and a name for one that isn't a file of the program.
// Canonical path of `path`, falling back to canonicalizing its parent directory when `path` is
// an unsaved file that does not exist on disk yet.
function realPathOr(path: string): string {
  try {
    return realpathSync(path);
  } catch (_e) {
    try {
      return join(realpathSync(dirname(path)), basename(path));
    } catch (_e2) {
      return resolve(path);
    }
  }
}

class Loader {
  entry: string;
  fish: FishPackage[] | undefined;
  modules: Module[] = [];
  sources: Source[] = [];
  byPath: Map<string, Module> = new Map<string, Module>();
  // `packages`: each package specifier imported, by the directory its import resolves from.
  packages: Package[] = [];
  // The module each class or interface of a package is declared in, by where the package declares
  // it, and the name that module exports it under. Every other import of it takes it from there,
  // since one declared again would be another type.
  packageClasses: Map<string, { from: Module; name: string }> = new Map();
  // Each file's `declare module "rust:<crate>"` blocks, by its real path, and the crates imported.
  rustBlocks: Map<string, Namespace[]> = new Map<string, Namespace[]>();
  // What each file with blocks names at its top level, which an interface a Rust type implements
  // is named through.
  rustScopes: Map<string, RustScope> = new Map<string, RustScope>();
  rust: RustCrate[] = [];
  // The real path of each module a `spawnWorker` call runs, by its worker number.
  workers: string[] = [];
  // The real path of each module a `new Worker(path)` call from node:worker_threads runs.
  nodeWorkers: string[] = [];
  // Fingerprinted static assets registered by `router.static(..., { embed: true, fingerprint: true })`.
  assets: FingerprintedAssets = newFingerprintedAssets();
  // Real paths of npm package directories whose `.ts` sources compile natively as Fish modules.
  nativeNpmRoots: string[] = [];

  constructor(entry: string, fish: FishPackage[] | undefined) {
    this.entry = entry;
    this.fish = fish;
  }

  addNativeNpmRoot(this: Mut<this>, dir: string): void {
    const real = realPathOr(dir);
    for (const existing of this.nativeNpmRoots)
      if (existing === real) return;
    this.nativeNpmRoots.push(real);
  }

  nativeNpmRootOf(this: Ref<this>, key: string): string | undefined {
    if (this.nativeNpmRoots.length === 0) return undefined;
    const real = realPathOr(key);
    for (const root of this.nativeNpmRoots) {
      if (real === root || real.startsWith(`${root}/`)) return root;
    }
    return undefined;
  }

  isNativeNpmFile(this: Ref<this>, key: string): boolean {
    return this.nativeNpmRootOf(key) !== undefined;
  }

  /** @throws {CompileError | Error | IoError} */
  std(
    this: Mut<this>,
    cx: Mut<Compilation>,
    read: Ref<Reader>,
    name: string,
  ): Module {
    if (name === "build") {
      const info: BuildInfo =
        cx.session.build !== undefined
          ? buildFor(cx.session.build, undefined, cx.session.build!.release)
          : { triple: "", release: false, flags: [] };
      return this.visit(
        cx,
        read,
        "std:build",
        buildModule(info),
        "std:build",
        true,
      );
    }
    const text = STD_MODULES[name];
    return this.visit(
      cx,
      read,
      `std:${name}`,
      text !== undefined ? text : "",
      name === "Bun" ? "bun" : name.startsWith("bun:") ? name : `std:${name}`,
      true,
    );
  }

  /** @throws {CompileError | Error | IoError} */
  visit(
    this: Mut<this>,
    cx: Mut<Compilation>,
    read: Ref<Reader>,
    path: string,
    text: string,
    name: string,
    std = false,
  ): Module {
    // A program's own file may be named `std:x.fsh`; its key is a full path, and it is shown apart.
    const file = !std && name.startsWith("std:") ? `./${name}` : name;
    const memory = path.startsWith(MEMORY) || path === BUILD_MODULE;
    if (!std && !memory) cx.looked.push(resolve(path));
    const key = std || memory ? path : realPathOr(path);
    const known = this.byPath.get(key);
    if (known !== undefined) return known;
    const base = this.modules.length * (FILE_SPAN as usize);
    if (base > 0) this.sources.push({ base, src: text, file });
    if (text.length >= (FILE_SPAN as usize))
      throw catalogued("E0909", "modules.fileTooLarge", [file], base, base);
    let parsed: Stmt[];
    try {
      // A TS-compat file isn't compiled, whether or not it parses.
      if (!std) refuseCompat(text, this.packaged(key));
      const parsing = fileStart(cx.session);
      if (cx.syntax !== undefined && !std) {
        let made = parseRecovering(text, cx.ids);
        parsed = made.program;
        let all: CompileError[] = cx.syntax!.map((x) => x.clone());
        while (made.errors.length > 0) {
          let e = made.errors.shift()!;
          shiftError(e, base);
          all.push(e);
        }
        cx.syntax = all;
      } else parsed = parse(text, cx.ids);
      fileEnd(cx.session, base, "parse", parsing);
    } catch (e) {
      // A parse or edition error's position is in its own file's text.
      if (e instanceof CompileError) shiftError(e, base);
      throw e;
    }
    if (base > 0) shiftSpansStmts(parsed, base);
    if (!std) lowerImportMeta(cx.ids, parsed, key, this.modules.length === 0);
    if (!std) lowerCommonJs(parsed);
    const foldedUsed = std
      ? undefined
      : foldBuildConditions(cx.ids, parsed, cx.session.build);
    // Only a file whose text holds `import(` can hold a dynamic import or an import type, so no
    // other file is walked for them.
    if (!std && /\bimport\s*\(/.test(text)) {
      lowerImportTypes(cx.ids, parsed);
      lowerDynamicImports(cx.ids, parsed);
    }
    if (!std && /\b(?:spawnWorker|workerPool)\b/.test(text)) {
      const calls = workerCalls(parsed);
      let numbers: usize[] = [];
      for (const c of calls) numbers.push(this.workerNumber(cx, path, c));
      lowerWorkerSpawns(cx.ids, parsed, calls, numbers);
    }
    if (!std && /\bWorker\b/.test(text)) {
      const calls = nodeWorkerCalls(parsed);
      if (calls.length > 0) {
        let numbers: usize[] = [];
        for (const c of calls) numbers.push(this.nodeWorkerNumber(cx, path, c));
        lowerNodeWorkers(cx.ids, parsed, calls, numbers);
      }
    }
    if (!std) lowerZod(cx.ids, parsed);
    if (!std && !memory)
      lowerStaticEmbeds(cx.ids, parsed, key, cx.looked, this.assets);
    if (!std && !memory) lowerFrontend(cx.ids, parsed, key, cx.looked);
    if (!std) lowerMemos(cx, parsed, text, base);
    if (!std) lowerStates(cx.ids, parsed);
    const lowered = std ? undefined : lowerNamespaces(cx.ids, parsed);
    const late = parsed.some((s) => decorated(s));
    if (!std && !cx.session.engineHook)
      refuseStdNames(parsed, text, base, late ? "macros" : "all");
    if (lowered !== undefined)
      for (const [path, space] of lowered.spaces)
        for (const m of space.members)
          cx.names.madeUp.set(
            memberPath(path, m),
            `'${shownPath(memberPath(path, m))}'`,
          );
    if (
      !std &&
      text.includes("Intl") &&
      qualifyIntl(
        cx.ids,
        parsed,
        lowered !== undefined && lowered.spaces.has("Intl"),
      )
    )
      for (const m of INTL_MEMBERS)
        cx.names.madeUp.set(memberPath("Intl", m), `'Intl.${m}'`);
    // A Rust crate's declarations are reached by importing `rust:<crate>`, not as this file's own.
    let statements: Stmt[] = [];
    let blocks: Namespace[] = [];
    parsed.reverse();
    while (parsed.length > 0) {
      const s = parsed.pop()!;
      if (!isRustBlock(s)) statements.push(s);
      else {
        const block = rustBlockOf(s);
        if (block !== undefined) blocks.push(block);
      }
    }
    if (!std && blocks.length > 0)
      this.rustScopes.set(key, rustScopeOf(statements));
    if (!std) this.rustBlocks.set(key, blocks);
    const pkg =
      this.fish !== undefined && !std && !memory
        ? packageOf(this.fish, key)?.dir
        : undefined;
    // The module is known before its imports are, so a cycle of imports finds it; its imports
    // and globals are filled in once they are loaded.
    let made: Module = {
      path: key,
      file,
      base,
      src: text,
      statements: [],
      targets: noTargets(),
      globals: new Map<string, Module>(),
      pkg,
    };
    if (late && !std) made.expands = true;
    if (foldedUsed !== undefined) made.foldedUsed = foldedUsed;
    if (lowered !== undefined) {
      made.spaces = lowered.exported;
      made.spaced = true;
    }
    const index = this.modules.length;
    this.byPath.set(key, handleOf(made));
    this.modules.push(made);
    let targets = noTargets();
    for (const s of statements) {
      const specifier = specifierOf(s);
      if (specifier === undefined) continue;
      const target = this.target(cx, read, path, key, s, specifier, statements);
      // The map holds a copy of the statement it is keyed by, as only its id is read.
      targets.set(cloneStmt(s), target);
    }
    if (!std) {
      let spaces: Namespaces =
        this.modules[index]!.spaces !== undefined
          ? copied(this.modules[index]!.spaces!)
          : new Map<string, NamespaceSpace>();
      const taken = exportedHere(statements, spaces);
      const reexported = reexportSpaces(cx.ids, statements, taken, (s) =>
        this.reexportsOf(targets, s),
      );
      if (reexported !== undefined) {
        for (const [path, space] of reexported) {
          for (const m of space.members)
            cx.names.madeUp.set(
              memberPath(path, m),
              `'${shownPath(memberPath(path, m))}'`,
            );
          spaces.set(path, copySpace(space));
        }
        this.modules[index]!.spaces = spaces;
        this.modules[index]!.spaced = true;
      }
    }
    if (
      !std &&
      importNamespaces(cx.ids, statements, (s) => this.spacesOf(targets, s))
    )
      this.modules[index]!.spaced = true;
    let globals = new Map<string, Module>();
    for (const name of globalsIn(statements)) {
      const global = this.std(cx, read, name);
      globals.set(name, global);
    }
    if (!std && this.editionAt(key, text) === "rc") {
      const crossing = this.crossing(statements, targets);
      let warned = lowerRcEdition(cx.ids, statements, crossing);
      if (warned.length > 0) {
        let all: CompileError[] =
          cx.editionWarnings !== undefined
            ? cx.editionWarnings!.map((w) => w.clone())
            : [];
        warned.reverse();
        while (warned.length > 0) all.push(warned.pop()!);
        cx.editionWarnings = all;
      }
      this.modules[index]!.rc = true;
    }
    this.modules[index]!.statements = statements;
    this.modules[index]!.targets = targets;
    this.modules[index]!.globals = globals;
    return handleOf(this.modules[index]!);
  }

  // The number of the worker module a `spawnWorker` call in the file at `path` names.
  /** @throws {CompileError | IoError} */
  workerNumber(
    this: Mut<this>,
    cx: Mut<Compilation>,
    path: string,
    c: Ref<WorkerCall>,
  ): usize {
    const key = realpathSync(
      resolveSpecifier(path, c.path, { start: c.start, end: c.end }, cx.looked),
    );
    const known = this.workers.indexOf(key);
    if (known >= 0) return known as usize;
    this.workers.push(key);
    return this.workers.length - 1;
  }

  // The number of the worker module a `new Worker(path)` call in the file at `path` names.
  /** @throws {CompileError | IoError} */
  nodeWorkerNumber(
    this: Mut<this>,
    cx: Mut<Compilation>,
    path: string,
    c: Ref<WorkerCall>,
  ): usize {
    const key = realpathSync(
      resolveSpecifier(path, c.path, { start: c.start, end: c.end }, cx.looked),
    );
    const known = this.nodeWorkers.indexOf(key);
    if (known >= 0) return known as usize;
    this.nodeWorkers.push(key);
    return this.nodeWorkers.length - 1;
  }

  // What the Fish file an `export * as ns` names exports, through its own `export *`s; undefined
  // for a std module, package or crate, which a re-export can't name this way yet.
  reexportsOf(
    this: Ref<this>,
    targets: Ref<Targets>,
    s: Ref<Stmt>,
  ): Reexported | undefined {
    const target = targets.get(s);
    if (target === undefined || /^[a-z]+:/.test(target.path)) return undefined;
    let names = new Set<string>();
    let out: Reexported = {
      names: [],
      spaces: new Map<string, NamespaceSpace>(),
    };
    this.gather(target.path, true, names, out, new Set<string>());
    for (const name of names) out.names.push(name);
    return out;
  }

  // The names and namespaces the module at `path` exports into `out`; an `export *` leaves out
  // the default, as TypeScript's does.
  gather(
    this: Ref<this>,
    path: string,
    top: boolean,
    names: Mut<Set<string>>,
    out: Mut<Reexported>,
    seen: Mut<Set<string>>,
  ): void {
    if (seen.has(path)) return;
    seen.add(path);
    const m = this.modules.find((m) => m.path === path);
    if (m === undefined) return;
    for (const name of exportNames(m))
      if (top || name !== "default") names.add(name);
    if (top && m.statements.some((s) => s.kind === "exportDefault"))
      names.add("default");
    if (m.spaces !== undefined)
      for (const [p, space] of m.spaces!) out.spaces.set(p, copySpace(space));
    for (const s of m.statements) {
      if (s.kind !== "exportAll" || s.alias !== undefined) continue;
      const t = m.targets.get(s);
      if (t !== undefined) this.gather(t.path, false, names, out, seen);
    }
  }

  // The namespaces the file an import names exports.
  spacesOf(
    this: Ref<this>,
    targets: Ref<Targets>,
    s: Ref<Stmt>,
  ): Namespaces | undefined {
    const target = targets.get(s);
    if (target === undefined) return undefined;
    const m = this.modules.find((m) => m.path === target.path);
    return m === undefined || m.spaces === undefined
      ? undefined
      : copied(m.spaces!);
  }

  // The module an import or re-export in the file at `path`, known as `key`, names.
  /** @throws {CompileError | Error | IoError} */
  target(
    this: Mut<this>,
    cx: Mut<Compilation>,
    read: Ref<Reader>,
    path: string,
    key: string,
    s: Ref<Stmt>,
    specifier: string,
    importing: Ref<Stmt[]>,
  ): Module {
    const std = key.startsWith("std:");
    if (specifier === "std:engine") {
      if (!cx.session.engineHook)
        throw catalogued("E0903", "modules.engineHook", [], s.start, s.end);
      return this.visit(
        cx,
        read,
        "std:engine",
        ENGINE_HOOK,
        "std:engine",
        true,
      );
    }
    if (path === BUILD_MODULE && stdModule(specifier) === undefined)
      throw new CompileError(
        "E0913",
        `the code a build script gives may import std's modules, not '${specifier}'`,
        s.start,
        s.end,
      );
    if (specifier === BUILD_MODULE) return this.buildScript(cx, read, path, s);
    if (specifier.startsWith("rust:"))
      return this.rustModule(
        cx,
        read,
        key,
        specifier.slice("rust:".length as i64),
        s,
      );
    if (specifier === "std:i18n") return this.i18n(cx, read, s);
    // A path alias the importing file's package lists stands for a file of that package, before
    // any package of the name, as tsconfig's `paths` do.
    const aliased =
      std || path === BUILD_MODULE ? undefined : this.aliased(path, specifier);
    if (aliased !== undefined)
      return this.target(cx, read, path, key, s, aliased, importing);
    // A bare name the importing file's own fish.toml depends on is that Fish package, even one
    // Node also has; `std:` and `node:` always mean the built-in, and any other bare name is npm's.
    const lib =
      this.fish !== undefined &&
      !std &&
      !/^(\.\.?(\/|$)|node:|std:)/.test(specifier)
        ? dependencyLib(
            this.fish,
            path,
            specifier,
            { start: s.start, end: s.end },
            cx.tests === true && testFile(this.fish, path, importing),
          )
        : undefined;
    if (lib !== undefined) {
      const text = readWith(read, lib);
      let target = this.visit(
        cx,
        read,
        lib,
        text,
        relative(dirname(this.entry), lib),
      );
      const holder =
        this.fish !== undefined ? packageOf(this.fish, lib) : undefined;
      if (holder !== undefined) {
        target.owner = {
          name: holder.manifest.name,
          dir: holder.dir,
          lib: holder.manifest.lib,
        };
        // The module the program is linked from is the stored one, which in Fish `visit` gave a
        // copy of, so it learns its package too.
        for (let i: usize = 0; i < this.modules.length; i++) {
          if (this.modules[i]!.path === target.path)
            this.modules[i]!.owner = {
              name: holder.manifest.name,
              dir: holder.dir,
              lib: holder.manifest.lib,
            };
        }
      }
      return target;
    }
    const named = stdModule(specifier);
    if (named !== undefined) return this.std(cx, read, named);
    // Std's own modules had `fish:` names once; saying where one went beats npm not having it.
    if (specifier.startsWith("fish:")) {
      const moved = specifier.slice("fish:".length as i64);
      if (stdModule(`std:${moved}`) !== undefined)
        throw catalogued(
          "E0902",
          "modules.fishPrefixMoved",
          [specifier, moved],
          s.start,
          s.end,
        );
      throw catalogued(
        "E0902",
        "modules.fishPrefix",
        [specifier],
        s.start,
        s.end,
      );
    }
    if (specifier.startsWith("std:")) {
      const name = specifier.slice("std:".length as i64);
      const near = nearest(name, stdModuleNames());
      throw new CompileError(
        "E0902",
        `std has no module named '${name}'; ${
          near !== undefined
            ? `did you mean 'std:${near}'?`
            : `it has ${stdModuleNames()
                .map((n) => `'${n}'`)
                .join(", ")}`
        }`,
        s.start,
        s.end,
      );
    }
    if (path.startsWith(MEMORY))
      throw catalogued("E0901", "modules.oneFile", [specifier], s.start, s.end);
    if (!/^\.\.?(\/|$)/.test(specifier)) {
      const nativeMod = this.tryNativeNpm(cx, read, path, specifier);
      if (nativeMod !== undefined) return nativeMod;
      return this.packageModule(cx, path, specifier, s, importing);
    }
    // A dependency builds from its own files, which its checksum covers, and reaches others by name,
    // whether the path climbs out as written or through a link.
    const owner =
      this.fish !== undefined && !std
        ? dependencyOf(this.fish, path)
        : undefined;
    const npmRoot =
      owner === undefined && !std ? this.nativeNpmRootOf(path) : undefined;
    const ownerDir = owner !== undefined ? owner.dir : npmRoot;
    const ownerName =
      owner !== undefined
        ? owner.manifest.name
        : npmRoot !== undefined
          ? basename(npmRoot!)
          : "";
    if (outside(ownerDir, join(dirname(realPathOr(path)), specifier)))
      throw escaped(specifier, ownerName, s);
    const attributed = attributeType(s);
    if (
      attributed !== undefined &&
      attributed !== "json" &&
      attributed !== "text" &&
      attributed !== "bytes" &&
      attributed !== "openapi"
    )
      throw catalogued(
        "E0911",
        "modules.importType",
        [attributed],
        s.start,
        s.end,
      );
    if (attributed !== undefined || specifier.endsWith(".json"))
      return this.embedded(
        cx,
        read,
        path,
        specifier,
        s,
        ownerDir,
        ownerName,
        attributed ?? "json",
      );
    const target = resolveSpecifier(
      path,
      specifier,
      { start: s.start, end: s.end },
      cx.looked,
    );
    if (outside(ownerDir, realpathSync(target)))
      throw escaped(specifier, ownerName, s);
    // Another package's files are reached through its lib, by name, even from a directory
    // that holds it.
    if (this.fish !== undefined && !std) {
      const holder = packageOf(this.fish, target);
      if (holder !== undefined && !samePackage(holder.dir, this.fish, path))
        throw catalogued(
          "E0903",
          "modules.fileOfPackage",
          [specifier, holder.manifest.name],
          s.start,
          s.end,
        );
    }
    const text = readWith(read, target);
    // A TS-compat .ts file isn't compiled: a Fish file importing it runs it in the JS engine, as
    // a package, typed from its own source and bundled by its path from the importing file.
    if (
      !std &&
      target.endsWith(".ts") &&
      this.editionAt(target, text) === "ts-compat"
    ) {
      const real = realpathSync(target);
      return this.packageModule(
        cx,
        path,
        `./${relative(dirname(realPathOr(path)), real)}`,
        s,
        importing,
        real,
      );
    }
    const shown = relative(dirname(this.entry), target);
    return this.visit(cx, read, target, text, shown !== "" ? shown : target);
  }

  // The module `build:`, the Fish source the entry package's build script gives, run the first
  // time a file imports it. Only that package's own files may, and the script's files may not.
  /** @throws {CompileError | Error | IoError} */
  buildScript(
    this: Mut<this>,
    cx: Mut<Compilation>,
    read: Ref<Reader>,
    path: string,
    s: Ref<Stmt>,
  ): Module {
    if (
      (cx.session.sandbox !== undefined && cx.session.sandbox!.enabled) ||
      (this.fish !== undefined &&
        this.fish!.length > 0 &&
        this.fish![0]!.manifest.isolated === true)
    )
      throw catalogued("E0914", "isolation.buildScript", [], s.start, s.end);
    const known = this.byPath.get(BUILD_MODULE);
    if (known !== undefined) return known;
    const add = `add a '${BUILD_SCRIPT}' beside fish.toml exporting 'function build(): string'`;
    if (this.fish === undefined || this.fish!.length === 0)
      throw new CompileError(
        "E0913",
        `'${BUILD_MODULE}' is the module a build script gives, and this program has no fish.toml; ${add}`,
        s.start,
        s.end,
      );
    if (dependencyOf(this.fish!, path) !== undefined)
      throw new CompileError(
        "E0913",
        `a dependency can't import '${BUILD_MODULE}': it is the module the program's own build script gives`,
        s.start,
        s.end,
      );
    const script = join(this.fish![0]!.dir, BUILD_SCRIPT);
    cx.looked.push(script);
    if (!existsSync(script))
      throw new CompileError(
        "E0913",
        `'${BUILD_MODULE}' is the module a build script gives, and this package has none; ${add}`,
        s.start,
        s.end,
      );
    if (realPathOr(this.entry) === realPathOr(script))
      throw new CompileError(
        "E0913",
        `a build script can't import '${BUILD_MODULE}', since that is the module it gives`,
        s.start,
        s.end,
      );
    if (cx.session.buildScripts === undefined)
      throw new CompileError(
        "E0913",
        `'${BUILD_MODULE}' is the module a build script gives, and build scripts aren't run here; build the program with fishc`,
        s.start,
        s.end,
      );
    const made = cx.session.buildScripts!(scriptSettings(cx.session), script, {
      start: s.start,
      end: s.end,
    });
    for (const f of made.looked) cx.looked.push(f);
    if (made.text === undefined) throw made.error!;
    return this.visit(cx, read, BUILD_MODULE, made.text!, BUILD_MODULE);
  }

  // std:i18n, made from the messages the entry's package names under `[i18n] source` and the
  // other locales' files beside it, once for the program at its first import `s`.
  /** @throws {CompileError | Error | IoError} */
  i18n(
    this: Mut<this>,
    cx: Mut<Compilation>,
    read: Ref<Reader>,
    s: Ref<Stmt>,
  ): Module {
    const known = this.byPath.get("std:i18n");
    if (known !== undefined) return known;
    const named = i18nSourceOf(this.entry);
    if (named === undefined)
      throw catalogued("E1120", "i18n.noSource", [], s.start, s.end);
    const dir = dirname(named!.path);
    const own = basename(named!.path);
    let names: string[];
    try {
      names = readdirSync(dir).filter((f) => f.endsWith(".json") && f !== own);
    } catch (_e) {
      throw catalogued(
        "E1120",
        "i18n.unread",
        [named!.written],
        s.start,
        s.end,
      );
    }
    names.sort();
    names.unshift(own);
    const at = dirname(named!.written);
    let files: LocaleText[] = [];
    for (const name of names) {
      const path = join(dir, name);
      const written = at === "." ? name : `${at}/${name}`;
      cx.looked.push(resolve(path));
      let text: string;
      try {
        text = readWith(read, path);
      } catch (_e) {
        throw catalogued("E1120", "i18n.unread", [written], s.start, s.end);
      }
      files.push({ locale: name.slice(0, -5), written, text });
    }
    const made = catalogModule(files, s.start, s.end);
    if (made.warnings.length > 0) {
      let all: CompileError[] =
        cx.editionWarnings !== undefined
          ? cx.editionWarnings!.map((w) => w.clone())
          : [];
      for (const w of made.warnings) all.push(w.clone());
      cx.editionWarnings = all;
    }
    return this.visit(cx, read, "std:i18n", made.text, "std:i18n", true);
  }

  // The relative specifier `specifier` stands for under the `[paths]` of the package holding `path`.
  /** @throws {IoError} */
  aliased(
    this: Ref<this>,
    path: string,
    specifier: string,
  ): string | undefined {
    if (this.fish === undefined) return undefined;
    const owner = packageOf(this.fish!, path);
    return owner === undefined || owner.manifest.paths === undefined
      ? undefined
      : aliasedSpecifier(owner.dir, owner.manifest.paths!, path, specifier);
  }

  // A file an import embeds as data, as a module whose one statement exports its value: JSON
  // written as a Fish literal, so it is typed and embedded as that literal is; text as a string;
  // bytes as a `u8[]` constant. As in an ES module, the value is the module's only export. An
  // OpenAPI document is instead the Fish source of its client, its schemas' types exported by name.
  /** @throws {CompileError | IoError} */
  embedded(
    this: Mut<this>,
    cx: Mut<Compilation>,
    read: Ref<Reader>,
    path: string,
    specifier: string,
    s: Ref<Stmt>,
    ownerDir: string | undefined,
    ownerName: string,
    type: string,
  ): Module {
    if (
      cx.session.sandbox !== undefined &&
      cx.session.sandbox!.enabled &&
      !cx.session.sandbox!.allowed.includes("fs")
    )
      throw catalogued(
        "E0914",
        "isolation.embedFile",
        [specifier],
        s.start,
        s.end,
      );
    if (this.fish !== undefined && this.fish!.length > 0) {
      const importerPkg = dependencyOf(this.fish!, path) ?? this.fish![0]!;
      let blockedByManifest = false;
      if (
        this.fish![0]!.manifest.isolated === true &&
        !this.fish![0]!.manifest.capabilities.includes("fs")
      ) {
        blockedByManifest = true;
      } else if (
        importerPkg.manifest.isolated === true &&
        !importerPkg.manifest.capabilities.includes("fs")
      ) {
        blockedByManifest = true;
      } else {
        // Check whether any ancestor package marks a dependency leading to `importerPkg` isolated without `fs`.
        for (const p of this.fish!) {
          let depList: { dir: string; isolated: boolean; grantsFs: boolean }[] =
            [];
          for (const d of p.manifest.dependencies) {
            const dDir = p.deps.get(d.name);
            if (dDir !== undefined)
              depList.push({
                dir: dDir,
                isolated: d.isolated === true,
                grantsFs:
                  d.capabilities !== undefined &&
                  d.capabilities!.includes("fs"),
              });
          }
          if (p.manifest.devDependencies !== undefined) {
            for (const d of p.manifest.devDependencies!) {
              const dDir = p.devDeps.get(d.name);
              if (dDir !== undefined)
                depList.push({
                  dir: dDir,
                  isolated: d.isolated === true,
                  grantsFs:
                    d.capabilities !== undefined &&
                    d.capabilities!.includes("fs"),
                });
            }
          }
          for (const entry of depList) {
            if (!entry.isolated || entry.grantsFs) continue;
            // BFS from entry.dir to see if importerPkg.dir is reachable.
            let seen = new Set<string>();
            let queue: string[] = [entry.dir];
            while (queue.length > 0) {
              const cur = queue.pop()!;
              if (cur === importerPkg.dir) {
                blockedByManifest = true;
                break;
              }
              if (seen.has(cur)) continue;
              seen.add(cur);
              for (const q of this.fish!) {
                if (q.dir !== cur) continue;
                for (const nextDir of q.deps.values())
                  if (!seen.has(nextDir)) queue.push(nextDir);
                for (const nextDir of q.devDeps.values())
                  if (!seen.has(nextDir)) queue.push(nextDir);
              }
            }
            if (blockedByManifest) break;
          }
          if (blockedByManifest) break;
        }
      }
      if (blockedByManifest)
        throw catalogued(
          "E0914",
          "isolation.embedFile",
          [specifier],
          s.start,
          s.end,
        );
    }
    const target = join(dirname(path), specifier);
    cx.looked.push(resolve(target));
    if (!existsSync(target) || !statSync(target).isFile())
      throw catalogued(
        "E0901",
        "modules.cantFind",
        [specifier],
        s.start,
        s.end,
      );
    if (outside(ownerDir, realpathSync(target)))
      throw escaped(specifier, ownerName, s);
    if (
      type !== "openapi" &&
      s.kind === "import" &&
      s.named !== undefined &&
      s.named!.length > 0
    ) {
      if (type === "json")
        throw catalogued(
          "E0911",
          "modules.jsonWhole",
          [specifier],
          s.start,
          s.end,
        );
      throw catalogued(
        "E0911",
        type === "text" ? "modules.textWhole" : "modules.bytesWhole",
        [specifier],
        s.start,
        s.end,
      );
    }
    const real = realpathSync(target);
    // One file may be imported as more than one type, each its own module.
    const key = type === "json" ? real : `${real}#${type}`;
    const known = this.byPath.get(key);
    if (known !== undefined) return known;
    const shown = relative(dirname(this.entry), target);
    const file = shown !== "" ? shown : target;
    const tooLarge = (size: usize) => size > JSON_LIMIT;
    const limit = catalogued(
      "E0909",
      "modules.importTooLarge",
      [file],
      s.start,
      s.end,
    );
    const base = this.modules.length * (FILE_SPAN as usize);
    let text: string;
    let statements: Stmt[];
    if (type === "bytes") {
      const bytes = readFileSync(target);
      if (tooLarge(bytes.length)) throw limit;
      text = `const bytes: u8[] = [${bytes.join(", ")}];\nexport default bytes;\n`;
      statements = parse(text, cx.ids);
      shiftSpansStmts(statements, base);
    } else if (type === "openapi") {
      if (/\.ya?ml$/i.test(target))
        throw catalogued(
          "E0911",
          "modules.openapiYaml",
          [file],
          s.start,
          s.end,
        );
      const given = read !== undefined ? read(target) : undefined;
      const raw = given !== undefined ? given! : readFileSync(target, "utf8");
      let doc: Json;
      try {
        doc = JSON.parse(raw);
      } catch (e) {
        throw catalogued(
          "E0911",
          "modules.invalidJson",
          [file, e.message],
          s.start,
          s.end,
        );
      }
      const made = clientSource(doc);
      if ("problem" in made)
        throw catalogued(
          "E0911",
          "modules.openapiProblem",
          [file, made.problem],
          s.start,
          s.end,
        );
      text = made.source;
      if (text.length >= (FILE_SPAN as usize))
        throw catalogued(
          "E0909",
          "modules.clientTooLarge",
          [file],
          s.start,
          s.end,
        );
      try {
        statements = clientStatements(cx.ids, text);
      } catch (e) {
        if (e instanceof CompileError) shiftError(e, base);
        throw e;
      }
      shiftSpansStmts(statements, base);
    } else {
      const given = read !== undefined ? read(target) : undefined;
      if (given !== undefined) text = given!;
      else if (type === "text") {
        const raw = readFileSync(target);
        if (tooLarge(raw.length)) throw limit;
        try {
          text = new TextDecoder("utf-8", { fatal: true }).decode(raw);
        } catch (_e) {
          throw catalogued(
            "E0911",
            "modules.invalidUtf8",
            [file],
            s.start,
            s.end,
          );
        }
      } else text = readFileSync(target, "utf8");
      if (tooLarge(text.length)) throw limit;
      let value: Expr | undefined;
      if (type === "text")
        value = {
          id: nextId(cx.ids),
          kind: "string",
          value: text,
          start: 0,
          end: text.length,
        };
      else {
        try {
          JSON.parse(text);
        } catch (e) {
          throw catalogued(
            "E0911",
            "modules.invalidJson",
            [file, e.message],
            s.start,
            s.end,
          );
        }
        try {
          value = parseExpression(text, cx.ids);
        } catch (e) {
          if (e instanceof CompileError) shiftError(e, base);
          throw e;
        }
      }
      const at = value!.start;
      const end = value!.end;
      statements = [
        shiftSpansStmt(
          {
            id: nextId(cx.ids),
            kind: "exportDefault",
            declaration: undefined,
            value: value!,
            start: at,
            end,
          },
          base,
        ),
      ];
    }
    this.sources.push({ base, src: text, file });
    const pkg =
      this.fish !== undefined ? packageOf(this.fish, real)?.dir : undefined;
    const made: Module = {
      path: key,
      file,
      base,
      src: text,
      statements,
      targets: noTargets(),
      globals: new Map<string, Module>(),
      pkg,
      embedded: true,
    };
    const handle = handleOf(made);
    this.byPath.set(key, handleOf(made));
    this.modules.push(made);
    return handle;
  }

  // The edition a file is in, by its directive or its package's.
  /** @throws {CompileError | IoError} */
  editionAt(this: Ref<this>, key: string, text: string): Edition {
    return editionOf(text, this.packaged(key));
  }

  // Attempts to resolve a bare npm specifier to its native TypeScript source when `fish.lock`
  // records `mode = "native"` with a matching source digest, or probes and records the choice
  // when a probe hook is installed on the session. Returns undefined to fall back to the JS engine.
  /** @throws {CompileError | Error | IoError} */
  tryNativeNpm(
    this: Mut<this>,
    cx: Mut<Compilation>,
    read: Ref<Reader>,
    from: string,
    specifier: string,
  ): Module | undefined {
    const entry = discoverNpmTsForSpecifier(from, specifier);
    if (entry === undefined) return undefined;
    const digest = npmSourceDigest(entry.packageDir);
    const fishDir =
      this.fish !== undefined && this.fish!.length > 0
        ? this.fish![0]!.dir
        : undefined;
    const lockRoot = npmLockRootFor(this.entry, fishDir);
    const looked = lookupNpmNativeLock(lockRoot, entry.packageName, digest);
    let targetFile = entry.entryFile;
    if (entry.subpath === "") {
      if (looked.status === "valid") {
        if (looked.record.mode === "js") return undefined;
        if (looked.record.sourceEntry !== "") {
          const safe = insideTsFile(
            entry.packageDir,
            looked.record.sourceEntry,
          );
          if (safe === undefined) return undefined;
          targetFile = safe!;
        }
      } else {
        if (
          cx.session.locking.locked ||
          cx.session.npmNativeProbe === undefined
        )
          return undefined;
        const probed = cx.session.npmNativeProbe!(
          entry.entryFile,
          entry.packageDir,
        );
        const mode: NpmCompileMode = probed.ok ? "native" : "js";
        const record: NpmNativeRecord = {
          name: entry.packageName,
          version: entry.version,
          mode,
          sourceEntry: entry.sourceEntry,
          sourceDigest: digest,
        };
        if (cx.session.locking.dryRun !== true)
          writeNpmNativeLock(lockRoot, record);
        if (!probed.ok) return undefined;
      }
    } else {
      if (looked.status === "valid" && looked.record.mode === "js")
        return undefined;
      if (cx.session.locking.locked) {
        if (looked.status !== "valid" || looked.record.mode !== "native")
          return undefined;
      } else {
        if (cx.session.npmNativeProbe === undefined) return undefined;
        const probed = cx.session.npmNativeProbe!(
          entry.entryFile,
          entry.packageDir,
        );
        if (!probed.ok) return undefined;
      }
    }
    this.addNativeNpmRoot(entry.packageDir);
    const text = readWith(read, targetFile);
    const shown = relative(dirname(this.entry), targetFile);
    return this.visit(
      cx,
      read,
      targetFile,
      text,
      shown !== "" ? shown : targetFile,
    );
  }

  // The edition a file is in without a directive: TS-compat for a `.ts` file, whatever its
  // package says, or else its package's. Native-compiled npm package `.ts` files use the native
  // Fish edition.
  /** @throws {IoError} */
  packaged(this: Ref<this>, key: string): Edition | undefined {
    // A package's declarations gathered into a module of their own have no file to look up.
    if (key === BUILD_MODULE || key.startsWith("pkg:")) return undefined;
    if (key.endsWith(".ts"))
      return this.isNativeNpmFile(key) ? CURRENT_EDITION : "ts-compat";
    return this.fish !== undefined
      ? packageOf(this.fish, key)?.manifest.edition
      : undefined;
  }

  // The names a file in the reference-counted edition imports from Fish files in the ownership
  // edition, which take what it passes them by value.
  /** @throws {CompileError | IoError} */
  crossing(
    this: Ref<this>,
    statements: Ref<Stmt[]>,
    targets: Ref<Targets>,
  ): Set<string> {
    let out = new Set<string>();
    for (const s of statements) {
      if (s.kind !== "import" || s.named === undefined) continue;
      const t = targets.get(s);
      if (
        t === undefined ||
        t.path.startsWith("std:") ||
        !(t.path.endsWith(".fsh") || t.path.endsWith(".ts")) ||
        this.editionAt(t.path, t.src) === "rc"
      )
        continue;
      for (const n of s.named!) if (!n.typeOnly) out.add(n.alias ?? n.name);
    }
    return out;
  }

  // A declaration file a package's declarations come from: given its own place in the program's
  // offsets, so a message about a declaration shows its line.
  /** @throws {IoError} */
  declarationFile(this: Mut<this>, file: string, given?: string): usize {
    const key = `dts:${file}`;
    const known = this.byPath.get(key);
    if (known !== undefined) return known.base;
    const text = given !== undefined ? given : readFileSync(file, "utf8");
    const base = this.modules.length * (FILE_SPAN as usize);
    const shown = relative(dirname(this.entry), file);
    this.sources.push({ base, src: text, file: shown });
    const made: Module = {
      path: key,
      file: shown,
      base,
      src: text,
      statements: [],
      targets: noTargets(),
      globals: new Map<string, Module>(),
    };
    this.byPath.set(key, handleOf(made));
    this.modules.push(made);
    return base;
  }

  // What an import from a package names, as a module of its own: the declarations of the names it
  // imports, each where the package declares it, as JS declarations.
  /** @throws {CompileError | IoError} */
  // `file` is a local .ts file that is its own declarations.
  packageModule(
    this: Mut<this>,
    cx: Mut<Compilation>,
    from: string,
    specifier: string,
    s: Ref<Stmt>,
    importing: Ref<Stmt[]>,
    file?: string,
  ): Module {
    let reader = new DeclarationReader();
    const exports =
      (file === undefined
        ? this.untypedExports(cx, reader, from, specifier, s, importing)
        : undefined) ??
      packageExports(cx.ids, reader, from, specifier, s, this.entry, file);
    const dir = dirname(realPathOr(from));
    let found: usize | undefined = undefined;
    for (let i: usize = 0; i < this.packages.length; i++) {
      if (
        found === undefined &&
        this.packages[i]!.specifier === specifier &&
        this.packages[i]!.dir === dir
      )
        found = i;
    }
    let index: usize;
    if (found !== undefined) index = found;
    else {
      index = this.packages.length;
      this.packages.push({
        specifier,
        dir,
        at: { start: s.start, end: s.end },
      });
    }
    // A package imported whole, or a default export that is a namespace, is reached through its
    // name: the members the file uses, as `ns.f`, are what it imports.
    const defaulted =
      s.kind === "import" && s.default !== undefined
        ? exports.names.get("default")
        : undefined;
    const spaced =
      defaulted !== undefined && unwrapped(defaulted.at).kind === "namespace";
    const whole =
      s.kind === "import"
        ? s.namespace !== undefined
          ? s.namespace
          : spaced
            ? s.default
            : undefined
        : undefined;
    // Each name imported is exported by the module; the types its declaration names, and theirs,
    // are declared in it too, as they are where the package declares them.
    // The names imported come first, so one also referred to is exported.
    let g: Gathering = {
      reader,
      specifier,
      index,
      statements: [],
      declaredHere: new Map<string, Declared>(),
      pending: [],
      exportedAs: new Map<string, string>(),
      classes: [],
      targets: noTargets(),
    };
    for (const [name, d] of exports.names) {
      const at = declaredAt(d);
      if (!g.exportedAs.has(at)) g.exportedAs.set(at, name);
    }
    if (s.kind === "import" && s.named !== undefined) {
      for (const sp of s.named) {
        const declared = exports.names.get(sp.name);
        if (declared !== undefined)
          this.add(cx, g, declared, sp.name, true, sp, sp.name);
      }
    } else if (s.kind === "exportNamed") {
      for (const sp of s.specifiers) {
        const declared = exports.names.get(sp.name);
        if (declared !== undefined)
          this.add(cx, g, declared, sp.name, true, sp, sp.name);
      }
    } else if (s.kind === "exportAll" && s.alias === undefined) {
      // Every name but the default, as TypeScript's `export *` gives. One Fish can't take is left
      // out, so a file importing it through the re-export is told the name isn't exported.
      let names: string[] = [];
      for (const name of exports.names.keys())
        if (name !== "default") names.push(name);
      for (const name of names) {
        const declared = exports.names.get(name);
        if (declared === undefined) continue;
        try {
          this.add(
            cx,
            g,
            declared,
            name,
            true,
            { start: s.start, end: s.end },
            name,
          );
        } catch (e) {
          if (!(e instanceof CompileError)) throw e;
        }
      }
    }
    // A member it lacks may be another name's, under a binding of its own; one reached through
    // the namespace is refused when the program is linked.
    if (whole !== undefined) {
      for (const m of membersUsed(importing, whole)) {
        const declared = exports.names.get(m.name);
        if (declared !== undefined)
          this.add(cx, g, declared, m.name, true, m, m.name);
      }
    }
    // A default export that isn't a namespace is a declaration of its own, exported as the default.
    if (defaulted !== undefined && !spaced) {
      // A named declaration keeps its name, which it may use of itself.
      const own = declaredName(unwrapped(defaulted.at));
      const local =
        own !== undefined && !g.declaredHere.has(own)
          ? own
          : `${specifier} default`;
      this.add(
        cx,
        g,
        defaulted,
        local,
        false,
        { start: s.start, end: s.end },
        "default",
      );
      const at: Span = { start: s.start, end: s.end };
      g.statements.push(exportAs(cx.ids, local, "default", at));
    }
    // In rounds, so what a round adds comes after it, as a queue gives it.
    while (g.pending.length > 0) {
      let round = g.pending.splice(0);
      round.reverse();
      while (round.length > 0) {
        const next = round.pop()!;
        const at: Span = {
          start: next.declared.at.start,
          end: next.declared.at.end,
        };
        const given = g.exportedAs.get(declaredAt(next.declared)) ?? next.name;
        this.add(cx, g, next.declared, next.name, false, at, given);
      }
    }
    const path = `pkg:${this.modules.length}`;
    const made: Module = {
      path,
      file: specifier,
      base: this.modules.length * (FILE_SPAN as usize),
      src: "",
      statements: g.statements,
      targets: g.targets,
      globals: new Map<string, Module>(),
      whole: whole !== undefined,
    };
    for (const c of g.classes)
      this.packageClasses.set(c.key, { from: handleOf(made), name: c.name });
    const handle = handleOf(made);
    this.byPath.set(path, handleOf(made));
    this.modules.push(made);
    return handle;
  }

  // The exports of a package installed with no declarations at all: each name the import asks
  // for, declared as an `any`, a JsValue, in a declaration file written for it. Which names the
  // package has is known only once its JS runs, which gives undefined for one it lacks.
  /** @throws {CompileError | IoError} */
  untypedExports(
    this: Mut<this>,
    cx: Mut<Compilation>,
    reader: Mut<DeclarationReader>,
    from: string,
    specifier: string,
    s: Ref<Stmt>,
    importing: Ref<Stmt[]>,
  ): Exports | undefined {
    if (
      specifier.startsWith("node:") ||
      specifier.startsWith("std:") ||
      NODE_MODULES.has(specifier.split("/")[0]!)
    )
      return undefined;
    const found = findTypings(from, specifier);
    if (!("missing" in found) || found.untyped === undefined) return undefined;
    if (s.kind === "exportAll")
      throw new CompileError(
        "E0902",
        `'${specifier}' has no declarations, so the names it has are known only once its JS runs; re-export the ones you use by name, as in 'export { a, b } from "${specifier}"'`,
        s.start,
        s.end,
      );
    let names: string[] = [];
    if (s.kind === "import") {
      if (s.default !== undefined) names.push("default");
      if (s.named !== undefined) for (const sp of s.named) names.push(sp.name);
      if (s.namespace !== undefined)
        for (const m of membersUsed(importing, s.namespace)) names.push(m.name);
    } else if (s.kind === "exportNamed")
      for (const sp of s.specifiers) names.push(sp.name);
    let text = "export {};\n";
    let seen = new Set<string>();
    for (const n of names) {
      if (seen.has(n)) continue;
      seen.add(n);
      text +=
        n === "default"
          ? "declare const __default: any;\nexport default __default;\n"
          : `export declare const ${n}: any;\n`;
    }
    // A file of its own each time, as two imports of the package may ask for different names.
    const file = join(found.untyped!, `(untyped ${this.modules.length}).d.ts`);
    try {
      reader.given(cx.ids, file, text);
    } catch (e) {
      if (!(e instanceof CompileError)) throw e;
      throw new CompileError(
        "E0902",
        `'${specifier}' has no declarations, so what it exports is imported as JsValues, but one of these names can't be: ${names.join(", ")}`,
        s.start,
        s.end,
      );
    }
    this.declarationFile(file, text);
    const exports = reader.exportsOf(cx.ids, file, specifier);
    if (typeof exports === "string")
      throw new CompileError("E0902", exports, s.start, s.end);
    return exports;
  }

  // Declares `name` in the package's module, as the declaration `declared` the package has.
  /** @throws {CompileError | IoError} */
  add(
    this: Mut<this>,
    cx: Mut<Compilation>,
    g: Mut<Gathering>,
    declared: Declared,
    name: string,
    exported: boolean,
    at: Ref<Span>,
    given: string,
  ): void {
    const had = g.declaredHere.get(name);
    if (had !== undefined) {
      if (had.at.id !== declared.at.id)
        throw catalogued(
          "E0907",
          "modules.declaredTwice",
          [g.specifier, name],
          at.start,
          at.end,
        );
      return;
    }
    const [kept, here] = dup(declared);
    g.declaredHere.set(name, kept);
    const key = declaredAt(here);
    const before = this.packageClasses.get(key);
    if (before !== undefined) {
      const shared = specifierAs(cx.ids, before.name, name, at);
      const taken: Stmt = {
        id: nextId(cx.ids),
        kind: "import",
        typeOnly: true,
        defer: false,
        default: undefined,
        namespace: undefined,
        named: [shared],
        module: g.specifier,
        attributes: undefined,
        start: at.start,
        end: at.end,
      };
      g.targets.set(cloneStmt(taken), handleOf(before.from));
      g.statements.push(taken);
      if (exported) g.statements.push(exportAs(cx.ids, name, name, at));
      return;
    }
    let made: Stmt | undefined = undefined;
    try {
      made = jsDeclaration(
        cx.ids,
        here,
        g.reader.statementsOf(here),
        name,
        g.specifier,
        g.index,
        at,
        given,
      );
    } catch (e) {
      // A declaration only referred to that Fish can't take is left out, refused where named.
      if (exported || !(e instanceof CompileError)) throw e;
    }
    if (made === undefined) return;
    let overloads = jsOverloads(
      cx.ids,
      here,
      g.reader.statementsOf(here),
      made,
      name,
      g.specifier,
      g.index,
      given,
    );
    // The first signature lists the others, which are declared beside it too.
    let listed: Func[] = [];
    let group: Stmt[] = [];
    overloads.reverse();
    while (overloads.length > 0) {
      const [one, other] = dup(overloads.pop()!);
      listed.push(one);
      group.push(other);
    }
    if (listed.length > 0 && made.kind === "function" && made.js !== undefined)
      made.js.overloads = listed;
    group.unshift(made);
    const refers = referenced(group);
    const base = this.declarationFile(here.file);
    // Each is shifted on its own, as the first's shift also reaches the others it lists.
    let shifted: Stmt[] = [];
    group.reverse();
    while (group.length > 0) shifted.push(shiftSpansStmt(group.pop()!, base));
    const first = shifted.shift()!;
    // Exported under a name no source can write, so an import the package doesn't export is still
    // refused.
    if (
      first.kind === "interface" &&
      (exported || g.exportedAs.has(key)) &&
      !g.classes.some((c) => c.key === key)
    ) {
      const hidden = `${name} of a package`;
      g.classes.push({ key, name: hidden });
      g.statements.push(exportAs(cx.ids, name, hidden, at));
    }
    if (exported) {
      const start = first.start;
      const end = first.end;
      g.statements.push({
        id: nextId(cx.ids),
        kind: "export",
        body: first,
        start,
        end,
      });
    } else g.statements.push(first);
    shifted.reverse();
    while (shifted.length > 0) g.statements.push(shifted.pop()!);
    for (const n of refers) {
      const found = g.reader.resolve(cx.ids, here, n);
      if (found !== undefined) g.pending.push({ declared: found, name: n });
    }
  }

  // The blocks in a file of a package, read for them when the program doesn't import the file.
  /** @throws {CompileError | IoError} */
  blocksIn(
    this: Mut<this>,
    cx: Mut<Compilation>,
    read: Ref<Reader>,
    file: string,
  ): Namespace[] {
    const key = realPathOr(file);
    const known = this.rustBlocks.get(key);
    if (known !== undefined) return known;
    const text = readWith(read, file);
    this.rustBlocks.set(key, []);
    if (!text.includes("rust:")) return [];
    const base = this.declarationFile(file, text);
    let parsed: Stmt[];
    try {
      parsed = parse(text, cx.ids);
    } catch (e) {
      if (e instanceof CompileError) shiftError(e, base);
      throw e;
    }
    shiftSpansStmts(parsed, base);
    let blocks: Namespace[] = [];
    let rest: Stmt[] = [];
    parsed.reverse();
    while (parsed.length > 0) {
      const s = parsed.pop()!;
      if (!isRustBlock(s)) {
        rest.push(s);
        continue;
      }
      const block = rustBlockOf(s);
      if (block !== undefined) blocks.push(block);
    }
    if (blocks.length > 0) this.rustScopes.set(key, rustScopeOf(rest));
    const [kept, given] = dup(blocks);
    this.rustBlocks.set(key, kept);
    return given;
  }

  // What `import { f } from "rust:<crate>"` names: the functions the importing file's package
  // declares for the crate, which its fish.toml must list.
  /** @throws {CompileError | Error | IoError} */
  rustModule(
    this: Mut<this>,
    cx: Mut<Compilation>,
    read: Ref<Reader>,
    from: string,
    crate: string,
    s: Ref<Stmt>,
  ): Module {
    const pkg =
      this.fish !== undefined ? packageOf(this.fish, from) : undefined;
    let dependency: RustDependency | undefined = undefined;
    if (pkg !== undefined && pkg.manifest.rustDependencies !== undefined) {
      for (const d of pkg.manifest.rustDependencies)
        if (dependency === undefined && d.name === crate)
          dependency = copiedDependency(d);
    }
    if (pkg === undefined || dependency === undefined)
      throw catalogued(
        "E1004",
        "modules.rustNotDependency",
        [crate, MANIFEST],
        s.start,
        s.end,
      );
    const dir = pkg.dir;
    const key = `rust:${dir}:${crate}`;
    const known = this.byPath.get(key);
    if (known !== undefined) return known;
    let problems: string[] = [];
    let blocks: Namespace[] = [];
    let declaring = "";
    for (const file of fishFiles(dir, problems)) {
      // The blocks a file has are kept for the next crate, so only the matching ones are taken.
      let matching = this.blocksIn(cx, read, file).filter(
        (b) => b.name === `rust:${crate}`,
      );
      if (matching.length > 0) declaring = file;
      matching.reverse();
      while (matching.length > 0) blocks.push(matching.pop()!);
    }
    if (blocks.length === 0)
      throw catalogued(
        "E1004",
        "modules.rustUndeclared",
        [crate],
        s.start,
        s.end,
      );
    if (blocks.length > 1)
      throw catalogued(
        "E1004",
        "modules.rustDeclaredTwice",
        [crate],
        blocks[1]!.start,
        blocks[1]!.end,
      );
    this.rust.push({ dependency, dir });
    let statements: Stmt[] = [];
    const block = blocks.shift()!;
    if (block.body !== undefined)
      statements = block.body.map((st) =>
        rustFunction(cx.ids, cx.rust, crate, st),
      );
    // Each interface a Rust type implements is imported as the file declaring the block names it.
    let targets = noTargets();
    const scope = this.rustScopes.get(realpathSync(declaring));
    let named = new Set<string>();
    let imports: Stmt[] = [];
    if (block.body !== undefined && scope !== undefined) {
      for (const st of block.body) {
        const c = unwrapped(st);
        if (c.kind !== "class") continue;
        for (const t of c.implements) {
          if (t.kind !== "ref") continue;
          const name = t.name.split(".")[0]!;
          if (named.has(name)) continue;
          named.add(name);
          const imported = rustImport(
            cx.ids,
            scope,
            name,
            `./${basename(declaring)}`,
            t,
          );
          if (imported === undefined || imported.kind !== "import") continue;
          const target = this.target(
            cx,
            read,
            declaring,
            realpathSync(declaring),
            imported,
            imported.module,
            [],
          );
          targets.set(cloneStmt(imported), target);
          imports.push(imported);
        }
      }
    }
    imports.reverse();
    while (imports.length > 0) statements.unshift(imports.pop()!);
    const made: Module = {
      path: key,
      file: `rust:${crate}`,
      base: this.modules.length * (FILE_SPAN as usize),
      src: "",
      statements,
      targets,
      globals: new Map<string, Module>(),
    };
    const handle = handleOf(made);
    this.byPath.set(key, handleOf(made));
    this.modules.push(made);
    return handle;
  }
}

// Whether `file`, with top-level `statements`, is a test file: one under its package's `tests/`
// directory, or one declaring a test, a property or a fuzz target.
/** @throws {IoError} */
function testFile(
  fish: Ref<FishPackage[]>,
  file: string,
  statements: Ref<Stmt[]>,
): boolean {
  const pkg = packageOf(fish, file);
  if (
    pkg !== undefined &&
    realPathOr(file).startsWith(join(pkg.dir, "tests") + "/")
  )
    return true;
  for (const s of statements) {
    if (s.kind !== "expr" || s.expr.kind !== "call") continue;
    const callee: Ref<Expr> = s.expr.callee;
    if (
      callee.kind === "ident" &&
      (callee.name === "test" ||
        callee.name === "property" ||
        callee.name === "fuzz")
    )
      return true;
    if (
      callee.kind === "call" &&
      callee.callee.kind === "member" &&
      callee.callee.name === "each" &&
      callee.callee.object.kind === "ident" &&
      callee.callee.object.name === "test"
    )
      return true;
  }
  return false;
}

// Whether the package holding `file` is the one whose directory is `dir`.
/** @throws {IoError} */
function samePackage(
  dir: string,
  fish: Ref<FishPackage[]>,
  file: string,
): boolean {
  const from = packageOf(fish, file);
  return from !== undefined && from.dir === dir;
}

function copiedDependency(d: Ref<RustDependency>): RustDependency {
  const features: Ref<string[] | undefined> = d.features;
  return {
    name: d.name,
    start: d.start,
    end: d.end,
    package: d.package,
    version: d.version,
    features: features !== undefined ? features.slice() : undefined,
    defaultFeatures: d.defaultFeatures,
    path: d.path,
    git: d.git,
    rev: d.rev,
    tag: d.tag,
    branch: d.branch,
  };
}

// What an importer holds of the module it names: where it is, with none of its statements or of
// the modules it imports in turn, which the loader's list holds once. A reader of a target takes
// its path or its base and finds the module itself in that list; a copy of the module in every
// importer held a program's whole tree several times over.
function handleOf(m: Ref<Module>): Module {
  let out: Module = {
    path: m.path,
    file: m.file,
    base: m.base,
    src: "",
    statements: [],
    targets: noTargets(),
    globals: new Map<string, Module>(),
    whole: m.whole,
    pkg: m.pkg,
  };
  if (m.owner !== undefined)
    out.owner = { name: m.owner.name, dir: m.owner.dir, lib: m.owner.lib };
  return out;
}

function noTargets(): Targets {
  const targets: Targets = new NodeMap<Stmt, Module>();
  return targets;
}

function specifierAs(
  ids: Mut<Ids>,
  name: string,
  alias: string,
  at: Ref<Span>,
): Specifier {
  return {
    id: nextId(ids),
    name,
    alias,
    typeOnly: false,
    start: at.start,
    end: at.end,
  };
}

// `export { name as alias }`.
function exportAs(
  ids: Mut<Ids>,
  name: string,
  alias: string,
  at: Ref<Span>,
): Stmt {
  return {
    id: nextId(ids),
    kind: "exportNamed",
    typeOnly: false,
    specifiers: [specifierAs(ids, name, alias, at)],
    module: undefined,
    start: at.start,
    end: at.end,
  };
}

// Whether `file` is outside the dependency package whose directory is `dir`.
function outside(dir: string | undefined, file: string): boolean {
  return dir !== undefined && !file.startsWith(dir + "/");
}

function escaped(specifier: string, name: string, s: Ref<Stmt>): CompileError {
  return catalogued(
    "E0903",
    "modules.leadsOutside",
    [specifier, name],
    s.start,
    s.end,
  );
}

// The name a declaration is written with, if it has one.
function declaredName(s: Ref<Stmt>): string | undefined {
  if (
    s.kind === "function" ||
    s.kind === "enum" ||
    s.kind === "typeAlias" ||
    s.kind === "interface" ||
    s.kind === "namespace" ||
    s.kind === "importEquals" ||
    s.kind === "exportAsNamespace"
  )
    return s.name;
  if (s.kind === "class") return s.name;
  return undefined;
}

// What a file declaring a Rust block names at its top level: its imports, and the names it
// declares itself.
type RustScope = { imports: Stmt[]; declared: string[] };

function rustScopeOf(statements: Ref<Stmt[]>): RustScope {
  let imports: Stmt[] = [];
  let declared: string[] = [];
  for (const s of statements) {
    if (s.kind === "import") imports.push(cloneStmt(s));
    const name = declaredName(unwrapped(s));
    if (name !== undefined) declared.push(name);
  }
  return { imports, declared };
}

// An import of `name` alone for a Rust module, at `at`: as the declaring file imports it, or from
// that file itself (`self`) when it declares it there, which it must then export. A name it has
// neither way is left to the checker, which says it can't find it.
function rustImport(
  ids: Mut<Ids>,
  scope: Ref<RustScope>,
  name: string,
  self: string,
  at: Ref<TypeNode>,
): Stmt | undefined {
  for (const s of scope.imports) {
    if (s.kind !== "import") continue;
    if (s.default === name)
      return importOf(ids, s.module, name, undefined, undefined, at);
    if (s.namespace === name)
      return importOf(ids, s.module, undefined, name, undefined, at);
    if (s.named !== undefined) {
      for (const sp of s.named)
        if ((sp.alias ?? sp.name) === name)
          return importOf(
            ids,
            s.module,
            undefined,
            undefined,
            { name: sp.name, alias: sp.alias },
            at,
          );
    }
  }
  if (!scope.declared.includes(name)) return undefined;
  return importOf(
    ids,
    self,
    undefined,
    undefined,
    { name, alias: undefined },
    at,
  );
}

function importOf(
  ids: Mut<Ids>,
  module: string,
  d: string | undefined,
  ns: string | undefined,
  one: { name: string; alias: string | undefined } | undefined,
  at: Ref<TypeNode>,
): Stmt {
  const named: Specifier[] | undefined =
    one !== undefined
      ? [
          {
            id: nextId(ids),
            name: one.name,
            alias: one.alias,
            typeOnly: false,
            start: at.start,
            end: at.end,
          },
        ]
      : undefined;
  return {
    id: nextId(ids),
    kind: "import",
    typeOnly: false,
    defer: false,
    default: d,
    namespace: ns,
    named,
    module,
    attributes: undefined,
    start: at.start,
    end: at.end,
  };
}

// `declare module "rust:<crate>" { ... }`.
function isRustBlock(s: Ref<Stmt>): boolean {
  return (
    s.kind === "declare" &&
    s.body.kind === "namespace" &&
    s.body.quoted &&
    s.body.name.startsWith("rust:")
  );
}

// The namespace a `declare` holds.
function rustBlockOf(s: Stmt): Namespace | undefined {
  if (s.kind !== "declare") return undefined;
  const body = s.body;
  return body.kind === "namespace" ? body : undefined;
}

// A function or class a Rust module declares, exported, its bodies the crate's: under the Fish
// name, at the Rust path `@rust` gives from the crate's root, or else at the same name there.
/** @throws {CompileError} */
function rustFunction(
  ids: Mut<Ids>,
  rust: Mut<RustTables>,
  crate: string,
  s: Ref<Stmt>,
): Stmt {
  const f: Ref<Stmt> = s.kind === "export" ? s.body : s;
  if (f.kind === "class")
    return {
      id: nextId(ids),
      kind: "export",
      body: rustClass(ids, rust, crate, f),
      start: s.start,
      end: s.end,
    };
  if (f.kind !== "function")
    throw catalogued("E1004", "modules.rustModuleForm", [], s.start, s.end);
  if (f.body !== undefined)
    throw catalogued("E1004", "modules.rustFunctionBody", [], f.start, f.end);
  if (!RUST_NAME.test(f.name))
    throw catalogued(
      "E1004",
      "modules.rustFunctionName",
      [f.name],
      f.start,
      f.end,
    );
  const path =
    f.decorators !== undefined
      ? rustPath(f.decorators, f.name, "function")
      : f.name;
  const [declared, keyed] = dup<Func>({
    ...f,
    id: nextId(ids),
    decorators: undefined,
  });
  rust.names.set(keyed, { crate, path, symbol: rustSymbol(crate, path) });
  return {
    id: nextId(ids),
    kind: "export",
    body: declared,
    start: s.start,
    end: s.end,
  };
}

// A Rust type declared as a class: a handle holding the boxed Rust value, whose constructor,
// statics and methods are the type's.
/** @throws {CompileError} */
function rustClass(
  ids: Mut<Ids>,
  rust: Mut<RustTables>,
  crate: string,
  c: Ref<Extract<Stmt, { kind: "class" }>>,
): Stmt {
  if (c.name === undefined || !RUST_NAME.test(c.name))
    throw catalogued("E1004", "modules.rustTypeName", [], c.start, c.end);
  if (c.typeParams.length > 0)
    throw catalogued(
      "E1004",
      "modules.rustGeneric",
      [],
      c.typeParams[0]!.start,
      c.typeParams[0]!.end,
    );
  if (c.extends !== undefined)
    throw catalogued(
      "E1004",
      "modules.rustExtends",
      [],
      c.extends.start,
      c.extends.end,
    );
  // `@rust.local` marks a type that isn't Send: kept on the thread that made it.
  const local = c.decorators.some(isLocal);
  const path = rustPath(
    c.decorators.filter((d) => !isLocal(d)),
    c.name,
    "type",
  );
  let members: ClassMember[] = [];
  for (const m of c.members)
    members.push(rustMember(ids, rust, crate, path, m));
  // The one field, the address of the boxed value, which nothing in Fish reads; the IR holds it
  // as a pointer. It is a number to the checker, so the handle crosses threads as its type does.
  const at = { start: c.start, end: c.start };
  const handle: ClassMember = {
    id: nextId(ids),
    kind: "field",
    name: HANDLE,
    optional: false,
    definite: false,
    type: { id: nextId(ids), kind: "ref", name: "usize", args: [], ...at },
    init: undefined,
    modifiers: [],
    decorators: [],
    ...at,
  };
  let all: ClassMember[] = [handle];
  members.reverse();
  while (members.length > 0) all.push(members.pop()!);
  const [declared, keyed] = dup<Extract<Stmt, { kind: "class" }>>({
    ...c,
    id: nextId(ids),
    decorators: [],
    members: all,
  });
  rust.classNodes.set(keyed, { crate, path, name: c.name, local });
  return declared;
}

// A member of a Rust type's class, under the Rust path of the type's own.
/** @throws {CompileError} */
function rustMember(
  ids: Mut<Ids>,
  rust: Mut<RustTables>,
  crate: string,
  path: string,
  m: Ref<ClassMember>,
): ClassMember {
  const named =
    m.kind === "constructor"
      ? "new"
      : m.kind === "method" && typeof m.name === "string"
        ? m.name
        : undefined;
  if (
    named === undefined ||
    (m.kind !== "constructor" && m.kind !== "method") ||
    (m.kind === "method" && (m.optional || m.generator))
  ) {
    throw catalogued("E1004", "modules.rustMembers", [], m.start, m.end);
  }
  if (m.kind === "method" && m.name === "constructor")
    throw catalogued("E0407", "classes.methodConstructor", [], m.start, m.end);
  if (m.body !== undefined)
    throw catalogued("E1004", "modules.rustMemberBody", [], m.start, m.end);
  if (m.modifiers.some((x) => x !== "static"))
    throw catalogued("E1004", "modules.rustModifiers", [], m.start, m.end);
  if (m.kind === "method" && !RUST_NAME.test(named))
    throw catalogued(
      "E1004",
      "modules.rustFunctionName",
      [named],
      m.start,
      m.end,
    );
  const member = rustPath(m.decorators, named, "member");
  let copy = cloneClassMember(m);
  const id = nextId(ids);
  if (copy.kind === "method") {
    copy.id = id;
    copy.decorators = [];
    copy.body = [];
  } else if (copy.kind === "constructor") {
    copy.id = id;
    copy.decorators = [];
    copy.body = [];
  }
  const [declared, keyed] = dup(copy);
  rust.names.set(keyed, {
    crate,
    path: `${path}::${member}`,
    symbol: rustSymbol(crate, `${path}::${member}`),
  });
  return declared;
}

function isLocal(d: Ref<Expr>): boolean {
  return (
    d.kind === "member" &&
    d.object.kind === "ident" &&
    d.object.name === "rust" &&
    d.name === "local"
  );
}

// The Rust path of a declaration from its decorators: `@rust("path")` from the crate's root, or
// for a member from its type.
/** @throws {CompileError} */
function rustPath(
  decorators: Ref<Expr[]>,
  name: string,
  what: "function" | "type" | "member",
): string {
  let path = name;
  for (const d of decorators) {
    const only =
      what === "type"
        ? "modules.rustTypeDecorator"
        : what === "member"
          ? "modules.rustMemberDecorator"
          : "modules.rustFunctionDecorator";
    if (
      d.kind !== "call" ||
      d.callee.kind !== "ident" ||
      d.callee.name !== "rust"
    )
      throw catalogued("E1004", only, [], d.start, d.end);
    if (d.args.length !== 1)
      throw catalogued("E1004", "modules.rustPathArg", [], d.start, d.end);
    const arg: Ref<Expr> = d.args[0]!;
    if (arg.kind !== "string")
      throw catalogued("E1004", "modules.rustPathArg", [], d.start, d.end);
    const parts = arg.value.split("::");
    if (
      !parts.every((part) => RUST_NAME.test(part)) ||
      (what === "member" && parts.length > 1)
    ) {
      throw catalogued(
        "E1004",
        what === "member" ? "modules.rustMemberPath" : "modules.rustPath",
        [],
        arg.start,
        arg.end,
      );
    }
    path = arg.value;
  }
  return path;
}

// A statement under `declare` or `export`.
function unwrapped(s: Ref<Stmt>): Ref<Stmt> {
  if (s.kind === "declare") return unwrapped(s.body);
  if (s.kind === "export") return unwrapped(s.body);
  return s;
}

// The members of a name a file reaches, as `ns.f`, each where it is first reached.
function membersUsed(
  statements: Ref<Stmt[]>,
  name: string,
): { name: string; start: usize; end: usize }[] {
  let found: { name: string; start: usize; end: usize }[] = [];
  let seen = new Set<string>();
  walk({ of: "stmts", node: statements }, (x) => {
    if (x.of !== "expr") return;
    const n = x.node;
    if (
      n.kind === "member" &&
      n.object.kind === "ident" &&
      n.object.name === name &&
      !seen.has(n.name)
    ) {
      seen.add(n.name);
      found.push({ name: n.name, start: n.start, end: n.end });
    }
  });
  return found;
}

// The exports of the package an import names, once each name it imports is found among them;
// a name not found is refused saying what the package exports.
/** @throws {CompileError | IoError} */
function packageExports(
  ids: Mut<Ids>,
  reader: Mut<DeclarationReader>,
  from: string,
  specifier: string,
  s: Ref<Stmt>,
  entry: string,
  file: string | undefined,
): Exports {
  const declarations = file ?? typingsOf(from, specifier, s);
  const exports = reader.exportsOf(
    ids,
    declarations,
    file === undefined ? specifier : undefined,
  );
  if (typeof exports === "string")
    throw new CompileError("E0902", exports, s.start, s.end);
  let names: string[] = [];
  if (s.kind === "import") {
    if (s.default !== undefined) names.push("default");
    if (s.named !== undefined) for (const sp of s.named) names.push(sp.name);
  } else if (s.kind === "exportNamed")
    for (const sp of s.specifiers) names.push(sp.name);
  const missing = names.find((n) => !exports.names.has(n));
  if (missing !== undefined) {
    let known: string[] = [];
    for (const k of exports.names.keys()) known.push(k);
    known.sort();
    const listed =
      known.length === 0
        ? "nothing"
        : known
            .slice(0, 12)
            .map((n) => `'${n}'`)
            .join(", ") +
          (known.length > 12 ? `, and ${known.length - 12} more` : "");
    // What a re-export couldn't reach may be where the name is.
    const unread =
      exports.problems.length > 0 ? `; ${exports.problems[0]}` : "";
    const at = specifierAt(s, missing);
    throw catalogued(
      "E0902",
      missing === "default"
        ? "modules.packageNoDefault"
        : "modules.packageNoExport",
      [
        specifier,
        missing,
        relative(dirname(entry), declarations),
        listed,
        unread,
      ],
      at.start,
      at.end,
    );
  }
  return exports;
}

// The declaration file of a package a file imports.
/** @throws {CompileError} */
function typingsOf(from: string, specifier: string, s: Ref<Stmt>): string {
  // A name a Node module has is that module, unless an npm package of that name is installed, as
  // a bundler takes it.
  const found =
    specifier.startsWith("node:") || specifier.startsWith("std:")
      ? undefined
      : findTypings(from, specifier);
  const node = specifier.startsWith("node:");
  const near =
    node || found === undefined || "missing" in found
      ? nearest(
          node ? specifier.slice("node:".length as i64) : specifier,
          [...STD_NAMES].filter((n) => !bunOnly(n)),
        )
      : undefined;
  const meant =
    near === undefined ? "" : `; did you mean '${node ? "node:" : ""}${near}'?`;
  if (
    found === undefined ||
    ("missing" in found && NODE_MODULES.has(specifier.split("/")[0]!))
  ) {
    if (
      node &&
      !NODE_MODULES.has(
        specifier.slice("node:".length as i64).split("/")[0]!,
      ) &&
      near !== undefined
    )
      throw new CompileError(
        "E0908",
        `'${specifier}' isn't a Node module${meant}`,
        s.start,
        s.end,
      );
    throw catalogued(
      "E0908",
      "modules.nodeModuleMissing",
      [specifier],
      s.start,
      s.end,
    );
  }
  if ("missing" in found)
    throw new CompileError(
      "E0902",
      `${found.missing}${found.missing.startsWith("can't find the package") ? meant : ""}`,
      s.start,
      s.end,
    );
  return found.file;
}

// Where an import or re-export names `name`, or the statement when it names it as its default.
function specifierAt(s: Ref<Stmt>, name: string): Span {
  if (s.kind === "import" && s.named !== undefined) {
    for (const sp of s.named)
      if (sp.name === name) return { start: sp.start, end: sp.end };
  } else if (s.kind === "exportNamed") {
    for (const sp of s.specifiers)
      if (sp.name === name) return { start: sp.start, end: sp.end };
  }
  return { start: s.start, end: s.end };
}

// The names a file declares or imports at its top level.
function topNames(statements: Ref<Stmt[]>): Set<string> {
  let bound = new Set<string>();
  for (const s of statements) {
    if (s.kind === "import") {
      if (s.default !== undefined) bound.add(s.default);
      if (s.namespace !== undefined) bound.add(s.namespace);
      if (s.named !== undefined)
        for (const sp of s.named)
          bound.add(sp.alias !== undefined ? sp.alias : sp.name);
    } else if (s.kind === "export")
      for (const n of namesOf(s.body)) bound.add(n);
    else if (s.kind === "exportDefault" && s.declaration !== undefined)
      for (const n of namesOf(s.declaration)) bound.add(n);
    else for (const n of namesOf(s)) bound.add(n);
  }
  return bound;
}

// Whether std declares `name` for its own code, or the checker knows it by name there.
function namedInStd(name: string): boolean {
  const names = (text: string): boolean => {
    for (let at = text.indexOf(name); at >= 0; at = text.indexOf(name, at + 1))
      if (
        !/^[\w$]/.test(text.slice(at + (name.length as i64))) &&
        !(at > 0 && /[\w$]/.test(text[(at - 1) as usize]))
      )
        return true;
    return false;
  };
  return (
    names(STD_SOURCE) || Object.values(STD_MODULES).some((text) => names(text))
  );
}

// The start of each family of std's own helpers that JSX, derives, actors and lifted tests name in
// the code they write. A program's macros can name them too, so none may take an address or a handle.
const WRITTEN = [
  "__html",
  "__island",
  "__bin",
  "__mp",
  "__cbor",
  "__pack",
  "__prop",
  "__actor",
  "__Actor",
  "__FatalTextDecoder",
];

// Whether `name` is of one of those families.
export function isWritten(name: string): boolean {
  return name.startsWith("__") && WRITTEN.some((w) => name.startsWith(w));
}

// Finds where code names what std keeps to itself without importing it, as `__tlsClient`, which a
// section of std puts in every file's reach: a name starting `__` that the code declares nowhere.
class StdNames implements Scoping {
  // The file's text and where it starts in the program, which tell a name the program wrote from
  // one the parser did, as JSX's helpers.
  src: string;
  base: usize;
  // The names declared at the file's top level.
  given: Set<string>;
  // Whether macros have run, so a name not in the text may be one's.
  expanded: boolean;
  // Local types, type parameters and the names 'infer' and mapped types bind, which a scoped walk
  // doesn't keep.
  types: Set<string> = new Set<string>();
  found: { name: string; at: Span } | undefined = undefined;

  constructor(src: string, base: usize, given: Set<string>, expanded: boolean) {
    this.src = src;
    this.base = base;
    this.given = given;
    this.expanded = expanded;
  }

  matters(name: string): boolean {
    return name.startsWith("__");
  }

  stopped(): boolean {
    return this.found !== undefined;
  }

  visit(this: Mut<this>, x: Ref<AnyNode>, hidden: Ref<Set<string>>): boolean {
    if (x.of === "matchArm") {
      const { pattern, guard, body } = x.node;
      const inner = joined(hidden, bindings(pattern));
      if (guard !== undefined)
        scopedWalk(this, { of: "expr", node: guard }, inner);
      if (body.kind === "block")
        scopedWalk(this, { of: "stmt", node: body }, inner);
      else scopedWalk(this, { of: "expr", node: body }, inner);
      return true;
    }
    if (x.of === "objectProp") {
      const p = x.node;
      if (p.kind === "shorthand") this.named(p.name, p, hidden);
    } else if (x.of === "typeNode") {
      const t = x.node;
      if (t.kind === "ref" && !this.types.has(t.name) && this.wrote(t.name, t))
        this.named(t.name, t, hidden);
    } else if (x.of === "expr") {
      const e = x.node;
      if (e.kind === "ident") {
        if (this.wrote(e.name, e)) this.named(e.name, e, hidden);
      } else if (e.kind === "destructure") {
        let targets: { name: string; start: usize; end: usize }[] = [];
        boundIn(e.pattern, targets);
        for (const t of targets) this.named(t.name, t, hidden);
      }
    } else if (x.of === "stmt") {
      const s = x.node;
      if (s.kind === "exportNamed" && s.module === undefined)
        for (const sp of s.specifiers) this.named(sp.name, sp, hidden);
      // A `matches` test binds its names in the branch it proves alone.
      if (s.kind === "if" && s.cond.kind === "matchesPattern") {
        const inner = joined(hidden, bindings(s.cond.pattern));
        scopedWalk(this, { of: "expr", node: s.cond }, hidden);
        scopedWalk(this, { of: "stmts", node: s.then }, inner);
        if (s.else !== undefined)
          scopedWalk(this, { of: "stmts", node: s.else! }, hidden);
        return true;
      }
    }
    return false;
  }

  wrote(name: string, at: Ref<Span>): boolean {
    if (!name.startsWith("__")) return false;
    if (
      at.start >= this.base &&
      this.src.startsWith(name, (at.start - this.base) as i64)
    )
      return true;
    return this.expanded && !isWritten(name);
  }

  named(
    this: Mut<this>,
    written: string,
    at: Ref<Span>,
    hidden: Ref<Set<string>>,
  ): void {
    if (this.found !== undefined || !written.startsWith("__")) return;
    const name = written.split(".")[0]!;
    if (hidden.has(name) || this.given.has(name) || !namedInStd(name)) return;
    this.found = { name, at: { start: at.start, end: at.end } };
  }

  statement(this: Mut<this>, s: Ref<Stmt>): void {
    walk({ of: "stmt", node: s }, (x) => {
      if (x.of === "typeParam") this.types.add(x.node.name);
      if (x.of === "typeNode") {
        const t = x.node;
        if (t.kind === "infer" || t.kind === "mapped") this.types.add(t.name);
      }
      if (x.of !== "stmt") return;
      const d = x.node;
      if (d.kind === "typeAlias" || d.kind === "interface")
        this.types.add(d.name);
    });
    scopedWalk(this, { of: "stmt", node: s }, new Set<string>());
  }
}

// Refuses a file naming what std keeps to itself: all of it, or its "macros" alone, as they may yet
// declare or drop names the rest uses, or, once "expanded", what they made too.
/** @throws {CompileError} */
export function refuseStdNames(
  code: Ref<Stmt[]>,
  text: string,
  base: usize,
  part: "all" | "macros" | "expanded",
): void {
  if (part !== "expanded" && !/\b__[A-Za-z]/.test(text)) return;
  let w = new StdNames(text, base, topNames(code), part === "expanded");
  // A macro or a lint is gone once it has run, and with it what its name hides.
  for (const s of code) {
    const d = innerOf(s);
    if (d.kind === "function" && d.macro) w.given.delete(d.name);
  }
  for (const s of code) {
    const d = innerOf(s);
    if (part !== "macros" || (d.kind === "function" && d.macro)) w.statement(s);
  }
  if (w.found !== undefined) {
    const { name, at } = w.found!;
    throw catalogued("E0401", "modules.stdName", [name], at.start, at.end);
  }
}

// The std modules a file uses as globals: a member of a std module's name, as `os.hostname`,
// where the file neither declares nor imports that name.
function globalsIn(statements: Ref<Stmt[]>): string[] {
  const bound = topNames(statements);
  let found: string[] = [];
  let seen = new Set<string>();
  walk({ of: "stmts", node: statements }, (x) => {
    if (x.of !== "expr") return;
    const n = x.node;
    if (
      n.kind === "member" &&
      n.object.kind === "ident" &&
      STD_NAMES.has(n.object.name) &&
      !bound.has(n.object.name) &&
      !seen.has(n.object.name)
    ) {
      seen.add(n.object.name);
      found.push(n.object.name);
    }
  });
  return found;
}

// The names of std's modules a program may also write bare, as its table has them.
function bareNames(): Set<string> {
  let names = new Set<string>();
  for (const name of Object.keys(STD_MODULES))
    if (!STD_ONLY.has(name)) names.add(name);
  return names;
}

const STD_NAMES = bareNames();

// Test-runner forms that Bun imports from "bun:test" and Fish lifts before checking.
const BUN_TEST_FORMS = new Set<string>([
  "test",
  "it",
  "describe",
  "beforeAll",
  "beforeEach",
  "afterEach",
  "afterAll",
]);

// Test-runner forms that Node imports from "node:test" and Fish lifts before checking.
const NODE_TEST_FORMS = new Set<string>([
  "test",
  "it",
  "describe",
  "suite",
  "before",
  "after",
  "beforeEach",
  "afterEach",
]);

// The largest file an import embeds as JSON, text or bytes: past this, it is data to read while running.
const JSON_LIMIT: usize = 1024 * 1024;

// The `type` an import's attributes give, as `with { type: "json" }` does.
function attributeType(s: Ref<Stmt>): string | undefined {
  if (s.kind !== "import" || s.attributes === undefined) return undefined;
  const a: Ref<Expr> = s.attributes!;
  if (a.kind !== "object") return undefined;
  for (const p of a.props) {
    if (
      p.kind === "property" &&
      typeof p.key === "string" &&
      p.key === "type" &&
      p.value.kind === "string"
    )
      return p.value.value;
  }
  return undefined;
}

// The file a statement imports from, or re-exports from.
export function specifierOf(s: Ref<Stmt>): string | undefined {
  if (s.kind === "import" || s.kind === "exportAll") return s.module;
  if (s.kind === "exportNamed") return s.module;
  return undefined;
}

// The file a relative specifier names, as TypeScript resolves one: the extension may be left out
// or written as TypeScript's or JavaScript's, and a directory means its `index.fsh`. A `.ts` file
// stands in where its `.fsh` file isn't, so a TypeScript project ports in place. When none is
// found, the files looked for are added to `looked`.
/** @throws {CompileError | IoError} */
export function resolveSpecifier(
  from: string,
  specifier: string,
  at: Ref<Span>,
  looked: Mut<string[]>,
): string {
  if (!/^\.\.?(\/|$)/.test(specifier)) {
    throw catalogued(
      "E0901",
      "modules.notAPath",
      [specifier],
      at.start,
      at.end,
    );
  }
  const path = join(dirname(from), specifier);
  const bare = path.replace(/\.(ts|js|mts|mjs)$/, "");
  const candidates = path.endsWith(".fsh")
    ? [path]
    : bare !== path
      ? [`${bare}.fsh`, `${bare}.ts`]
      : [
          `${path}.fsh`,
          join(path, "index.fsh"),
          `${path}.ts`,
          join(path, "index.ts"),
        ];
  for (const c of candidates)
    if (existsSync(c) && statSync(c).isFile()) return c;
  for (const c of candidates) looked.push(resolve(c));
  const tried = candidates
    .map((c) => `'${relative(dirname(from), c)}'`)
    .join(" and ");
  throw catalogued(
    "E0901",
    "modules.cantFindLooked",
    [specifier, `${tried}${nearFile(path, specifier)}`],
    at.start,
    at.end,
  );
}

// "; did you mean './x'?" for the importable file or directory beside the one `path` names whose
// name is closest to it, written as `specifier` was, or nothing.
/** @throws {IoError} */
function nearFile(path: string, specifier: string): string {
  const dir = dirname(path);
  if (!existsSync(dir) || !statSync(dir).isDirectory()) return "";
  const stem = (name: string): string =>
    name.replace(/\.(fsh|ts|js|mts|mjs)$/, "");
  let names: string[] = [];
  for (const entry of readdirSync(dir)) {
    const full = join(dir, entry);
    if (
      entry.endsWith(".fsh")
        ? statSync(full).isFile()
        : existsSync(join(full, "index.fsh"))
    )
      names.push(stem(entry));
  }
  const written = basename(specifier);
  const near = specifier.endsWith(written)
    ? nearest(stem(written), names)
    : undefined;
  if (near === undefined) return "";
  return `; did you mean '${specifier.slice(0, (specifier.length - written.length) as i64)}${near}${written.slice(stem(written).length as i64)}'?`;
}

// A top-level declaration, under the name it has program-wide. A `fixed` one keeps its name: a C
// function, which two files may both declare, and the entry's `main` and exported functions.
// `file` is the index of the file declaring it, which with its name tells it from any other.
// `type`: a program's own type starting '__', always told apart, since a value of its name may be std's.
type Decl = {
  name: string;
  unique: string;
  fixed: boolean;
  file: usize;
  type: boolean;
};
// What an import binds: the module's index among the program's, and the name it exports.
// `made`: linking wrote it, as for `process.env.HOME = v`, so it may name what std keeps to itself.
type Import = { from: usize; name: string; at: Span; made: boolean };
export type Linked = {
  path: string;
  file: string;
  base: usize;
  pkg: string | undefined;
  index: usize;
  // The file's declarations with exports unwrapped, imports and re-exports left out.
  body: Stmt[];
  own: Map<string, Decl>;
  imports: Map<string, Import>;
  // What each exported name is: a name in the file, or another file's export.
  exports: Map<string, { local: string } | { from: usize; name: string }>;
  // Where each is written, and whether as a type alone.
  exportedAt: Map<string, { at: Span; typeOnly: boolean }>;
  stars: usize[];
  used: Set<string>;
  // The files it imports or re-exports from, in the order it names them.
  deps: usize[];
  // The imports the file writes that nothing in it uses, a macro's still among them.
  unused: Written[];
};
// An import binding as the file writes it: its name in the file, and where.
type Written = { alias: string; at: Span };

// The program the checker reads: every file's declarations, each file seeing only its own names
// and what it imports. A top-level name keeps its spelling unless that would mean something else
// in another file, when it takes a suffix telling the files apart (`helper-fsh2`), which messages leave
// out. Only the entry file keeps `export function`, which a library makes a C function.
// With `lenient`, an import of a name no file exports is left unlinked, as one an expansion of a
// macro has yet to make.
/** @throws {CompileError} */
export function flatten(
  compilation: Mut<Compilation>,
  loaded: Mut<Loaded>,
  library = false,
  lenient = false,
): Stmt[] {
  let indexOf = new Map<string, usize>();
  for (let i: usize = 0; i < loaded.modules.length; i++)
    indexOf.set(loaded.modules[i]!.path, i);
  let all: Linked[] = [];
  // JavaScript takes every kind of export, so C's rules for a library's are native's alone.
  const js = compilation.session.build?.triple === "js";
  for (let i: usize = 0; i < loaded.modules.length; i++) {
    const l = linkOf(
      compilation.ids,
      loaded.modules,
      i,
      indexOf,
      library && !js,
    );
    all.push(l);
  }
  const modules: Ref<Module[]> = loaded.modules;
  for (const l of all) {
    for (const [alias, imp] of l.imports) {
      const name = imp.name;
      const at: Ref<Span> = imp.at;
      if (!imp.made && !l.path.startsWith("std:")) {
        const kept = keptByStd(all, imp.from, name, new Set<string>());
        if (kept !== undefined) throw stdInternal(kept!.name, kept!.file, at);
      }
      if (l.own.has(alias))
        throw catalogued(
          "E0907",
          "modules.importedAndDeclared",
          [alias, name, `${alias.slice(0, 1).toUpperCase()}${alias.slice(1)}`],
          at.start,
          at.end,
        );
      if (
        exported(all, imp.from, name, new Set<string>()) !== undefined ||
        lenient
      )
        continue;
      const from: Ref<Module> = modules[imp.from]!;
      // A std module's own declarations aren't for a program to export.
      const hidden =
        all[imp.from]!.own.has(name) && !from.path.startsWith("std:")
          ? message("modules.notExported", [name])
          : "";
      // Reached by a package's name from outside it, the lib is all there is to see.
      const owner: Ref<{ name: string; dir: string; lib: string } | undefined> =
        from.owner;
      if (owner !== undefined && l.pkg !== owner.dir) {
        // Only the package's files this build loaded are known; one its lib never imports isn't.
        const inner =
          name !== "default" &&
          all.some(
            (m) =>
              m.index !== imp.from &&
              m.pkg === owner.dir &&
              m.exports.has(name),
          );
        if (inner)
          throw catalogued(
            "E0903",
            "modules.privateToPackage",
            [name, owner.name, owner.lib],
            at.start,
            at.end,
          );
        throw catalogued(
          "E0902",
          name === "default" ? "modules.libNoDefault" : "modules.libNoExport",
          [name, owner.name, owner.lib, hidden],
          at.start,
          at.end,
        );
      }
      if (name === "default")
        throw catalogued(
          "E0902",
          "modules.noDefaultExport",
          [from.file, hidden],
          at.start,
          at.end,
        );
      throw catalogued(
        "E0902",
        "modules.noNamedExport",
        [
          from.file,
          name,
          hidden !== ""
            ? hidden
            : didYouMean(
                name,
                [...all[imp.from]!.exports.keys()].filter(
                  (e) => !e.startsWith("__"),
                ),
              ),
        ],
        at.start,
        at.end,
      );
    }
  }
  if (!lenient) compilation.importWarnings = unusedImports(all);
  const taken = settledUniques(all);
  if (js && !lenient) compilation.moduleExports = moduleExports(all);
  let names = new Map<usize, Map<string, string>>();
  for (const l of all) {
    let written = new Map<string, string>();
    for (const d of l.own.values()) written.set(d.unique, d.name);
    for (const alias of l.imports.keys()) {
      const d = local(all, l.index, alias, new Set<string>());
      if (d !== undefined) written.set(d.unique, alias);
    }
    names.set(l.base, written);
  }
  let foreign = new Map<string, { signature: string; file: string }>();
  let program: Stmt[] = [];
  // A library has no start-up, so its top-level code stays where the checker refuses it; a macro
  // round's copy of the program leaves it where it was.
  let runs: Stmt[][] = [];
  let initsByFile: string[][] = [];
  let imports: usize[][] = [];
  for (let li: usize = 0; li < all.length; li++) {
    const to = renamesIn(all, li, taken);
    let body = all[li]!.body.splice(0);
    renameIn(compilation.ids, body, (name) => to.get(name));
    const file = all[li]!.file;
    // Std's consts are all computed while compiling.
    const starts = !library && !lenient;
    const consts = starts && !modules[li]!.path.startsWith("std:");
    let ran: Stmt[] = [];
    let fileInits: string[] = [];
    body.reverse();
    while (body.length > 0) {
      const s = body.pop()!;
      if (starts && runsAtStartUp(s)) {
        if (!(li === 0 && callsMain(s))) ran.push(s);
        continue;
      }
      if (consts) {
        let made = makings(compilation.ids, s);
        made.reverse();
        while (made.length > 0) ran.push(made.pop()!);
      }
      const d: Ref<Stmt> = s.kind === "export" ? s.body : s;
      if (d.kind === "function" && d.init === true) fileInits.push(d.name);
      if (firstForeign(s, foreign, file !== "" ? file : "the entry file"))
        program.push(s);
    }
    runs.push(ran);
    initsByFile.push(fileInits);
    imports.push([...all[li]!.deps]);
  }
  const started = startUp(compilation.ids, program, runs, imports);
  if (started !== undefined) loaded.startUp = started;
  if (!lenient) {
    let initOrder: string[] = [];
    for (const i of evaluationOrder(imports))
      for (const name of initsByFile[i]!) initOrder.push(name);
    compilation.initOrder = initOrder.length > 0 ? initOrder : undefined;
  }
  if (!lenient) compilation.fileNames = names;
  if (!lenient) compilation.published = publishedNames(all, loaded.modules);
  // Kept for a file read again into the same program, as `fishc watch` does; their bodies are
  // the program's now.
  if (!lenient) loaded.links = all;
  // Linking a file reads the others' statements, so each kept its own; a plain build reads none
  // again, so they go before the check holds the program beside them.
  if (!lenient && compilation.session.plain === true)
    for (let i: usize = 0; i < loaded.modules.length; i++)
      loaded.modules[i]!.statements = [];
  return program;
}

// Each import a file writes and never uses. A macro's is left out, as its use is gone once the macro
// has expanded.
function unusedImports(all: Ref<Linked[]>): CompileError[] {
  let out: CompileError[] = [];
  for (const l of all) {
    for (const w of l.unused) {
      const imp = l.imports.get(w.alias);
      const d =
        imp !== undefined
          ? exported(all, imp.from, imp.name, new Set<string>())
          : undefined;
      if (d !== undefined && all[d.file]!.body.some((s) => isMacro(s, d.name)))
        continue;
      out.push(
        new CompileError(
          "W0013",
          `unused import '${w.alias}'; remove it`,
          w.at.start,
          w.at.end,
        ),
      );
    }
  }
  return out;
}

// Whether a file's statement declares the macro `name`.
function isMacro(s: Ref<Stmt>, name: string): boolean {
  const d: Ref<Stmt> = s.kind === "export" ? s.body : s;
  return d.kind === "function" && d.macro && d.name === name;
}

// Every name the entry file exports, its own and those its `export *`s pass on, which leave out
// the default and what std keeps to itself.
function moduleExports(all: Ref<Linked[]>): ModuleExport[] {
  let out: ModuleExport[] = [];
  let seen = new Set<string>();
  let files: usize[] = [0];
  for (let i: usize = 0; i < files.length; i++) {
    const l: Ref<Linked> = all[files[i]!]!;
    for (const [name, { at, typeOnly }] of l.exportedAt) {
      if (seen.has(name) || (i > 0 && name === "default")) continue;
      if (keptByStd(all, files[i]!, name, new Set<string>()) !== undefined)
        continue;
      seen.add(name);
      out.push({
        name,
        unique: exported(all, 0, name, new Set<string>())?.unique,
        typeOnly,
        at: { start: at.start, end: at.end },
      });
    }
    for (const star of l.stars) if (!files.includes(star)) files.push(star);
  }
  return out;
}

// The program-wide names of what each Fish package's lib exports, which other packages may call.
function publishedNames(
  all: Ref<Linked[]>,
  modules: Ref<Module[]>,
): Set<string> {
  let out = new Set<string>();
  for (let i: usize = 0; i < all.length; i++) {
    if (modules[i]!.owner === undefined) continue;
    let names: string[] = [...all[i]!.exports.keys()];
    for (const star of all[i]!.stars)
      for (const n of all[star]!.exports.keys()) names.push(n);
    for (const n of names) {
      const d = exported(all, i, n, new Set<string>());
      if (d !== undefined) out.add(d.unique);
    }
  }
  return out;
}

// The file at `index` parsed again from `text`, as loading parsed it: its spans in its own place
// in the program and its `import.meta` lowered. Each import keeps the id its statement had, so it
// still reaches the file it did; the caller has found the file's imports unchanged. Gives why it
// can't be parsed in place instead, when it holds a Rust block or reaches another global.
/** @throws {CompileError} */
export function reparsedFile(
  ids: Mut<Ids>,
  loaded: Ref<Loaded>,
  index: usize,
  text: string,
): { statements: Stmt[]; fallback: string | undefined } {
  const m: Ref<Module> = loaded.modules[index]!;
  if (m.embedded === true)
    return { statements: [], fallback: "the file is imported as data" };
  let parsed = parse(text, ids);
  if (m.base > 0) shiftSpansStmts(parsed, m.base);
  lowerImportMeta(ids, parsed, m.path, index === 0);
  lowerCommonJs(parsed);
  lowerZod(ids, parsed);
  if (parsed.some((s) => isRustBlock(s)))
    return { statements: [], fallback: "the file declares Rust" };
  if (m.rc === true)
    return {
      statements: [],
      fallback: "the file is in the reference-counted edition",
    };
  if (
    m.spaced === true ||
    parsed.some(
      (s) =>
        s.kind === "namespace" ||
        (s.kind === "export" && s.body.kind === "namespace"),
    )
  )
    return {
      statements: [],
      fallback: "the file declares or imports namespaces",
    };
  // What a macro made of the file is in the program, which the file as written isn't.
  if (parsed.some((s) => decorated(s)))
    return { statements: [], fallback: "the file has decorators or macros" };
  refuseStdNames(parsed, text, m.base, "all");
  const known = m.targets.ids();
  let at: usize = 0;
  for (let i: usize = 0; i < parsed.length; i++) {
    if (specifierOf(parsed[i]!) === undefined) continue;
    if (at >= known.length)
      return { statements: [], fallback: "the file's imports changed" };
    renumbered(parsed[i]!, known[at]!);
    at++;
  }
  if (at !== known.length)
    return { statements: [], fallback: "the file's imports changed" };
  if (parsed.some((s) => runsAtStartUp(s)))
    return {
      statements: [],
      fallback: "the program has top-level code that runs at start-up",
    };
  const globals = globalsIn(parsed);
  if (
    globals.length !== m.globals.size ||
    globals.some((g) => !m.globals.has(g))
  )
    return {
      statements: [],
      fallback: "the file reaches other std modules through their names",
    };
  return { statements: parsed, fallback: undefined };
}

// Whether a top-level statement is a macro, or has a decorator a macro expands.
function decorated(s: Ref<Stmt>): boolean {
  const d: Ref<Stmt> =
    s.kind === "export"
      ? s.body
      : s.kind === "exportDefault" && s.declaration !== undefined
        ? s.declaration
        : s;
  if (d.kind === "function")
    return d.macro || (d.decorators !== undefined && d.decorators.length > 0);
  if (d.kind === "declare" && d.body.kind === "function")
    return (
      (d.body.decorators !== undefined && d.body.decorators.length > 0) ||
      d.body.params.some((p) => p.decorators.length > 0)
    );
  if (d.kind === "class")
    return (
      d.decorators.length > 0 ||
      d.members.some(
        (m) =>
          m.kind !== "index" &&
          m.kind !== "staticBlock" &&
          m.decorators.length > 0,
      )
    );
  if (d.kind === "typeAlias")
    return d.decorators !== undefined && d.decorators.length > 0;
  if (d.kind === "interface")
    return d.decorators !== undefined && d.decorators.length > 0;
  if (d.kind === "enum")
    return d.decorators !== undefined && d.decorators.length > 0;
  return false;
}

// Gives an import or re-export statement the id `id`.
function renumbered(s: Mut<Stmt>, id: usize): void {
  switch (s.kind) {
    case "import":
      s.id = id;
      break;
    case "exportAll":
      s.id = id;
      break;
    case "exportNamed":
      s.id = id;
      break;
  }
}

// The file at `index`, given as `statements` read again from `text`, linked into the program
// `loaded` holds as its first link linked it: its statements renamed as they are in the program,
// or why that can't be, when its declarations, imports or exports, or the unique names any file's
// declarations take, come out otherwise. Its module and link are replaced either way.
/** @throws {CompileError} */
export function relinkedFile(
  ids: Mut<Ids>,
  loaded: Mut<Loaded>,
  index: usize,
  text: string,
  statements: Stmt[],
  library: boolean,
): { statements: Stmt[]; fallback: string | undefined } {
  if (loaded.links === undefined)
    return { statements: [], fallback: "the program wasn't linked" };
  if (statements.some((s) => s.kind === "declare"))
    return { statements: [], fallback: "the file declares C or JS names" };
  let m: Mut<Module> = loaded.modules[index]!;
  m.src = text;
  m.statements = statements;
  let indexOf = new Map<string, usize>();
  for (let i: usize = 0; i < loaded.modules.length; i++)
    indexOf.set(loaded.modules[i]!.path, i);
  let l = linkOf(ids, loaded.modules, index, indexOf, library);
  let links: Mut<Linked[]> = loaded.links!;
  const before = uniquesOf(links);
  const same = sameLink(links[index]!, l);
  links[index] = l;
  const taken = settledUniques(links);
  if (!same)
    return {
      statements: [],
      fallback: "the file's declarations, imports or exports changed",
    };
  if (uniquesOf(links) !== before)
    return {
      statements: [],
      fallback: "a file's declaration takes another name in the program",
    };
  const to = renamesIn(links, index, taken);
  let body = links[index]!.body.splice(0);
  renameIn(ids, body, (name) => to.get(name));
  return { statements: body, fallback: undefined };
}

// Every declaration's unique name, file by file, as one text to compare.
function uniquesOf(links: Ref<Linked[]>): string {
  let out: string[] = [];
  for (const l of links)
    for (const [name, d] of l.own) out.push(`${l.index}:${name}=${d.unique}`);
  return out.join(",");
}

// Whether two links of a file declare, import and export the same names.
function sameLink(a: Ref<Linked>, b: Ref<Linked>): boolean {
  const own = (l: Ref<Linked>) =>
    [...l.own].map(([n, d]) => `${n}=${d.name}:${d.fixed}:${d.type}`).join(",");
  const imports = (l: Ref<Linked>) =>
    [...l.imports].map(([n, i]) => `${n}=${i.from}.${i.name}`).join(",");
  const exports = (l: Ref<Linked>) =>
    [...l.exports]
      .map(([n, e]) =>
        "local" in e ? `${n}=${e.local}` : `${n}=${e.from}.${e.name}`,
      )
      .join(",");
  return (
    own(a) === own(b) &&
    imports(a) === imports(b) &&
    exports(a) === exports(b) &&
    a.stars.join(",") === b.stars.join(",")
  );
}

// Settles each top-level declaration's unique name, giving every unique name taken. A name keeps
// its spelling unless another file uses it for something else, its own local or a std name, which
// would otherwise reach this declaration.
function settledUniques(all: Mut<Linked[]>): Set<string> {
  let taken = new Set<string>();
  for (let li: usize = 0; li < all.length; li++) {
    let names: string[] = [];
    for (const name of all[li]!.own.keys()) names.push(name);
    for (const name of names) {
      const d = all[li]!.own.get(name);
      if (d === undefined) continue;
      const elsewhere = all.some(
        (o) =>
          o.index !== li &&
          o.used.has(d.name) &&
          !sameDecl(local(all, o.index, d.name, new Set<string>()), d),
      );
      let unique =
        !d.type && (d.fixed || (!elsewhere && !taken.has(d.name)))
          ? d.name
          : apart(d.name, all[li]!.path);
      if (!d.fixed && taken.has(unique)) {
        let probe: usize = 1;
        while (taken.has(`${unique}${probe}`)) probe++;
        unique = `${unique}${probe}`;
      }
      taken.add(unique);
      all[li]!.own.set(name, {
        name: d.name,
        unique,
        fixed: d.fixed,
        file: d.file,
        type: d.type,
      });
    }
  }
  return taken;
}

// What each name file `li` uses is renamed to in the program.
function renamesIn(
  all: Ref<Linked[]>,
  li: usize,
  taken: Ref<Set<string>>,
): Map<string, string> {
  let to = new Map<string, string>();
  for (const name of all[li]!.used) {
    // `name-fsh<n>`, a name a macro's quote written in file n pins, is what `name` means there.
    const pinned = /^(.*)-fsh(\d+)$/.exec(name);
    if (pinned !== null) {
      const meant = String(pinned[1]);
      const there = Number(String(pinned[2]));
      const d =
        there !== null && there < (all.length as f64)
          ? local(all, there as usize, meant, new Set<string>())
          : undefined;
      if (d !== undefined) to.set(name, d.unique);
      continue;
    }
    const d = local(all, li, name, new Set<string>());
    // A name another file declares, and this one neither declares nor imports, is this file's
    // own local or nothing at all here.
    let unique = d !== undefined ? d.unique : name;
    if (d === undefined && taken.has(name)) {
      unique = apart(name, all[li]!.path);
      if (taken.has(unique)) {
        let probe: usize = 1;
        while (taken.has(`${unique}${probe}`)) probe++;
        unique = `${unique}${probe}`;
      }
    }
    if (unique !== name) to.set(name, unique);
  }
  return to;
}

// Whether a statement stays in the program: a C function declared again with the same types is
// left out, and with other types refused.
/** @throws {CompileError} */
function firstForeign(
  s: Ref<Stmt>,
  foreign: Mut<Map<string, { signature: string; file: string }>>,
  file: string,
): boolean {
  if (s.kind !== "declare") return true;
  const f: Ref<Stmt> = s.body;
  if (f.kind !== "function") return true;
  // The types as written, without where: a declaration a macro gave has its quote's spans.
  const signature = `${f.params.map((p) => shapeOf(p.type)).join(",")}:${shapeOf(f.returnType)}`;
  const known = foreign.get(f.name);
  if (known === undefined) {
    foreign.set(f.name, { signature, file });
    return true;
  }
  if (known.signature !== signature)
    throw catalogued(
      "E1002",
      "modules.cFunctionTypes",
      [f.name, known.file],
      f.start,
      f.end,
    );
  return false;
}

// The declaration a module exports as `name`, through its re-exports.
function exported(
  all: Ref<Linked[]>,
  m: usize,
  name: string,
  seen: Mut<Set<string>>,
): Decl | undefined {
  const l: Ref<Linked> = all[m]!;
  const key = `${l.path}\0${name}`;
  if (seen.has(key)) return undefined;
  seen.add(key);
  const e = l.exports.get(name);
  if (e !== undefined)
    return "local" in e
      ? local(all, m, e.local, seen)
      : exported(all, e.from, e.name, seen);
  if (name === "default") return undefined;
  for (const star of l.stars) {
    const found = exported(all, star, name, seen);
    if (found !== undefined) return found;
  }
  return undefined;
}

// The std module, and its name starting `__`, that `name` exported by the module at `m` comes from, if
// it does: directly, or passed on by files of the program under any name.
function keptByStd(
  all: Ref<Linked[]>,
  m: usize,
  name: string,
  seen: Mut<Set<string>>,
): { name: string; file: string } | undefined {
  const l: Ref<Linked> = all[m]!;
  if (l.path.startsWith("std:"))
    return name.startsWith("__") && l.exports.has(name)
      ? { name, file: l.file }
      : undefined;
  const key = `${l.path}\0${name}`;
  if (seen.has(key)) return undefined;
  seen.add(key);
  const e = l.exports.get(name);
  if (e !== undefined) {
    if (!("local" in e)) return keptByStd(all, e.from, e.name, seen);
    const imported = l.imports.get(e.local);
    return imported !== undefined
      ? keptByStd(all, imported.from, imported.name, seen)
      : undefined;
  }
  if (name === "default") return undefined;
  for (const star of l.stars) {
    const found = keptByStd(all, star, name, seen);
    if (found !== undefined) return found;
  }
  return undefined;
}

function stdInternal(name: string, owner: string, at: Ref<Span>): CompileError {
  return catalogued(
    "E0903",
    "modules.stdInternal",
    [name, owner],
    at.start,
    at.end,
  );
}

// The declaration `name` means in a file: its own, or what it imports under that name.
function local(
  all: Ref<Linked[]>,
  l: usize,
  name: string,
  seen: Mut<Set<string>>,
): Decl | undefined {
  const own = all[l]!.own.get(name);
  if (own !== undefined) return own;
  const imported = all[l]!.imports.get(name);
  return imported !== undefined
    ? exported(all, imported.from, imported.name, seen)
    : undefined;
}

function sameDecl(a: Ref<Decl | undefined>, b: Ref<Decl>): boolean {
  return a !== undefined && a.file === b.file && a.name === b.name;
}

// Canonical path key for deterministic module disambiguation: relative to the outermost repo
// (.git) or workspace (fish.toml) root when inside one, else the normalized path.
export function canonicalModuleKey(path: string): string {
  if (path.startsWith("std:") || path.startsWith("npm:")) return path.clone();
  const norm = path.replaceAll("\\", "/");
  if (!norm.includes("/")) return norm;
  let dir = dirname(path);
  let gitRoot: string | undefined = undefined;
  let pkgRoot: string | undefined = undefined;
  for (;;) {
    if (existsSync(join(dir, ".git"))) gitRoot = dir.clone();
    if (existsSync(join(dir, "fish.toml"))) pkgRoot = dir.clone();
    const parent = dirname(dir);
    if (parent === dir) break;
    dir = parent;
  }
  const root = gitRoot !== undefined ? gitRoot : pkgRoot;
  if (root !== undefined) {
    const rel = relative(root!, path).replaceAll("\\", "/");
    if (rel !== "" && !rel.startsWith("..")) return rel;
  }
  return norm;
}

// Deterministic 8-digit decimal tag from a module's canonical path, so module-scoped symbols stay
// identical regardless of load order or entry point while keeping the `-fsh<digits>` shape.
export function moduleTag(path: string): string {
  const key = canonicalModuleKey(path);
  const digest = createHash("sha256").update(key).digest("hex");
  let acc: u64 = 0;
  for (let i: usize = 0; i < 8; i++) {
    const c = digest.charCodeAt(i);
    const digit: u64 =
      c >= 48 && c <= 57 ? ((c - 48) as u64) : ((c - 87) as u64);
    acc = acc * (16 as u64) + digit;
  }
  const tag = (10000000 as u64) + (acc % (90000000 as u64));
  return `${tag}`;
}

// A name told apart from another file's: `-` can't be written in a name, and messages leave the
// suffix out.
function apart(name: string, path: string): string {
  return `${name}-fsh${moduleTag(path)}`;
}

// A module's statements, for linking: in place in the module too, so its file still holds them.
function lent(m: Mut<Module>): Stmt[] {
  let taken = m.statements.splice(0);
  let out: Stmt[] = [];
  taken.reverse();
  while (taken.length > 0) {
    const [kept, given] = dup(taken.pop()!);
    m.statements.push(kept);
    out.push(given);
  }
  return out;
}

/** @throws {CompileError} */
function bindIn(
  imports: Mut<Map<string, Import>>,
  alias: string,
  from: usize,
  name: string,
  at: Ref<Span>,
  made = false,
): void {
  if (imports.has(alias))
    throw catalogued(
      "E0907",
      "modules.alreadyImported",
      [alias],
      at.start,
      at.end,
    );
  imports.set(alias, {
    from,
    name,
    at: { start: at.start, end: at.end },
    made,
  });
}

/** @throws {CompileError} */
function declareIn(
  l: Mut<Linked>,
  s: Stmt,
  entry: boolean,
  library: boolean,
): void {
  const inner = innerOf(s);
  const fixed =
    s.kind === "declare" ||
    (s.kind === "export" &&
      (s.body.kind === "declare" ||
        (entry && library && s.body.kind === "function"))) ||
    (entry && s.kind === "function" && s.name === "main");
  if (!entry && inner.kind === "function" && inner.name === "main") {
    throw catalogued(
      "E0405",
      "modules.mainOutsideEntry",
      [l.file],
      inner.start,
      inner.end,
    );
  }
  const named: Ref<Stmt> = inner.kind === "declare" ? inner.body : inner;
  const names = namesOf(named);
  const type =
    (named.kind === "typeAlias" || named.kind === "interface") &&
    named.name.startsWith("__") &&
    !l.path.startsWith("std:");
  l.body.push(s);
  for (const name of names) {
    if (!l.own.has(name))
      l.own.set(name, { name, unique: name, fixed, file: l.index, type });
  }
}

// The names a file's own statements export, its exported namespaces included.
function exportedHere(
  statements: Ref<Stmt[]>,
  spaces: Ref<Namespaces>,
): Set<string> {
  let out = new Set<string>();
  for (const s of statements) {
    if (s.kind === "export")
      for (const n of exportedNames(s)) out.add(n.split("::")[0]!);
    else if (s.kind === "exportNamed")
      for (const sp of s.specifiers)
        out.add(sp.alias !== undefined ? sp.alias : sp.name);
  }
  for (const path of spaces.keys()) out.add(path.split("::")[0]!);
  return out;
}

// A declaration with an `export` or `declare` before it taken off.
function innerOf(s: Ref<Stmt>): Ref<Stmt> {
  if (s.kind === "export") return s.body;
  if (s.kind === "declare") return s.body;
  return s;
}

// The names an `export` before a declaration exports.
function exportedNames(s: Ref<Stmt>): string[] {
  if (s.kind !== "export") return [];
  const body: Ref<Stmt> = s.body;
  return body.kind === "declare" ? namesOf(body.body) : namesOf(body);
}

function cOnly(at: Ref<Span>): CompileError {
  return catalogued("E1002", "modules.cOnly", [], at.start, at.end);
}

/** @throws {CompileError} */
function linkOf(
  ids: Mut<Ids>,
  modules: Mut<Module[]>,
  index: usize,
  indexOf: Ref<Map<string, usize>>,
  library: boolean,
): Linked {
  const entry = index === 0;
  let statements = lent(modules[index]!);
  const module: Ref<Module> = modules[index]!;
  let l: Linked = {
    path: module.path,
    file: module.file,
    base: module.base,
    pkg: module.pkg,
    index,
    body: [],
    own: new Map<string, Decl>(),
    imports: new Map<string, Import>(),
    exports: new Map<
      string,
      { local: string } | { from: usize; name: string }
    >(),
    exportedAt: new Map<string, { at: Span; typeOnly: boolean }>(),
    stars: [],
    used: new Set<string>(),
    deps: [],
    unused: [],
  };
  let written: Written[] = [];
  // A library gives C its entry file's exported functions, under their own names.
  let listed: Specifier[] = [];
  let spaces = new Map<string, { from: usize; explicit: boolean }>();
  statements.reverse();
  while (statements.length > 0) {
    let s = statements.pop()!;
    const target = module.targets.get(s);
    const from = target !== undefined ? indexOf.get(target.path) : undefined;
    const to: usize = from !== undefined ? from : 0;
    if (
      from !== undefined &&
      !(s.kind === "import" && s.typeOnly) &&
      !l.deps.includes(to)
    )
      l.deps.push(to);
    if (
      entry &&
      library &&
      (s.kind === "exportAll" ||
        s.kind === "exportDefault" ||
        (s.kind === "exportNamed" && from !== undefined))
    )
      throw cOnly({ start: s.start, end: s.end });
    if (s.kind === "import") {
      // A std module, a package or a file imported whole is reached through its name, as
      // `os.hostname()` or `m.f()`.
      const nodeTestDefault =
        s.module === "node:test" && s.default !== undefined;
      if (nodeTestDefault && s.default !== "test")
        throw catalogued(
          "E0907",
          "modules.nodeTestDefault",
          [],
          s.start,
          s.end,
        );
      const whole =
        s.namespace !== undefined
          ? s.namespace
          : nodeTestDefault
            ? undefined
            : s.default;
      const spaced =
        from !== undefined &&
        (s.namespace !== undefined ||
          (modules[to]!.whole === true && s.default !== undefined));
      if (whole !== undefined && (stdModule(s.module) !== undefined || spaced))
        spaces.set(whole, { from: to, explicit: true });
      else if (s.namespace !== undefined)
        throw catalogued(
          "E0801",
          "modules.namespaceImport",
          [s.module],
          s.start,
          s.end,
        );
      else if (s.default !== undefined && !nodeTestDefault) {
        bindIn(l.imports, s.default, to, "default", {
          start: s.start,
          end: s.end,
        });
        if (!s.typeOnly)
          written.push({
            alias: s.default,
            at: { start: s.start, end: s.end },
          });
      }
      if (s.named !== undefined) {
        for (const sp of s.named) {
          if (modules[to]!.path === "std:path" && sp.name === "posix") {
            spaces.set(sp.alias !== undefined ? sp.alias : sp.name, {
              from: to,
              explicit: true,
            });
            continue;
          }
          if (modules[to]!.path === "std:buffer" && sp.name === "Buffer") {
            if (sp.alias !== undefined && sp.alias !== "Buffer")
              throw catalogued(
                "E0907",
                "modules.bufferGlobal",
                [],
                sp.start,
                sp.end,
              );
            continue;
          }
          if (
            (sp.alias === undefined || sp.alias === sp.name) &&
            isStdGlobalExport(modules[to]!.path, sp.name)
          ) {
            continue;
          }
          if (
            (s.module === "bun:test" && BUN_TEST_FORMS.has(sp.name)) ||
            (s.module === "node:test" && NODE_TEST_FORMS.has(sp.name))
          ) {
            if (sp.alias !== undefined && sp.alias !== sp.name)
              throw catalogued(
                "E0907",
                s.module === "node:test"
                  ? "modules.nodeTestForm"
                  : "modules.bunTestForm",
                [sp.name],
                sp.start,
                sp.end,
              );
            continue;
          }
          const path = modules[to]!.path;
          if (
            !s.module.startsWith("std:") &&
            path.startsWith("std:") &&
            STD_NAME_ONLY.has(`${path.slice(4)}.${sp.name}`)
          )
            throw catalogued(
              "E0902",
              "modules.stdNameOnly",
              [s.module, sp.name, path],
              sp.start,
              sp.end,
            );
          bindIn(
            l.imports,
            sp.alias !== undefined ? sp.alias : sp.name,
            to,
            sp.name,
            sp,
          );
          if (!s.typeOnly && !sp.typeOnly)
            written.push({
              alias: sp.alias !== undefined ? sp.alias : sp.name,
              at: { start: sp.start, end: sp.end },
            });
        }
      }
    } else if (s.kind === "importEquals") {
      throw catalogued(
        "E0801",
        "modules.importEquals",
        [s.name],
        s.start,
        s.end,
      );
    } else if (s.kind === "exportAll") {
      if (s.alias !== undefined)
        throw unsupported("unsupported.namespaceReExportsExportNameFrom", s);
      l.stars.push(to);
    } else if (s.kind === "exportNamed") {
      for (const sp of s.specifiers) {
        if (
          from !== undefined &&
          modules[to]!.path.startsWith("std:") &&
          sp.name.startsWith("__") &&
          !module.path.startsWith("std:")
        )
          throw stdInternal(sp.name, modules[to]!.file, sp);
        const as = sp.alias !== undefined ? sp.alias : sp.name;
        l.exports.set(
          as,
          from !== undefined ? { from, name: sp.name } : { local: sp.name },
        );
        l.exportedAt.set(as, {
          at: { start: sp.start, end: sp.end },
          typeOnly: s.typeOnly || sp.typeOnly,
        });
      }
      if (entry && library)
        for (const sp of s.specifiers)
          listed.push({
            id: sp.id,
            name: sp.name,
            alias: sp.alias,
            typeOnly: sp.typeOnly,
            start: sp.start,
            end: sp.end,
          });
    } else if (s.kind === "export") {
      const names = exportedNames(s);
      const at: Span = { start: s.start, end: s.end };
      if (
        entry &&
        (s.body.kind === "function" ||
          (s.body.kind === "let" && s.body.threadLocal === true))
      )
        declareIn(l, s, entry, library);
      else declareIn(l, s.body, entry, library);
      for (const name of names) {
        l.exports.set(name, { local: name });
        l.exportedAt.set(name, { at: { ...at }, typeOnly: false });
      }
    } else if (s.kind === "exportDefault") {
      const value = s.value;
      l.exportedAt.set("default", {
        at: { start: s.start, end: s.end },
        typeOnly: false,
      });
      if (value !== undefined && value.kind === "ident") {
        l.exports.set("default", { local: value.name });
        continue;
      }
      let declaration: Stmt =
        s.declaration !== undefined
          ? s.declaration
          : {
              id: nextId(ids),
              kind: "let",
              keyword: "const",
              declarations: [
                {
                  id: nextId(ids),
                  target: {
                    id: nextId(ids),
                    kind: "ident",
                    name: "default",
                    start: s.start,
                    end: s.end,
                  },
                  type: undefined,
                  init: value,
                  start: s.start,
                  end: s.end,
                },
              ],
              start: s.start,
              end: s.end,
            };
      if (declaration.kind === "class" && declaration.name === undefined)
        declaration.name = "default";
      if (declaration.kind === "function" && unnamed(declaration))
        declaration.name = "default";
      const names = namesOf(declaration);
      const first = names.length > 0 ? names[0]! : "default";
      declareIn(l, declaration, entry, library);
      l.exports.set("default", { local: first });
    } else declareIn(l, s, entry, library);
  }
  for (const sp of listed) {
    // Only functions cross to C; a listed class, type or const stays a module export.
    if (!l.body.some((s) => s.kind === "function" && s.name === sp.name))
      continue;
    const at = l.body.findIndex(
      (s) =>
        s.kind === "function" && s.name === sp.name && s.body !== undefined,
    );
    if (at < 0 || (sp.alias !== undefined && sp.alias !== sp.name))
      throw cOnly(sp);
    let removed = l.body.splice(at, 1);
    const body = removed.shift()!;
    const start = body.start;
    const end = body.end;
    l.body.splice(at, 0, { id: nextId(ids), kind: "export", body, start, end });
    const d = l.own.get(sp.name);
    if (d !== undefined)
      l.own.set(sp.name, {
        name: d.name,
        unique: d.unique,
        fixed: true,
        type: d.type,
        file: d.file,
      });
  }
  for (const [name, global] of module.globals) {
    const from = indexOf.get(global.path);
    if (
      from !== undefined &&
      !l.own.has(name) &&
      !l.imports.has(name) &&
      !spaces.has(name)
    )
      spaces.set(name, { from, explicit: false });
  }
  // A std module's value members imported by name, as `import { argv } from "std:process"`.
  let valued = new Map<string, "value" | "table">();
  for (const [alias, imp] of l.imports) {
    const kind = valuesOf(modules[imp.from]!).get(imp.name);
    if (kind !== undefined) valued.set(alias, kind);
  }
  if (spaces.size > 0 || valued.size > 0)
    throughSpaces(ids, modules, l.body, spaces, l.imports, valued);
  // A file module's call naming an encoding, linked to the function giving a string.
  let encoded = false;
  for (const imp of l.imports.values())
    if (ENCODED.has(modules[imp.from]!.path)) encoded = true;
  if (encoded) byEncoding(modules, l.body, l.imports);
  if (module.src.includes("fatal")) fatalDecoders(l.body);
  timerShapes(modules, l.body, l.imports);
  optionLinks(modules, l.body, l.imports);
  let used = new Set<string>();
  renameIn(ids, l.body, (name) => {
    used.add(name);
    return undefined;
  });
  if (module.foldedUsed !== undefined)
    for (const name of module.foldedUsed!) used.add(name);
  l.used = used;
  if (
    !module.path.startsWith("std:") &&
    !module.path.startsWith("dts:") &&
    !module.path.startsWith("pkg:") &&
    !module.path.startsWith("rust:") &&
    module.stripped !== true &&
    module.spaced !== true
  ) {
    for (const w of written)
      if (
        !l.used.has(w.alias) &&
        !reexported(l, w.alias) &&
        !rewritable(modules, l.imports.get(w.alias))
      )
        l.unused.push({
          alias: w.alias,
          at: { start: w.at.start, end: w.at.end },
        });
  }
  return l;
}

// Whether a file exports one of its imports, as `export { name }`.
function reexported(l: Ref<Linked>, name: string): boolean {
  for (const e of l.exports.values())
    if ("local" in e && e.local === name) return true;
  return false;
}

// Whether linking may have rewritten uses of an import into another name: a std module's value
// member, a file call taking an encoding, or a call linked by its options.
function rewritable(
  modules: Ref<Module[]>,
  imp: Ref<Import | undefined>,
): boolean {
  if (imp === undefined) return true;
  const path = modules[imp.from]!.path;
  return (
    valuesOf(modules[imp.from]!).has(imp.name) ||
    ENCODED.has(path) ||
    OPTION_LINKS.has(`${path} ${imp.name}`)
  );
}

// Prelude and std globals that a std module also exports under its own name, so named imports
// (`import { URL } from "node:url"`) and namespace accesses (`url.URL`) resolve to the global.
function isStdGlobalExport(path: string, name: string): boolean {
  if (path === "std:buffer") return name === "Buffer";
  if (path === "std:url")
    return (
      name === "URL" || name === "URLSearchParams" || name === "URLPattern"
    );
  if (path === "std:util")
    return name === "TextEncoder" || name === "TextDecoder";
  if (path === "std:perf_hooks")
    return (
      name === "Performance" ||
      name === "PerformanceEntry" ||
      name === "PerformanceMark" ||
      name === "PerformanceMeasure" ||
      name === "PerformanceMarkOptions" ||
      name === "PerformanceMeasureOptions" ||
      name === "PerformanceObserver" ||
      name === "PerformanceObserverEntryList" ||
      name === "PerformanceObserverOptions" ||
      name === "PerformanceObserverCallback"
    );
  return false;
}

// Whether a function declaration has no name, as `export default function () {}` gives one.
function unnamed(f: Ref<Func>): boolean {
  const name: Ref<string | undefined> = f.name;
  return name === undefined;
}

type Bind = {
  alias: string;
  from: usize;
  name: string;
  at: Span;
  made?: boolean;
};
// What turning a std module's members into imports needs of the module bound whole: its file,
// whether it is a package's, its exports, and how its members are read.
// `own`: a Fish file's module, whose exports the linker checks, through its re-exports too.
type Space = {
  from: usize;
  explicit: boolean;
  path: string;
  file: string;
  whole: boolean;
  own: boolean;
  exports: string[];
  values: Map<string, "value" | "table">;
  members: string[];
};

// Turns each `os.hostname` on a std module bound whole into a name imported from it, written
// so no program can write it. A global's member the module doesn't have is left alone, since a
// local of that name may be meant; an import's is refused. Where a function's parameter, a
// block's declaration or a catch clause takes the name, it means that instead.
class Spaces implements Scoping {
  spaces: Map<string, Space> = new Map<string, Space>();
  valued: Map<string, "value" | "table"> = new Map<string, "value" | "table">();
  bound: Set<string> = new Set<string>();
  binds: Bind[] = [];
  rewrites: Rewrites = new Rewrites();
  ids: Ids = { last: 0 };
  failure: CompileError | undefined = undefined;

  matters(name: string): boolean {
    return this.spaces.has(name) || this.valued.has(name);
  }

  stopped(): boolean {
    return this.failure !== undefined;
  }

  fail(this: Mut<this>, e: CompileError): boolean {
    if (this.failure === undefined) this.failure = e;
    return true;
  }

  bind(
    this: Mut<this>,
    alias: string,
    from: usize,
    name: string,
    at: Ref<Span>,
    made = false,
  ): void {
    if (!this.bound.has(alias))
      this.binds.push({
        alias,
        from,
        name,
        at: { start: at.start, end: at.end },
        made,
      });
    this.bound.add(alias);
  }

  // `process.env.HOME` and `process.env[name]`: a table member's key, read through its function.
  table(
    x: Ref<Expr>,
    hidden: Ref<Set<string>>,
  ): { from: usize; owner: string; name: string } | undefined {
    if (x.kind !== "member") return undefined;
    const object: Ref<Expr> = x.object;
    if (object.kind !== "ident" || hidden.has(object.name)) return undefined;
    const on = this.spaces.get(object.name);
    return on !== undefined && on.values.get(x.name) === "table"
      ? { from: on.from, owner: object.name, name: x.name }
      : undefined;
  }

  // `n` replaced by a call of the table's module's function `fn`.
  tableCall(
    this: Mut<this>,
    n: Ref<Expr>,
    t: { from: usize; owner: string },
    fn: string,
    args: Expr[],
  ): boolean {
    const alias = `${t.owner}:${fn}`;
    this.bind(alias, t.from, fn, { start: n.start, end: n.end }, true);
    const callee: Expr = {
      id: nextId(this.ids),
      kind: "ident",
      name: alias,
      start: n.start,
      end: n.end,
    };
    this.rewrites.replaceAt(n.id, {
      id: 0,
      kind: "call",
      callee,
      typeArgs: [],
      args,
      optional: false,
      start: n.start,
      end: n.end,
    });
    return true;
  }

  visit(this: Mut<this>, x: Ref<AnyNode>, hidden: Ref<Set<string>>): boolean {
    // `m.Point` and `typeof m.f` name the file's export as a type does.
    if (x.of === "typeNode") {
      const t = x.node;
      if (t.kind !== "ref") return false;
      const dot = t.name.indexOf(".");
      if (dot < 0) return false;
      const owner = t.name.slice(0, dot);
      const space = this.spaces.get(owner);
      if (space === undefined || hidden.has(owner)) return false;
      const rest = t.name.slice(dot + 1);
      const next = rest.indexOf(".");
      const name = next < 0 ? rest : rest.slice(0, next);
      if (isStdGlobalExport(space.path, name)) {
        for (const a of t.args)
          scopedWalk(this, { of: "typeNode", node: a }, hidden);
        this.rewrites.replaceTypeNode(t, {
          id: 0,
          kind: "ref",
          name: next < 0 ? name : name + rest.slice(next),
          args: t.args.map((a) => cloneTypeNode(a)),
          start: t.start,
          end: t.end,
        });
        return true;
      }
      if (!space.own) return false;
      const alias = `${owner}:${name}`;
      this.bind(alias, space.from, name, t);
      for (const a of t.args)
        scopedWalk(this, { of: "typeNode", node: a }, hidden);
      this.rewrites.replaceTypeNode(t, {
        id: 0,
        kind: "ref",
        name: next < 0 ? alias : alias + rest.slice(next),
        args: t.args.map((a) => cloneTypeNode(a)),
        start: t.start,
        end: t.end,
      });
      return true;
    }
    if (x.of === "pattern") {
      const p = x.node;
      if (p.kind === "ident") return this.valuedName(p.id, p.name, p, hidden);
      return false;
    }
    // `{ ...process.env, NAME: value }`: the table copied as a dictionary.
    if (x.of === "objectProp") {
      const prop = x.node;
      if (prop.kind !== "spread") return false;
      const whole = this.table(prop.value, hidden);
      if (whole !== undefined && this.exportsHave(whole.owner, "__envObject"))
        return this.tableCall(prop.value, whole, "__envObject", []);
      return false;
    }
    if (x.of !== "expr") return false;
    const n = x.node;
    // `process.env.NAME = value` and `delete process.env.NAME` write the table through its module.
    if (n.kind === "assign") {
      const target: Ref<Expr> = n.target;
      if (target.kind === "member" || target.kind === "index") {
        const named: Ref<Expr> = target.object;
        if (
          named.kind === "ident" &&
          this.valued.get(named.name) === "table" &&
          !hidden.has(named.name)
        )
          return this.fail(
            catalogued(
              "E0908",
              "modules.setTable",
              [named.name],
              n.start,
              n.end,
            ),
          );
        // `process.exitCode = v`: a value member with a setter, written through it.
        if (
          target.kind === "member" &&
          named.kind === "ident" &&
          !hidden.has(named.name) &&
          this.exportsHave(named.name, `__${target.name}Set`)
        ) {
          const setter = {
            from: this.spaces.get(named.name)!.from,
            owner: named.name,
          };
          if (n.op !== "=")
            return this.fail(
              new CompileError(
                "E0908",
                `'${n.op}' on '${named.name}.${target.name}' isn't supported yet; set it with '='`,
                n.start,
                n.end,
              ),
            );
          scopedWalk(this, { of: "expr", node: n.value }, hidden);
          return this.tableCall(n, setter, `__${target.name}Set`, [
            cloneExpr(n.value),
          ]);
        }
        const t = this.table(named, hidden);
        if (t !== undefined) {
          if (n.op !== "=" || !this.exportsHave(t.owner, "__envSet"))
            return this.fail(
              catalogued(
                "E0908",
                "modules.tableOperator",
                [n.op, t.owner, t.name],
                n.start,
                n.end,
              ),
            );
          const key = this.keyOf(target, hidden);
          scopedWalk(this, { of: "expr", node: n.value }, hidden);
          return this.tableCall(n, t, "__envSet", [key, cloneExpr(n.value)]);
        }
      }
    }
    if (n.kind === "unary" && n.op === "delete") {
      const operand: Ref<Expr> = n.operand;
      if (
        (operand.kind === "member" || operand.kind === "index") &&
        !operand.optional
      ) {
        const t = this.table(operand.object, hidden);
        if (t !== undefined && this.exportsHave(t.owner, "__envDelete")) {
          const key = this.keyOf(operand, hidden);
          return this.tableCall(n, t, "__envDelete", [key]);
        }
      }
    }
    // `env.HOME` and `env[k]` on a table imported by name call it with the key.
    if ((n.kind === "member" || n.kind === "index") && !n.optional) {
      const imported: Ref<Expr> = n.object;
      if (
        imported.kind === "ident" &&
        this.valued.get(imported.name) === "table" &&
        !hidden.has(imported.name)
      ) {
        const key = this.keyOf(n, hidden);
        const callee: Expr = {
          id: nextId(this.ids),
          kind: "ident",
          name: imported.name,
          start: imported.start,
          end: imported.end,
        };
        this.rewrites.replaceAt(n.id, {
          id: 0,
          kind: "call",
          callee,
          typeArgs: [],
          args: [key],
          optional: false,
          start: n.start,
          end: n.end,
        });
        return true;
      }
    }
    // `argv` imported by name reads as a value, calling it, except where it is called.
    if (n.kind === "ident") {
      const space = this.spaces.get(n.name);
      if (space !== undefined && space.own && !hidden.has(n.name))
        return this.fail(
          catalogued("E0801", "namespaces.notValue", [n.name], n.start, n.end),
        );
      return this.valuedName(n.id, n.name, n, hidden);
    }
    if ((n.kind === "member" || n.kind === "index") && !n.optional) {
      const keyed = this.table(n.object, hidden);
      if (keyed !== undefined) {
        const alias = `${keyed.owner}:${keyed.name}`;
        this.bind(alias, keyed.from, keyed.name, {
          start: n.start,
          end: n.end,
        });
        const key = this.keyOf(n, hidden);
        const callee: Expr = {
          id: nextId(this.ids),
          kind: "ident",
          name: alias,
          start: n.start,
          end: n.end,
        };
        this.rewrites.replaceAt(n.id, {
          id: 0,
          kind: "call",
          callee,
          typeArgs: [],
          args: [key],
          optional: false,
          start: n.start,
          end: n.end,
        });
        return true;
      }
    }
    if (n.kind === "call") {
      // `Object.entries(process.env)` and `Object.keys(process.env)`: the whole table, through the
      // module's own function for it, where it has one.
      const callee: Ref<Expr> = n.callee;
      const whole =
        n.args.length === 1 ? this.table(n.args[0]!, hidden) : undefined;
      const reader =
        callee.kind === "member" || callee.kind === "ident"
          ? callee.name === "entries"
            ? "__envEntries"
            : callee.name === "keys"
              ? "__envKeys"
              : undefined
          : undefined;
      if (
        whole !== undefined &&
        reader !== undefined &&
        callee.kind === "member" &&
        callee.object.kind === "ident" &&
        callee.object.name === "Object" &&
        !hidden.has("Object") &&
        this.exportsHave(whole.owner, reader)
      )
        return this.tableCall(n, whole, reader, []);
      // A call's callee is the function itself; a value member elsewhere reads through its function.
      if (callee.kind === "ident" && this.valued.has(callee.name)) {
        for (const a of n.args)
          scopedWalk(this, { of: "expr", node: a }, hidden);
        return true;
      }
      // Calling a std module namespace directly (as `express()`) invokes its default export.
      if (
        callee.kind === "ident" &&
        !hidden.has(callee.name) &&
        this.exportsHave(callee.name, "default")
      ) {
        const on = this.spaces.get(callee.name)!;
        if (on.path.startsWith("std:")) {
          const alias = `${callee.name}:default`;
          this.bind(alias, on.from, "default", callee);
          for (const a of n.args)
            scopedWalk(this, { of: "expr", node: a }, hidden);
          this.rewrites.replaceAt(callee.id, {
            id: 0,
            kind: "ident",
            name: alias,
            start: callee.start,
            end: callee.end,
          });
          return true;
        }
      }
      if (callee.kind === "member") {
        const owner: Ref<Expr> = callee.object;
        const posix = this.posixOf(owner, hidden);
        if (posix !== undefined) {
          this.rewrite(callee, posix, false);
          for (const a of n.args)
            scopedWalk(this, { of: "expr", node: a }, hidden);
          return true;
        }
        if (
          owner.kind === "ident" &&
          this.spaces.has(owner.name) &&
          !hidden.has(owner.name)
        ) {
          this.rewrite(callee, owner.name, false);
          for (const a of n.args)
            scopedWalk(this, { of: "expr", node: a }, hidden);
          return true;
        }
        // `process.hrtime.bigint()`: a member of a module's function, called through the module's
        // `__hrtimeBigint`.
        if (owner.kind === "member") {
          const space: Ref<Expr> = owner.object;
          const fn = `__${owner.name}${callee.name.slice(0, 1).toUpperCase()}${callee.name.slice(1)}`;
          const on =
            space.kind === "ident" && !hidden.has(space.name)
              ? this.spaces.get(space.name)
              : undefined;
          if (
            space.kind === "ident" &&
            on !== undefined &&
            on.exports.includes(fn)
          ) {
            let args: Expr[] = [];
            for (const a of n.args) {
              scopedWalk(this, { of: "expr", node: a }, hidden);
              args.push(cloneExpr(a));
            }
            return this.tableCall(
              n,
              { from: on.from, owner: space.name },
              fn,
              args,
            );
          }
        }
      }
    }
    if (n.kind === "member") {
      const object: Ref<Expr> = n.object;
      const posix = this.posixOf(object, hidden);
      if (posix !== undefined) return this.rewrite(n, posix, true);
      if (
        object.kind === "ident" &&
        !hidden.has(object.name) &&
        this.spaces.has(object.name)
      )
        return this.rewrite(n, object.name, true);
      if (
        object.kind === "member" &&
        (object.name === "stdout" || object.name === "stderr") &&
        n.name !== "write" &&
        n.name !== "isTTY" &&
        n.name !== "fd" &&
        n.name !== "columns" &&
        n.name !== "rows" &&
        n.name !== "getColorDepth" &&
        n.name !== "hasColors" &&
        n.name !== "getWindowSize" &&
        n.name !== "clearLine" &&
        n.name !== "clearScreenDown" &&
        n.name !== "cursorTo" &&
        n.name !== "moveCursor"
      ) {
        const owner: Ref<Expr> = object.object;
        const name =
          owner.kind === "ident" && !hidden.has(owner.name) ? owner.name : "";
        const space = this.spaces.get(name);
        if (space !== undefined && space.path === "std:process")
          return this.fail(
            catalogued(
              "E0801",
              "modules.streamMember",
              [name, object.name, n.name],
              n.start,
              n.end,
            ),
          );
      }
    }
    return false;
  }

  // A name imported by name as a value member, read by calling it.
  valuedName(
    this: Mut<this>,
    id: usize,
    name: string,
    at: Ref<Span>,
    hidden: Ref<Set<string>>,
  ): boolean {
    if (!this.valued.has(name) || hidden.has(name)) return false;
    if (this.valued.get(name) === "table")
      return this.fail(
        catalogued("E0908", "modules.readByKey", [name], at.start, at.end),
      );
    const callee: Expr = {
      id: nextId(this.ids),
      kind: "ident",
      name,
      start: at.start,
      end: at.end,
    };
    this.rewrites.replaceAt(id, {
      id: 0,
      kind: "call",
      callee,
      typeArgs: [],
      args: [],
      optional: false,
      start: at.start,
      end: at.end,
    });
    return true;
  }

  // The key a member or index reads, as an expression, its own names rewritten too.
  keyOf(this: Mut<this>, n: Ref<Expr>, hidden: Ref<Set<string>>): Expr {
    if (n.kind === "index") {
      scopedWalk(this, { of: "expr", node: n.index }, hidden);
      return cloneExpr(n.index);
    }
    const name = n.kind === "member" ? n.name : "";
    return {
      id: nextId(this.ids),
      kind: "string",
      value: name,
      start: n.start,
      end: n.end,
    };
  }

  // The name of a whole `std:path` an expression reads, if it does.
  pathSpace(n: Ref<Expr>, hidden: Ref<Set<string>>): string | undefined {
    if (n.kind !== "ident" || hidden.has(n.name)) return undefined;
    const space = this.spaces.get(n.name);
    return space !== undefined && space.path === "std:path"
      ? n.name
      : undefined;
  }

  // `path.posix` is `path` itself, Fish's path being POSIX's on every target.
  posixOf(n: Ref<Expr>, hidden: Ref<Set<string>>): string | undefined {
    return n.kind === "member" && n.name === "posix" && !n.optional
      ? this.pathSpace(n.object, hidden)
      : undefined;
  }

  exportsHave(owner: string, name: string): boolean {
    const space = this.spaces.get(owner);
    return space !== undefined && space.exports.includes(name);
  }

  // `os.hostname` into the name imported from the module, called when it is a value member.
  rewrite(
    this: Mut<this>,
    n: Ref<Expr>,
    owner: string,
    read: boolean,
  ): boolean {
    const space = this.spaces.get(owner);
    if (n.kind !== "member" || space === undefined) return false;
    const name = n.name;
    if (isStdGlobalExport(space.path, name)) {
      this.rewrites.replaceAt(n.id, {
        id: 0,
        kind: "ident",
        name,
        start: n.start,
        end: n.end,
      });
      return true;
    }
    // Refused here too, as linking's own import of the name would hide the program's.
    if (
      space.path.startsWith("std:") &&
      name.startsWith("__") &&
      space.exports.includes(name)
    )
      return this.fail(stdInternal(name, space.file, n));
    if (!space.own && !space.exports.includes(name)) {
      // A package's module holds only the members the file uses, so what else it has isn't listed.
      if (space.explicit && space.whole)
        return this.fail(
          catalogued(
            "E0902",
            "modules.noExport",
            [space.file, name],
            n.start,
            n.end,
          ),
        );
      if (space.explicit)
        return this.fail(
          catalogued(
            "E0902",
            "modules.noExportListed",
            [
              space.file,
              name,
              space.exports
                .filter((e) => !e.startsWith("__"))
                .map((e) => `'${e}'`)
                .join(", "),
            ],
            n.start,
            n.end,
          ),
        );
      // Nothing else in a program is named Bun, so a member it lacks is one outside Fish's subset.
      if (space.path === "std:Bun")
        return this.fail(
          catalogued(
            "E0902",
            "modules.bunSubset",
            [name, space.members.map((e) => `'${e}'`).join(", ")],
            n.start,
            n.end,
          ),
        );
      return false;
    }
    const kind = space.values.get(name);
    if (read && kind === "table")
      return this.fail(
        catalogued(
          "E0908",
          "modules.memberReadByKey",
          [owner, name],
          n.start,
          n.end,
        ),
      );
    const alias = `${owner}:${name}`;
    this.bind(alias, space.from, name, { start: n.start, end: n.end });
    const ident: Expr = {
      id: nextId(this.ids),
      kind: "ident",
      name: alias,
      start: n.start,
      end: n.end,
    };
    if (read && kind === "value")
      this.rewrites.replaceAt(n.id, {
        id: 0,
        kind: "call",
        callee: ident,
        typeArgs: [],
        args: [],
        optional: false,
        start: n.start,
        end: n.end,
      });
    else this.rewrites.replaceAt(n.id, ident);
    return true;
  }
}

/** @throws {CompileError} */
function throughSpaces(
  ids: Mut<Ids>,
  modules: Ref<Module[]>,
  body: Mut<Stmt[]>,
  spaces: Ref<Map<string, { from: usize; explicit: boolean }>>,
  imports: Mut<Map<string, Import>>,
  valued: Map<string, "value" | "table">,
): void {
  let w = new Spaces();
  for (const [name, space] of spaces) {
    const m: Ref<Module> = modules[space.from]!;
    const members: string[] = m.path === "std:Bun" ? bunMembers(m) : [];
    const own = m.whole !== true && !m.path.startsWith("std:");
    const made: Space = {
      from: space.from,
      explicit: space.explicit,
      path: m.path,
      file: m.file,
      whole: m.whole === true,
      own,
      exports: exportNames(m),
      values: valuesOf(m),
      members,
    };
    w.spaces.set(name, made);
  }
  w.valued = valued;
  w.ids = { last: ids.last };
  scopedWalk(w, { of: "stmts", node: body }, new Set<string>());
  ids.last = w.ids.last;
  if (w.failure !== undefined) throw w.failure;
  for (const b of w.binds)
    bindIn(imports, b.alias, b.from, b.name, b.at, b.made === true);
  rebuiltStmts(body, w.rewrites);
}

// The functions and names Bun's module has, as an error lists them.
function bunMembers(m: Ref<Module>): string[] {
  let out: string[] = [];
  for (const s of m.statements) {
    // The `__` functions are the loader's, for `Bun.env` written and spread.
    if (
      s.kind === "export" &&
      s.body.kind === "function" &&
      !s.body.name.startsWith("__")
    )
      out.push(s.body.name);
    else if (s.kind === "exportNamed")
      for (const sp of s.specifiers)
        out.push(sp.alias !== undefined ? sp.alias : sp.name);
  }
  return out;
}

// What a file module's call of one of its imports reads its encoding from, by alias.
type Encoded = { from: usize; name: string; role: "read" | "write" | usize };

// `readFile(path, "utf8")` and `readFile(path, { encoding: "utf8" })` give a string, which
// `readFileText` gives; without an encoding, bytes. A write's "utf8" is what it writes anyway. A
// call taking other options, as `spawnSync`, keeps them and drops only the encoding.
// The encoding is read while compiling, so it must be a literal, and UTF-8 is the one known.
class Encodings implements Scoping {
  files: Map<string, Encoded> = new Map<string, Encoded>();
  taken: Set<string> = new Set<string>();
  binds: Bind[] = [];
  edits: Edits = new Edits();
  failure: CompileError | undefined = undefined;

  matters(name: string): boolean {
    return this.files.has(name);
  }

  stopped(): boolean {
    return this.failure !== undefined;
  }

  visit(this: Mut<this>, x: Ref<AnyNode>, hidden: Ref<Set<string>>): boolean {
    if (x.of !== "expr") return false;
    const n = x.node;
    if (n.kind !== "call") return false;
    const callee: Ref<Expr> = n.callee;
    if (callee.kind !== "ident" || hidden.has(callee.name)) return false;
    const target = this.files.get(callee.name);
    if (target === undefined) return false;
    const role = target.role;
    const at: usize = role === "read" ? 1 : role === "write" ? 2 : role;
    if (at >= n.args.length) return false;
    const given: Ref<Expr> = n.args[at]!;
    const options = typeof role === "number";
    const readWithOptions =
      role === "read" && given.kind === "object" && target.name === "readFile";
    if (
      (options || readWithOptions) &&
      (given.kind !== "object" || !given.props.some((p) => isEncoding(p)))
    )
      return false;
    let found: { name: string | null } | undefined = undefined;
    if (given.kind === "string" && !options) found = { name: given.value };
    else if (given.kind === "object")
      found = encodingOf(given, options || readWithOptions);
    if (found === undefined) {
      if (this.failure === undefined)
        this.failure = catalogued(
          "E0908",
          options ? "modules.encodingOptionLiteral" : "modules.encodingLiteral",
          [target.name],
          given.start,
          given.end,
        );
      return false;
    }
    let encoding = found.name;
    // Node's "buffer" asks for bytes, what no encoding gives.
    if ((options || readWithOptions) && encoding === "buffer") encoding = null;
    if (encoding !== null && !/^utf-?8$/i.test(encoding)) {
      if (this.failure === undefined)
        this.failure = catalogued(
          "E0908",
          "modules.encodingUnknown",
          [target.name, encoding],
          given.start,
          given.end,
        );
      return false;
    }
    if (options || readWithOptions) this.edits.unencoded.add(given.id);
    else this.edits.dropped.set(n.id, at);
    if (role === "write" || encoding === null) return false;
    const alias = `${callee.name}:text`;
    if (!this.taken.has(alias)) {
      this.taken.add(alias);
      this.binds.push({
        alias,
        from: target.from,
        name: `${target.name}Text`,
        at: { start: given.start, end: given.end },
      });
    }
    this.edits.names.set(callee.id, alias);
    return false;
  }
}

/** @throws {CompileError} */
function byEncoding(
  modules: Ref<Module[]>,
  body: Mut<Stmt[]>,
  imports: Mut<Map<string, Import>>,
): void {
  let w = new Encodings();
  for (const [alias, imp] of imports) {
    w.taken.add(alias);
    const roles = ENCODED.get(modules[imp.from]!.path);
    const role = roles !== undefined ? roles.get(imp.name) : undefined;
    if (role !== undefined)
      w.files.set(alias, { from: imp.from, name: imp.name, role });
  }
  scopedWalk(w, { of: "stmts", node: body }, new Set<string>());
  if (w.failure !== undefined) throw w.failure;
  for (const b of w.binds) bindIn(imports, b.alias, b.from, b.name, b.at, true);
  rebuiltStmts(body, w.edits);
}

// `new TextDecoder(label, { fatal: true })` throws where a plain decoder doesn't, so it is std's
// class whose decode says so. The option is read while compiling, so it must be a literal.
class FatalDecoders implements Scoping {
  edits: Edits = new Edits();
  failure: CompileError | undefined = undefined;

  matters(name: string): boolean {
    return name === "TextDecoder";
  }

  stopped(): boolean {
    return this.failure !== undefined;
  }

  visit(this: Mut<this>, x: Ref<AnyNode>, hidden: Ref<Set<string>>): boolean {
    if (x.of !== "expr") return false;
    const n = x.node;
    if (n.kind !== "new") return false;
    const callee: Ref<Expr> = n.callee;
    if (
      callee.kind !== "ident" ||
      callee.name !== "TextDecoder" ||
      hidden.has("TextDecoder")
    )
      return false;
    const args: Ref<Expr[] | undefined> = n.args;
    if (args === undefined || args.length < 2) return false;
    const options: Ref<Expr> = args[1]!;
    if (options.kind !== "object") return false;
    for (const p of options.props) {
      if (p.kind === "property" && p.key === "fatal") {
        const value: Ref<Expr> = p.value;
        if (value.kind !== "bool") {
          if (this.failure === undefined)
            this.failure = fatalLiteral(value.start, value.end);
          return false;
        }
        if (value.value) this.edits.names.set(callee.id, "__FatalTextDecoder");
        return false;
      }
      if (p.kind === "shorthand" && p.name === "fatal") {
        if (this.failure === undefined)
          this.failure = fatalLiteral(p.start, p.end);
        return false;
      }
    }
    return false;
  }
}

// A std async call whose result's type an option decides, linked to the function giving the other
// type when the option is true: `readdir(path, { withFileTypes: true })` from std:fs/promises gives
// Dirents, which `readdirEntries` gives, and `lookup(host, { all: true })` from std:dns/promises
// every address, which `lookupAll` gives. An async function can't be overloaded yet, so the option
// is read while compiling and must be a literal.
type OptionLink = { option: string; target: string; gives: string };
const OPTION_LINKS = new Map<string, OptionLink>([
  [
    "std:fs/promises readdir",
    {
      option: "withFileTypes",
      target: "readdirEntries",
      gives: "names or Dirents",
    },
  ],
  [
    "std:dns lookup",
    { option: "all", target: "lookupAll", gives: "one address or all of them" },
  ],
  [
    "std:dns/promises lookup",
    { option: "all", target: "lookupAll", gives: "one address or all of them" },
  ],
]);

class OptionLinks implements Scoping {
  files: Map<string, { from: usize; name: string; link: OptionLink }> = new Map<
    string,
    { from: usize; name: string; link: OptionLink }
  >();
  taken: Set<string> = new Set<string>();
  binds: Bind[] = [];
  edits: Edits = new Edits();
  failure: CompileError | undefined = undefined;

  matters(name: string): boolean {
    return this.files.has(name);
  }

  stopped(): boolean {
    return this.failure !== undefined;
  }

  visit(this: Mut<this>, x: Ref<AnyNode>, hidden: Ref<Set<string>>): boolean {
    if (x.of !== "expr") return false;
    const n = x.node;
    if (n.kind !== "call") return false;
    const callee: Ref<Expr> = n.callee;
    if (callee.kind !== "ident" || hidden.has(callee.name)) return false;
    const file = this.files.get(callee.name);
    if (file === undefined || n.args.length < 2) return false;
    const options: Ref<Expr> = n.args[1]!;
    if (options.kind !== "object") return false;
    const link = file.link;
    for (const p of options.props) {
      if (p.kind === "shorthand" && p.name === link.option) {
        if (this.failure === undefined)
          this.failure = optionLiteral(file.name, link, p.start, p.end);
        return false;
      }
      if (p.kind !== "property" || p.key !== link.option) continue;
      const value: Ref<Expr> = p.value;
      if (value.kind !== "bool") {
        if (this.failure === undefined)
          this.failure = optionLiteral(file.name, link, value.start, value.end);
        return false;
      }
      if (!value.value) return false;
      const alias = `${callee.name}:${link.target}`;
      if (!this.taken.has(alias)) {
        this.taken.add(alias);
        this.binds.push({
          alias,
          from: file.from,
          name: link.target,
          at: { start: options.start, end: options.end },
        });
      }
      this.edits.names.set(callee.id, alias);
      return false;
    }
    return false;
  }
}

function optionLiteral(
  name: string,
  link: Ref<OptionLink>,
  start: usize,
  end: usize,
): CompileError {
  return new CompileError(
    "E0908",
    `'${name}' takes ${link.option} as a literal, true or false, so whether it gives ${link.gives} is known while compiling`,
    start,
    end,
  );
}

/** @throws {CompileError} */
function optionLinks(
  modules: Ref<Module[]>,
  body: Mut<Stmt[]>,
  imports: Mut<Map<string, Import>>,
): void {
  let w = new OptionLinks();
  for (const [alias, imp] of imports) {
    w.taken.add(alias);
    const link = OPTION_LINKS.get(`${modules[imp.from]!.path} ${imp.name}`);
    if (link !== undefined)
      w.files.set(alias, {
        from: imp.from,
        name: imp.name.clone(),
        link: { option: link.option, target: link.target, gives: link.gives },
      });
  }
  if (w.files.size === 0) return;
  scopedWalk(w, { of: "stmts", node: body }, new Set<string>());
  if (w.failure !== undefined) throw w.failure;
  for (const b of w.binds) bindIn(imports, b.alias, b.from, b.name, b.at, true);
  rebuiltStmts(body, w.edits);
}

// std:timers/promises' setTimeout and setInterval, each linked to the function its call's shape
// names: `Value` when it is given a value, and setTimeout's `Abortable` when it is given options,
// which only then can throw. An `undefined` or `null` value is dropped, as Node passes on nothing.
// std:http's createServer given an async listener written in place is linked to createServerAsync,
// as a function type can't be either sync or async.
// std:process's on and once given "exit" or "beforeExit" as a literal are linked to __onExit.
class TimerShapes implements Scoping {
  files: Map<string, { from: usize; name: string; module: string }> = new Map<
    string,
    { from: usize; name: string; module: string }
  >();
  taken: Set<string> = new Set<string>();
  binds: Bind[] = [];
  edits: Edits = new Edits();

  matters(name: string): boolean {
    return this.files.has(name);
  }

  stopped(): boolean {
    return false;
  }

  visit(this: Mut<this>, x: Ref<AnyNode>, hidden: Ref<Set<string>>): boolean {
    if (x.of !== "expr") return false;
    const n = x.node;
    if (
      n.kind !== "call" ||
      n.args.length < 1 ||
      n.args.some((a) => a.kind === "spread")
    )
      return false;
    const callee: Ref<Expr> = n.callee;
    if (callee.kind !== "ident" || hidden.has(callee.name)) return false;
    const target = this.files.get(callee.name);
    if (target === undefined) return false;
    let name = target.name;
    if (target.name === "createServer") {
      const idx: usize = target.module === "std:https" ? 1 : 0;
      if (n.args.length > idx) {
        const listener: Ref<Expr> = n.args[idx]!;
        if (
          (listener.kind === "arrow" || listener.kind === "function") &&
          listener.async
        )
          name = "createServerAsync";
      }
    } else if (target.name === "on" || target.name === "once") {
      const signal: Ref<Expr> = n.args[0]!;
      if (
        signal.kind === "string" &&
        (signal.value === "exit" || signal.value === "beforeExit")
      )
        name = "__onExit";
    } else if (n.args.length >= 2) {
      const given: Ref<Expr> = n.args[1]!;
      const value = !(
        (given.kind === "ident" && given.name === "undefined") ||
        given.kind === "null"
      );
      if (!value) this.edits.dropped.set(n.id, 1);
      const options = target.name === "setTimeout" && n.args.length > 2;
      name = `${target.name}${value ? "Value" : ""}${options ? "Abortable" : ""}`;
    }
    if (name === target.name) return false;
    const alias = `${callee.name}:${name}`;
    if (!this.taken.has(alias)) {
      this.taken.add(alias);
      this.binds.push({
        alias,
        from: target.from,
        name,
        at: { start: n.start, end: n.end },
      });
    }
    this.edits.names.set(callee.id, alias);
    return false;
  }
}

/** @throws {CompileError} */
function timerShapes(
  modules: Ref<Module[]>,
  body: Mut<Stmt[]>,
  imports: Mut<Map<string, Import>>,
): void {
  let w = new TimerShapes();
  for (const [alias, imp] of imports) {
    w.taken.add(alias);
    if (
      modules[imp.from]!.path === "std:timers/promises" &&
      (imp.name === "setTimeout" || imp.name === "setInterval")
    )
      w.files.set(alias, {
        from: imp.from,
        name: imp.name,
        module: modules[imp.from]!.path,
      });
    if (
      ((modules[imp.from]!.path === "std:http" ||
        modules[imp.from]!.path === "std:https") &&
        imp.name === "createServer") ||
      (modules[imp.from]!.path === "std:process" &&
        (imp.name === "on" || imp.name === "once"))
    )
      w.files.set(alias, {
        from: imp.from,
        name: imp.name,
        module: modules[imp.from]!.path,
      });
  }
  if (w.files.size === 0) return;
  scopedWalk(w, { of: "stmts", node: body }, new Set<string>());
  for (const b of w.binds) bindIn(imports, b.alias, b.from, b.name, b.at, true);
  rebuiltStmts(body, w.edits);
}

function fatalLiteral(start: usize, end: usize): CompileError {
  return catalogued("E0908", "modules.fatalLiteral", [], start, end);
}

/** @throws {CompileError} */
function fatalDecoders(body: Mut<Stmt[]>): void {
  let w = new FatalDecoders();
  scopedWalk(w, { of: "stmts", node: body }, new Set<string>());
  if (w.failure !== undefined) throw w.failure;
  rebuiltStmts(body, w.edits);
}

// The std calls typed by their encoding, by module: which read, which write, and which take it
// among other options, at the argument given.
const ENCODED = new Map<string, Map<string, "read" | "write" | usize>>([
  [
    "std:fs/promises",
    new Map<string, "read" | "write" | usize>([["readFile", "read"]]),
  ],
  [
    "std:fs",
    new Map<string, "read" | "write" | usize>([
      ["readFileSync", "read"],
      ["writeFileSync", "write"],
      ["appendFileSync", "write"],
    ]),
  ],
  [
    "std:child_process",
    new Map<string, "read" | "write" | usize>([
      ["spawnSync", 2],
      ["execFileSync", 2],
      ["execSync", 1],
    ]),
  ],
]);

// The encoding an options object names: its text, null for `encoding: null`, or undefined when
// it isn't a literal, or the object holds anything else and `others` doesn't allow it. The name is
// held in an object, since Fish has one absent value where JS has two.
function encodingOf(
  o: Ref<Extract<Expr, { kind: "object" }>>,
  others: boolean,
): { name: string | null } | undefined {
  let named: usize = 0;
  for (const p of o.props) if (isEncoding(p)) named++;
  if (named !== 1 || (!others && o.props.length > 1)) return undefined;
  for (const p of o.props) {
    if (!isEncoding(p)) continue;
    if (p.kind !== "property") return undefined;
    const value: Ref<Expr> = p.value;
    if (value.kind === "null") return { name: null };
    return value.kind === "string" ? { name: value.value } : undefined;
  }
  return undefined;
}

// What a std module's members are read as, by name.
function valuesOf(m: Ref<Module>): Map<string, "value" | "table"> {
  let out = new Map<string, "value" | "table">();
  const table = STD_VALUES_BY_MODULE.get(m.path.replace(/^std:/, ""));
  if (table !== undefined) for (const [k, v] of table) out.set(k, v);
  return out;
}

const STD_VALUES_BY_MODULE = stdValues();

function stdValues(): Map<string, Map<string, "value" | "table">> {
  let out = new Map<string, Map<string, "value" | "table">>();
  for (const [module, members] of Object.entries(STD_VALUES)) {
    let table = new Map<string, "value" | "table">();
    for (const [k, v] of Object.entries(members)) table.set(k, v);
    out.set(module, table);
  }
  return out;
}

// `import.meta`'s members as constants: the file's real path where it was built, which the binary
// keeps as Bun's compiled executables do, its name and directory, its file URL, and whether it is
// the entry file. They are read as members, by a literal key, or by destructuring `import.meta`
// in a declaration; any other use is left for the checker to refuse.
// What a `comptime` condition over `std:build` comes to while loading: a string, a boolean or
// null, or undefined when it reads anything else.
type Decided = { value: string | boolean | null } | undefined;

// An `if` whose condition reads what `std:build` gives under `comptime`, as in
// `if (comptime target.os === "linux")`, decided as the file is loaded: the branch not taken is
// dropped unchecked, as Zig does, so code for one platform may call what only that platform has.
// A condition reading anything else is an ordinary one, both branches checked.
function foldBuildConditions(
  ids: Mut<Ids>,
  statements: Mut<Stmt[]>,
  build: Ref<BuildInfo | undefined>,
): Set<string> | undefined {
  // Each name this file imports from std:build, as `target`, `flags` or `*` for the namespace.
  let names = new Map<string, string>();
  for (const s of statements) {
    if (s.kind !== "import" || s.module !== "std:build") continue;
    if (s.namespace !== undefined) names.set(s.namespace!, "*");
    if (s.named !== undefined)
      for (const sp of s.named!)
        if (sp.name === "target" || sp.name === "flags")
          names.set(sp.alias ?? sp.name, sp.name);
  }
  if (names.size === 0) return undefined;
  const info: BuildInfo =
    build !== undefined
      ? buildFor(build, undefined, build.release)
      : { triple: "", release: false, flags: [] };
  let folds = new BuildFolds(names, info);
  scopedWalk(folds, { of: "stmts", node: statements }, new Set<string>());
  if (folds.decided.size === 0) return undefined;
  let foldedUsed = new Set<string>();
  let rewrites = new Rewrites();
  walk({ of: "stmts", node: statements }, (x) => {
    if (x.of !== "stmt" || x.node.kind !== "if") return;
    const decided = folds.decided.get(x.node.id);
    if (decided === undefined) return;
    let recorded: Stmt[] = [cloneStmt(x.node)];
    renameIn(ids, recorded, (name) => {
      foldedUsed.add(name);
      return undefined;
    });
    const taken: Ref<Stmt[] | undefined> = decided ? x.node.then : x.node.else;
    const at = { start: x.node.start, end: x.node.end };
    if (taken === undefined)
      rewrites.replaceStmt(x.node, { id: nextId(ids), kind: "empty", ...at });
    else
      rewrites.replaceStmt(x.node, {
        id: nextId(ids),
        kind: "block",
        body: taken.map((s) => cloneStmt(s)),
        ...at,
      });
  });
  rebuiltStmts(statements, rewrites);
  return foldedUsed;
}

// Finds each `if` that `std:build` decides, by its id, a name an enclosing scope binds again being
// that scope's.
class BuildFolds implements Scoping {
  names: Map<string, string>;
  info: BuildInfo;
  decided: Map<usize, boolean> = new Map<usize, boolean>();

  constructor(names: Map<string, string>, info: BuildInfo) {
    this.names = names;
    this.info = info;
  }

  matters(name: string): boolean {
    return this.names.has(name);
  }

  stopped(): boolean {
    return false;
  }

  visit(this: Mut<this>, n: Ref<AnyNode>, hidden: Ref<Set<string>>): boolean {
    const own = boundInside(n);
    if (own.some((o) => this.matters(o) && !hidden.has(o))) {
      const inner = joined(hidden, own);
      forEachChild(reborrowNode(n), (c) => scopedWalk(this, c, inner));
      return true;
    }
    if (n.of !== "stmt" || n.node.kind !== "if") return false;
    // A tested pattern's names reach the first branch alone.
    if (n.node.cond.kind === "matchesPattern") {
      scopedWalk(this, { of: "expr", node: n.node.cond }, hidden);
      const inner = joined(hidden, bindings(n.node.cond.pattern));
      scopedWalk(this, { of: "stmts", node: n.node.then }, inner);
      if (n.node.else !== undefined)
        scopedWalk(this, { of: "stmts", node: n.node.else! }, hidden);
      return true;
    }
    let names = new Map<string, string>();
    for (const [alias, name] of this.names)
      if (!hidden.has(alias)) names.set(alias, name);
    const cond: Ref<Expr> = n.node.cond;
    const read = someNode(
      { of: "expr", node: cond },
      (c) => c.of === "expr" && c.node.kind === "comptime",
    );
    const d = read ? decide(cond, names, this.info) : undefined;
    if (d !== undefined && typeof d.value === "boolean")
      this.decided.set(n.node.id, d.value);
    return false;
  }
}

// The names a match arm, a switch's cases or a function or class expression binds for what is
// inside it.
function boundInside(n: Ref<AnyNode>): string[] {
  if (n.of === "matchArm") return bindings(n.node.pattern);
  if (n.of === "expr") {
    const e = n.node;
    if (e.kind === "function" || e.kind === "class") {
      const name = e.name;
      return name !== undefined ? [name.clone()] : [];
    }
  }
  if (n.of !== "stmt") return [];
  const s = n.node;
  let found: string[] = [];
  if (s.kind === "switch")
    for (const c of s.cases)
      for (const b of c.body)
        if (b.kind !== "typeAlias" && b.kind !== "interface")
          for (const name of namesOf(b)) found.push(name);
  return found;
}

// Which of `target` and `flags` an expression names: by the name imported, or through the namespace.
function buildName(
  e: Ref<Expr>,
  names: Ref<Map<string, string>>,
): string | undefined {
  if (e.kind === "ident") {
    const named = names.get(e.name);
    return named === "*" ? undefined : named;
  }
  if (
    e.kind === "member" &&
    e.object.kind === "ident" &&
    names.get(e.object.name) === "*" &&
    (e.name === "target" || e.name === "flags")
  )
    return e.name;
  return undefined;
}

function decide(
  e: Ref<Expr>,
  names: Ref<Map<string, string>>,
  info: Ref<BuildInfo>,
): Decided {
  switch (e.kind) {
    case "comptime":
      return decide(e.expr, names, info);
    case "bool":
      return { value: e.value };
    case "string":
      return { value: e.value };
    case "null":
      return { value: null };
    case "unary": {
      if (e.op !== "!") return undefined;
      const inner = decide(e.operand, names, info);
      return inner !== undefined && typeof inner.value === "boolean"
        ? { value: !inner.value }
        : undefined;
    }
    case "binary": {
      const left = decide(e.left, names, info);
      const right = decide(e.right, names, info);
      if (left === undefined || right === undefined) return undefined;
      if (e.op === "===" || e.op === "!==")
        return { value: (left.value === right.value) === (e.op === "===") };
      if (
        (e.op === "&&" || e.op === "||") &&
        typeof left.value === "boolean" &&
        typeof right.value === "boolean"
      )
        return {
          value:
            e.op === "&&"
              ? left.value && right.value
              : left.value || right.value,
        };
      return undefined;
    }
    case "member": {
      if (buildName(e.object, names) !== "target") return undefined;
      const facts = buildFacts(info);
      if (e.name === "os") return { value: facts.os };
      if (e.name === "arch") return { value: facts.arch };
      if (e.name === "libc") return { value: facts.libc };
      if (e.name === "release") return { value: info.release };
      return undefined;
    }
    case "call": {
      if (
        e.callee.kind !== "member" ||
        buildName(e.callee.object, names) !== "flags" ||
        e.args.length !== 1 ||
        e.args[0]!.kind !== "string"
      )
        return undefined;
      const arg: Ref<Expr> = e.args[0]!;
      const name = arg.kind === "string" ? arg.value : "";
      const found = info.flags.find((f) => f.name === name);
      if (e.callee.name === "has") return { value: found !== null };
      if (e.callee.name === "get")
        return { value: found !== null ? found.value : null };
      return undefined;
    }
    default:
      return undefined;
  }
}

// TypeScript's CommonJS forms read as ES ones, keeping their ids: `import x = require("m")` as
// `import x from "m"`, and `export = value` as `export default value`. A standalone namespace
// isn't a value, so `export = N` of one is refused.
/** @throws {CompileError} */
function lowerCommonJs(statements: Mut<Stmt[]>): void {
  for (let i: usize = 0; i < statements.length; i++) {
    const lowered = commonJsOf(statements, statements[i]!);
    if (lowered !== undefined) statements[i] = lowered;
  }
}

/** @throws {CompileError} */
function commonJsOf(statements: Ref<Stmt[]>, s: Ref<Stmt>): Stmt | undefined {
  if (s.kind === "importEquals" && s.require !== undefined) {
    return {
      id: s.id,
      kind: "import",
      typeOnly: s.typeOnly,
      defer: false,
      default: s.name,
      namespace: undefined,
      named: undefined,
      module: s.require!,
      attributes: undefined,
      start: s.start,
      end: s.end,
    };
  }
  if (s.kind !== "exportAssign") return undefined;
  const v: Ref<Expr> = s.value;
  // A standalone namespace isn't a value; a namespace merged with a declaration exports that value.
  if (
    v.kind === "ident" &&
    statements.some((d) => namespaceNamed(d, v.name)) &&
    !statements.some((d) =>
      namesOf(d.kind === "export" ? d.body : d).includes(v.name),
    )
  )
    throw catalogued("E0801", "namespaces.notValue", [v.name], v.start, v.end);
  return {
    id: s.id,
    kind: "exportDefault",
    declaration: undefined,
    value: cloneExpr(s.value),
    start: s.start,
    end: s.end,
  };
}

function namespaceNamed(s: Ref<Stmt>, name: string): boolean {
  const inner: Ref<Stmt> = s.kind === "export" ? s.body : s;
  return (
    inner.kind === "namespace" &&
    (inner.name === name || inner.name.startsWith(`${name}.`))
  );
}

function lowerImportMeta(
  ids: Mut<Ids>,
  statements: Mut<Stmt[]>,
  path: string,
  entry: boolean,
): void {
  // A script's `if (import.meta.main) main();`, as Bun runs one, says only what a native program
  // does anyway, so it goes.
  let i = statements.length;
  while (i > 0) {
    i--;
    if (startsMain(statements[i]!)) statements.splice(i as i64, 1);
  }
  let values = new Map<string, string | boolean>([
    ["path", path],
    ["file", basename(path)],
    ["dir", dirname(path)],
    ["url", pathToFileURL(path).href],
    ["main", entry],
    ["dirname", dirname(path)],
    ["filename", path],
  ]);
  let rewrites = new Rewrites();
  walk({ of: "stmts", node: statements }, (x) => {
    if (x.of === "declarator") {
      const d = x.node;
      const init: Ref<Expr | undefined> = d.init;
      if (d.target.kind !== "object" || init === undefined || !isMeta(init))
        return;
      const at: Span = { start: init.start, end: init.end };
      let props: ObjectProp[] = [];
      for (const [key, value] of values) {
        const id = nextId(ids);
        props.push({
          id,
          kind: "property",
          key,
          value: metaLiteral(ids, value, at),
          start: at.start,
          end: at.end,
        });
      }
      rewrites.replaceAt(init.id, {
        id: nextId(ids),
        kind: "object",
        props,
        start: at.start,
        end: at.end,
      });
      return;
    }
    if (x.of !== "expr") return;
    const n = x.node;
    let key: string | undefined = undefined;
    if (n.kind === "member" && isMeta(n.object)) key = n.name;
    else if (n.kind === "index" && isMeta(n.object)) {
      const index: Ref<Expr> = n.index;
      if (index.kind === "string") key = index.value;
    }
    if (key === undefined) return;
    const value = values.get(key);
    if (value === undefined) return;
    rewrites.replaceAt(
      n.id,
      metaLiteral(ids, value, { start: n.start, end: n.end }),
    );
  });
  rebuiltStmts(statements, rewrites);
}

function isMeta(e: Ref<Expr>): boolean {
  return e.kind === "meta" && e.name === "import.meta";
}

function metaLiteral(
  ids: Mut<Ids>,
  value: string | boolean,
  at: Ref<Span>,
): Expr {
  if (typeof value === "string")
    return {
      id: nextId(ids),
      kind: "string",
      value,
      start: at.start,
      end: at.end,
    };
  return { id: nextId(ids), kind: "bool", value, start: at.start, end: at.end };
}

function startsMain(s: Ref<Stmt>): boolean {
  if (s.kind !== "if" || s.else !== undefined || s.then.length !== 1)
    return false;
  const cond: Ref<Expr> = s.cond;
  const body: Ref<Stmt> = s.then[0]!;
  if (body.kind !== "expr") return false;
  const call: Ref<Expr> = body.expr;
  return (
    cond.kind === "member" &&
    cond.object.kind === "meta" &&
    cond.object.name === "import.meta" &&
    cond.name === "main" &&
    call.kind === "call" &&
    call.callee.kind === "ident" &&
    call.callee.name === "main" &&
    call.args.length === 0 &&
    call.typeArgs.length === 0
  );
}

// The names a module exports.
function exportNames(from: Ref<Module>): string[] {
  let out: string[] = [];
  for (const s of from.statements) {
    if (s.kind === "export") for (const n of namesOf(s.body)) out.push(n);
    else if (s.kind === "exportNamed")
      for (const sp of s.specifiers)
        out.push(sp.alias !== undefined ? sp.alias : sp.name);
    else if (s.kind === "exportDefault") out.push("default");
  }
  return out;
}

// A type as written, without where or its ids, to compare two declarations' types by.
function shapeOf(t: Ref<TypeNode | undefined>): string {
  return t === undefined
    ? ""
    : quotedShape(quoteTree({ of: "typeNode", node: t }));
}

function quotedShape(v: Ref<QuoteValue>): string {
  switch (v.kind) {
    case "none":
      return "";
    case "text":
      return JSON.stringify(v.value);
    case "boolean":
      return v.value ? "true" : "false";
    case "int":
      return `${v.value}`;
    case "bigint":
      return `${v.value}n`;
    case "float":
      return `${v.value}`;
    case "list":
      return `[${v.items.map((x) => quotedShape(x)).join(",")}]`;
    case "node": {
      let parts: string[] = [];
      for (const f of v.fields)
        if (f.name !== "start" && f.name !== "end" && f.name !== "id")
          parts.push(`${f.name}:${quotedShape(f.value)}`);
      return `${v.of}{${parts.join(",")}}`;
    }
  }
  return "";
}

// Moves an error raised while parsing a file to where the file sits in the program.
export function shiftError(e: Mut<CompileError>, by: usize): void {
  e.start += by;
  e.end += by;
  for (let i: usize = 0; i < e.notes.length; i++) {
    e.notes[i]!.start += by;
    e.notes[i]!.end += by;
  }
  for (let i: usize = 0; i < e.errors.length; i++) shiftError(e.errors[i]!, by);
}
