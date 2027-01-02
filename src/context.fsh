import type { Declarations, Tables } from "./compilation.fsh";
import { inheritedId, shownName, isLifetime } from "./classes.fsh";
import type { Members } from "./interfaces.fsh";
import { catalogued, CompileError, type Note } from "./diag.fsh";
import type {
  AssignOp,
  BinaryOp,
  Expr,
  Id,
  ObjectProp,
  Param,
  PropertyName,
  Pattern,
  Span,
  Stmt,
  TypeMember,
  TypeNode,
} from "./parser.fsh";
import {
  bindings,
  literalOf,
  made,
  type PatternInfo,
  type PatternTest,
} from "./match.fsh";
import {
  EMBEDDED,
  MAP_METHODS,
  SET_METHODS,
  TypeMap,
  type ParamRecord,
  type FutureType,
  type InteriorRecord,
  TypeSet,
  integerInfo,
  isFloat,
  isInteger,
  isNumeric,
  type Numeric,
  type DynType,
  type HandleType,
  type InterfaceType,
  type Typing,
  type Hole,
} from "./typing.fsh";
import type {
  Access,
  ArrayType,
  FixedType,
  MapType,
  LiteralType,
  VariantType,
  Bound,
  Integer,
  UnionType,
  ClassType,
  ClosureType,
  CallbackType,
  FunctionType,
  ObjectType,
  RefType,
  RegexType,
  Type,
} from "./typing.fsh";
import type { EnumInfo, EnumInstance } from "./enums.fsh";
import { EXPRESSION_FORMS } from "./unsupported.fsh";
import { isAsyncDisposeKey, isDisposeKey } from "./keys.fsh";
import { BUFFER_READS, BUFFER_WRITES } from "./std.fsh";
import type {
  Arenas,
  BodyId,
  ClassId,
  InstanceId,
  LocalId,
  Instance,
  Body,
  ClassInfo,
  DynTable,
  Told,
} from "./arenas.fsh";
import { literalValue, type Facts, type Guard } from "./narrow.fsh";
import {
  forEachChild,
  nextId,
  NodeMap,
  NodeSet,
  reborrowNode,
  renumberExpr,
  respanExpr,
  Rewrites,
  someNode,
  walkWhile,
  type AnyNode,
  type Ids,
  type SiteTable,
} from "./nodes.fsh";
import { cloneExpr, cloneObjectProp, cloneTypeNode } from "./rebuild.fsh";

// What the expression checker's parts share: the context a body's check gives them, with the
// entry points a part re-enters expression checking through, the state it keeps for them, and
// their helpers.

export type Call = Extract<Expr, { kind: "call" }>;
export type Elements = Extract<Expr, { kind: "array" }>["elements"];

export const I64_MAX = (1n << 63n) - 1n;
// The methods of std's Router that add a route for one path and one handler.
export const ROUTE_METHODS = ["get", "post", "put", "patch", "delete", "all"];
// What a route's handler says beyond a plain one: what each of its parameters is given, the type it
// reads the request's body as, what it gives when that isn't a Response, each as the handler wrote
// it when it is an arrow, whether its call is awaited, and whether it says it throws.
export type RouteHandler = {
  roles: HandlerRole[];
  body?: TypeNode;
  reads?: Type;
  answer?: TypeNode;
  gives?: Type;
  awaits: boolean;
  throws: boolean;
};
// What one parameter of a route's handler is given: the request, the router's state, the body read
// as JSON, what a class implementing std's FromRequest makes of the request, or a field of the
// state found by its type.
export type HandlerRole =
  | { kind: "req" }
  | { kind: "state" }
  | { kind: "body" }
  | { kind: "from"; name: string; awaits: boolean }
  | { kind: "field"; name: string; copies: boolean };
// What `coerceAs` passes for the message it makes only when the value doesn't fit: this, then the
// renames `coerceNow` made of the type the message starts with, each "\u0001<from>\u0002<to>" with
// both types shown, then "\u0000".
export const MISMATCH = "\u0000mismatch";

// `String.raw`'s text: the parts as written, each value between two, as a template; a literal
// value is folded into the text, so a template of literals is a constant.
export function rawTemplate(
  parts: Ref<string[]>,
  values: Ref<Expr[]>,
  at: Span,
): Expr {
  let quasis: string[] = [parts.length > 0 ? parts[0]! : ""];
  let exprs: Expr[] = [];
  for (let i = 0; i < values.length; i++) {
    const after = i + 1 < parts.length ? parts[i + 1]! : "";
    const text = literalText(values[i]!);
    if (text === undefined) {
      exprs.push(cloneExpr(values[i]!));
      quasis.push(after);
    } else {
      quasis[quasis.length - 1] += text + after;
    }
  }
  // Parts with no value between them, which only the call form gives, run together.
  quasis[quasis.length - 1] += parts.slice((values.length + 1) as i64).join("");
  const raw = quasis.slice();
  return {
    id: 0,
    kind: "template",
    quasis,
    raw,
    exprs,
    start: at.start,
    end: at.end,
  };
}

// The text of a literal as a template would splice it in.
export function literalText(x: Ref<Expr>): string | undefined {
  if (x.kind === "string") return x.value;
  if (x.kind === "bool") return String(x.value);
  if (x.kind === "int" && x.value <= I64_MAX) return x.value.toString();
  if (x.kind === "template" && x.exprs.length === 0) return x.quasis[0];
  return undefined;
}

export const isConstAssertion = (e: Expr) =>
  e.kind === "as" &&
  e.type.kind === "ref" &&
  e.type.name === "const" &&
  e.type.args.length === 0;

// The operators an expression of only literals may use and still take its type from context.
export const LITERAL_OPERATORS = new Set<string>([
  "+",
  "-",
  "*",
  "/",
  "%",
  "**",
  "&",
  "|",
  "^",
  "<<",
  ">>",
  ">>>",
]);
export const BITWISE_OPERATORS = new Set<string>([
  "&",
  "|",
  "^",
  "<<",
  ">>",
  ">>>",
]);

// The console methods that print their arguments as `console.log` does, and those writing to stdout.
const CONSOLE_PRINTS = new Set([
  "log",
  "error",
  "warn",
  "debug",
  "info",
  "group",
  "assert",
  "trace",
  "table",
]);
const CONSOLE_STDOUT = new Set(["log", "debug", "info", "group", "table"]);
// The console methods taking a label, or nothing: what they print the runtime writes.
export const CONSOLE_LABELS = new Set(["time", "timeEnd", "count", "groupEnd"]);

// Globals every program has, reached only through their members.
const MEMBER_GLOBALS = new Set([
  "console",
  "process",
  "JSON",
  "Number",
  "Promise",
  "Math",
  "Reflect",
  "Intl",
  "Symbol",
  "BigInt",
  "Atomics",
]);

// A member a built-in global doesn't have, reported at the member: left alone, reading the global
// as a value fails first and says the global itself can't be found.
export function missingMember(e: Ref<Expr>, err: CompileError): CompileError {
  if (
    e.kind !== "member" ||
    e.object.kind !== "ident" ||
    err.code !== "E0401" ||
    err.start !== e.object.start ||
    !MEMBER_GLOBALS.has(e.object.name)
  )
    return err;
  const object = e.object.name;
  if (object !== "console")
    return catalogued(
      "E0502",
      "expr.globalNoMember",
      [object, e.name],
      e.start,
      e.end,
    );
  return catalogued(
    "E0502",
    "expr.consoleNoMember",
    [
      e.name,
      [...CONSOLE_PRINTS, ...CONSOLE_LABELS, "dir"]
        .map((m) => `'${m}'`)
        .join(", "),
    ],
    e.start,
    e.end,
  );
}

export function isPrint(callee: Ref<Expr>): boolean {
  if (callee.kind === "ident") return callee.name === "print";
  return (
    callee.kind === "member" &&
    CONSOLE_PRINTS.has(callee.name) &&
    callee.object.kind === "ident" &&
    callee.object.name === "console"
  );
}

// Where a print writes: stdout, or stderr for `console.error`, `warn`, `assert` and `trace`.
export const printStream = (callee: Ref<Expr>): 1 | 2 =>
  callee.kind === "member" && !CONSOLE_STDOUT.has(callee.name) ? 2 : 1;

// The name a place is read through: `a` for `a`, `a.b` and `a[i]`, and `this` for `this.x`.
export function placeRoot(x: Ref<Expr>): string | undefined {
  if (x.kind === "ident") return x.name;
  if (x.kind === "this") return "this";
  if (x.kind === "member" || x.kind === "index") return placeRoot(x.object);
  return undefined;
}

// The type names of a generic function's scope with those a call binds, the call's winning.
export function joinedScope(
  scope: Ref<Map<string, Type>>,
  bindings: Ref<Map<string, Type>>,
): Map<string, Type> {
  let out = new Map<string, Type>();
  for (const [k, v] of scope) out.set(k, v);
  for (const [k, v] of bindings) out.set(k, v);
  return out;
}

// Whether a type parameter this body is written over stands for `void`, here or around a closure:
// its values are then used as the definition, checked for any type, uses them.
export function voidStands<C extends Context>(ctx: Mut<C>): boolean {
  let at = ctx.instance().id;
  const tables = ctx.tables();
  for (;;) {
    const i = tables.arenas.instanceOf(at);
    const body = tables.arenas.bodyOf(i.body);
    let given = [...i.bindings.values()];
    if (body.scope !== undefined)
      for (const t of body.scope.values()) given.push(t);
    const outer = body.closure?.parent;
    if (given.some((t) => tables.typing.lower(t) === "void")) return true;
    if (outer === undefined) return false;
    at = outer;
  }
}

// Whether a place is a name or `this`, or fields read from one without `?.`.
export function namedPlace(x: Ref<Expr>): boolean {
  if (x.kind === "member" && !x.optional) return namedPlace(x.object);
  return x.kind === "this" || x.kind === "ident";
}

// The method `signal.onabort = f` is checked and compiled as, a name no program can write.
export const ONABORT = "set onabort";

// How many arguments a std block's method takes, before any AbortSignal, when it has the method;
// some are the std's own, which only its code calls.
export function blockArity(
  which: string,
  name: string,
  std: boolean,
): usize | undefined {
  if (which === "Semaphore")
    return name === "acquire" || name === "available" || name === "tryAcquire"
      ? 0
      : name === "acquireMany" || name === "addPermits"
        ? 1
        : undefined;
  if (which === "Channel")
    return name === "send" || name === "trySend" || (name === "settle" && std)
      ? 1
      : name === "receive" || name === "tryReceive" || name === "close"
        ? 0
        : undefined;
  if (which === "AbortController") return name === "abort" ? 0 : undefined;
  if (which === "AbortSignal") return name === "throwIfAborted" ? 0 : undefined;
  if (which === "TaskGroup") return name === "spawn" ? 1 : undefined;
  if (which === "TcpListener" || which === "UnixListener")
    return name === "accept"
      ? 0
      : (name === "listenTls" || name === "reloadTls") && std
        ? 2
        : undefined;
  if (which === "TcpStream" || which === "UnixStream")
    return name === "read" || name === "write"
      ? 1
      : name === "startTls" && std
        ? 3
        : (name === "protocol" ||
              name === "tlsSession" ||
              name === "isQuiet") &&
            std
          ? 0
          : undefined;
  return undefined;
}

// An Atomic's read-modify-write methods besides 'exchange', each giving the value it held before.
export const ATOMIC_UPDATES = new Set([
  "add",
  "sub",
  "max",
  "min",
  "and",
  "or",
  "xor",
]);

// Memory orderings accepted by Atomic methods, raw pointer atomics and fences.
export const ATOMIC_ORDERS = new Set([
  "relaxed",
  "acquire",
  "release",
  "acq_rel",
  "seq_cst",
]);

// Raw-memory atomic intrinsic names (usable only inside `unsafe`).
export const RAW_ATOMIC_NAMES = new Set([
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
]);

// Raw fetch-modify-write intrinsic names mapped to their LLVM `atomicrmw` operation.
export const RAW_ATOMIC_FETCH = new Map<string, string>([
  ["atomicFetchAdd", "add"],
  ["atomicFetchSub", "sub"],
  ["atomicFetchAnd", "and"],
  ["atomicFetchOr", "or"],
  ["atomicFetchXor", "xor"],
]);

// Maps a Fish ordering name to LLVM IR's ordering keyword.
export function llvmOrdering(order: string): string {
  return order === "relaxed" ? "monotonic" : order;
}

// Reads a literal ordering string from `args[index]`, or returns `fallback`.
export function atomicOrderAt(
  args: Ref<Expr[]>,
  index: usize,
  fallback: string,
): string {
  if (args.length <= index) return fallback;
  const arg: Ref<Expr> = args[index]!;
  return arg.kind === "string" ? arg.value : fallback;
}

// Default failure ordering for a compare-exchange given its success ordering.
export function defaultFailureOrder(success: string): string {
  if (success === "acq_rel") return "acquire";
  if (success === "release") return "relaxed";
  return success;
}

