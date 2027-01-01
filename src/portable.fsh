import { existsSync, readFileSync } from "std:fs";
import { dirname, resolve } from "std:path";
import { catalogued, type CompileError } from "./diag.fsh";
import { findManifest, readManifest } from "./manifest.fsh";
import { directive } from "./migrate.fsh";
import { parse, type Expr, type Stmt } from "./parser.fsh";
import { namesOf } from "./scoping.fsh";
import { forEachChild, type AnyNode } from "./walk.fsh";

// `fishc check --portable`: the forms in a program's own files that only Fish has, so a package
// whose files pass runs under Bun, which strips its types, as it compiles natively. Types stay,
// since `fishc dts` declares Fish's for TypeScript; what is refused is syntax Bun doesn't parse,
// names it has no global of, and modules it can't load.

// Fish's built-in names that neither JavaScript, Node nor Bun has as a global.
const FISH_GLOBALS = new Set<string>([
  "print",
  "panic",
  "todo",
  "unreachable",
  "spawn",
  "spawnBlocking",
  "sleep",
  "yieldNow",
  "dbg",
  "assert",
  "Some",
  "None",
  "shared",
  "Rc",
  "Cell",
  "Atomic",
  "Lock",
  "RwLock",
  "Semaphore",
  "Channel",
  "TaskGroup",
  "taskGroup",
  "channel",
  "select",
  "lazy",
  "sizeOf",
  "alignOf",
  "ptrOf",
  "mutPtrOf",
  "dataPtr",
  "mutDataPtr",
  "nullPtr",
  "uninitialized",
  "uninitializedArray",
  "assumeInitialized",
  "volatileRead",
  "volatileWrite",
  "atomicLoad",
  "atomicStore",
  "atomicSwap",
  "atomicExchange",
  "atomicCompareExchange",
  "atomicFetchAdd",
  "atomicFetchSub",
  "atomicFetchAnd",
  "atomicFetchOr",
  "atomicFetchXor",
  "atomicFence",
  "asm",
  "cString",
  "fromCString",
  "quote",
  "quoteType",
  "expectType",
  "property",
  "fuzz",
  "jsEvaluate",
  "FixedArray",
  "JsValue",
  "TcpListener",
  "TcpStream",
  "UdpSocket",
  "UnixListener",
  "UnixStream",
  "AbortError",
  "Arena",
  "BinaryCursor",
  "BinaryError",
  "Broadcast",
  "BroadcastReceiver",
  "ChannelSocket",
  "ClientError",
  "ConcurrentMap",
  "CookieJar",
  "CookieMap",
  "Html",
  "HttpServer",
  "IoError",
  "JsError",
  "JsonError",
  "LaggedError",
  "Notify",
  "ParseArgsError",
  "Router",
  "ServerWebSocket",
  "StateRouter",
  "TaskPanic",
  "TlsListener",
  "WaitGroup",
  "WebSocketSender",
  "httpsRedirect",
  "schedule",
  "serve",
  "serveConnection",
  "supervise",
]);

// A file of the program, with what it was refused for, in source order.
export type PortableFile = {
  file: string;
  src: string;
  errors: CompileError[];
};

// What one file holds that Bun can't run, and the relative modules it imports, which are the
// program's files too.
export type Portable = { errors: CompileError[]; imports: string[] };

type Found = {
  src: string;
  errors: CompileError[];
  declared: Set<string>;
  packages: Set<string>;
  imports: string[];
};

// Every file reached from `entry` through relative `.ts` imports, each with its refusals.
/** @throws {CompileError | IoError} */
export function portableErrors(entry: string): PortableFile[] {
  const packages = fishPackages(entry);
  let out: PortableFile[] = [];
  let queue = [resolve(entry)];
  let seen = new Set<string>();
  while (queue.length > 0) {
    const file = queue.shift()!;
    if (seen.has(file)) continue;
    seen.add(file);
    const src = readFileSync(file, "utf8");
    const found = portableIn(src, file.endsWith(".ts"), packages);
    for (const spec of found.imports) {
      const target = resolve(dirname(file), spec);
      if (target.endsWith(".ts") && existsSync(target)) queue.push(target);
    }
    out.push({ file, src, errors: found.errors });
  }
  return out;
}

// The dependencies the package holding `entry` takes from Fish's registry, paths or git, which
// Bun finds nowhere.
/** @throws {CompileError | IoError} */
function fishPackages(entry: string): Set<string> {
  let out = new Set<string>();
  const manifest = findManifest(dirname(resolve(entry)));
  if (manifest === undefined) return out;
  const read = readManifest(
    readFileSync(manifest!, "utf8"),
    dirname(manifest!),
  );
  for (const d of read.dependencies) out.add(d.name);
  return out;
}