// Whether `failure` is a legal compare-exchange failure ordering for `success`.
export function failureOrderAllowed(success: string, failure: string): boolean {
  if (failure === "relaxed") return true;
  if (failure === "acquire")
    return (
      success === "acquire" || success === "acq_rel" || success === "seq_cst"
    );
  if (failure === "seq_cst") return success === "seq_cst";
  return false;
}

// Validates a literal memory ordering argument for a load, store, rmw or fence operation.
/** @throws {CompileError} */
export function validateAtomicOrder(
  arg: Ref<Expr>,
  opName: string,
  mode: "load" | "store" | "rmw" | "fence",
): string {
  if (arg.kind !== "string")
    throw catalogued(
      "E0504",
      "expr.atomicOrderLiteral",
      [opName],
      arg.start,
      arg.end,
    );
  const order = arg.value;
  if (!ATOMIC_ORDERS.has(order))
    throw catalogued(
      "E0504",
      "expr.atomicOrderUnknown",
      [order],
      arg.start,
      arg.end,
    );
  if (mode === "load" && (order === "release" || order === "acq_rel"))
    throw catalogued(
      "E0504",
      "expr.atomicOrderLoad",
      [opName, order],
      arg.start,
      arg.end,
    );
  if (mode === "store" && (order === "acquire" || order === "acq_rel"))
    throw catalogued(
      "E0504",
      "expr.atomicOrderStore",
      [opName, order],
      arg.start,
      arg.end,
    );
  if (mode === "fence" && order === "relaxed")
    throw catalogued(
      "E0504",
      "expr.atomicOrderFence",
      [opName, order],
      arg.start,
      arg.end,
    );
  return order;
}

// Validates a compare-exchange failure ordering against its success ordering.
/** @throws {CompileError} */
export function validateAtomicFailureOrder(
  arg: Ref<Expr>,
  opName: string,
  success: string,
): string {
  if (arg.kind !== "string")
    throw catalogued(
      "E0504",
      "expr.atomicOrderLiteral",
      [opName],
      arg.start,
      arg.end,
    );
  const failure = arg.value;
  if (!ATOMIC_ORDERS.has(failure))
    throw catalogued(
      "E0504",
      "expr.atomicOrderUnknown",
      [failure],
      arg.start,
      arg.end,
    );
  if (failure === "release" || failure === "acq_rel")
    throw catalogued(
      "E0504",
      "expr.atomicOrderFailure",
      [opName, failure],
      arg.start,
      arg.end,
    );
  if (!failureOrderAllowed(success, failure))
    throw catalogued(
      "E0504",
      "expr.atomicOrderFailureStronger",
      [opName, failure, success],
      arg.start,
      arg.end,
    );
  return failure;
}

// A UdpSocket's socket options, in the order fsh_rt_udp_option numbers them.
export const TRIES = ["tryAcquire", "trySend", "tryReceive", "tryLock"];
export const UDP_OPTIONS = [
  "setBroadcast",
  "setMulticastTtl",
  "setMulticastLoop",
  "joinMulticast",
  "leaveMulticast",
];
// A TcpStream's socket options, in the order fsh_rt_tcp_option numbers them.
export const TCP_OPTIONS = [
  "setNoDelay",
  "setKeepAlive",
  "setReadTimeout",
  "setWriteTimeout",
];

// Whether a type holds an Atomic, a Lock, a Semaphore or a JoinHandle, whose state a copy splits.
export function holdsPinned(typing: Ref<Typing>, t: Type): boolean {
  return typing.holdsPart(t, (u) => {
    if (typeof u === "string") return false;
    const r = typing.recRef(u);
    return (
      (r.kind === "interior" && r.which !== "Cell") ||
      (r.kind === "block" &&
        (r.which === "Semaphore" || r.which === "Permit")) ||
      r.kind === "handle"
    );
  });
}

// What expression checking needs from the program and the function it is in.
// What a body's check knows of it as a whole, which its expressions read and change.
export class ContextState {
  // Whether this is a closure owning what it captures: async, or `move`.
  owning: boolean = false;
  self: Body["self"] = undefined;
  // Whether `this` is only read here, in a closure as where it was made.
  readsThis = false;
  // The class whose constructor or method this is, which may reach its non-public members.
  owner: ClassType | undefined = undefined;
  // A derived constructor's `super(...)`, the one place a base constructor may be called.
  superCall: Expr | undefined = undefined;
  // Whether the body is a sync `main` run as an async one, as a program setting timers does.
  syncMain: boolean = false;
  closing: boolean = false;
  // The body's parameters it changes.
  changedParams: Set<LocalId> = new Set<LocalId>();
  // Whether the body is a generator's.
  generator: boolean = false;
  // Whether the program runs on the async runtime: its `main` is async.
  runtime: boolean = false;
  // The method holding a lock while the body runs as its callback, and whether that lock is a
  // shared value's.
  locked: string | undefined = undefined;
  sharing: boolean = false;
  // Whether that value is an Rc's, which only this thread reaches.
  counting: boolean = false;
  // Whether the body is a `taskGroup` closure's, whose group takes children that throw.
  grouping: boolean = false;
  // Whether the body is an async function's, and the awaits written where it can stop at them.
  async: boolean = false;
  awaitable: NodeSet<Expr> = new NodeSet<Expr>();
  // The yields whose value is used where the generator can stop at them, and checking one.
  yieldable: NodeSet<Expr> = new NodeSet<Expr>();
  // The matches written where the body can stop inside an arm, nothing else of their statement
  // pending: a statement of their own, or all of a declaration's initializer or a return's value;
  // and for each match being checked, whether its arms may await or yield.
  pausable: NodeSet<Expr> = new NodeSet<Expr>();
  matching: boolean[] = [];
  // Whether the body is a closure written inside `unsafe`.
  unsafe: boolean = false;
  // The `cString(...)` calls written straight as a C function's arguments.
  cArgs: NodeSet<Expr> = new NodeSet<Expr>();
  // Whether the checker is currently inside an `@ensures(...)` contract expression.
  inEnsures: boolean = false;
}

// How deep a body's check stands where a statement of it starts, for one that fails part way.
export type Standing = {
  facts: usize;
  targets: usize;
  handlers: usize;
  floors: usize;
  loops: usize;
  matching: usize;
  scopes: usize;
  finalizing: usize;
  finalizers: usize;
  comptimeDepth: usize;
  unsafeDepth: usize;
};

export interface Context {
  // Infers type arguments from a written type and the argument it meets, as generics' infer does.
  /** @throws {CompileError} */
  inferArgs(
    this: Mut<this>,
    node: Ref<TypeNode>,
    arg: Type,
    names: Ref<Set<string>>,
    bindings: Mut<Map<string, Type>>,
    at: Ref<Span>,
  ): void;
  // Whether a function is a macro, applied to declarations rather than called.
  macroBody(id: BodyId): boolean;
  // The instance being checked.
  checking(): InstanceId;
  // Whether the program is a library, whose runtime its first spawn starts, so a sync export may.
  library(): boolean;
  tables(this: Mut<this>): Mut<Tables>;
  // The typing, for reading records from a method that changes nothing.
  typing(): Ref<Typing>;
  // The tables and the instance being checked, for reads that change nothing.
  view(): Ref<Tables>;
  held(): Ref<Instance>;
  decls(): Ref<Declarations>;
  types(this: Mut<this>): Mut<SiteTable<Type>>;
  locals(
    this: Mut<this>,
  ): Mut<NodeMap<Expr | Stmt | Param | ObjectProp, LocalId>>;
  coercions(this: Mut<this>): Mut<SiteTable<Type>>;
  calls(this: Mut<this>): Mut<SiteTable<InstanceId>>;
  setters(this: Mut<this>): Mut<NodeMap<Expr, InstanceId>>;
  byName(): Ref<Map<string, BodyId>>;
  classes(): Ref<Map<string, ClassId>>;
  enums(): Ref<Map<string, EnumInfo>>;
  // A C-like enum's member, and its members' names, read once the enum is settled.
  /** @throws {CompileError} */
  enumMember(
    this: Mut<this>,
    name: string,
    member: string,
  ): LiteralType | undefined;
  /** @throws {CompileError} */
  enumMemberNames(this: Mut<this>, name: string): string[];
  // A data-carrying enum made with these type arguments.
  /** @throws {CompileError} */
  enumInstance(
    this: Mut<this>,
    name: string,
    args: Type[],
    at: Ref<Span>,
  ): EnumInstance;
  /** @throws {CompileError} */
  construct(
    this: Mut<this>,
    name: string,
    typeArgs: Ref<TypeNode[]>,
    argTypes: Type[],
    at: Ref<Span>,
  ): ClassId | undefined;
  // A generic class's constructor parameters as written.
  templateParams(this: Mut<this>, name: string): Param[] | undefined;
  // A generic class as its definition is checked, whose statics every instance shares.
  definedClass(this: Mut<this>, name: string): ClassId | undefined;
  members(): Members;
  exprsState: Mut<ExpressionsState>;
  // What the body's check knows of it, which the expression checker reads and changes.
  st: Mut<ContextState>;
  /** @throws {CompileError} */
  returnOf(this: Mut<this>, instance: InstanceId, at: Ref<Span>): Type;
  // Whether the current body's pass has already hit an unannotated direct self-call.
  isSelfRecursed(): boolean;
  // What a call returns as the calling body sees it: in terms of the calling instance's own
  // type parameters, where it passed them.
  /** @throws {CompileError} */
  resultOf(
    this: Mut<this>,
    instance: InstanceId,
    at: Ref<Span & { id: usize }>,
  ): Type;
  // What a call's returned reference borrows from, and the record of it for each call.
  /** @throws {CompileError} */
  sourcesOf(
    this: Mut<this>,
    instance: InstanceId,
    args: Ref<Expr[]>,
    receiver: Ref<Expr> | undefined,
    at: Ref<Span>,
    lent: Ref<boolean[]>,
  ): Expr[];
  borrowsFrom(this: Mut<this>): Mut<NodeMap<Expr, Expr[]>>;
  /** @throws {CompileError} */
  classOf(this: Mut<this>, t: ClassType): ClassId;
  /** @throws {CompileError} */
  instanceOf(
    this: Mut<this>,
    f: BodyId,
    bindings: Map<string, Type> | undefined,
  ): InstanceId;
  /** @throws {CompileError} */
  instantiate(
    this: Mut<this>,
    f: BodyId,
    typeArgs: Ref<TypeNode[]>,
    args: Ref<Expr[]>,
    argTypes: Type[],
    at: Ref<Span & Id>,
    newTarget?: ClassType,
  ): InstanceId;
  /** @throws {CompileError} */
  paramTypes(this: Mut<this>, instance: InstanceId): Type[];
  // The binding a name refers to; `at`, the use, is where a closure first captures it.
  lookup(
    this: Mut<this>,
    name: string,
    at: Ref<Expr | ObjectProp> | undefined,
  ): LocalId | undefined;
  // The binding a name refers to, without capturing it, and this body's binding for a variable
  // of a body around it, captured if need be.
  peek(name: string): LocalId | undefined;
  reach(
    this: Mut<this>,
    l: LocalId,
    at: Ref<Expr | ObjectProp> | undefined,
  ): LocalId;
  // The names a use at `at` reaches, its bindings in scope then top-level values, for suggesting one.
  names(this: Mut<this>, at: usize): string[];
  // The names of the classes, generic ones included, a use at `at` reaches.
  classNames(at: usize): string[];
  // Records the bindings a call of a nested function builds its environment from.
  envOf(this: Mut<this>, e: Ref<Expr>, of: InstanceId, env: LocalId[]): void;
  dynOf(this: Mut<this>, e: Ref<Expr>, table: DynTable): void;
  // What this body's check adds to what is known of the whole program.
  told(this: Mut<this>): Mut<Told>;
  // Whether a binding is the one a sync nested function's declaration makes.
  nestedLocal(l: LocalId): boolean;
  // Notes a closure's use of `this`, which it captures.
  noteThis(this: Mut<this>, e: Ref<Expr>): void;
  // A nested function calling itself by name, typed by its own signature.
  /** @throws {CompileError} */
  selfCall(
    this: Mut<this>,
    e: Ref<Call>,
  ): { type: Type; what: string } | undefined;
  // Whether this `this` may be used: a constructor's can't until every field is assigned.
  thisReady(this: Mut<this>, e: Ref<Expr>): boolean;
  // Narrowing: what a condition proves, checking under what was proven, and a variable's
  // type where something narrowed it.
  /** @throws {CompileError} */
  proves(this: Mut<this>, e: Ref<Expr>): Guard;
  standing(this: Mut<this>): Standing;
  readsNever(this: Mut<this>, from: Ref<Standing>): boolean;
  // Notes which predicate's answer the code `e` was found in may have needed.
  doubts(
    this: Mut<this>,
    e: Ref<CompileError>,
    at: Ref<Span>,
    node: AnyNode,
  ): void;
  // Checks under facts proven, until `forgetFacts` is called.
  assumeFacts(this: Mut<this>, proven: Facts): void;
  forgetFacts(this: Mut<this>): void;
  // Runs a match arm in a scope of its own, holding the names its pattern binds.
  enterArm(this: Mut<this>): void;
  leaveArm(this: Mut<this>): void;
  // Checks a match arm's block, whose `return`s give the arm its value: each value and its type.
  /** @throws {CompileError} */
  block(
    this: Mut<this>,
    arm: Ref<Extract<Stmt, { kind: "block" }>>,
    wanted: boolean,
  ): [Expr, Type][];
  // What each match pattern tests, for codegen.
  patterns(this: Mut<this>): Mut<NodeMap<Pattern, PatternInfo>>;
  copiesOut(this: Mut<this>): Mut<NodeSet<Expr>>;
  // Declares a name a pattern binds, read-only, in the arm's scope.
  /** @throws {CompileError} */
  bind(this: Mut<this>, name: string, type: Type, node: Ref<Expr>): LocalId;
  // Marks an await written where the body can stop at it.
  /** @throws {CompileError} */
  awaiting(this: Mut<this>, e: Ref<Expr>): void;
  // Makes a name a later alternative of a pattern binds the binding the first one declared.
  /** @throws {CompileError} */
  alias(this: Mut<this>, name: string, type: Type, node: Ref<Expr>): void;
  narrowed(this: Mut<this>, l: LocalId): Type | undefined;
  alsoRead(this: Mut<this>, e: Ref<Expr>): Type[];
  // Whether a type predicate's answer that is in force here is one nothing checks yet.
  unchecked(this: Mut<this>): boolean;
  forget(this: Mut<this>, l: LocalId, at: Ref<Span>): void;
  /** @throws {CompileError} */
  replaces(this: Mut<this>, l: LocalId, at: Ref<Expr>): void;
  // Notes that `at` assigns a variable by name, or else changes what it holds.
  /** @throws {CompileError} */
  notesChange(
    this: Mut<this>,
    l: LocalId,
    assigns: boolean,
    at: Ref<Expr>,
  ): void;
  explainsLost(this: Mut<this>, e: Ref<Expr>, err: Mut<CompileError>): void;
  /** @throws {CompileError} */
  lendsWhole(this: Mut<this>, l: LocalId, at: Ref<Expr>): void;
  // Notes a read of a variable as narrowed.
  narrowRead(this: Mut<this>, l: LocalId, at: Ref<Expr>): void;
  // Notes a read of a variable as the `number` a type predicate said an `unknown` is, or that the
  // read at a node takes no number out of one.
  numberRead(this: Mut<this>, l: LocalId, at: usize, read: Type): void;
  numberUnread(this: Mut<this>, at: usize): void;
  lentUnknown(this: Mut<this>, e: Ref<Expr>, lent: boolean): Type | undefined;
  // A field's type where a check narrowed its path, noting the read; and a change at a path
  // inside a binding or `this`, which forgets what was known below it.
  narrowedField(this: Mut<this>, e: Ref<Expr>): Type | undefined;
  // Whether a check proved an interface's optional method there on a value.
  present(this: Mut<this>, object: Ref<Expr>, name: string): boolean;
  /** @throws {CompileError} */
  changesPath(
    this: Mut<this>,
    root: LocalId | "this",
    path: string,
    action: string,
    at: Ref<Expr>,
  ): void;
  // Forgets what was known below each mutable reference `e` copies into a value of type `to`.
  /** @throws {CompileError} */
  relends(this: Mut<this>, e: Ref<Expr>, to: Type): void;
  // The instance being checked.
  instance(this: Mut<this>): Mut<Instance>;
  // False for a binding declared in another case of a switch, which entering this case skips.
  reachable(l: LocalId): boolean;
  // Records an error a call raises, and what the instance called may throw.
  /** @throws {CompileError} */
  raise(this: Mut<this>, at: Ref<Expr>, type: Type, what: string): void;
  // Records an error a task group's child gives the group, past any `try` around its spawn.
  /** @throws {CompileError} */
  raisePast(this: Mut<this>, at: Ref<Expr>, type: Type): void;
  // Checks comptime code, which may throw any error: one it doesn't catch is a compile error.
  enterComptime(this: Mut<this>): void;
  leaveComptime(this: Mut<this>): void;
  // Checks what a `throw` raises.
  /** @throws {CompileError} */
  thrown(this: Mut<this>, at: Ref<Expr>, value: Ref<Expr>): void;
  /** @throws {CompileError} */
  errorOf(this: Mut<this>, instance: InstanceId): Type | undefined;
  // What the body's function declares it throws.
  throwsDeclared(): Type | undefined;
  // The calls that asked for this instance, each as a note at it.
  /** @throws {CompileError} */
  askedFor(this: Mut<this>): Note[];
  // Checks the body as written first, when this is an instance of a generic one, so what that
  // check decides holds for every instance.
  /** @throws {CompileError} */
  asWritten(this: Mut<this>): void;
  // Whether this check is of the body as written, whose decisions hold for every instance.
  /** @throws {CompileError} */
  checksWritten(this: Mut<this>): boolean;
  // Whether a binding stands for a variable a closure captures, and whether this is a closure;
  // and a change to a capture, `this` when undefined, which makes it mutable.
  captured(l: LocalId): boolean;
  /** @throws {CompileError} */
  yielding(this: Mut<this>, e: Ref<Extract<Expr, { kind: "yield" }>>): Type;
  /** @throws {CompileError} */
  changesCapture(
    this: Mut<this>,
    l: LocalId | undefined,
    path: string,
    action: string,
    target: Ref<Expr>,
    throughMut: boolean,
  ): void;
  // Records a whole write through a narrowed mutable reference that may change its member.
  /** @throws {CompileError} */
  rewritten(this: Mut<this>, l: LocalId, at: Ref<Expr>): void;
  // How deeply nested the scope declaring a binding is.
  depthOf(l: LocalId): usize;
  // A written type, as this body sees it.
  /** @throws {CompileError} */
  resolveType(this: Mut<this>, t: Ref<TypeNode>): Type;
  // A type an earlier check of a generic body gave, as this instance has it.
  /** @throws {CompileError} */
  typeHere(this: Mut<this>, t: Type): Type;
  // An arrow function's type, its body checked; and the instance a closure type runs.
  // A closure written inside `unsafe` is checked inside it too.
  /** @throws {CompileError} */
  closure(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "arrow" }>>,
    expected: FunctionType | undefined,
    unsafe: boolean | undefined,
    owning: boolean | undefined,
  ): ClosureType;
  // Whether a function written in a body takes an interface, which makes it generic.
  /** @throws {CompileError} */
  takesInterface(this: Mut<this>, params: Ref<Param[]>): boolean;
  // Makes a generic arrow written as a value a generic function of its own, the arrow its name.
  /** @throws {CompileError} */
  liftArrow(this: Mut<this>, e: Ref<Extract<Expr, { kind: "arrow" }>>): Expr;
  // A type node resolved with type parameters bound, as a generic function type's for a call.
  /** @throws {CompileError} */
  resolveWith(
    this: Mut<this>,
    t: Ref<TypeNode>,
    scope: Map<string, Type>,
  ): Type;
  closureBody(this: Mut<this>, t: ClosureType): InstanceId;
  // The bounds of a body's implicit type parameters, by parameter index.
  /** @throws {CompileError} */
  implicitOf(this: Mut<this>, f: BodyId): Map<usize, Bound>;
  // A parameter's type as written, read in its function's own sight and with no type parameters.
  /** @throws {CompileError} */
  writtenParamType(this: Mut<this>, f: BodyId, i: usize): Type;
  // The type an arrow argument of a generic body is checked against, once the others are known.
  /** @throws {CompileError} */
  callbackType(
    this: Mut<this>,
    f: BodyId,
    typeArgs: Ref<TypeNode[]>,
    args: Ref<Expr[]>,
    argTypes: (Type | undefined)[],
    i: usize,
    at: Ref<Span>,
  ): CallbackType | undefined;
  // Rejects a constructor call lending a value mutably as a type parameter that would let its
  // read-only fields be written.
  /** @throws {CompileError} */
  constructs(
    this: Mut<this>,
    f: BodyId,
    args: Ref<Expr[]>,
    argTypes: Type[],
  ): void;
  // Whether a variable whose type is still open takes `to`, for a use needing it.
  infer(this: Mut<this>, e: Ref<Expr>, to: Type): boolean;
  // Whether `e` names an open whole-number literal variable or `reduce` accumulator.
  isCandidate(this: Mut<this>, e: Ref<Expr>): boolean;
  // The float type demanded for a `reduce` or `reduceRight` whole-number literal initial value.
  reduceDemand(this: Mut<this>, e: Ref<Expr>): Numeric | undefined;
  // Demands a float type for a `reduce` or `reduceRight` whole-number literal initial value.
  demandReduce(this: Mut<this>, initId: usize, to: Numeric): boolean;
  // Whether `e` names a `let` written with neither a type nor a value, whether its first
  // assignment is still to come, and the type that assignment gave it.
  untyped(
    this: Mut<this>,
    e: Ref<Expr>,
  ): { waiting: boolean; type: Type | undefined } | undefined;
  // Gives such a `let` the type of its first assigned value, for the next pass.
  typedFirst(this: Mut<this>, e: Ref<Expr>, to: Type): void;
  // The expression checker's entry points, which a part of it checking one kind of expression
  // re-enters through, since checking an expression nests others of every kind.
  // An expression of only number literals and operators takes the number type it meets where
  // it is written, as `1` does in `let a: u8 = 1` or `a + 1`.
  // A float literal only becomes a float type.
  /** @throws {CompileError} */
  adapt(this: Mut<this>, given: Ref<Expr>, to: Type): boolean;
  /** @throws {CompileError} */
  adaptFields(this: Mut<this>, given: Ref<Expr>, type: Type, to: Type): Type;
  // As `adapt`, for a number a parameter takes, or one a guard turned into another kind but that is
  // held as a `to`.
  /** @throws {CompileError} */
  takesNumber(this: Mut<this>, given: Ref<Expr>, to: Type): boolean;
  literalOnly(this: Mut<this>, given: Ref<Expr>, floats: boolean): boolean;
  // What a closure or a generic enum's member is expected to be, from where it goes, since
  // neither can always tell its own type: a closure its parameters', an enum its type arguments.
  /** @throws {CompileError} */
  expect(this: Mut<this>, given: Ref<Expr>, t: Type): void;
  // A call's type, `void` included, or any other expression's.
  /** @throws {CompileError} */
  result(this: Mut<this>, given: Ref<Expr>): Type;
  // Only a statement may call a function that returns nothing.
  /** @throws {CompileError} */
  effect(this: Mut<this>, given: Ref<Expr>): void;
  // Checks a call: what it returns, and how a message names what it calls. A method called in
  // an optional chain gives an Option.
  /** @throws {CompileError} */
  call(this: Mut<this>, given: Ref<Call>): { type: Type; what: string };
  /** @throws {CompileError} */
  calleeNow(this: Mut<this>, e: Ref<Call>): { type: Type; what: string };
  /** @throws {CompileError} */
  constKeyed(this: Mut<this>, e: Ref<Expr>): Type;
  // An argument for a parameter typed with a `const` type parameter, checked as if written `as const`.
  /** @throws {CompileError} */
  constArg(this: Mut<this>, given: Ref<Expr>): Type;
  /** @throws {CompileError} */
  cGlobal(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "ident" }>>,
    writing: boolean,
  ): Type;
  /** @throws {CompileError} */
  threadLocal(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "ident" }>>,
    writing: boolean,
  ): Type;
  // A `subarray` is a copy, so a write to it would be lost where JavaScript's reaches the array
  // it views: it is read, and never bound with 'let', assigned, lent mutably or changed.
  /** @throws {CompileError} */
  readOnlySubarray(this: Mut<this>, e: Ref<Expr>): void;
  // Whether a value passes where a package declares a type: as it fits it, or as a value JS takes
  // for it, inside unions and arrays too.
  passesJs(this: Mut<this>, from: Type, to: Type): boolean;
  // `source[Symbol.iterator]()`, when `held` is a class with that method: what iterating it runs.
  /** @throws {CompileError} */
  iteratorCall(
    this: Mut<this>,
    source: Ref<Expr>,
    held: Type,
  ): Expr | undefined;
  // The Map or Set a class extending one embeds, which iterating the class iterates unless the
  // class declares its own `[Symbol.iterator]`.
  /** @throws {CompileError} */
  embeddedIterated(
    this: Mut<this>,
    source: Ref<Expr>,
    held: Type,
  ): Expr | undefined;
  /** @throws {CompileError} */
  args(
    this: Mut<this>,
    list: Ref<Expr[]>,
    argTypes: Ref<Type[]>,
    target: InstanceId,
    at: Ref<Span>,
  ): void;
  // `coerce` with the catalog's message `key`, its arguments the two types shown then `args`, made
  // only when the value doesn't fit: showing both types on every value checked was much of
  // checking's time.
  /** @throws {CompileError} */
  coerceAs(
    this: Mut<this>,
    a: Ref<Expr>,
    type: Type,
    to: Type,
    key: string,
    args: string[],
  ): void;
  // `coerceAs`, naming `shown` as the type the value meets.
  /** @throws {CompileError} */
  coerceShown(
    this: Mut<this>,
    a: Ref<Expr>,
    type: Type,
    to: Type,
    shown: Type,
    key: string,
    args: string[],
  ): void;
  /** @throws {CompileError} */
  value(this: Mut<this>, given: Ref<Expr>): Type;
  // An object literal with computed keys, as the same literal with each key's name written, and
  // each shorthand naming a narrowed reference written out; `writesOut` is whether it has one.
  /** @throws {CompileError} */
  keyed(this: Mut<this>, e: Ref<Extract<Expr, { kind: "object" }>>): Expr;
  writesOut(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "object" }>>,
  ): boolean;
  // The name a computed key gives: a literal's, or one a const, an `as const` value or an enum
  // member holds, as its literal type says.
  /** @throws {CompileError} */
  knownKey(this: Mut<this>, key: Ref<Expr>): string;
  /** @throws {CompileError} */
  typeOf(this: Mut<this>, e: Ref<Expr>): Type;
  /** @throws {CompileError} */
  conditionalValue(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "conditional" }>>,
  ): Type;
  // A value meeting a declared type must fit it. A wider one is copied down to it, except
  // that a fresh object literal may not name extra properties, as in TypeScript.
  /** @throws {CompileError} */
  coerce(
    this: Mut<this>,
    given: Ref<Expr>,
    type: Type,
    to: Type,
    message: string,
  ): void;
  /** @throws {CompileError} */
  excess(this: Mut<this>, given: Ref<Expr>, to: Type): void;
  // A variable, `this`, or a field inside one: somewhere a value lives, rather than a
  // temporary.
  // A getter's result is a temporary, so a path through one isn't a place.
  place(this: Mut<this>, given: Ref<Expr>): boolean;
  // Checks that a place, already typed, may change. `const` is deeply immutable, so no field
  // of a constant can change, and `this` changes only in a constructor or a method declared
  // `this: Mut<this>`.
  // A setter changes its whole object, whatever field it is named for: `setter` says one runs.
  /** @throws {CompileError} */
  changeable(
    this: Mut<this>,
    given: Ref<Expr>,
    action: string,
    setter: boolean,
  ): void;
  keptOrRead(this: Mut<this>, given: Ref<Expr>): Type;
  // Whether `this` may change here. A closure changing it changes it where it was made.
  /** @throws {CompileError} */
  exprsChangesThis(
    this: Mut<this>,
    path: string,
    action: string,
    target: Ref<Expr>,
  ): void;
  // Whether a variable may change here, at `path` inside it, possibly through a mutable
  // reference. A closure changing what it captures changes the variable where it was made.
  /** @throws {CompileError} */
  exprsChangesLocal(
    this: Mut<this>,
    id: LocalId,
    path: string,
    action: string,
    target: Ref<Expr>,
    throughMut: boolean,
  ): void;
  // An operator works on a literal's base type, so `1` adds like any i64. A type parameter
  // bounded by a union or primitive is used as its bound at its definition, and in an instance as
  // its argument.
  /** @throws {CompileError} */
  operand(this: Mut<this>, e: Ref<Expr>): Type;
  /** @throws {CompileError} */
  declares(this: Mut<this>, c: ClassType, name: string): boolean;
  // A value that is only read, seen through a reference to it.
  /** @throws {CompileError} */
  read(this: Mut<this>, e: Ref<Expr>): Type;
  // Fish has no truthiness: a condition is a boolean, never a number tested against zero.
  /** @throws {CompileError} */
  condition(this: Mut<this>, e: Ref<Expr>): void;
}