// What `src` holds that Bun can't run; `ts` says whether its file is a `.ts` file, the only kind
// Bun loads, and `packages` names the Fish packages its package depends on.
/** @throws {CompileError} */
export function portableIn(
  src: string,
  ts: boolean,
  packages: Ref<Set<string>>,
): Portable {
  const program = parse(src, { last: 0 });
  let found: Found = {
    src,
    errors: [],
    declared: new Set(),
    packages: packages.clone(),
    imports: [],
  };
  const firstLine = (): usize => {
    const newline = src.indexOf("\n");
    return newline > 0 ? (newline as usize) : 1;
  };
  if (!ts)
    found.errors.push(catalogued("E0007", "portable.file", [], 0, firstLine()));
  else {
    const edition = directive(src);
    if (edition === undefined || edition.edition === "ts-compat")
      found.errors.push(
        catalogued(
          "E0007",
          "portable.edition",
          [],
          edition?.start ?? 0,
          edition?.end ?? firstLine(),
        ),
      );
  }
  declaredIn({ of: "stmts", node: program }, found.declared);
  visit({ of: "stmts", node: program }, found);
  found.errors.sort((a, b) =>
    a.start < b.start ? -1 : a.start > b.start ? 1 : 0,
  );
  return { errors: found.errors, imports: found.imports };
}

// Every name the file declares anywhere, at any depth: a use of one of Fish's names that the file
// declares is the file's own.
function declaredIn(n: AnyNode, out: Mut<Set<string>>): void {
  if (n.of === "pattern" && n.node.kind === "ident") out.add(n.node.name);
  else if (n.of === "specifier") out.add(n.node.alias ?? n.node.name);
  else if (n.of === "classNode" && n.node.name !== undefined)
    out.add(n.node.name!);
  else if (
    n.of === "expr" &&
    n.node.kind === "function" &&
    n.node.name !== undefined
  )
    out.add(n.node.name!);
  else if (n.of === "stmt") {
    const s = n.node;
    for (const name of namesOf(s)) out.add(name);
    if (s.kind === "namespace" && !s.quoted) out.add(s.name.split(".")[0]!);
    if (s.kind === "import") {
      if (s.default !== undefined) out.add(s.default!);
      if (s.namespace !== undefined) out.add(s.namespace!);
    }
    if (s.kind === "importEquals") out.add(s.name);
  }
  forEachChild(n, (c) => declaredIn(c, out));
}

function refuse(
  found: Mut<Found>,
  key: string,
  args: string[],
  start: usize,
  end: usize,
): void {
  found.errors.push(catalogued("E0007", key, args, start, end));
}

function visit(n: AnyNode, found: Mut<Found>): void {
  switch (n.of) {
    case "expr":
      expression(n.node, found);
      break;
    case "stmt":
      statement(n.node, found);
      break;
    case "classNode":
      for (const d of n.node.decorators) decorator(d, found);
      break;
    case "classMember":
      for (const d of n.node.decorators) decorator(d, found);
      if (n.node.marks !== undefined)
        for (const d of n.node.marks!) decorator(d, found);
      if (
        n.node.kind === "method" ||
        n.node.kind === "constructor" ||
        n.node.kind === "get" ||
        n.node.kind === "set"
      ) {
        if (n.node.throws !== undefined)
          refuse(
            found,
            "portable.throws",
            [],
            n.node.throws!.start,
            n.node.throws!.end,
          );
      }
      break;
    case "param":
      if (n.node.comptime)
        refuse(found, "portable.comptime", [], n.node.start, n.node.end);
      for (const d of n.node.decorators) decorator(d, found);
      break;
    case "typeNode":
      if (n.node.kind === "function" && n.node.throws !== undefined)
        refuse(
          found,
          "portable.throws",
          [],
          n.node.throws!.start,
          n.node.throws!.end,
        );
      break;
    case "typeMember":
      if (n.node.kind === "method" && n.node.throws !== undefined)
        refuse(
          found,
          "portable.throws",
          [],
          n.node.throws!.start,
          n.node.throws!.end,
        );
      break;
    case "enumMember":
      if (n.node.payload !== undefined)
        refuse(found, "portable.payload", [], n.node.start, n.node.end);
      break;
    default:
      break;
  }
  forEachChild(n, (c) => visit(c, found));
}