// The ways several Promises are awaited at once.
export type Combiner = "all" | "race" | "allSettled" | "any";
export const COMBINERS: string[] = ["all", "race", "allSettled", "any"];
// The timer globals, Node's and the browser's, and std's behind `process.nextTick`.
export const TIMER_CALLS = new Set([
  "setTimeout",
  "setInterval",
  "clearTimeout",
  "clearInterval",
  "setImmediate",
  "clearImmediate",
  "queueMicrotask",
  "__nextTick",
]);
export const TIMER_METHODS = new Set(["unref", "ref", "hasRef"]);
// The timers that schedule a callback, by the runtime's number for their kind.
export const TIMER_KINDS: string[] = [
  "setTimeout",
  "setInterval",
  "__nextTick",
  "queueMicrotask",
  "setImmediate",
];

// What a literal format does with the arguments after it, as the runtime's routine reads it:
// the specifier each one it takes is given to, and where those left, appended, start.
export function formatPlan(
  format: string,
  count: usize,
): { specs: string[]; rest: usize } {
  let specs: string[] = [];
  let taken: usize = 0;
  let last: usize = 0;
  for (let i: usize = 0; i + 1 < format.length; i++) {
    if (format[i] !== "%") continue;
    const next = format[++i]!;
    if (next === "%") {
      last = i + 1;
      continue;
    }
    if (taken + 1 === count || !"sdifoOcj".includes(next)) continue;
    specs.push(next);
    taken++;
    last = i + 1;
  }
  return { specs, rest: last === 0 ? 0 : taken + 1 };
}
// The string methods that may take a regex, and the calls that did, by method.
export const REGEX_METHODS = new Set([
  "replace",
  "replaceAll",
  "split",
  "match",
  "matchAll",
  "search",
]);

// What a string method given a regex gives, from the regex: one whose captures aren't known may
// have one that takes no part. Each instance of a generic body works it out from its own regex.
export function regexStringType(
  typing: Mut<Typing>,
  name: string,
  rx: RegexType,
  unknown: boolean,
): Type {
  if (name === "search") return "i64";
  if (name === "match") {
    let each: Type;
    if (unknown) {
      const elem = typing.unionType(["string", "null"]);
      each = typing.arrayType(elem);
    } else if (typing.rec(rx).flags.includes("g")) {
      each = typing.arrayType("string");
    } else {
      each = typing.matchType(rx);
    }
    return typing.unionType([each, "null"]);
  }
  if (name === "matchAll") {
    const each = typing.matchType(rx);
    return typing.arrayType(each);
  }
  if (name === "split") {
    const each: Type =
      typing.rec(rx).captures.some((c) => c.optional) || unknown
        ? typing.unionType(["string", "null"])
        : "string";
    return typing.arrayType(each);
  }
  return "string";
}
// A regex's flag properties, by the flag each reads.
export const REGEX_FLAGS: Record<string, string> = {
  hasIndices: "d",
  global: "g",
  ignoreCase: "i",
  multiline: "m",
  dotAll: "s",
  unicode: "u",
  unicodeSets: "v",
  sticky: "y",
};
// The integer methods named for how they overflow, as Rust's are: `checkedAdd`, `wrappingShl`,
// `saturatingPow`, `overflowingMul` and the rest, by family then operation.
export const INTEGER_METHODS: Record<string, string[]> = {
  checked: ["Add", "Sub", "Mul", "Div", "Rem", "Neg", "Shl", "Shr", "Pow"],
  wrapping: ["Add", "Sub", "Mul", "Div", "Rem", "Neg", "Shl", "Shr", "Pow"],
  saturating: ["Add", "Sub", "Mul", "Div", "Neg", "Pow"],
  overflowing: ["Add", "Sub", "Mul"],
};
// A method name as its family and operation, when it is one of them.
export function integerMethod(name: string): [string, string] | undefined {
  for (const family of Object.keys(INTEGER_METHODS)) {
    if (!name.startsWith(family)) continue;
    const operation = name.slice(family.length as i64);
    return INTEGER_METHODS[family]!.includes(operation)
      ? [family, operation]
      : undefined;
  }
  return undefined;
}
// Maps bit-intrinsic names (both short intrinsic names and std:math names) to their canonical
// lowering name.
export function bitIntrinsic(name: string): string | undefined {
  switch (name) {
    case "clz":
    case "leadingZeros":
      return "leadingZeros";
    case "ctz":
    case "trailingZeros":
      return "trailingZeros";
    case "popcount":
    case "countOnes":
      return "countOnes";
    case "bswap":
    case "swapBytes":
      return "swapBytes";
    case "rotl":
    case "rotateLeft":
      return "rotateLeft";
    case "rotr":
    case "rotateRight":
      return "rotateRight";
    default:
      return undefined;
  }
}
// Short bit-intrinsic names available as global functions and as methods on every integer width.
export function bitShortIntrinsic(name: string): string | undefined {
  switch (name) {
    case "clz":
      return "leadingZeros";
    case "ctz":
      return "trailingZeros";
    case "popcount":
      return "countOnes";
    case "bswap":
      return "swapBytes";
    case "rotl":
      return "rotateLeft";
    case "rotr":
      return "rotateRight";
    default:
      return undefined;
  }
}
// `Math`'s functions on f64, by how many numbers each takes.
export const MATH_FLOAT: Record<string, usize> = {
  floor: 1,
  ceil: 1,
  round: 1,
  trunc: 1,
  sqrt: 1,
  cbrt: 1,
  exp: 1,
  expm1: 1,
  log: 1,
  log1p: 1,
  log2: 1,
  log10: 1,
  sin: 1,
  cos: 1,
  tan: 1,
  asin: 1,
  acos: 1,
  atan: 1,
  sinh: 1,
  cosh: 1,
  tanh: 1,
  asinh: 1,
  acosh: 1,
  atanh: 1,
  fround: 1,
  f16round: 1,
  pow: 2,
  atan2: 2,
  hypot: 2,
  fma: 3,
};
// Number's constants, as the literals they stand for: the safe integers adapt to the integer
// type around them as a written literal does, and the rest are f64.
export const NUMBER_CONSTANTS = [
  "MAX_SAFE_INTEGER",
  "MIN_SAFE_INTEGER",
  "EPSILON",
  "MAX_VALUE",
  "MIN_VALUE",
  "POSITIVE_INFINITY",
  "NEGATIVE_INFINITY",
  "NaN",
];
export function numberConstant(
  name: string,
  id: usize,
  at: Ref<Span>,
): Expr | undefined {
  const { start, end } = at;
  if (name === "MAX_SAFE_INTEGER")
    return { id, kind: "int", value: 9007199254740991n, start, end };
  if (name === "MIN_SAFE_INTEGER")
    return { id, kind: "int", value: -9007199254740991n, start, end };
  if (name === "EPSILON")
    return { id, kind: "float", value: 2.220446049250313e-16, start, end };
  if (name === "MAX_VALUE")
    return { id, kind: "float", value: 1.7976931348623157e308, start, end };
  if (name === "MIN_VALUE")
    return { id, kind: "float", value: 5e-324, start, end };
  if (name === "POSITIVE_INFINITY")
    return { id, kind: "float", value: 1 / 0, start, end };
  if (name === "NEGATIVE_INFINITY")
    return { id, kind: "float", value: -1 / 0, start, end };
  if (name === "NaN") return { id, kind: "float", value: 0 / 0, start, end };
  return undefined;
}
// The sized integer type a name is, if it is one.
export function integerNamed(name: string): Integer | undefined {
  switch (name) {
    case "i8":
      return "i8";
    case "i16":
      return "i16";
    case "i32":
      return "i32";
    case "i64":
      return "i64";
    case "i128":
      return "i128";
    case "isize":
      return "isize";
    case "u8":
      return "u8";
    case "u16":
      return "u16";
    case "u32":
      return "u32";
    case "u64":
      return "u64";
    case "u128":
      return "u128";
    case "usize":
      return "usize";
  }
  return undefined;
}

// Number's predicates, each the prelude helper it calls.
export const NUMBER_PREDICATES: Record<string, string> = {
  isNaN: "number is nan",
  isFinite: "number is finite",
  isInteger: "number is integer",
  isSafeInteger: "number is safe integer",
};
export const MATH_CONSTANTS: Record<string, f64> = {
  PI: 3.141592653589793,
  E: 2.718281828459045,
  LN2: 0.6931471805599453,
  LN10: 2.302585092994046,
  LOG2E: 1.4426950408889634,
  LOG10E: 0.4342944819032518,
  SQRT2: 1.4142135623730951,
  SQRT1_2: 0.7071067811865476,
};

// What a variable holding a part of a destructuring assignment is named by, which no program can
// write.
export const PART = "destructured ";

// How a rest tuple's element or its array reads in a message, as written: `t[2]` and `t[1...]`,
// the tuple read printed before `restSuffix`. Callers test `e` with the same two conditions,
// `t.rest[0]` reading its base `t` from `e.object.object` and `t.rest` from `e.object`.
export function restSuffix(
  restStarts: Ref<Tables["restStarts"]>,
  e: Ref<Expr>,
): string {
  if (e.kind === "index" && e.index.kind === "int")
    return `[${BigInt(restStarts.get(e.object)!) + e.index.value}]`;
  return `[${restStarts.get(e)!}...]`;
}

// A class's static property, `C.x`: a `static readonly` field, the const `C.x`, or a static
// accessor, the static methods `get x` and `set x`. Reads and writes of one are rewritten in
// place into a read of that const or a call of those methods, forms the rest of the compiler knows.
export type Static = {
  declaring: ClassId;
  field?: Access;
  getter?: BodyId;
  setter?: BodyId;
};

// What checking a body's expressions keeps between uses of its expression checker.
// Whether a parameter is written as an optional function, `f?: () => void` or `f: (() => void) | undefined`.
export function optionalFunction(p: Ref<Param>): boolean {
  if (p.type === undefined) return false;
  const t: Ref<TypeNode> = p.type;
  if (t.kind === "function") return p.optional;
  return t.kind === "union" && t.types.some((m) => m.kind === "function");
}

export class ExpressionsState {
  // The function type each arrow is given to, which types the parameters it leaves unwritten.
  expecting = new NodeMap<Expr, FunctionType>();
  // The type each generic enum's member is expected to have, by the member expression.
  wanted = new NodeMap<Expr, Type>();
  // The T a `new Promise` or `Promise.resolve` is awaited where a T is wanted for.
  awaitedAs = new NodeMap<Expr, Type>();
  // What the Promise of a function-typed parameter's call throws when awaited, as its type says,
  // though the closure an instance was given may throw less.
  promisedThrows = new NodeMap<Expr, Type>();
  // The pairs of JS shapes being compared, each taken to fit while it is.
  comparing = new TypeMap<Type, TypeSet<Type>>();
  // The pairs `passesJs` is comparing, by their ids, which a type referring to itself meets again.
  passing = new Set<string>();
  // Arrows checked to own what they capture, being stored.
  owning = new Set<usize>();
  // Array literals written where a tuple is expected, which are that tuple, and those passed where
  // a generic function takes a tuple, which are a tuple of their own elements' types.
  tuples = new NodeMap<Expr, ObjectType>();
  shaped = new Set<usize>();
  // Those passed where the tuple has optional or rest elements take its shape, by its type node.
  shapedBy = new NodeMap<Expr, Extract<TypeNode, { kind: "tuple" }>>();
  fixedLiterals = new NodeMap<Expr, FixedType>();
  // The place an assignment is checking as its target, while it does.
  writing: usize | undefined = undefined;
  // That place, when the write reads it first, as `+=` and `++` do, keeping its member.
  updating: usize | undefined = undefined;
  // Field path invalidations deferred during a plain `=` assignment until its RHS is checked.
  deferredChanges:
    | { root: LocalId | "this"; path: string; action: string; at: Expr }[]
    | undefined = undefined;
  // Fields of `this` touched by a `Mut<this>` method being called on `this`, when known.
  mutatedThisFields: string[] | undefined = undefined;
  // The assignment an expression statement is, whose value nothing uses.
  statementAssign: usize | undefined = undefined;
  // `sort` and `reverse` calls, and the member reads naming other methods, that change a copy, by
  // what the copy was read through: only their result holds the change.
  changedCopies = new Map<usize, string>();
  // The bodies of arrows given where a function giving nothing is wanted, whose result is dropped.
  ignored = new Set<usize>();
  // The `matches` test an `if` is checking as its condition, whose names its consequent binds.
  bindingTest: usize | undefined = undefined;
  // Objects of index expressions already checked, which their next read takes as checked.
  once = new Set<usize>();
  // Whether `keyed` wrote out a shorthand, so a copy of a literal made since may hold it as written.
  wroteOut = false;
  // Shorthands whose field wants a reference to all their variable holds, lent where it lives.
  lentWhole = new Set<usize>();
  // Variables a lifted function takes and only reads, lent mutably without losing what is known.
  keepsHeld = new Set<usize>();
  // The type each literal written where one is wanted meets, by the literal's id.
  meets = new Map<usize, Type>();
  // The number type a cast makes each of the values its operand chooses from, by the value's id.
  castAs = new Map<usize, Numeric>();
  // A typed array's `subarray` calls, each by the place it copies, which a write can't reach.
  subarrays = new NodeMap<Expr, string>();
  // Reads of a `Mut` through a shared reference, which give a `Ref`.
  readShared = new Set<usize>();
  // Variables read as declared, whatever a check or assignment narrowed them to.
  asDeclared = new Set<usize>();
  // Names used as the object of a field read, an index or a method call.
  objects = new Set<usize>();
  oversized: Extract<Expr, { kind: "int" }>[] = [];
  // How many \`unsafe\` blocks enclose the code being checked.
  unsafeDepth: usize;
  // Literals found to fit the type they were given, `-9223372036854775808` among them.
  fitted = new Set<usize>();
  // Powers of literals whose exponent no u32 holds, unless they became floats.
  powers: [Expr, Expr][] = [];

  constructor(unsafe: boolean) {
    this.unsafeDepth = unsafe ? 1 : 0;
  }
}

// A string, or a string literal that isn't an enum's member.
export function isText(typing: Ref<Typing>, t: Type): boolean {
  if (typeof t === "string") return t === "string";
  const r = typing.rec(t);
  return (
    r.kind === "pattern" ||
    (r.kind === "literal" &&
      typeof r.value === "string" &&
      r.owner === undefined) ||
    (r.kind === "brand" && r.base === "string")
  );
}

// A string enum's member, or a union of them, which joins into a string as its value.
export function enumText(typing: Ref<Typing>, t: Type): boolean {
  if (typeof t === "string") return false;
  const r = typing.rec(t);
  if (r.kind !== "union")
    return (
      r.kind === "literal" &&
      typeof r.value === "string" &&
      r.owner !== undefined
    );
  for (const m of r.members) if (!enumText(typing, m)) return false;
  return true;
}

// What a string's length, index and methods work on: text, or a union of string literals.
export function stringLike(typing: Ref<Typing>, t: Type): boolean {
  if (isText(typing, t)) return true;
  if (typeof t === "string") return false;
  const r = typing.rec(t);
  if (r.kind !== "union") return false;
  for (const m of r.members) if (!isText(typing, m)) return false;
  return true;
}

// The blocking file calls std:fs is written over: their parameters, what each gives, and
// whether it throws an IoError.
export function syncFileSignatures(
  typing: Mut<Typing>,
): Record<string, [Type[], Type, boolean]> {
  const bytes = typing.arrayType("u8");
  const strings = typing.arrayType("string");
  const stat = typing.tupleType(["i64", "i64", "f64", "i64"]);
  const made = typing.unionType(["string", "null"]);
  const spawned = typing.tupleType(["i64", "i64", "i64", bytes, bytes]);
  return {
    fileReadSync: [["string"], bytes, true],
    fileWriteSync: [["string", bytes], "void", true],
    pathExists: [["string"], "boolean", false],
    // Size, mode, modification time in milliseconds, and kind: 1 a file, 2 a directory, 3 a link.
    pathStat: [["string", "boolean"], stat, true],
    dirRead: [["string"], strings, true],
    pathReal: [["string"], "string", true],
    // realpath(3) itself, as fs/promises realpath calls it.
    pathRealNative: [["string"], "string", true],
    pathReadLink: [["string"], "string", true],
    dirTemp: [["string"], "string", true],
    pathRemove: [["string", "boolean", "boolean"], "void", true],
    // A path, recursive and mode, giving the first directory made, or null.
    dirMake: [["string", "boolean", "i64"], made, true],
    pathRename: [["string", "string"], "void", true],
    // From, to and the COPYFILE_ flags.
    fileCopy: [["string", "string", "i64"], "void", true],
    pathUnlink: [["string"], "void", true],
    // A path and the R_OK, W_OK and X_OK bits.
    pathAccess: [["string", "i64"], "void", true],
    // A path and a mode std has checked.
    pathChmod: [["string", "i64"], "void", true],
    // A target, the link made to it, and whether the link is symbolic.
    pathLink: [["string", "string", "boolean"], "void", true],
    // A path, atime and mtime in seconds, and whether a link is followed.
    pathUtimes: [["string", "f64", "f64", "boolean"], "void", true],
    // A command, its arguments, the working directory ("" for this one's), stdin, the runtime's
    // flags and "K=V" environment, giving the pid, exit status (-1 for a signal), signal number,
    // stdout and stderr.
    processSpawn: [
      ["string", strings, "string", bytes, "i64", strings],
      spawned,
      true,
    ],
    // A handle processSpawn gave for a child it only started, giving what processSpawn gives.
    processFinish: [["i64"], spawned, true],
  };
}

// Each string method: its parameters, what it returns, and how many arguments it needs.
export function stringMethods(
  typing: Mut<Typing>,
): Record<string, [Type[], Type, usize]> {
  const text = typing.unionType(["string", "null"]);
  const point = typing.unionType(["u32", "null"]);
  const strings = typing.arrayType("string");
  return {
    charCodeAt: [["usize"], "u16", 1],
    at: [["i64"], text, 1],
    charAt: [["i64"], "string", 1],
    codePointAt: [["usize"], point, 1],
    lastIndexOf: [["string", "i64"], "i64", 1],
    indexOf: [["string", "i64"], "i64", 1],
    includes: [["string", "i64"], "boolean", 1],
    startsWith: [["string", "i64"], "boolean", 1],
    endsWith: [["string", "i64"], "boolean", 1],
    split: [["string", "usize"], strings, 0],
    trim: [[], "string", 0],
    trimStart: [[], "string", 0],
    trimEnd: [[], "string", 0],
    toUpperCase: [[], "string", 0],
    toLowerCase: [[], "string", 0],
    replace: [["string", "string"], "string", 2],
    replaceAll: [["string", "string"], "string", 2],
    padStart: [["usize", "string"], "string", 1],
    padEnd: [["usize", "string"], "string", 1],
    repeat: [["usize"], "string", 1],
    slice: [["i64", "i64"], "string", 1],
    substring: [["i64", "i64"], "string", 1],
    normalize: [["string"], "string", 0],
    isWellFormed: [[], "boolean", 0],
    toWellFormed: [[], "string", 0],
    graphemes: [[], strings, 0],
    localeCompare: [["string"], "i64", 1],
  };
}

// The methods an array has.
// A type's name with its article, as `an 'i64'` or `a 'string'`.
export const article = (name: string) =>
  `${/^[aeiou]/i.test(name) ? "an" : "a"} '${name}'`;

// The methods that run a callback on each element.
export const CALLBACK_METHODS = new Set([
  "map",
  "filter",
  "find",
  "some",
  "every",
  "reduce",
  "forEach",
  "flatMap",
  "findIndex",
  "findLast",
  "findLastIndex",
  "reduceRight",
]);
// Generators' iterator helpers, and the std function each calls.
export const GENERATOR_HELPERS: Record<string, string> = {
  map: "iter map",
  filter: "iter filter",
  take: "iter take",
  drop: "iter drop",
  flatMap: "iter flat map",
  reduce: "iter reduce",
  toArray: "array collect",
  forEach: "iter for each",
  some: "iter some",
  every: "iter every",
  find: "iter find",
  zip: "iter zip",
  chunk: "iter chunk",
  withIndex: "iter with index",
};
// The callback methods whose callback decides yes or no.
export const PREDICATES = new Set([
  "filter",
  "find",
  "some",
  "every",
  "findIndex",
  "findLast",
  "findLastIndex",
]);
// The methods that read an array's elements by value.
export const READING_METHODS = new Set([
  "includes",
  "indexOf",
  "lastIndexOf",
  "join",
  "slice",
  "concat",
  "flat",
]);
// The methods that change an array in place, beside push, pop and sort.
// The methods giving a changed copy of the array, leaving it as it is.
export const COPYING_METHODS = new Set([
  "toReversed",
  "toSorted",
  "toSpliced",
  "with",
]);
export const CHANGING_METHODS = new Set([
  "shift",
  "unshift",
  "splice",
  "reverse",
  "fill",
  "copyWithin",
  "reserve",
  "shrinkToFit",
]);
// The methods giving an iterator over an array, as generators in the prelude.
export const ITERATORS: Record<string, string> = {
  entries: "array entries",
  keys: "array keys",
  values: "array values",
};
// The iterators an array of mutable references has, lending its elements rather than cloning them.
export const MUT_ITERATORS: Record<string, string> = {
  entries: "array entries mut",
  values: "array values mut",
};
// Searches of a sorted array, and the prelude helper each is a call of.
export const SEARCHES: Record<string, string> = {
  binarySearch: "array binary search",
  partitionPoint: "array partition point",
};
// `u8`'s statics decoding text into bytes, and the prelude function each calls.
export const BYTE_DECODERS: Record<string, string> = {
  fromBase64: "array from base64",
  fromHex: "array from hex",
};
// The methods encoding a `u8[]` as text, and the prelude function each calls.
export const BYTE_METHODS: Record<string, string> = {
  toBase64: "array to base64",
  toHex: "array to hex",
  setFromBase64: "array set from base64",
  setFromHex: "array set from hex",
};
// How many arguments each of a Map's and a Set's methods takes, and those changing it.
export const MAP_ARGUMENTS: Record<string, usize> = {
  set: 2,
  add: 1,
  get: 1,
  has: 1,
  delete: 1,
  clear: 0,
  update: 2,
  getOrInsert: 2,
  getOrInsertComputed: 2,
  keys: 0,
  values: 0,
  entries: 0,
  forEach: 1,
};
export const MAP_CHANGES = new Set([
  "set",
  "add",
  "delete",
  "clear",
  "update",
  "getOrInsert",
  "getOrInsertComputed",
]);
// Converting floats to an integer element with 'as' saturates at its bounds, where a typed array
// in JavaScript wraps modulo 2 to its bit count; said wherever 'as' is suggested for that.
export function floatInto(from: Type, to: Type): string {
  return isFloat(from) && isInteger(to)
    ? `; from a float, 'as' saturates at the bounds of '${to}', where JavaScript wraps modulo 2^${integerInfo(to).bits}${to === "u8" ? ", so 300.5 becomes 255 rather than 44" : ""}`
    : "";
}