function expression(e: Ref<Expr>, found: Mut<Found>): void {
  switch (e.kind) {
    case "float": {
      const head = found.src.slice(e.start as i64, (e.start + 2) as i64);
      if (head === "0x" || head === "0X")
        refuse(found, "portable.hexFloat", [], e.start, e.end);
      break;
    }
    case "match":
      refuse(found, "portable.match", [], e.start, e.end);
      break;
    case "pipe":
      refuse(found, "portable.pipe", [], e.start, e.end);
      break;
    case "comptime":
      refuse(found, "portable.comptime", [], e.start, e.end);
      break;
    case "unsafe":
      refuse(found, "portable.unsafe", [], e.start, e.end);
      break;
    case "matches":
    case "matchesPattern":
      refuse(found, "portable.matches", [], e.start, e.end);
      break;
    case "arrow":
      if (e.move) refuse(found, "portable.move", [], e.start, e.end);
      if (e.throws !== undefined)
        refuse(found, "portable.throws", [], e.throws!.start, e.throws!.end);
      break;
    case "ident":
      if (FISH_GLOBALS.has(e.name) && !found.declared.has(e.name))
        refuse(found, "portable.global", [e.name], e.start, e.end);
      break;
    default:
      break;
  }
}

function statement(s: Ref<Stmt>, found: Mut<Found>): void {
  switch (s.kind) {
    case "comptime":
      refuse(found, "portable.comptime", [], s.start, s.end);
      break;
    case "unsafe":
      refuse(found, "portable.unsafe", [], s.start, s.end);
      break;
    case "forOf":
      if (s.mutable === true)
        refuse(found, "portable.mutOf", [], s.start, s.end);
      break;
    case "let":
      if (s.threadLocal === true)
        refuse(found, "portable.decoratorPlace", [], s.start, s.start + 1);
      break;
    case "function":
      if (s.macro)
        refuse(
          found,
          "portable.macro",
          [s.lint === true ? "lint" : "macro"],
          s.start,
          s.end,
        );
      if (s.throws !== undefined)
        refuse(found, "portable.throws", [], s.throws!.start, s.throws!.end);
      if (s.decorators !== undefined)
        for (const d of s.decorators!)
          refuse(found, "portable.decoratorPlace", [], d.start, d.end);
      if (s.marks !== undefined)
        for (const d of s.marks!)
          refuse(found, "portable.decoratorPlace", [], d.start, d.end);
      // The parser keeps these as flags, not decorators, so the first '@' stands for them.
      if (
        s.blocking === true ||
        s.noPanic === true ||
        s.weak === true ||
        s.init === true ||
        s.hints !== undefined
      )
        refuse(found, "portable.decoratorPlace", [], s.start, s.start + 1);
      break;
    case "class":
      for (const d of s.decorators) decorator(d, found);
      if (s.marks !== undefined) for (const d of s.marks!) decorator(d, found);
      break;
    case "enum":
    case "typeAlias":
    case "interface":
      if (s.decorators !== undefined)
        for (const d of s.decorators!)
          refuse(found, "portable.decoratorPlace", [], d.start, d.end);
      break;
    case "import":
      if (
        !s.typeOnly &&
        !(
          s.default === undefined &&
          s.namespace === undefined &&
          s.named !== undefined &&
          s.named!.length > 0 &&
          s.named!.every((sp) => sp.typeOnly)
        )
      )
        module(s.module, s.start, s.end, found);
      break;
    case "exportAll":
      if (!s.typeOnly) module(s.module, s.start, s.end, found);
      break;
    case "exportNamed":
      if (
        s.module !== undefined &&
        !s.typeOnly &&
        !s.specifiers.every((sp) => sp.typeOnly)
      )
        module(s.module!, s.start, s.end, found);
      break;
    default:
      break;
  }
}

// A decorator is TypeScript's own on a class or a member, but one naming nothing the file declares
// is Fish's, as `@derive` and `@blocking` are.
function decorator(d: Ref<Expr>, found: Mut<Found>): void {
  const head = headOf(d);
  if (head !== undefined && !found.declared.has(head))
    refuse(found, "portable.decorator", [head], d.start, d.end);
}

function headOf(e: Ref<Expr>): string | undefined {
  if (e.kind === "ident") return e.name;
  if (e.kind === "call") return headOf(e.callee);
  if (e.kind === "member") return headOf(e.object);
  return undefined;
}

// A module Bun loads: one of node: and bun:'s, an npm package, or a file other than a `.fsh` one.
// A relative one is one of the program's files.
function module(
  specifier: string,
  start: usize,
  end: usize,
  found: Mut<Found>,
): void {
  if (
    /^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(specifier) &&
    !specifier.startsWith("node:") &&
    !specifier.startsWith("bun:")
  ) {
    refuse(found, "portable.module", [specifier], start, end);
    return;
  }
  if (specifier.endsWith(".fsh")) {
    refuse(found, "portable.fishFile", [specifier], start, end);
    return;
  }
  if (specifier.startsWith("./") || specifier.startsWith("../")) {
    found.imports.push(specifier);
    return;
  }
  const parts = specifier.split("/");
  const name =
    specifier.startsWith("@") && parts.length > 1
      ? `${parts[0]!}/${parts[1]!}`
      : parts[0]!;
  if (found.packages.has(name))
    refuse(found, "portable.fishPackage", [name], start, end);
}