// The array methods that change their array, which a subarray's copy can't take.
export const SUBARRAY_WRITES = new Set([
  "push",
  "pop",
  "sort",
  "shift",
  "unshift",
  "splice",
  "reverse",
  "fill",
  "copyWithin",
  "set",
  "setFromBase64",
  "setFromHex",
  "reserve",
  "shrinkToFit",
]);
// Node's Buffer methods std has besides its reads.
export const BUFFER_METHODS = new Set([
  "toString",
  "equals",
  "compare",
  "write",
  "copy",
  "swap16",
  "swap32",
  "swap64",
]);
export const BUFFER_WIDTHS = new Map<string, string>(
  Object.entries(BUFFER_READS),
);
export const BUFFER_WRITE_WIDTHS = new Map<string, string>(
  Object.entries(BUFFER_WRITES),
);
export const TYPED_MEMBERS = new Set([
  "byteLength",
  "byteOffset",
  "buffer",
  "BYTES_PER_ELEMENT",
]);
export const MUT_ARRAY_ALLOWED = new Set(["push", "pop", "shift", "unshift"]);
// The array methods a FixedArray has, those that neither change its length nor reorder it in
// place nor lend it out past the call: each runs on an array of clones of its elements.
export const FIXED_METHODS = new Set([
  "at",
  "toBase64",
  "toHex",
  ...Object.keys(SEARCHES),
  ...CALLBACK_METHODS,
  ...READING_METHODS,
  ...COPYING_METHODS,
]);
export const ARRAY_METHODS = new Set([
  "push",
  "pop",
  "sort",
  "at",
  ...Object.keys(ITERATORS),
  ...Object.keys(SEARCHES),
  ...Object.keys(BYTE_METHODS),
  ...CALLBACK_METHODS,
  ...READING_METHODS,
  ...COPYING_METHODS,
  ...CHANGING_METHODS,
]);

// The properties and methods a string, an array, or a Map or Set has, read from the sets the
// checks above accept, so the language server's member completion can't offer what doesn't
// compile; undefined for any other type. A reference is seen through.
export function builtinMembers(
  typing: Mut<Typing>,
  t: Type,
): { properties: string[]; methods: string[] } | undefined {
  const r = typing.recOf(t);
  const at = typing.unfold(r?.kind === "ref" ? r.to : t);
  if (stringLike(typing, at))
    return {
      properties: ["length"],
      methods: [
        ...new Set([
          ...Object.keys(stringMethods(typing)),
          "concat",
          ...REGEX_METHODS,
        ]),
      ],
    };
  if (typeof at === "string") return undefined;
  const rec = typing.rec(at);
  if (rec.kind === "fixed") return { properties: ["length"], methods: [] };
  if (rec.kind === "array") {
    const bytes = rec.element === "u8";
    return {
      properties:
        rec.typed !== undefined
          ? ["length", "capacity", ...TYPED_MEMBERS]
          : ["length", "capacity"],
      methods: [...ARRAY_METHODS].filter(
        (m) => bytes || BYTE_METHODS[m] === undefined,
      ),
    };
  }
  if (rec.kind === "map" && rec.dict === undefined)
    return {
      properties: ["size"],
      methods: [...(rec.set ? SET_METHODS : MAP_METHODS)],
    };
  return undefined;
}

// Whether `name` is a member of the Map or Set a class embeds.
export function collectionMember(c: Ref<ClassInfo>, name: string): boolean {
  return (
    name === "size" ||
    (c.embedded === "Set" ? SET_METHODS : MAP_METHODS).has(name)
  );
}

// Whether a class or one of its bases declares a method or an accessor `name`.
export function declaresMember(
  arenas: Ref<Arenas>,
  c: Ref<ClassInfo>,
  name: string,
): boolean {
  return (
    inheritedId(arenas, c, "methods", name) !== undefined ||
    inheritedId(arenas, c, "getters", name) !== undefined ||
    inheritedId(arenas, c, "setters", name) !== undefined
  );
}

// The name a property of an object literal is written with, a spread's aside.
export function propName(p: Ref<ObjectProp>): string {
  if (p.kind === "shorthand") return p.name;
  return p.kind === "spread" ? "" : keyText(p.key);
}

export function keyText(key: Ref<PropertyName>): string {
  return typeof key === "string" ? key : "";
}

// A field or element read on the way from a place to its root: its name, `[]` for an element,
// and for an element the kind of its index and the name an index variable has.
export type PlaceStep = { name: string; index: string; indexName: string };
// A place's root: what kind of expression it is, and a variable's name.
export type PlaceRoot = { kind: string; name: string };

// Whether an expression makes a promise: `new Promise(...)` or a `Promise` static's call.
export function makesPromise(x: Ref<Expr>): boolean {
  if (x.kind === "new")
    return x.callee.kind === "ident" && x.callee.name === "Promise";
  return (
    x.kind === "call" &&
    x.callee.kind === "member" &&
    x.callee.object.kind === "ident" &&
    x.callee.object.name === "Promise"
  );
}

// A copy of an object literal's property, method or accessor under a key now known.
export function withKey(p: Ref<ObjectProp>, key: string): ObjectProp {
  const c = cloneObjectProp(p);
  if (c.kind === "property") return { ...c, key };
  if (c.kind === "method") return { ...c, key };
  if (c.kind === "get" || c.kind === "set") return { ...c, key };
  return c;
}

// An event of walking a pipe's right side for its topics: a `%` to replace, or a tree to walk in
// its place, a replacement or a nested pipe's left side.
export type TopicEvent = { walk: boolean; node: Expr; assigned: boolean };

// A copy of a tree with fresh ids.
export function renumbered(tree: Expr, ids: Mut<Ids>): Expr {
  return renumberExpr(tree, () => nextId(ids));
}

// Whether a condition's facts rule a branch out: some binding can be nothing there.
export function ruledOut(facts: Ref<Facts>): boolean {
  for (const t of facts.values()) if (t === "never") return true;
  return false;
}

// A name a pattern binds, or one its defaults read, that is among `names`: the first is found.
export function declaredIn(
  p: Ref<Pattern>,
  names: Ref<Set<string>>,
  found: Mut<Expr[]>,
): void {
  walkWhile({ of: "pattern", node: p }, (n) => {
    if (found.length > 0) return false;
    if (n.of === "pattern" && n.node.kind === "ident" && names.has(n.node.name))
      found.push({
        id: n.node.id,
        kind: "ident",
        name: n.node.name,
        start: n.node.start,
        end: n.node.end,
      });
    else if (
      n.of === "expr" &&
      n.node.kind === "ident" &&
      names.has(n.node.name)
    )
      found.push(cloneExpr(n.node));
    return true;
  });
}

// What a pattern tests, with the type of the value it meets.
export function infoOf(type: Type, test: PatternTest): PatternInfo {
  switch (test.kind) {
    case "any":
      return { type, kind: "any" };
    case "literal":
      return test.member !== undefined
        ? { type, kind: "literal", value: test.value, member: test.member }
        : { type, kind: "literal", value: test.value };
    case "variant":
      return { type, kind: "variant", variant: test.variant, args: test.args };
    case "some":
      return { type, kind: "some", inner: test.inner, arg: test.arg };
    case "none":
      return { type, kind: "none" };
    case "or":
      return { type, kind: "or", alternatives: test.alternatives };
    case "object":
      return test.rest !== undefined
        ? {
            type,
            kind: "object",
            shapes: test.shapes,
            fields: test.fields,
            rest: test.rest,
          }
        : { type, kind: "object", shapes: test.shapes, fields: test.fields };
    case "array":
      return { type, kind: "array", element: test.element, items: test.items };
    case "range":
      return {
        type,
        kind: "range",
        member: test.member,
        low: test.low,
        high: test.high,
      };
    case "template":
      return { type, kind: "template", quasis: test.quasis, holes: test.holes };
    case "regex":
      return { type, kind: "regex", regex: test.regex, holes: test.holes };
    case "typed":
      return {
        type,
        kind: "typed",
        held: test.held,
        inner: test.inner,
        arg: test.arg,
      };
    case "at":
      return { type, kind: "at", target: test.target, pattern: test.pattern };
  }
}

// How std's matcher reads a template literal type's hole: any text, a float's or an integer's
// within its type's range, written as its least and greatest values.
export function holeText(h: Hole): string {
  if (h === "string") return "string";
  if (isFloat(h)) return "number";
  const { bits, signed } = integerInfo(h);
  const least = signed ? -(1n << BigInt(bits - 1)) : 0n;
  const greatest = signed
    ? (1n << BigInt(bits - 1)) - 1n
    : (1n << BigInt(bits)) - 1n;
  return `${least} ${greatest}`;
}

// A copy of a call, for one made from it.
export function callNode(e: Ref<Call>): Call {
  return { ...e };
}

export function templateWith(e: Ref<Expr>, exprs: Expr[]): Expr {
  if (e.kind !== "template") return cloneExpr(e);
  const made: Extract<Expr, { kind: "template" }> = { ...e, exprs };
  return made;
}

export function binaryWith(e: Ref<Expr>, left: Expr, right: Expr): Expr {
  if (e.kind !== "binary") return cloneExpr(e);
  const made: Extract<Expr, { kind: "binary" }> = { ...e, left, right };
  return made;
}

export function newNode(
  e: Ref<Extract<Expr, { kind: "new" }>>,
): Extract<Expr, { kind: "new" }> {
  return { ...e };
}

// A copy of a call or `new` with other arguments.
export function withArgs(
  e: Ref<Extract<Expr, { kind: "call" | "new" }>>,
  args: Expr[],
): Expr {
  if (e.kind === "call") return { ...e, args };
  return { ...e, args };
}

// Copies of type nodes, for a node made from another.
export function cloneTypeNodes(list: Ref<TypeNode[]>): TypeNode[] {
  let out: TypeNode[] = [];
  for (const t of list) out.push(cloneTypeNode(t));
  return out;
}

// Copies of a tuple type's elements.
export function cloneElements(
  list: Ref<Extract<TypeNode, { kind: "tuple" }>["elements"]>,
): Extract<TypeNode, { kind: "tuple" }>["elements"] {
  let out: Extract<TypeNode, { kind: "tuple" }>["elements"] = [];
  for (const x of list)
    out.push({
      id: x.id,
      name: x.name,
      type: cloneTypeNode(x.type),
      optional: x.optional,
      rest: x.rest,
      start: x.start,
      end: x.end,
    });
  return out;
}

// What walking a pipe's right side finds, in order: its `%`s, the trees to walk in their place,
// and `%`s assigned.
export function topicEvents(
  body: Ref<Expr>,
  rewrites: Ref<Rewrites>,
): TopicEvent[] {
  let events: TopicEvent[] = [];
  const top = body.id;
  walkWhile({ of: "expr", node: body }, (item) => {
    if (item.of !== "expr") return true;
    const now = rewrites.rewritten(item.node);
    // A replacement has the id of what it replaced, so one being walked is not looked up again.
    if (now !== undefined && now.id !== top) {
      events.push({ walk: true, node: now, assigned: false });
      return false;
    }
    const n = item.node;
    if (n.kind === "assign" && n.target.kind === "topic")
      events.push({ walk: false, node: cloneExpr(n.target), assigned: true });
    if (n.kind === "update" && n.operand.kind === "topic")
      events.push({ walk: false, node: cloneExpr(n.operand), assigned: true });
    if (n.kind === "topic") {
      events.push({ walk: false, node: cloneExpr(n), assigned: false });
      return false;
    }
    if (n.kind === "pipe") {
      const left = rewrites.rewritten(n.value);
      events.push({
        walk: true,
        node: cloneExpr(left !== undefined ? left : n.value),
        assigned: false,
      });
      return false;
    }
    return true;
  });
  return events;
}

// Whether a function declares type parameters other than lifetimes.
export function genericIn(f: Ref<Body> | undefined): boolean {
  if (f === undefined || f.typeParams === undefined) return false;
  for (const p of f.typeParams) if (!isLifetime(p)) return true;
  return false;
}

// The strings of `String.raw`'s first argument when called, `{ raw: [...] }` of string literals.
export function rawStrings(first: Ref<Expr>): string[] | undefined {
  if (first.kind !== "object" || first.props.length !== 1) return undefined;
  return rawProp(first.props[0]!);
}
export function rawProp(prop: Ref<ObjectProp>): string[] | undefined {
  if (
    prop.kind !== "property" ||
    prop.key !== "raw" ||
    prop.value.kind !== "array"
  )
    return undefined;
  let strings: string[] = [];
  for (const p of prop.value.elements) {
    if (p === undefined || p.kind !== "string") return undefined;
    strings.push(p.value);
  }
  return strings;
}

// A disposer is the drop's to run, once: a call written out would be a second run. An async
// one, `awaited`, is the 'await using' declaration's to await.
export function disposedByHand(at: Ref<Expr>, awaited: boolean): CompileError {
  if (awaited)
    return catalogued("E0710", "expr.asyncDisposeByHand", [], at.start, at.end);
  return catalogued("E0710", "expr.disposeByHand", [], at.start, at.end);
}

/** @throws {CompileError} */
export function notByHand(e: Ref<Expr>): void {
  if (
    e.kind === "index" &&
    (isDisposeKey(e.index) || isAsyncDisposeKey(e.index))
  )
    throw disposedByHand(e, isAsyncDisposeKey(e.index));
}

// A path as a message shows it, the collection a class extending Map or Set embeds left unsaid.
export const shownPath = (path: string) => path.replaceAll(`.${EMBEDDED}`, "");

// How an index reads in a message: a name or a number as written, anything else as `...`.
export function indexText(e: Ref<Expr>): string {
  return e.kind === "ident"
    ? e.name
    : e.kind === "int"
      ? String(e.value)
      : "...";
}

// Whether a value a timer passes on is a name or a literal, read the same when set and when run.
export function plainArg(x: Ref<Expr>): boolean {
  if (x.kind === "unary") return x.op === "-" && plainArg(x.operand);
  return (
    x.kind === "ident" ||
    x.kind === "int" ||
    x.kind === "float" ||
    x.kind === "bigint" ||
    x.kind === "string" ||
    x.kind === "bool" ||
    x.kind === "null"
  );
}

// The name a parameter's pattern binds, as a signature shows it, or `_`.
export function patternName(p: Ref<Pattern>): string {
  return p.kind === "ident" || p.kind === "variant" ? p.name : "_";
}

// The name a property written `key: value` gives, unless its key is computed.
export function propertyKey(p: Ref<ObjectProp>): string | undefined {
  if (p.kind !== "property") return undefined;
  return keyName(p.key);
}

export function keyName(key: Ref<PropertyName>): string | undefined {
  return typeof key === "string" ? key : undefined;
}

// Whether a part of an object literal is a property whose value is the literal `value`.
export function propertyHolds(
  p: Ref<ObjectProp>,
  value: string | bigint | boolean,
): boolean {
  return p.kind === "property" && literalValue(p.value) === value;
}

// The operator a compound assignment applies, `=` for a plain one.
export function assignedWith(op: AssignOp): BinaryOp | "=" | undefined {
  switch (op) {
    case "=":
      return "=";
    case "+=":
      return "+";
    case "-=":
      return "-";
    case "*=":
      return "*";
    case "/=":
      return "/";
    case "%=":
      return "%";
    case "&=":
      return "&";
    case "|=":
      return "|";
    case "^=":
      return "^";
    case "<<=":
      return "<<";
    case ">>=":
      return ">>";
    case ">>>=":
      return ">>>";
    case "&&=":
      return "&&";
    case "||=":
      return "||";
    case "??=":
      return "??";
    case "**=":
      return "**";
  }
}

// A literal type's value as a property name, as JavaScript names a key.
export function literalKey(v: string | bigint | boolean): string {
  if (typeof v === "string") return v;
  if (typeof v === "bigint") return v.toString();
  return v ? "true" : "false";
}

// Whether a value is written as nothing: `null`, or `undefined` where no local of that name is.
export function writtenEmpty(
  e: Ref<Expr>,
  locals: Ref<NodeMap<Expr | Stmt | Param | ObjectProp, LocalId>>,
): boolean {
  return (
    e.kind === "null" ||
    (e.kind === "ident" && e.name === "undefined" && !locals.has(e))
  );
}

// The name an expression reads, when it is a name.
export function identName(x: Ref<Expr>): string | undefined {
  return x.kind === "ident" ? x.name : undefined;
}

// Why a value can't be cloned, the catalog's `key` with `args`; said of an array method `by` that
// gives clones of elements, it is the key's `Elements` form, naming `by` first.
export function cloneRefused(
  key: string,
  args: string[],
  at: Ref<Span>,
  by: string | undefined,
): CompileError {
  return by !== undefined
    ? catalogued("E0213", `${key}Elements`, [by!, ...args], at.start, at.end)
    : catalogued("E0213", key, args, at.start, at.end);
}

// How many arguments a call or `new` is written with.
export function argCount(
  e: Ref<Extract<Expr, { kind: "call" | "new" }>>,
): usize {
  if (e.kind === "call") return e.args.length;
  return e.args === undefined ? 0 : e.args.length;
}

// The name a type reference names, as a package's class's base is written.
export function refName(t: Ref<TypeNode>): string | undefined {
  return t.kind === "ref" ? t.name : undefined;
}

// The name an object type's member is written with, unless computed or a signature.
export function memberName(m: Ref<TypeMember>): string | undefined {
  if (
    m.kind !== "property" &&
    m.kind !== "method" &&
    m.kind !== "get" &&
    m.kind !== "set"
  )
    return undefined;
  return nameText(m.name);
}

// A property name written as a name, not computed.
export function nameText(n: Ref<PropertyName>): string | undefined {
  return typeof n === "string" ? n : undefined;
}

// The name a place's root is, through fields, elements and `!`s.
export function rootName(e: Ref<Expr>): string | undefined {
  if (e.kind === "member" || e.kind === "index") return rootName(e.object);
  if (e.kind === "nonNull") return rootName(e.expr);
  return e.kind === "ident" ? e.name : undefined;
}

// Whether a `!` is marked redundant; undefined when it isn't marked, or isn't a `!`.
export function bangMark(e: Ref<Expr>): boolean | undefined {
  return e.kind === "nonNull" ? e.redundant : undefined;
}

// The message rejecting an expression form the checker has no meaning for, by its key.
export function expressionForm(kind: string): string {
  switch (kind) {
    case "super":
      return EXPRESSION_FORMS.super;
    case "spread":
      return EXPRESSION_FORMS.spread;
    case "function":
      return EXPRESSION_FORMS.function;
    case "class":
      return EXPRESSION_FORMS.class;
    case "privateName":
      return EXPRESSION_FORMS.privateName;
    case "index":
      return EXPRESSION_FORMS.index;
    case "instantiation":
      return EXPRESSION_FORMS.instantiation;
    case "meta":
      return EXPRESSION_FORMS.meta;
    case "import":
      return EXPRESSION_FORMS.import;
    case "topic":
      return EXPRESSION_FORMS.topic;
    case "comptime":
      return EXPRESSION_FORMS.comptime;
    case "sequence":
      return EXPRESSION_FORMS.sequence;
    case "tagged":
      return EXPRESSION_FORMS.tagged;
  }
  // As reading a form with no name gives.
  return "unsupported.undefinedForm";
}

// The name a place written in JS has, as a message shows it.
export function placeName(e: Ref<Expr>): string {
  return e.kind === "member" || e.kind === "ident" ? e.name : "undefined";
}

// The type parameter a parameter's type names, written bare.
export function refParamName(p: Ref<Param>): string | undefined {
  return p.type !== undefined &&
    p.type.kind === "ref" &&
    p.type.args.length === 0
    ? p.type.name
    : undefined;
}

// The interior-mutable type a name names.
export function interiorNamed(
  name: string,
): InteriorRecord["which"] | undefined {
  switch (name) {
    case "Atomic":
      return "Atomic";
    case "Lock":
      return "Lock";
    case "RwLock":
      return "RwLock";
    case "Cell":
      return "Cell";
  }
  return undefined;
}

// The parameters typed with one of a body's `const` type parameters itself, as `x: T`.
export function constParams(f: Ref<Body>): usize[] {
  let out: usize[] = [];
  if (f.typeParams === undefined) return out;
  for (let i: usize = 0; i < f.params.length; i++) {
    const param: Ref<Param> = f.params[i]!;
    if (param.rest || param.type === undefined) continue;
    const t: Ref<TypeNode> = param.type!;
    if (t.kind !== "ref" || t.args.length > 0) continue;
    for (const p of f.typeParams)
      if (p.name === t.name && p.modifiers.includes("const")) out.push(i);
  }
  return out;
}

// Whether an expression is an `as` or a `satisfies` written on a variable, `this`, or a path of
// fields, elements and `!`s below one, which can be checked twice to the same result.
export function wrapsPlace(e: Ref<Expr>): boolean {
  if (e.kind === "satisfies") return readsPlace(e.expr);
  return e.kind === "as" && !constAssertion(e) && readsPlace(e.expr);
}

// Whether an expression is such a place, wrappers on its path included.
export function readsPlace(e: Ref<Expr>): boolean {
  if (e.kind === "ident" || e.kind === "this") return true;
  if (e.kind === "member") return !e.optional && readsPlace(e.object);
  if (e.kind === "index")
    return !e.optional && readsPlace(e.object) && plainIndex(e.index);
  if (e.kind === "nonNull")
    return e.narrows === undefined && readsPlace(e.expr);
  return wrapsPlace(e);
}

function plainIndex(e: Ref<Expr>): boolean {
  if (e.kind === "int" || e.kind === "string") return true;
  if (e.kind === "binary") return plainIndex(e.left) && plainIndex(e.right);
  if (e.kind === "unary") return plainIndex(e.operand);
  return readsPlace(e);
}

// Whether such a wrapper is on the path of fields, elements and `!`s an expression reads.
export function holdsWrapper(e: Ref<Expr>): boolean {
  if (e.kind === "member") return holdsWrapper(e.object);
  if (e.kind === "index") return holdsWrapper(e.object);
  if (e.kind === "nonNull") return holdsWrapper(e.expr);
  return wrapsPlace(e);
}

// The ids of an expression and of each one its path of fields, elements, `!`s and wrappers reads.
export function pathIds(e: Ref<Expr>): usize[] {
  const above: usize[] =
    e.kind === "member" || e.kind === "index"
      ? pathIds(e.object)
      : e.kind === "nonNull" || e.kind === "as" || e.kind === "satisfies"
        ? pathIds(e.expr)
        : [];
  return [e.id, ...above];
}

// Records the path of what is called, changed, lent or looped over, which acts on the place itself
// rather than on what is read out of it.
export function actsOnPlace(tables: Mut<Tables>, e: Ref<Expr>): void {
  for (const id of pathIds(e)) tables.placesActedOn.add(id);
}

// Whether an expression is written `as const`.
export function constAssertion(e: Ref<Expr>): boolean {
  return (
    e.kind === "as" &&
    e.type.kind === "ref" &&
    e.type.name === "const" &&
    e.type.args.length === 0
  );
}

export function combinerNamed(name: string): Combiner | undefined {
  if (name === "all") return "all";
  if (name === "race") return "race";
  if (name === "allSettled") return "allSettled";
  if (name === "any") return "any";
  return undefined;
}

// A callback's parameter type for a value it is passed: the value when it copies, a borrow of it
// otherwise.
export function lentType(typing: Mut<Typing>, u: Type): Type {
  return typing.isCopy(u) ? u : typing.refType(u, false);
}

export function socketNamed(
  name: string,
):
  | "TcpListener"
  | "TcpStream"
  | "UnixListener"
  | "UnixStream"
  | "UdpSocket"
  | undefined {
  if (name === "TcpListener") return "TcpListener";
  if (name === "TcpStream") return "TcpStream";
  if (name === "UnixListener") return "UnixListener";
  if (name === "UnixStream") return "UnixStream";
  if (name === "UdpSocket") return "UdpSocket";
  return undefined;
}

// A function lifted out of the body around it is named `<body>.<name>+<offset>`; a message names
// it as written, and a private member without the class a subclass's own is renamed for.
export function writtenAs(symbol: string): string {
  const plus = symbol.lastIndexOf("+");
  return plus < 0
    ? symbol.replace(/(#[^@]*)@.*$/, "$1")
    : symbol.slice(symbol.lastIndexOf(".", plus) + 1, plus);
}

// A body's name as written. A nested function's closure is named for the function around it.
export function bodyWritten(b: Ref<Body>): string {
  return b.closure?.self ?? writtenAs(b.name);
}

export function recOf<T extends Type>(typing: Ref<Typing>, t: T | undefined) {
  return t === undefined || typeof t === "string"
    ? undefined
    : typing.rec(t as Exclude<T, string>);
}

export function kindOf(typing: Ref<Typing>, t: Type | undefined) {
  return typing.kindOf(t);
}

export function isRefType(typing: Ref<Typing>, t: Type): t is RefType {
  return kindOf(typing, t) === "ref";
}

export function isArray(typing: Ref<Typing>, t: Type): t is ArrayType {
  return kindOf(typing, t) === "array";
}

// Whether a value holds an array of references, growable or fixed.
export function holdsRefArray(typing: Ref<Typing>, t: Type): boolean {
  return typing.holdsPart(
    t,
    (u) =>
      (isArray(typing, u) && typing.holdsRef(typing.rec(u).element)) ||
      (isFixed(typing, u) && typing.holdsRef(typing.rec(u).element)),
    true,
  );
}

export function isFixed(typing: Ref<Typing>, t: Type): t is FixedType {
  return kindOf(typing, t) === "fixed";
}

export function printable(typing: Ref<Typing>, t: Type): boolean {
  const r = recOf(typing, t);
  return (
    r === undefined ||
    r.kind === "literal" ||
    r.kind === "pattern" ||
    (r.kind === "union" && r.members.every((m) => printable(typing, m)))
  );
}

// The function type a type parameter is bounded by, if it is.
export function boundFunction(typing: Ref<Typing>, t: Type) {
  const r = recOf(typing, t);
  const bound = r?.kind === "param" ? r.bound : undefined;
  return kindOf(typing, bound) === "function"
    ? (bound as FunctionType)
    : undefined;
}

// A type parameter no instance has given a type yet, as a generic body's definition holds.
export function placeholder(typing: Ref<Typing>, t: Type) {
  const r = recOf(typing, t);
  return r?.kind === "param" && r.concrete === undefined;
}

// A declaration's scope is the closest arrow, match arm, block, loop or `try` around it; it
// captures the place only where a `%` is inside that scope.
export function hidesIn(
  n: AnyNode,
  scope: AnyNode,
  names: Ref<Set<string>>,
  found: Mut<Expr[]>,
): void {
  if (found.length > 0) return;
  const kind =
    n.of === "stmt" ? n.node.kind : n.of === "expr" ? n.node.kind : "";
  const opens =
    n.of === "matchArm" ||
    (n.of === "expr" && kind === "arrow") ||
    (n.of === "stmt" &&
      (kind === "block" ||
        kind === "for" ||
        kind === "forOf" ||
        kind === "forIn" ||
        kind === "try"));
  const within = opens ? reborrowNode(n) : reborrowNode(scope);
  // Parameters, `let` declarators, match patterns, catch parameters and destructuring declare names.
  const declares =
    n.of === "param" ||
    n.of === "matchArm" ||
    n.of === "declarator" ||
    (n.of === "stmt" && kind === "try") ||
    (n.of === "expr" && kind === "destructure");
  const topical =
    n.of !== "stmts" &&
    declares &&
    someNode(
      reborrowNode(within),
      (c) => c.of === "expr" && c.node.kind === "topic",
    );
  forEachChild(reborrowNode(n), (c) => {
    if (declares && c.of === "pattern") {
      if (topical) declaredIn(c.node, names, found);
    } else hidesIn(c, reborrowNode(within), names, found);
  });
}

// A copy of an expression standing where `at` was, for messages and for keys by position.
export function spanned(e: Expr, at: Ref<Expr>): Expr {
  return respanExpr(e, { start: at.start, end: at.end });
}

// Whether a literal pattern can never match a field of a literal type.
export function contradicts(
  typing: Ref<Typing>,
  x: Ref<Pattern>,
  field: Type,
): boolean {
  const r = recOf(typing, field);
  if (r?.kind !== "literal" || x.kind !== "literal") return false;
  return literalOf(x.value) !== r.value;
}

// The variant among a type's members that a pattern names: `Circle`, or `Shape.Circle`.
export function variantNamed(
  typing: Ref<Typing>,
  members: Ref<Type[]>,
  name: string,
): VariantType | undefined {
  const parts = name.split(".");
  const member = parts.at(-1)!;
  const owner = parts.length > 1 ? parts.slice(0, -1).join(".") : undefined;
  for (const m of members) {
    const r = recOf(typing, m);
    if (
      r?.kind === "variant" &&
      r.member === member &&
      (owner === undefined || r.enum === owner)
    )
      return m as VariantType;
  }
  return undefined;
}

// A call gives every parameter but the optional ones it leaves out, which come last.
/** @throws {CompileError} */
export function arity(given: usize, params: Ref<Param[]>, at: Ref<Span>) {
  // A rest parameter's array is packed from what follows the others, when they are all given.
  let required: usize = 0;
  for (const p of params) if (!p.optional && !p.rest) required++;
  if (
    params.length > 0 &&
    params[params.length - 1]!.rest &&
    given + 1 < params.length
  ) {
    if (given < required)
      throw catalogued(
        "E0501",
        required === 1 ? "expr.atLeastOneArg" : "expr.atLeastArgs",
        [`${required}`, `${given}`],
        at.start,
        at.end,
      );
  }
  if (given >= required && given <= params.length) return;
  const expected =
    required === params.length ? `${required}` : `${required}-${params.length}`;
  throw catalogued(
    "E0501",
    expected === "1" ? "expr.expectedOneArg" : "expr.expectedArgs",
    [expected, `${given}`],
    at.start,
    at.end,
  );
}

// Why a string method can't take a 'RegExp' kept where its pattern isn't known.
export function untypedMatches(what: string, at: Ref<Span>): CompileError {
  return catalogued("E0508", "expr.regexUnknown", [what], at.start, at.end);
}

export function tuplePartsNow(e: Ref<Expr>): (Expr | undefined)[] {
  let out: (Expr | undefined)[] = [];
  if (e.kind === "array") {
    for (const x of e.elements)
      out.push(x === undefined ? undefined : cloneExpr(x));
  } else if (e.kind === "object") {
    for (const p of e.props)
      out.push(p.kind === "property" ? cloneExpr(p.value) : undefined);
  }
  return out;
}

// How JavaScript shows a pattern given as a string: a '/' not already escaped, outside a class,
// and line terminators escaped, and an empty one as '(?:)'.
export function shownSource(pattern: string): string {
  if (pattern === "") return "(?:)";
  let out = "",
    inClass = false;
  for (let i = 0; i < pattern.length; i++) {
    const c = pattern[i]!;
    if (c === "\\" && i + 1 < pattern.length) {
      out += c + pattern[++i];
      continue;
    }
    if (c === "[") inClass = true;
    else if (c === "]") inClass = false;
    out +=
      c === "/" && !inClass
        ? "\\/"
        : c === "\n"
          ? "\\n"
          : c === "\r"
            ? "\\r"
            : c === "\u2028"
              ? "\\u2028"
              : c === "\u2029"
                ? "\\u2029"
                : c;
  }
  return out;
}

// A typed array's element as std's helpers for it are named, f64 by its own name rather than
// as the 'number' a diagnostic shows.
export function typedElement(typing: Ref<Typing>, element: Type): string {
  const shown = typing.show(element);
  return shown === "number" ? "f64" : shown;
}

/** @throws {CompileError} */
export function bufferArity(
  e: Ref<Call>,
  least: usize,
  most: usize,
  key: string,
  args: string[] = [],
): void {
  if (e.args.length < least || e.args.length > most)
    throw catalogued("E0504", key, args, e.start, e.end);
}

// Literals, and unions of them, are written as their values.
export function joinable(typing: Ref<Typing>, t: Type): boolean {
  const r = recOf(typing, t);
  if (
    isNumeric(t) ||
    t === "boolean" ||
    t === "string" ||
    r?.kind === "literal"
  )
    return true;
  if (r?.kind !== "union") return false;
  for (const m of r.members) if (!joinable(typing, m)) return false;
  return true;
}

// The state a StateRouter's handlers take, for a method of one.
export function routerState(
  typing: Ref<Typing>,
  owner: Type,
): Type | undefined {
  if (typeof owner === "string") return undefined;
  const r = typing.rec(owner);
  if (r.kind !== "class") return undefined;
  const g = r.generic;
  return g !== undefined && g.name === "StateRouter" ? g.args[0]! : undefined;
}

export function isInterface(typing: Ref<Typing>, t: Type): t is InterfaceType {
  return kindOf(typing, t) === "interface";
}

// A numeric literal's value, negated or not: a bigint for an integer, a number for a float.
export function numberLiteral(a: Ref<Expr>): bigint | f64 | undefined {
  if (a.kind === "int") return a.value;
  if (a.kind === "float") return a.value;
  if (a.kind === "unary" && a.op === "-") {
    const n = numberLiteral(a.operand);
    if (typeof n === "bigint") return -n;
    return n === undefined ? undefined : -n;
  }
  return undefined;
}

// A property or method of an `unknown`, which has none until a check says what it holds.
export function unnarrowed(
  e: Ref<Extract<Expr, { kind: "member" }>>,
): CompileError {
  return catalogued(
    "E0502",
    "expr.unknownProperty",
    [shownName(e.name)],
    e.start,
    e.end,
  );
}

export function isDyn(typing: Ref<Typing>, t: Type): t is DynType {
  return kindOf(typing, t) === "dyn";
}

export function isClassType(typing: Ref<Typing>, t: Type): t is ClassType {
  return kindOf(typing, t) === "class";
}

export function isFutureOrHandle(
  typing: Ref<Typing>,
  t: Type,
): t is FutureType | HandleType {
  const kind = kindOf(typing, t);
  return kind === "future" || kind === "handle";
}

export function chainedNow(e: Ref<Expr>): boolean {
  if (e.kind === "member" || e.kind === "index")
    return e.optional || chainedNow(e.object);
  if (e.kind === "call") return e.optional || chainedNow(e.callee);
  return false;
}

export function isMapType(typing: Ref<Typing>, t: Type): t is MapType {
  return kindOf(typing, t) === "map";
}

// A dictionary isn't iterable, as a plain object isn't in JavaScript.
export function notIterable(at: Ref<Span>): CompileError {
  return catalogued("E0119", "expr.dictionaryLoop", [], at.start, at.end);
}

// Whether an object literal has a computed key, which `keyed` makes known.
export function computesKeys(
  e: Ref<Extract<Expr, { kind: "object" }>>,
): boolean {
  for (const p of e.props)
    if (
      p.kind !== "shorthand" &&
      p.kind !== "spread" &&
      typeof p.key !== "string"
    )
      return true;
  return false;
}

// The bound of a type parameter.
export function paramBound(typing: Ref<Typing>, t: Type): Type | undefined {
  const r = recOf(typing, t);
  return r !== undefined && r.kind === "param" ? r.bound : undefined;
}

export function isObjectType(typing: Ref<Typing>, t: Type): t is ObjectType {
  return kindOf(typing, t) === "object";
}

// A brand's base, which `Math` works on as it would on any of its values; a unit stays, since
// what `Math` gives would lose it.
export function brandBase(typing: Ref<Typing>, t: Type): Type {
  const r = recOf(typing, t);
  return r?.kind === "brand" && r.unit === undefined ? r.base : t;
}

export function membersOf(typing: Ref<Typing>, t: Type): Type[] {
  const r = recOf(typing, t);
  return r !== undefined && r.kind === "union" ? r.members.slice() : [t];
}

// Whether a union holds `t` as one of its members.
export function unionHolds(typing: Ref<Typing>, to: Type, t: Type): boolean {
  const r = recOf(typing, to);
  return r !== undefined && r.kind === "union" && r.members.includes(t);
}

export function isUnionType(typing: Ref<Typing>, t: Type): t is UnionType {
  return kindOf(typing, t) === "union";
}

// Whether a type is a JsValue, a handle to any JS value.
export function isJsValueType(typing: Ref<Typing>, t: Type): boolean {
  const r = recOf(typing, t);
  return r !== undefined && r.kind === "block" && r.which === "JsValue";
}

// Whether `e` is written as a name, as `this` or a variable it moved to is.
export function isNamed(e: Ref<Expr>): boolean {
  return e.kind === "this" || e.kind === "ident";
}

// The base a class's own copy of a base's method lends `to` from what is `named`, `this` or a
// variable it moved to: the class embeds it where the object starts, so it is lent as the base's own is.
export function basePart(
  typing: Mut<Typing>,
  owner: ClassType | undefined,
  self: ClassType | undefined,
  named: boolean,
  type: Type | undefined,
  to: Type,
): Type | undefined {
  if (
    !named ||
    owner === undefined ||
    self === undefined ||
    type !== self ||
    !typing.derives(self, owner)
  )
    return undefined;
  if (typing.sameLowered(owner, to)) return owner;
  // In a generic subclass's copy of a base method, `owner` may hold `within`-placeholders
  // (`B<T_within>`) while `to` holds concrete type arguments (`B<i64>`).
  const ro = typing.rec(owner);
  const rt = typing.recOf(to);
  if (
    ro.generic !== undefined &&
    rt?.kind === "class" &&
    rt.generic !== undefined &&
    ro.name.split("<")[0]! === rt.name.split("<")[0]! &&
    ro.generic.name === rt.generic.name &&
    ro.generic.args.length === rt.generic.args.length
  ) {
    const oArgs = ro.generic.args.slice();
    const tArgs = rt.generic.args.slice();
    if (
      oArgs.every((a, i) => {
        const oa = typing.paramTarget(a);
        const ta = typing.paramTarget(tArgs[i as usize]!);
        return typing.sameLowered(oa, ta) && typing.sameLowered(ta, oa);
      })
    )
      return to;
  }
  return undefined;
}

// Whether a type parameter stands for a plain value, as one bounded by a union or primitive
// does: a primitive, literal, pattern or brand, or a union of them. One with an interface or
// object bound offers its bound's members, even as the `never` a left-out optional stands for.
export function valueParam(typing: Ref<Typing>, r: Ref<ParamRecord>): boolean {
  if (r.bound !== undefined) return false;
  if (r.within === true) return true;
  const c = recOf(typing, r.concrete);
  if (c === undefined || c.kind !== "union")
    return plainValue(typing, r.concrete!);
  for (const m of c.members) if (!plainValue(typing, m)) return false;
  return true;
}

export function plainValue(typing: Ref<Typing>, t: Type): boolean {
  const k = kindOf(typing, t);
  return k === undefined || k === "literal" || k === "pattern" || k === "brand";
}
